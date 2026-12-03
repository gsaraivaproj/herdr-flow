#!/bin/bash
# forge.sh tests: lib/forge.sh against a gh stub replaying the synthetic fixtures in tests/fixtures/
# (DEMO-827, DEMO-830, PRs #101 and #102). Run: bash tests/forge.sh
set -u
HF_HOME="${HF_HOME:-$HOME/.herdr-flow}"
T=$(cd "$(mktemp -d)" && pwd -P)
trap 'rm -rf "$T"' EXIT
pass=0; fail=0
eq()  { if [ "$2" = "$3" ]; then pass=$((pass + 1)); else fail=$((fail + 1)); printf 'FAIL %s\n  expected: [%s]\n  actual:   [%s]\n' "$1" "$2" "$3"; fi; }
has() { case "$3" in *"$2"*) pass=$((pass + 1)) ;; *) fail=$((fail + 1)); printf 'FAIL %s\n  missing:  [%s]\n  actual:   [%s]\n' "$1" "$2" "$3" ;; esac; }

FIX="$T/fix"; mkdir -p "$FIX" "$T/bin" "$T/main"
cp "$HF_HOME"/tests/fixtures/*.json "$FIX/"
export FIX
cat > "$T/bin/gh" <<'EOT'
#!/bin/bash
echo "gh $*" >> "$FIX/calls.log"
case "$1 $2" in
  "pr list") for a in "$@"; do k="$a"; done; s=""; p=""
             for a in "$@"; do [ "$p" = --search ] && s="$a"; p="$a"; done
             [ -f "$FIX/gh-prlist-$s.json" ] && cat "$FIX/gh-prlist-$s.json" || echo '[]' ;;
  "pr view") cat "$FIX/gh-prview-$3.json" ;;
  "repo view") echo '{"owner":{"login":"example"},"name":"app"}' ;;
  "api graphql") cat "$FIX/graphql.json" 2>/dev/null || exit 1 ;;
  "api repos/{owner}/{repo}/pulls/"*) f="$FIX/gh-pulls-comments-$(echo "$2" | sed -E 's|.*/pulls/([0-9]+)/.*|\1|').json"; [ -f "$f" ] && cat "$f" || echo '[]' ;;
  *) exit 2 ;;
esac
EOT
chmod +x "$T/bin/"*
cat > "$T/config.sh" <<EOT
HF_TICKET_RE='DEMO-[0-9]+'
HF_MAIN="$T/main"
EOT
export HF_ME=sam HF_REVIEW_BOTS="copilot-pull-request-reviewer github-actions"
export HF_HOME HF_CONFIG="$T/config.sh" HF_GH_BIN="$T/bin/gh"
. "$HF_HOME/lib/status.sh"
. "$HF_HOME/lib/forge.sh"

# --- GitHub ---
r=$(hf_prs_for_key DEMO-827)
eq "gh: DEMO-827 keeps only its own PR" "#101	merged	DEMO-827	master	https://github.com/example/app/pull/101" "$r"
eq "gh: DEMO-830 has no own PR (noise dropped)" "" "$(hf_prs_for_key DEMO-830)"
eq "gh: lowercase key works" "1" "$(hf_prs_for_key demo-827 | wc -l | tr -d ' ')"
# synthetic noise: key prefix of a longer key, title-only match, mention-only
jq -n '[{number:5,state:"OPEN",headRefName:"DEMO-83-x",baseRefName:"master",title:"DEMO-83: x",url:"u5"},
        {number:6,state:"CLOSED",headRefName:"other",baseRefName:"master",title:"DEMO-827: from title",url:"u6"},
        {number:7,state:"OPEN",headRefName:"unrelated",baseRefName:"master",title:"mentions DEMO-827",url:"u7"},
        {number:8,state:"OPEN",headRefName:"demo-827-lower",baseRefName:"develop",title:"x",url:"u8"}]' > "$FIX/gh-prlist-DEMO-827.json"
eq "gh: prefix, title and branch rules" "#6	closed	other	master	u6
#8	open	demo-827-lower	develop	u8" "$(hf_prs_for_key DEMO-827)"
jq -n '[{number:5,state:"OPEN",headRefName:"DEMO-83-x",baseRefName:"master",title:"DEMO-83: x",url:"u5"},
        {number:9,state:"OPEN",headRefName:"DEMO-827-b",baseRefName:"master",title:"x",url:"u9"}]' > "$FIX/gh-prlist-DEMO-83.json"
eq "gh: DEMO-83 does not match DEMO-827" "#5" "$(hf_prs_for_key DEMO-83 | cut -f1)"
cp "$HF_HOME/tests/fixtures/gh-prlist-DEMO-827.json" "$FIX/"

s=$(hf_pr_state '#101')
eq "gh state: state"      "merged" "$(echo "$s" | jq -r .state)"
eq "gh state: ref"        "#101" "$(echo "$s" | jq -r .ref)"
eq "gh state: draft"      "false" "$(echo "$s" | jq -r .draft)"
eq "gh state: conflict"   "false" "$(echo "$s" | jq -r .conflict)"
eq "gh state: base"       "master" "$(echo "$s" | jq -r .base)"
eq "gh state: head sha"   "$(jq -r .headRefOid "$FIX/gh-prview-101.json")" "$(echo "$s" | jq -r .head_sha)"
eq "gh state: merged_by"  "$(jq -r .mergedBy.login "$FIX/gh-prview-101.json")" "$(echo "$s" | jq -r .merged_by)"
eq "gh state: merged_at"  "$(jq -r .mergedAt "$FIX/gh-prview-101.json")" "$(echo "$s" | jq -r .merged_at)"
eq "gh state: ci none failing" "[]" "$(echo "$s" | jq -c .ci.failing)"
eq "gh state: ci success (neutral only)" "success" "$(echo "$s" | jq -r .ci.status)"
eq "gh state: approvals count (3 APPROVED in the fixture)" "3" "$(echo "$s" | jq -r .approvals.count)"
eq "gh state: threads from GraphQL stub missing -> null" "null" "$(echo "$s" | jq -c .unresolved_threads)"
has "gh state: bot comment author" "review-bot" "$(echo "$s" | jq -c .comments)"
eq "gh state: at most 5 comments" "true" "$(echo "$s" | jq '.comments | length <= 5')"
echo '{"data":{"repository":{"pullRequest":{"reviewThreads":{"nodes":[{"isResolved":true},{"isResolved":false},{"isResolved":false}]}}}}}' > "$FIX/graphql.json"
eq "gh state: unresolved threads" "2" "$(hf_pr_state '#101' | jq -r .unresolved_threads)"
eq "gh state: bare number" "#101" "$(hf_pr_state 101 | jq -r .ref)"
# synthetic: failing, pending, conflicting, approved-stale
jq '.state="OPEN" | .mergeable="CONFLICTING" | .isDraft=true
    | .statusCheckRollup=[{"__typename":"CheckRun","name":"rspec","status":"COMPLETED","conclusion":"FAILURE"},
                          {"__typename":"CheckRun","name":"lint","status":"IN_PROGRESS","conclusion":""},
                          {"__typename":"StatusContext","context":"ci/x","state":"ERROR"}]
    | .latestReviews=[{"state":"APPROVED","author":{"login":"a"},"commit":{"oid":"old"}}]
    | .reviewRequests=[{"login":"bob"}] | .mergedBy=null | .mergedAt=null' "$HF_HOME/tests/fixtures/gh-prview-101.json" > "$FIX/gh-prview-777.json"
s=$(hf_pr_state '#777')
eq "gh synth: open"      "open" "$(echo "$s" | jq -r .state)"
eq "gh synth: draft"     "true" "$(echo "$s" | jq -r .draft)"
eq "gh synth: conflict"  "true" "$(echo "$s" | jq -r .conflict)"
eq "gh synth: ci failing" "failing" "$(echo "$s" | jq -r .ci.status)"
eq "gh synth: failing names" '["rspec","ci/x"]' "$(echo "$s" | jq -c .ci.failing)"
eq "gh synth: approval stale" "true" "$(echo "$s" | jq -r .approvals.stale)"
eq "gh synth: approvals count" "1" "$(echo "$s" | jq -r .approvals.count)"
eq "gh synth: reviewers pending" '["bob"]' "$(echo "$s" | jq -c .reviewers_pending)"
eq "gh synth: merged_by null" "null" "$(echo "$s" | jq -c .merged_by)"
jq '.statusCheckRollup=[{"__typename":"CheckRun","name":"lint","status":"QUEUED","conclusion":""}]' "$FIX/gh-prview-777.json" > "$FIX/gh-prview-778.json"
eq "gh synth: ci pending" "pending" "$(hf_pr_state 778 | jq -r .ci.status)"
jq '.statusCheckRollup=[]' "$FIX/gh-prview-777.json" > "$FIX/gh-prview-779.json"
eq "gh synth: ci none" "none" "$(hf_pr_state 779 | jq -r .ci.status)"
# HF_CI_IGNORE: a person's gate (Approval Gate, ACTION_REQUIRED) is not CI
jq '.statusCheckRollup=[{"__typename":"CheckRun","name":"rspec","status":"COMPLETED","conclusion":"SUCCESS"},
                        {"__typename":"CheckRun","name":"Approval Gate","status":"COMPLETED","conclusion":"ACTION_REQUIRED"}]' "$FIX/gh-prview-777.json" > "$FIX/gh-prview-780.json"
eq "gh synth: Approval Gate counts without the ignore list" "failing" "$(HF_CI_IGNORE= hf_pr_state 780 | jq -r .ci.status)"
eq "gh synth: ignored gate -> success" "success" "$(HF_CI_IGNORE='Other|Approval Gate' hf_pr_state 780 | jq -r .ci.status)"
jq '.statusCheckRollup=[{"__typename":"CheckRun","name":"Approval Gate","status":"IN_PROGRESS","conclusion":""}]' "$FIX/gh-prview-777.json" > "$FIX/gh-prview-781.json"
eq "gh synth: only the ignored gate -> none" "none" "$(HF_CI_IGNORE='Approval Gate' hf_pr_state 781 | jq -r .ci.status)"
hf_pr_state 4040 > /dev/null 2>&1; eq "gh state: CLI failure -> non-zero" "1" "$?"

# read-only: no gh call other than pr list/view, repo view, api GET and the GraphQL query
bad=$(grep -vE '^gh (pr list|pr view|repo view|api repos/\{owner\}/\{repo\}/pulls/[0-9]+/comments|api graphql)' "$FIX/calls.log" | grep '^gh')
eq "gh: read-only calls only" "" "$bad"
has "gh: runs inside HF_MAIN (no crash with a plain dir)" "pr list" "$(cat "$FIX/calls.log")"

# merge sha, review state, authors (synthetic additions to the recorded view)
jq '. + {mergeCommit:{oid:"abc123"}, author:{login:"me"},
         commits:[{authors:[{login:"me"}]},{authors:[{login:"colleague"}]}],
         latestReviews:[{state:"CHANGES_REQUESTED",author:{login:"r"},commit:{oid:"x"}}]}' \
  "$HF_HOME/tests/fixtures/gh-prview-101.json" > "$FIX/gh-prview-780.json"
s=$(hf_pr_state 780)
eq "gh state: merge_sha" "abc123" "$(echo "$s" | jq -r .merge_sha)"
eq "gh state: author and last_author" "me colleague" "$(echo "$s" | jq -r '"\(.author) \(.last_author)"')"
eq "gh state: changes_requested" "true" "$(echo "$s" | jq -r .changes_requested)"
eq "gh state: no CHANGES_REQUESTED -> false" "false" "$(hf_pr_state '#101' | jq -r .changes_requested)"
eq "gh state: missing fields -> null merge_sha" "null" "$(hf_pr_state '#101' | jq -c .merge_sha)"

# --- review: who must act ---
# synthetic capture of PR #102 (DEMO-830): bob requested changes, HF_ME answered and pushed after it
cp "$HF_HOME/tests/fixtures/gh-graphql-102.json" "$FIX/graphql.json"
s=$(hf_pr_state 102)
eq "review #102: the object" '{"to_answer":0,"to_answer_bots":0,"to_answer_by":[],"waiting_reviewer":2,"waiting_on":["bob"],"changes_requested_by":["bob"],"changes_pending_on":"reviewer","changes":{"bob":"reviewer"}}' "$(echo "$s" | jq -c .review)"
eq "review #102: unresolved_threads still the count" "2" "$(echo "$s" | jq -r .unresolved_threads)"
# synthetic threads: gql 'RESOLVED FIRST LAST'...
gql() { local out='[' sep='' t; for t in "$@"; do set -- $t
    out="$out$sep{\"isResolved\":$1,\"firstC\":{\"nodes\":[{\"author\":{\"login\":\"$2\"}}]},\"lastC\":{\"nodes\":[{\"author\":{\"login\":\"$3\"},\"createdAt\":\"2026-12-03T10:00:00Z\"}]}}"; sep=','; done
  echo "{\"data\":{\"repository\":{\"pullRequest\":{\"reviewThreads\":{\"nodes\":$out]}}}}}" > "$FIX/graphql.json"; }
rv() { hf_pr_state "$1" | jq -c ".review | $2"; }
# a plain open PR with no review at all
jq '.state="OPEN" | .latestReviews=[] | .commits=[{"committedDate":"2026-12-01T00:00:00Z","authors":[{"login":"sam"}]}]' "$HF_HOME/tests/fixtures/gh-prview-102.json" > "$FIX/gh-prview-801.json"
gql "false alice alice" "false alice sam" "false bob bob" "true carol carol"
eq "review: unanswered threads count, mine wait, resolved ignored" '{"to_answer":2,"waiting_reviewer":1}' "$(rv 801 '{to_answer, waiting_reviewer}')"
eq "review: to_answer_by lists the last authors" '["alice","bob"]' "$(rv 801 .to_answer_by)"
eq "review: waiting_on is the thread starter I answered" '["alice"]' "$(rv 801 .waiting_on)"
eq "review: no changes requested -> pending null" '{"by":[],"on":null}' "$(rv 801 '{by: .changes_requested_by, on: .changes_pending_on}')"
gql "false alice alice" "false copilot-pull-request-reviewer copilot-pull-request-reviewer" "false x y[bot]" "false github-actions github-actions"
eq "review: bots are counted separately (inside to_answer)" '{"to_answer":4,"to_answer_bots":3}' "$(rv 801 '{to_answer, to_answer_bots}')"
gql "false alice SAM"
eq "review: HF_ME match ignores case" '{"to_answer":0,"waiting_reviewer":1}' "$(rv 801 '{to_answer, waiting_reviewer}')"
eq "review: HF_ME unset -> nothing is mine, all to answer" '{"to_answer":1,"waiting_reviewer":0}' "$(HF_ME= hf_pr_state 801 | jq -c '.review | {to_answer, waiting_reviewer}')"
gql "false sam sam"
eq "review: my own thread, last by me: waiting but on nobody" '{"waiting_reviewer":1,"waiting_on":[]}' "$(rv 801 '{waiting_reviewer, waiting_on}')"
echo '{"data":{"repository":{"pullRequest":{"reviewThreads":{"nodes":[]}}}}}' > "$FIX/graphql.json"
eq "review: no threads -> zeros" '{"to_answer":0,"to_answer_bots":0,"to_answer_by":[],"waiting_reviewer":0,"waiting_on":[],"changes_requested_by":[],"changes_pending_on":null,"changes":{}}' "$(rv 801 .)"
rm -f "$FIX/graphql.json"
eq "review: GraphQL failure -> zeros, unresolved null" '{"to_answer":0,"unresolved":null}' "$(hf_pr_state 801 | jq -c '{to_answer: .review.to_answer, unresolved: .unresolved_threads}')"
# changes requested: pushed after the review -> reviewer; no push -> depends on the threads
jq '.state="OPEN" | .latestReviews=[{"state":"CHANGES_REQUESTED","author":{"login":"bob"},"submittedAt":"2026-12-02T12:00:00Z"}]
    | .commits=[{"committedDate":"2026-12-02T11:00:00Z","authors":[{"login":"sam"}]}]' "$FIX/gh-prview-801.json" > "$FIX/gh-prview-802.json"
gql "false bob bob" "false bob sam"
eq "review: changes, no push, a thread unanswered -> me" '{"on":"me","by":["bob"],"changes":{"bob":"me"}}' "$(rv 802 '{on: .changes_pending_on, by: .changes_requested_by, changes}')"
gql "false bob sam" "false bob sam"
eq "review: changes, no push, every thread of that reviewer answered -> reviewer" '{"on":"reviewer","wo":["bob"]}' "$(rv 802 '{on: .changes_pending_on, wo: .waiting_on}')"
gql "false bob sam" "false other other"
eq "review: another person's open thread does not hold the reviewer's turn" '{"on":"reviewer","to_answer":1}' "$(rv 802 '{on: .changes_pending_on, to_answer}')"
gql "true bob bob"
eq "review: changes with no unresolved thread and no push -> me (nothing proves I answered)" '"me"' "$(rv 802 .changes_pending_on)"
jq '.commits=[{"committedDate":"2026-12-02T13:00:00Z","authors":[{"login":"sam"}]}]' "$FIX/gh-prview-802.json" > "$FIX/gh-prview-803.json"
gql "false bob bob"
eq "review: a commit newer than the review -> reviewer even with an unanswered thread" '"reviewer"' "$(rv 803 .changes_pending_on)"
jq '.latestReviews += [{"state":"CHANGES_REQUESTED","author":{"login":"Other"},"submittedAt":"2026-12-02T12:30:00Z"}]' "$FIX/gh-prview-802.json" > "$FIX/gh-prview-804.json"
gql "false bob sam" "false Other Other"
eq "review: per reviewer; one still on me makes the PR mine" '{"on":"me","changes":{"bob":"reviewer","Other":"me"}}' "$(rv 804 '{on: .changes_pending_on, changes}')"
eq "review: changes_requested_by lists both" '["bob","Other"]' "$(rv 804 .changes_requested_by)"

# --- timeout ---
cat > "$T/bin/slow" <<'EOT'
#!/bin/bash
sleep 5
EOT
chmod +x "$T/bin/slow"
HF_GH_BIN="$T/bin/slow" HF_FORGE_TIMEOUT=1
t0=$(date +%s); hf_prs_for_key DEMO-1 > /dev/null 2>&1; rc=$?; t1=$(date +%s)
eq "timeout: slow CLI fails" "1" "$rc"
eq "timeout: within 3 s" "true" "$([ $((t1 - t0)) -le 3 ] && echo true || echo false)"
eq "timeout: hf_tmo fallback without perl" "true" "$(PATH=/bin:/usr/bin; t0=$(date +%s); hf_tmo 1 sleep 5; [ $(( $(date +%s) - t0 )) -le 3 ] && echo true || echo false)"

# bots never answer: a bot thread the user replied to waits on nobody; a bot's changes request is ignored
rv() { jq -nc --arg me me --argjson bots '["review-bot"]' --argjson th "$1" --argjson chg "$2" "$HF_REVIEW_JQ"' review($th; $chg)'; }
r=$(rv '[{"first":"review-bot","last":"me"},{"first":"bob","last":"me"}]' '[{"login":"review-bot","pushed":false}]')
eq "bots: only the person is waited on" '["bob"]' "$(echo "$r" | jq -c .waiting_on)"
eq "bots: bot thread replied is not waiting" "1" "$(echo "$r" | jq -r .waiting_reviewer)"
eq "bots: bot changes request ignored" "null" "$(echo "$r" | jq -r .changes_pending_on)"
r=$(rv '[{"first":"review-bot","last":"me"}]' '[]')
eq "bots: only a replied bot thread -> nothing pending" "0|[]" "$(echo "$r" | jq -r '"\(.waiting_reviewer)|\(.waiting_on|tojson)"')"
r=$(rv '[{"first":"review-bot","last":"review-bot"}]' '[]')
eq "bots: an unanswered bot comment still counts for me (as bot)" "1|1" "$(echo "$r" | jq -r '"\(.to_answer)|\(.to_answer_bots)"')"

printf '%d passed, %d failed\n' "$pass" "$fail"
[ "$fail" -eq 0 ]
