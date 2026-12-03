# Herdr Flow — GitHub PR queries by ticket key. Sourced, never executed. Read-only:
# only `gh pr list|view`, `gh api` GET and read-only GraphQL.
# bash 3.2 compatible, safe under `set -u`. HF_GH_BIN is stubbable.
# Repo commands run inside HF_MAIN so gh picks the repository.
HF_HOME="${HF_HOME:-$HOME/.herdr-flow}"
HF_FORGE_TIMEOUT="${HF_FORGE_TIMEOUT:-20}"

# hf_tmo SECONDS CMD... -> runs CMD, killed after SECONDS (no `timeout` on macOS).
# perl alarm when present (the alarm survives exec), else background + kill.
hf_tmo() {
  local secs="$1" pid wd rc
  shift
  if command -v perl >/dev/null 2>&1; then
    # Own process group, killed whole on expiry: a stray grandchild must not hold our pipe open.
    perl -e 'my $s = shift; setpgrp(0, 0); my $p = fork; if (!$p) { exec @ARGV or exit 127 }
      $SIG{ALRM} = sub { kill "TERM", -$$; exit 124 }; alarm $s; waitpid $p, 0; exit($? >> 8)' "$secs" "$@"
    return $?
  fi
  "$@" &
  pid=$!
  ( sleep "$secs"; kill "$pid" 2>/dev/null ) >/dev/null 2>&1 &
  wd=$!
  wait "$pid" 2>/dev/null; rc=$?
  kill "$wd" 2>/dev/null
  wait "$wd" 2>/dev/null
  return $rc
}

# _hf_gh ARGS... -> gh inside HF_MAIN with the timeout; stdout is the JSON.
_hf_gh() { ( cd "${HF_MAIN:-.}" 2>/dev/null; hf_tmo "$HF_FORGE_TIMEOUT" "${HF_GH_BIN:-gh}" "$@" ); }

# hf_prs_for_key KEY -> lines "ref<TAB>state<TAB>head<TAB>base<TAB>url", sorted by ref; state is
# open|merged|closed. Only PRs whose head branch or title STARTS with KEY (case-insensitive;
# "[KEY]" counts; DEMO-12 does not match DEMO-123). Plain search also returns PRs that merely mention it.
hf_prs_for_key() {
  local key="${1:-}" out
  [ -n "$key" ] || return 1
  out=$(_hf_gh pr list --state all --search "$key" --limit 50 \
    --json number,state,headRefName,baseRefName,title,url) || {
    echo "forge: gh failed for $key" >&2; return 1; }
  printf '%s' "$out" | jq -r --arg k "$key" '
    ("^\\[?" + $k + "([^0-9]|$)") as $re
    | .[] | select((.headRefName | test($re; "i")) or (.title | test($re; "i")))
    | [ ("#" + (.number | tostring)), (.state | ascii_downcase), .headRefName, .baseRefName, .url ] | @tsv' | sort
}

# The "who must act" rule. jq args: $me (HF_ME), $bots (lowercase logins, HF_REVIEW_BOTS).
# review($th; $chg): $th = unresolved threads [{first, last}] (login of the first and the last comment, null when unknown);
# $chg = [{login, pushed}] (current CHANGES_REQUESTED reviews; pushed = a commit newer than the review).
#  - thread: to answer when its last comment is not by HF_ME (to_answer_bots: those by a bot, counted inside to_answer), waiting when it is.
#  - bots never answer: a bot's thread HF_ME replied to waits on nobody, and a bot's CHANGES_REQUESTED is ignored.
#  - changes requested by R: the reviewer's turn when HF_ME pushed after the review, or R has unresolved threads and HF_ME
#    holds the last word in all of them; otherwise it is mine.
HF_REVIEW_JQ='
def lc: (. // "") | ascii_downcase;
def isme: ($me != "") and (lc == ($me | ascii_downcase));
def isbot: lc as $a | ($a | endswith("[bot]")) or ($bots | index($a) != null);
def review($th; $chg):
  ($th | map(select(.last | isme | not))) as $ta
  | ($th | map(select((.last | isme) and ((.first | isbot) | not)))) as $tw
  | ($chg | map(select(.login | isbot | not)) | map(. as $c | $c + {turn: (if $c.pushed or (([$th[] | select((.first | lc) == ($c.login | lc))]) as $mine
        | ($mine | length) > 0 and ($mine | all(.last | isme))) then "reviewer" else "me" end)})) as $cs
  | { to_answer: ($ta | length),
      to_answer_bots: ($ta | map(select(.last | isbot)) | length),
      to_answer_by: ($ta | map(.last // "?") | unique),
      waiting_reviewer: ($tw | length),
      waiting_on: ([$tw[].first | select(. != null and (isme | not) and (isbot | not))] + [$cs[] | select(.turn == "reviewer") | .login] | unique),
      changes_requested_by: [$cs[].login],
      changes_pending_on: (if ($cs | length) == 0 then null elif ($cs | any(.turn == "me")) then "me" else "reviewer" end),
      changes: ($cs | map({key: .login, value: .turn}) | from_entries) };
'
# _hf_bots -> HF_REVIEW_BOTS as a JSON array of lowercase logins
_hf_bots() { printf '%s\n' ${HF_REVIEW_BOTS:-} | jq -R 'ascii_downcase' | jq -cs 'map(select(length > 0))'; }

# hf_pr_state REF -> one JSON object:
#   {ref, state: open|merged|closed, draft, conflict, ci: {status: success|failing|pending|none, failing: [names]},
#    approvals: {count, stale}, reviewers_pending: [..], unresolved_threads (null when unknown),
#    comments: [{id, author}] (last 5), head_sha, base, merged_by, merged_at,
#    approved_by / changes_by (logins of current approvals / change requests),
#    changes_requested (a current CHANGES_REQUESTED review), merge_sha (null until merged),
#    author (PR author), last_author (newest commit's author; equals `author` when it is the same person),
#    review: {to_answer, to_answer_bots (subset of to_answer), to_answer_by: [logins of those last comments], waiting_reviewer, waiting_on: [logins],
#             changes_requested_by: [logins], changes_pending_on: "me"|"reviewer"|null, changes: {login: "me"|"reviewer"}}
#      (see HF_REVIEW_JQ: unresolved threads whose last comment is not HF_ME are "to answer"; by HF_ME, "waiting reviewer")}
# REF: `#101` (or 101).
hf_pr_state() {
  local ref="${1:-}" n view revc threads
  [ -n "$ref" ] || return 1
  n="${ref#\#}"
  view=$(_hf_gh pr view "$n" --json number,state,isDraft,mergeable,statusCheckRollup,latestReviews,reviewRequests,comments,headRefOid,baseRefName,mergedBy,mergedAt,author,mergeCommit,commits) || {
    echo "forge: gh failed for $ref" >&2; return 1; }
  revc=$(_hf_gh api "repos/{owner}/{repo}/pulls/$n/comments" --paginate) || revc='[]'
  printf '%s' "$revc" | jq -e . >/dev/null 2>&1 || revc='[]'
  threads=$(_hf_gh_threads "$n") || threads=null   # array of {isResolved, firstC, lastC} or null
  # HF_CI_IGNORE (config.sh, "|"-separated check names): gates that are not CI, e.g. a required "Approval" check
  # that only mirrors a person's review (shown as ACTION_REQUIRED). They never count as failing or pending.
  jq -n --arg ref "#$n" --argjson v "$view" --argjson rc "$revc" --argjson th "$threads" --arg ign "${HF_CI_IGNORE:-}" \
    --arg me "${HF_ME:-}" --argjson bots "$(_hf_bots)" "$HF_REVIEW_JQ"'
    def ignored: ($ign | split("|") | map(select(length > 0)));
    def checks: ($v.statusCheckRollup // []) | map(select((.name // .context // "") as $c | (ignored | index($c)) | not));
    def bad: checks | map(select(
        ((.__typename // "") == "StatusContext" and (.state == "FAILURE" or .state == "ERROR"))
        or ((.__typename // "") != "StatusContext" and (.conclusion == "FAILURE" or .conclusion == "TIMED_OUT" or .conclusion == "STARTUP_FAILURE" or .conclusion == "ACTION_REQUIRED"))));
    def waiting: checks | map(select(
        ((.__typename // "") == "StatusContext" and (.state == "PENDING" or .state == "EXPECTED"))
        or ((.__typename // "") != "StatusContext" and .status != "COMPLETED")));
    { ref: $ref,
      state: ($v.state | ascii_downcase),
      draft: ($v.isDraft // false),
      conflict: ($v.mergeable == "CONFLICTING"),
      ci: { status: (if (bad | length) > 0 then "failing" elif (waiting | length) > 0 then "pending"
                     elif (checks | length) == 0 then "none" else "success" end),
            failing: [bad[] | (.name // .context)] },
      approvals: (([($v.latestReviews // [])[] | select(.state == "APPROVED")]) as $a
                  | { count: ($a | length),
                      stale: ($a | any(((.commit.oid // "") != "") and (.commit.oid != $v.headRefOid))) }),
      reviewers_pending: [($v.reviewRequests // [])[] | (.login // .slug // .name)],
      unresolved_threads: (if $th == null then null else [$th[] | select(.isResolved | not)] | length end),
      review: ((if $th == null then [] else [$th[] | select(.isResolved | not)
                  | {first: (.firstC.nodes[0].author.login // null), last: (.lastC.nodes[0].author.login // null)}] end) as $ut
               | ((($v.commits // [])[-1].committedDate) // "") as $cd
               | review($ut; [($v.latestReviews // [])[] | select(.state == "CHANGES_REQUESTED")
                              | {login: .author.login, pushed: ($cd != "" and (.submittedAt // "") != "" and $cd > .submittedAt)}])),
      comments: (([$rc[] | {id, author: ((.user.login // .user) | sub("\\[bot\\]$"; ""))}]
                  + [($v.comments // [])[] | {id, author: .author.login}]) | .[-5:]),
      head_sha: $v.headRefOid, base: $v.baseRefName,
      merged_by: ($v.mergedBy.login // null), merged_at: ($v.mergedAt // null),
      changes_requested: (($v.latestReviews // []) | any(.state == "CHANGES_REQUESTED")),
      approved_by: [($v.latestReviews // [])[] | select(.state == "APPROVED") | .author.login],
      changes_by: [($v.latestReviews // [])[] | select(.state == "CHANGES_REQUESTED") | .author.login],
      merge_sha: ($v.mergeCommit.oid // null),
      author: ($v.author.login // null),
      last_author: ((($v.commits // [])[-1].authors // [])[0].login // null) }'
}

# _hf_gh_threads N -> JSON array of the PR's review threads, [{isResolved, firstC, lastC}] (read-only GraphQL query: a POST
# that only reads; firstC / lastC are the first and last comment's author login and time), or non-zero.
_hf_gh_threads() {
  local nm own repo out
  nm=$(_hf_gh repo view --json owner,name) || return 1
  own=$(printf '%s' "$nm" | jq -r '.owner.login // .owner') || return 1
  repo=$(printf '%s' "$nm" | jq -r '.name') || return 1
  out=$(_hf_gh api graphql -f query='query($o:String!,$r:String!,$n:Int!){repository(owner:$o,name:$r){pullRequest(number:$n){reviewThreads(first:100){nodes{isResolved firstC:comments(first:1){nodes{author{login}}} lastC:comments(last:1){nodes{author{login} createdAt}}}}}}}' \
    -f o="$own" -f r="$repo" -F n="$1") || return 1
  printf '%s' "$out" | jq -ce '.data.repository.pullRequest.reviewThreads.nodes | select(type == "array")'
}
