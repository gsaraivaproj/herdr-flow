#!/bin/bash
# hf-probe tests. Stubs gh, jira-ro and hc replaying the synthetic fixtures; a sandbox HF_HOME and temp
# STATUS dirs: no real state/ or STATUS file is touched. Run: bash tests/watch.sh
set -u
SRC="${HF_HOME:-$HOME/.herdr-flow}"
T=$(cd "$(mktemp -d)" && pwd -P)
trap 'rm -rf "$T"' EXIT
pass=0; fail=0
eq()  { if [ "$2" = "$3" ]; then pass=$((pass + 1)); else fail=$((fail + 1)); printf 'FAIL %s\n  expected: [%s]\n  actual:   [%s]\n' "$1" "$2" "$3"; fi; }
has() { case "$3" in *"$2"*) pass=$((pass + 1)) ;; *) fail=$((fail + 1)); printf 'FAIL %s\n  missing:  [%s]\n  actual:   [%s]\n' "$1" "$2" "$3" ;; esac; }
export GIT_AUTHOR_NAME=t GIT_AUTHOR_EMAIL=t@t GIT_COMMITTER_NAME=t GIT_COMMITTER_EMAIL=t@t GIT_CONFIG_NOSYSTEM=1
G() { git -c commit.gpgsign=false -c init.defaultBranch=master "$@"; }

# sandbox home: code from the source tree, state of its own
H="$T/home"; mkdir -p "$H" "$T/specs" "$T/bin" "$T/ctx" "$T/fix"
cp -R "$SRC/lib" "$SRC/bin" "$H/"
FIX="$T/fix"; export FIX
cp "$SRC"/tests/fixtures/*.json "$FIX/"
export HF_HOME="$H" HF_CONFIG="$T/config.sh" HC_BIN="$T/bin/hc" HF_GH_BIN="$T/bin/gh" \
  HF_JIRA_BIN="$T/bin/jira" HF_CTX_DIR="$T/ctx"
unset HF_NOW_EPOCH
export HF_TURN_DIR="$T/turn"; mkdir -p "$HF_TURN_DIR"

mkcfg() { # FORGE [MAIN]
cat > "$T/config.sh" <<CFG
HF_MACHINE=test
HF_TICKET_RE='DEMO-[0-9]+'
HF_SPECS_DIRS="$T/specs"
HF_MAIN="${2:-$T/main}"
HF_REVIEW_BOTS="copilot-pull-request-reviewer github-actions"
HF_DONE_STATES='Done|Closed|Ready to Deploy'
HF_IDLE_CLOSE=1800 HF_CTX_WARN=70 HF_CTX_COMPACT=85
CFG
}
mkdir -p "$T/main"; mkcfg github

cat > "$T/bin/gh" <<'EOT'
#!/bin/bash
echo "gh $*" >> "$FIX/calls.log"
case "$1 $2" in
  "pr list") s=""; p=""; for a in "$@"; do [ "$p" = --search ] && s="$a"; p="$a"; done
             [ -f "$FIX/gh-prlist-$s.json" ] && cat "$FIX/gh-prlist-$s.json" || echo '[]' ;;
  "pr view") [ -f "$FIX/gh-prview-$3.json" ] && cat "$FIX/gh-prview-$3.json" || exit 1 ;;
  "repo view") echo '{"owner":{"login":"example"},"name":"app"}' ;;
  "api graphql") [ -f "$FIX/graphql.json" ] && cat "$FIX/graphql.json" || exit 1 ;;
  "api repos/{owner}/{repo}/pulls/"*) echo '[]' ;;
  *) exit 2 ;;
esac
EOT
cat > "$T/bin/hc" <<'EOT'
#!/bin/bash
case "$1" in
  ls) [ -f "$FIX/hc-fail" ] && exit 1; cat "$FIX/hc-ls.json" ;;
  get) cat "$FIX/hc-get-$2.json" ;;
  read) cat "$FIX/hc-read-$2.txt" 2>/dev/null ;;
  run|rm) echo "$*" >> "$FIX/hc.calls" ;;
  *) exit 2 ;;
esac
EOT
cat > "$T/bin/jira" <<'EOT'
#!/bin/bash
echo "jira $*" >> "$FIX/calls.log"
k=$(echo "$1" | sed -E 's|.*/issue/([A-Z]+-[0-9]+).*|\1|')
[ -f "$FIX/jira-issue-$k.json" ] && cat "$FIX/jira-issue-$k.json" || exit 1
EOT
chmod +x "$T/bin/"*

# ---- helpers ----
mk() { # KEY PHASE STATE [field=value ...]  -> STATUS in $T/specs
  local key="$1" phase="$2" state="$3" f; shift 3
  f="$T/specs/$key-STATUS.md"
  { echo "---"; echo "ticket: $key"; echo "machine: test"; echo "project: p"; echo "name: ${key##*-}"
    echo "phase: $phase"; echo "state: $state"; echo "session: sess-$key"; echo "agent: null"; echo "launch_dir: $T/wt/$key"
    for kv in "$@"; do echo "${kv%%=*}: ${kv#*=}"; done
    echo "---"; echo "## Log"; } > "$f"
}
rm_status() { rm -f "$T/specs/$1-STATUS.md"; }
reset() { rm -rf "$HF_TURN_DIR"/* "$FIX"/hc-read-*.txt "$H/state" "$T/specs"/* "$T/ctx"/* "$FIX/nc.down" "$FIX/hc-fail"; : > "$FIX/calls.log"; terms; }
P() { "$H/bin/hf-probe" "$@" 2>"$T/err"; }
types() { printf '%s' "$1" | jq -rs '[.[] | "\(.ticket):\(.type)"] | join(" ")'; }
field() { printf '%s' "$1" | jq -rs --arg t "$2" --arg f "$3" '[.[] | select(.type == $t)][0][$f] | tostring'; }
terms() { # lines "addr|name|cwd|status.state|ticket label" (claude-code terminals; only the label identifies a ticket)
  local ls='[' get line addr name cwd st lab sep=""
  for line in "$@"; do
    IFS='|' read -r addr name cwd st lab <<<"$line"
    ls="$ls$sep{\"address\":\"$addr\",\"agent\":\"claude-code\",\"state\":\"live\"}"; sep=","
    jq -cn --arg a "$addr" --arg n "$name" --arg c "$cwd" --arg s "$st" --arg l "$lab" '{address:$a,name:(if $n=="" then null else $n end),cwd:$c,labels:(if $l=="" then {} else {ticket:$l} end),status:{app:"claude-code",state:$s}}' > "$FIX/hc-get-$addr.json"
  done
  echo "{\"terminals\":$ls],\"machines\":[]}" > "$FIX/hc-ls.json"
}
prv() { # N [jq filter over the open base] -> $FIX/gh-prview-N.json
  jq -c "${2:-.}" > "$FIX/gh-prview-$1.json" <<EOJ
{"number":$1,"state":"OPEN","isDraft":false,"mergeable":"MERGEABLE","statusCheckRollup":[],"latestReviews":[],"reviewRequests":[],"comments":[],"headRefOid":"h1","baseRefName":"master","mergedBy":null,"mergedAt":null,"author":{"login":"me"},"mergeCommit":null,"commits":[{"authors":[{"login":"me"}]}]}
EOJ
}

# ================= sessions =================
reset
mk DEMO-1 implementation blocked blocker='"which base?"'
o=$(P); eq "needs_you: blocked STATE fires" "DEMO-1:needs_you" "$(types "$o")"
eq "needs_you: carries the blocker text" "which base?" "$(field "$o" needs_you detail)"
eq "snapshot written" "true" "$([ -f "$H/state/watch/DEMO-1.json" ] && echo true || echo false)"
o=$(P); eq "needs_you: second pass is silent" "" "$(types "$o")"
mk DEMO-1 implementation blocked blocker='"another question"'
o=$(P); eq "needs_you: a new blocker text fires again" "DEMO-1:needs_you" "$(types "$o")"
mk DEMO-1 implementation working
o=$(P); eq "needs_you: cleared when unblocked (unblocked + lost: no live terminal)" "DEMO-1:unblocked DEMO-1:lost" "$(types "$o")"
has "unblocked: detail has the new state" "now working" "$(field "$o" unblocked detail)"
eq "unblocked: was = the last blocker" "another question" "$(field "$o" unblocked was)"
o=$(P); eq "unblocked: once" "" "$(types "$o")"
terms "t1|1|$T/wt/DEMO-1|blocked|DEMO-1"
mk DEMO-1 implementation working
o=$(P); eq "needs_you: terminal reporting blocked fires" "DEMO-1:needs_you" "$(types "$o")"
eq "needs_you: terminal detail" "terminal:blocked" "$(field "$o" needs_you detail)"
o=$(P); eq "needs_you: terminal blocked, second pass silent" "" "$(types "$o")"

# blocked -> blocked with a new text is a new needs_you, not an unblocked
reset; terms "t1|1|/x|working|DEMO-1"
mk DEMO-1 implementation blocked blocker='"q1"'; P >/dev/null
mk DEMO-1 implementation blocked blocker='"q2"'
o=$(P); eq "blocker text changed: needs_you only, no unblocked" "DEMO-1:needs_you" "$(types "$o")"
eq "snapshot keeps the blocker text" "q2" "$(jq -r .sess.blk.text "$H/state/watch/DEMO-1.json")"
eq "snapshot keeps when it was first seen" "true" "$(jq '.sess.blk.since | type == "number"' "$H/state/watch/DEMO-1.json")"
mk DEMO-1 implementation waiting next='"review the PR"'
o=$(P); eq "blocked -> waiting: unblocked" "DEMO-1:unblocked" "$(types "$o")"
has "unblocked: detail has state and next" "now waiting; next: review the PR" "$(field "$o" unblocked detail)"
eq "unblocked: snapshot cleared" "null" "$(jq -c '.sess.blk' "$H/state/watch/DEMO-1.json")"
reset; terms "t1|1|/x|working|DEMO-1"; mk DEMO-1 implementation working
o=$(P); eq "never blocked: no unblocked" "" "$(types "$o")"

reset
mk DEMO-2 implementation working
o=$(P); eq "lost: working with no live terminal" "DEMO-2:lost" "$(types "$o")"
o=$(P); eq "lost: once" "" "$(types "$o")"
terms "t2|2|/elsewhere|working|DEMO-2"
o=$(P); eq "lost: terminal found by its ticket label -> nothing, flag cleared" "" "$(types "$o")"
terms
o=$(P); eq "lost: fires again after having been cleared" "DEMO-2:lost" "$(types "$o")"
reset; terms "t3||$T/wt/DEMO-2|working"; mk DEMO-2 implementation working
o=$(P); eq "lost: an UNLABELLED Claude in the launch dir is not the ticket's terminal" "DEMO-2:lost" "$(types "$o")"
reset; terms "t3||$T/wt/DEMO-2|working|DEMO-2"; mk DEMO-2 implementation working
o=$(P); eq "lost: the labelled one in the launch dir is" "" "$(types "$o")"
reset; terms "t3||$T/main|working" "t3b||$T/main|working|DEMO-3"; mk DEMO-2 implementation working launch_dir="$T/main"; mk DEMO-3 implementation working launch_dir="$T/main"
o=$(P); eq "lost: two tickets sharing a main-checkout launch_dir do not cross" "DEMO-2:lost" "$(types "$o")"
reset; touch "$FIX/hc-fail"; mk DEMO-2 implementation working
o=$(P); eq "lost: hc failing -> unknown, no event" "" "$(types "$o")"
reset; terms "t4|demo-9|/x|working|DEMO-9" "t5|2|/x|working"; mk DEMO-2 implementation working
o=$(P); eq "lost: a terminal of another ticket does not count" "DEMO-2:lost" "$(types "$o")"
reset; terms "t4|demo-2|/x|working"; mk DEMO-2 implementation working
o=$(P); eq "lost: a terminal merely NAMED demo-2 (or 2) does not match" "DEMO-2:lost" "$(types "$o")"
reset; mk DEMO-2 done done
o=$(P); eq "done STATUS is ignored" "" "$(types "$o")"

reset; terms "t6|6|/x|done|DEMO-6"; mk DEMO-6 implementation waiting
HF_NOW_EPOCH=1000000 o=$(HF_NOW_EPOCH=1000000 P); eq "idle: first sight starts the timer" "" "$(types "$o")"
o=$(HF_NOW_EPOCH=1001799 P); eq "idle: 1799 s -> nothing" "" "$(types "$o")"
o=$(HF_NOW_EPOCH=1001800 P); eq "idle: 1800 s -> idle" "DEMO-6:idle" "$(types "$o")"
eq "idle: ref is the terminal" "t6" "$(field "$o" idle ref)"
o=$(HF_NOW_EPOCH=1009000 P); eq "idle: once" "" "$(types "$o")"
terms "t6|6|/x|working|DEMO-6"
o=$(HF_NOW_EPOCH=1010000 P); eq "idle: a status change resets the timer" "" "$(types "$o")"
terms "t6|6|/x|done|DEMO-6"
o=$(HF_NOW_EPOCH=1010100 P); o=$(HF_NOW_EPOCH=1012000 P); eq "idle: fires again after the change" "DEMO-6:idle" "$(types "$o")"
mk DEMO-6 implementation waiting
terms
o=$(HF_NOW_EPOCH=1020000 P); eq "idle: no live terminal -> no idle" "" "$(types "$o")"

# turn state and background tasks: Herdr says working while background tasks run
reset; terms "t6|6|/x|working|DEMO-6"; mk DEMO-6 implementation waiting
printf '❯ \n  ⏵⏵ auto mode on · 2 shells\n' > "$FIX/hc-read-t6.txt"
echo "idle 1000000" > "$HF_TURN_DIR/sess-DEMO-6"
o=$(HF_NOW_EPOCH=1000000 P); eq "turn idle + Herdr working: timer starts, no event yet" "" "$(types "$o")"
eq "snapshot has bg" 2 "$(jq -r '.sess.bg' "$H/state/watch/DEMO-6.json")"
o=$(HF_NOW_EPOCH=1001800 P); eq "idle suppressed while bg > 0" "" "$(types "$o")"
o=$(HF_NOW_EPOCH=1009000 P); eq "idle still suppressed much later (bg > 0)" "" "$(types "$o")"
printf '❯ \n  ⏵⏵ auto mode on\n' > "$FIX/hc-read-t6.txt"
o=$(HF_NOW_EPOCH=1009100 P); eq "bg gone: idle fires (turn idle long enough)" "DEMO-6:idle" "$(types "$o")"
eq "snapshot bg back to 0" 0 "$(jq -r '.sess.bg' "$H/state/watch/DEMO-6.json")"
o=$(HF_NOW_EPOCH=1009200 P); eq "idle once" "" "$(types "$o")"
reset; terms "t6|6|/x|done|DEMO-6"; mk DEMO-6 implementation waiting
printf '✻ Thinking…\n  ⏵⏵ auto mode on · esc to interrupt\n' > "$FIX/hc-read-t6.txt"
echo "busy 1000000" > "$HF_TURN_DIR/sess-DEMO-6"
o=$(HF_NOW_EPOCH=1000000 P); o=$(HF_NOW_EPOCH=1002000 P); eq "turn busy (Herdr done): never idle" "" "$(types "$o")"
reset; terms "t6|6|/x|blocked|DEMO-6"; mk DEMO-6 implementation waiting
echo "busy 1000000" > "$HF_TURN_DIR/sess-DEMO-6"
o=$(HF_NOW_EPOCH=1000010 P); eq "needs_you: turn busy and Herdr blocked" "DEMO-6:needs_you" "$(types "$o")"
reset; terms "t6|6|/x|blocked|DEMO-6"; mk DEMO-6 implementation waiting
echo "idle 1000000" > "$HF_TURN_DIR/sess-DEMO-6"
o=$(HF_NOW_EPOCH=1000010 P); eq "needs_you: turn idle ignores a stale Herdr blocked" "" "$(types "$o")"
reset; terms "t6|6|/x|working|DEMO-6"; mk DEMO-6 implementation waiting
o=$(HF_NOW_EPOCH=1000000 P); o=$(HF_NOW_EPOCH=1001800 P); eq "no turn file: falls back to Herdr (working resets nothing, no idle)" "" "$(types "$o")"
reset; terms "t6|6|/x|working|DEMO-6"; mk DEMO-6 implementation working
o=$(P); eq "lost: a live terminal is never lost, whatever the turn" "" "$(types "$o")"

reset; terms "t7|7|/x|working|DEMO-7"; mk DEMO-7 implementation working session=s7
sed -i.bak 's/^session: .*/session: s7/' "$T/specs/DEMO-7-STATUS.md"
echo 65 > "$T/ctx/s7.pct"; o=$(P); eq "ctx: 65% -> nothing" "" "$(types "$o")"
echo 72 > "$T/ctx/s7.pct"; o=$(P); eq "ctx_70 at 72%" "DEMO-7:ctx_70" "$(types "$o")"
eq "ctx_70 detail" "72%" "$(field "$o" ctx_70 detail)"
o=$(P); eq "ctx_70: once" "" "$(types "$o")"
echo 88 > "$T/ctx/s7.pct"; o=$(P); eq "ctx_85 at 88% (ctx_70 not repeated)" "DEMO-7:ctx_85" "$(types "$o")"
o=$(P); eq "ctx_85: once" "" "$(types "$o")"
echo 40 > "$T/ctx/s7.pct"; o=$(P); eq "ctx: dropping below 50 resets silently" "" "$(types "$o")"
echo 71 > "$T/ctx/s7.pct"; o=$(P); eq "ctx_70 again after the reset" "DEMO-7:ctx_70" "$(types "$o")"
echo 55 > "$T/ctx/s7.pct"; o=$(P); echo 72 > "$T/ctx/s7.pct"; o=$(P); eq "ctx: 55 (between 50 and 70) does not reset" "" "$(types "$o")"
echo 40 > "$T/ctx/s7.pct"; P >/dev/null; echo 90 > "$T/ctx/s7.pct"; o=$(P); eq "ctx: jump from 40 to 90 fires both" "DEMO-7:ctx_70 DEMO-7:ctx_85" "$(types "$o")"

# ================= forge: GitHub =================
reset; terms "t8|8|/x|working|DEMO-8"
mk DEMO-827 pr waiting prs='"#101"' base_pr='"#104 (own)"'
cp "$SRC/tests/fixtures/gh-prview-101.json" "$FIX/gh-prview-101.json"
prv 104 '.state="MERGED"|.mergedAt="2026-11-23T21:21:22Z"|.mergedBy={"login":"x"}'
o=$(P); eq "no --forge: no forge events (and no forge calls)" "" "$(types "$o")"
eq "no --forge: no gh call" "0" "$(grep -c '^gh' "$FIX/calls.log")"
o=$(P --forge); eq "forge: merged PR + merged base on first sight" "DEMO-827:merged DEMO-827:base_merged" "$(types "$o")"
eq "merged: ref" "#101" "$(field "$o" merged ref)"
eq "base_merged: ref" "#104" "$(field "$o" base_merged ref)"
o=$(P --forge); eq "forge: second pass silent (each event once)" "" "$(types "$o")"

reset; terms "t8|8|/x|working|DEMO-8"
mk DEMO-20 pr waiting prs='"#777"'
prv 777 '.statusCheckRollup=[{"__typename":"CheckRun","name":"rspec","status":"COMPLETED","conclusion":"FAILURE"}]'
o=$(P --forge); eq "ci_failed on first sight" "DEMO-20:ci_failed" "$(types "$o")"
eq "ci_failed: failing job names" "rspec" "$(field "$o" ci_failed detail)"
o=$(P --forge); eq "ci_failed: once" "" "$(types "$o")"
prv 777 '.statusCheckRollup=[{"__typename":"CheckRun","name":"rspec","status":"COMPLETED","conclusion":"SUCCESS"}]'
o=$(P --forge); eq "ci_passed after a failure" "DEMO-20:ci_passed" "$(types "$o")"
o=$(P --forge); eq "ci_passed: once" "" "$(types "$o")"
prv 777 '.statusCheckRollup=[{"__typename":"CheckRun","name":"rspec","status":"COMPLETED","conclusion":"FAILURE"}]'
o=$(P --forge); eq "ci_failed again on a new failure" "DEMO-20:ci_failed" "$(types "$o")"

reset
mk DEMO-21 pr waiting prs='"#778"'
prv 778 '.comments=[{"id":"c1","author":{"login":"ana"}}]'
o=$(P --forge); eq "new_comments: existing comments only seed" "" "$(types "$o")"
prv 778 '.comments=[{"id":"c1","author":{"login":"ana"}},{"id":"c2","author":{"login":"bob"}}]'
o=$(P --forge); eq "new_comments: a new human comment" "DEMO-21:new_comments" "$(types "$o")"
eq "new_comments: bot false" "false" "$(field "$o" new_comments bot)"
eq "new_comments: authors" '["bob"]' "$(printf '%s' "$o" | jq -c .authors)"
o=$(P --forge); eq "new_comments: once" "" "$(types "$o")"
prv 778 '.comments=[{"id":"c1","author":{"login":"ana"}},{"id":"c2","author":{"login":"bob"}},{"id":"c3","author":{"login":"copilot-pull-request-reviewer"}}]'
o=$(P --forge); eq "new_comments: review bot -> bot true" "true" "$(field "$o" new_comments bot)"
prv 778 '.comments+=[{"id":"c4","author":{"login":"github-actions"}},{"id":"c5","author":{"login":"carl"}}]'
o=$(P --forge); eq "new_comments: bot + human -> bot false" "false" "$(field "$o" new_comments bot)"

reset
mk DEMO-22 pr waiting prs='"#779"'
prv 779 '.latestReviews=[{"state":"CHANGES_REQUESTED","author":{"login":"r"},"commit":{"oid":"h1"}}]'
o=$(P --forge); eq "changes_requested" "DEMO-22:changes_requested" "$(types "$o")"
o=$(P --forge); eq "changes_requested: once" "" "$(types "$o")"
prv 779 '.latestReviews=[{"state":"APPROVED","author":{"login":"r"},"commit":{"oid":"h1"}}]'
o=$(P --forge); eq "approved" "DEMO-22:approved" "$(types "$o")"
o=$(P --forge); eq "approved: once" "" "$(types "$o")"
prv 779 '.mergeable="CONFLICTING"|.latestReviews=[{"state":"APPROVED","author":{"login":"r"},"commit":{"oid":"h1"}}]'
o=$(P --forge); eq "conflict" "DEMO-22:conflict" "$(types "$o")"
o=$(P --forge); eq "conflict: once" "" "$(types "$o")"
prv 779 '.state="CLOSED"'
o=$(P --forge); eq "closed" "DEMO-22:closed" "$(types "$o")"
o=$(P --forge); eq "closed: once" "" "$(types "$o")"

reset
mk DEMO-23 pr waiting prs='"#780"'
prv 780; o=$(P --forge); eq "foreign_push: first pass seeds" "" "$(types "$o")"
prv 780 '.headRefOid="h2"'; o=$(P --forge); eq "foreign_push: own push is not foreign" "" "$(types "$o")"
prv 780 '.headRefOid="h3"|.commits=[{"authors":[{"login":"me"}]},{"authors":[{"login":"colleague"}]}]'
o=$(P --forge); eq "foreign_push: a colleague's commit" "DEMO-23:foreign_push" "$(types "$o")"
has "foreign_push: detail names the author" "colleague" "$(field "$o" foreign_push detail)"
o=$(P --forge); eq "foreign_push: once" "" "$(types "$o")"

reset
mk DEMO-24 pr waiting prs='"#781"' base_pr='"#782 (dave)"'
prv 781; prv 782
o=$(P --forge); eq "base: seeded silently" "" "$(types "$o")"
prv 782 '.headRefOid="b2"'
o=$(P --forge); eq "base_updated" "DEMO-24:base_updated" "$(types "$o")"
o=$(P --forge); eq "base_updated: once" "" "$(types "$o")"
prv 782 '.headRefOid="b2"|.state="MERGED"|.mergedAt="2026-11-25T10:00:00Z"'
o=$(P --forge); eq "base_merged after updates" "DEMO-24:base_merged" "$(types "$o")"
o=$(P --forge); eq "base_merged: once" "" "$(types "$o")"

# stacks: blockers
reset
mk DEMO-830 analysis waiting blockers='"ticket:DEMO-828; decision:which API? @ana jira 2026-11-25"'
cp "$SRC/tests/fixtures/gh-prlist-DEMO-830.json" "$FIX/"
jq -c '[{baseRefName:"master",headRefName:"DEMO-828-images-backend",number:103,state:"OPEN",title:"DEMO-828: x",url:"u"}]' <<<'{}' > "$FIX/gh-prlist-DEMO-828.json"
jq -c '. + [{baseRefName:"master",headRefName:"DEMO-828-old",number:105,state:"MERGED",title:"DEMO-828: old",url:"u0"}]' "$FIX/gh-prlist-DEMO-828.json" > "$FIX/x.json" && mv "$FIX/x.json" "$FIX/gh-prlist-DEMO-828.json"
o=$(P --forge); eq "blocker_pr_opened: PR found for a blocker without one (merged PRs of the key ignored)" "DEMO-830:blocker_pr_opened" "$(types "$o")"
eq "blocker_pr_opened: ref" "#103" "$(field "$o" blocker_pr_opened ref)"
o=$(P --forge); eq "blocker_pr_opened: once" "" "$(types "$o")"
reset
mk DEMO-830 analysis waiting blockers='"ticket:DEMO-828#103"'
prv 103
o=$(P --forge); eq "blocker with PR: seeded silently" "" "$(types "$o")"
prv 103 '.headRefOid="n2"'; o=$(P --forge); eq "blocker_updated" "DEMO-830:blocker_updated" "$(types "$o")"
o=$(P --forge); eq "blocker_updated: once" "" "$(types "$o")"
prv 103 '.headRefOid="n2"|.state="MERGED"'; o=$(P --forge); eq "blocker_merged" "DEMO-830:blocker_merged" "$(types "$o")"
o=$(P --forge); eq "blocker_merged: once" "" "$(types "$o")"

# phase=pr without prs: found by key
reset
mk DEMO-827 pr waiting
cp "$SRC/tests/fixtures/gh-prlist-DEMO-827.json" "$FIX/"
cp "$SRC/tests/fixtures/gh-prview-101.json" "$FIX/"; cp "$SRC/tests/fixtures/gh-prview-101.json" "$FIX/gh-prview-104.json"
o=$(P --forge); eq "phase=pr without prs: its PR is discovered by key (only its own, not DEMO-826's)" "DEMO-827:merged" "$(types "$o")"

# ================= HF_ME: the user's own actions =================
reset
mk DEMO-30 pr waiting prs='"#790"'
prv 790; HF_ME=me P --forge >/dev/null
prv 790 '.headRefOid="h2"|.commits=[{"authors":[{"login":"me"}]},{"authors":[{"login":"ME"}]}]'
o=$(HF_ME=me P --forge); eq "by_me: foreign_push does not fire when the pusher is HF_ME" "" "$(types "$o")"
prv 790 '.headRefOid="h3"|.commits=[{"authors":[{"login":"me"}]},{"authors":[{"login":"colleague"}]}]'
o=$(HF_ME=me P --forge); eq "by_me: a colleague's push still fires" "DEMO-30:foreign_push" "$(types "$o")"
reset
mk DEMO-31 pr waiting prs='"#791"'
prv 791 '.comments=[{"id":"c1","author":{"login":"ana"}}]'; HF_ME=me P --forge >/dev/null
prv 791 '.comments=[{"id":"c1","author":{"login":"ana"}},{"id":"c2","author":{"login":"me"}}]'
o=$(HF_ME=me P --forge); eq "by_me: comments only by HF_ME are not emitted" "" "$(types "$o")"
prv 791 '.comments=[{"id":"c1","author":{"login":"ana"}},{"id":"c2","author":{"login":"me"}},{"id":"c3","author":{"login":"bob"}},{"id":"c4","author":{"login":"me"}}]'
o=$(HF_ME=me P --forge); eq "by_me: a mix keeps only the others' comments" "DEMO-31:new_comments" "$(types "$o")"
eq "by_me: mix authors" '["bob"]' "$(printf '%s' "$o" | jq -c .authors)"
has "by_me: mix count" "1 new comment(s) by bob" "$(field "$o" new_comments detail)"
reset
mk DEMO-32 pr waiting prs='"#792"'
prv 792 '.statusCheckRollup=[{"__typename":"CheckRun","name":"rspec","status":"COMPLETED","conclusion":"FAILURE"}]'
o=$(HF_ME=me P --forge); eq "by_me: ci_failed from the user's own push is tagged" "true" "$(field "$o" ci_failed by_me)"
reset
mk DEMO-32 pr waiting prs='"#792"'
prv 792 '.statusCheckRollup=[{"__typename":"CheckRun","name":"rspec","status":"COMPLETED","conclusion":"FAILURE"}]|.commits=[{"authors":[{"login":"colleague"}]}]'
o=$(HF_ME=me P --forge); eq "by_me: ci_failed after a colleague's push is not tagged" "null" "$(field "$o" ci_failed by_me)"
reset
mk DEMO-33 pr waiting prs='"#793"'
prv 793 '.state="MERGED"|.mergedAt="2026-11-23T21:21:22Z"|.mergedBy={"login":"me"}'
o=$(HF_ME=me P --forge); eq "by_me: merged by HF_ME is tagged" "true" "$(field "$o" merged by_me)"
reset
mk DEMO-33 pr waiting prs='"#793"'
prv 793 '.state="MERGED"|.mergedAt="2026-11-23T21:21:22Z"|.mergedBy={"login":"other"}'
o=$(HF_ME=me P --forge); eq "by_me: merged by someone else is not" "null" "$(field "$o" merged by_me)"
reset
mk DEMO-34 pr waiting prs='"#794"'
prv 794 '.latestReviews=[{"state":"CHANGES_REQUESTED","author":{"login":"me"},"commit":{"oid":"h1"}}]'
o=$(HF_ME=me P --forge); eq "by_me: changes_requested by HF_ME is tagged" "true" "$(field "$o" changes_requested by_me)"
reset
mk DEMO-34 pr waiting prs='"#794"'
prv 794 '.latestReviews=[{"state":"CHANGES_REQUESTED","author":{"login":"rev"},"commit":{"oid":"h1"}}]'
o=$(HF_ME=me P --forge); eq "by_me: changes_requested by another is not" "null" "$(field "$o" changes_requested by_me)"
reset
mk DEMO-35 pr waiting prs='"#795"'
prv 795 '.latestReviews=[{"state":"APPROVED","author":{"login":"rev"},"commit":{"oid":"h1"}}]'
o=$(P --forge); eq "by_me: HF_ME unset tags nothing" "null" "$(field "$o" approved by_me)"

# ================= Jira =================
reset
mk DEMO-830 analysis waiting
o=$(P --forge); eq "jira: first sight seeds silently" "" "$(types "$o")"
eq "jira: path asks for the right fields" "1" "$(grep -c 'jira /rest/api/3/issue/DEMO-830?fields=status,updated,description,comment' "$FIX/calls.log")"
eq "jira: the snapshot keeps the summary" "$(jq -r '.fields.summary // ""' "$SRC/tests/fixtures/jira-issue-DEMO-830.json")" "$(jq -r '.jira.summary // ""' "$H/state/watch/DEMO-830.json")"
o=$(P); eq "jira: not queried without --forge" "" "$(types "$o")"
jq '.fields.status.name="Code Review"' "$SRC/tests/fixtures/jira-issue-DEMO-830.json" > "$FIX/jira-issue-DEMO-830.json"
o=$(P --forge); eq "ticket_updated: status" "DEMO-830:ticket_updated" "$(types "$o")"
eq "ticket_updated: detail" "status In Progress -> Code Review" "$(field "$o" ticket_updated detail)"
o=$(P --forge); eq "ticket_updated: once" "" "$(types "$o")"
jq '.fields.status.name="Code Review" | .fields.description.content[0].content[0].text="changed"' "$SRC/tests/fixtures/jira-issue-DEMO-830.json" > "$FIX/jira-issue-DEMO-830.json"
o=$(P --forge); eq "ticket_updated: description" "description changed" "$(field "$o" ticket_updated detail)"
jq '.fields.status.name="Code Review" | .fields.description.content[0].content[0].text="changed" | .fields.comment.comments += [{"id":"1002","author":{"displayName":"Ana"}}]' "$SRC/tests/fixtures/jira-issue-DEMO-830.json" > "$FIX/jira-issue-DEMO-830.json"
o=$(P --forge); eq "ticket_updated: new comment with author" "new comment by Ana" "$(field "$o" ticket_updated detail)"
jq '.fields.status.name="Closed"' "$FIX/jira-issue-DEMO-830.json" > "$FIX/j.json" && mv "$FIX/j.json" "$FIX/jira-issue-DEMO-830.json"
o=$(P --forge); eq "ticket_done (and the status change)" "DEMO-830:ticket_updated DEMO-830:ticket_done" "$(types "$o")"
o=$(P --forge); eq "ticket_done: once" "" "$(types "$o")"
reset; mk DEMO-830 analysis waiting
jq '.fields.status.name="Done"' "$SRC/tests/fixtures/jira-issue-DEMO-830.json" > "$FIX/jira-issue-DEMO-830.json"
o=$(P --forge); eq "ticket_done on first sight" "DEMO-830:ticket_done" "$(types "$o")"
cp "$SRC/tests/fixtures/jira-issue-DEMO-830.json" "$FIX/"

# ================= --dry, read-only =================
mkcfg github "$T/main"
reset; terms "t8|8|/x|working|DEMO-8"
mk DEMO-827 pr waiting prs='"#101"' base_pr='"#104 (own)"'
cp "$SRC/tests/fixtures/gh-prview-101.json" "$FIX/"; prv 104 '.state="MERGED"'
o=$(P --forge --dry); eq "dry: events are still printed" "DEMO-827:merged DEMO-827:base_merged" "$(types "$o")"
eq "dry: state/ was not created" "false" "$([ -e "$H/state" ] && echo true || echo false)"
o=$(P --forge --dry); eq "dry: nothing is remembered, same events again" "DEMO-827:merged DEMO-827:base_merged" "$(types "$o")"
P --forge >/dev/null
eq "wet run writes the snapshot" "true" "$([ -f "$H/state/watch/DEMO-827.json" ] && echo true || echo false)"
o=$(P --forge --dry); eq "dry: reads existing snapshots (silent now)" "" "$(types "$o")"
before=$(find "$H/state" -type f -exec shasum {} + | sort)
P --forge --dry >/dev/null
eq "dry: snapshots unchanged" "$before" "$(find "$H/state" -type f -exec shasum {} + | sort)"
bad=$(grep -vE '^gh (pr list|pr view|repo view|api repos/\{owner\}/\{repo\}/pulls/[0-9]+/comments|api graphql)' "$FIX/calls.log" | grep '^gh')
eq "read-only: only GET-style gh calls" "" "$bad"
eq "read-only: Jira only through jira-ro paths" "0" "$(grep '^jira' "$FIX/calls.log" | grep -vc '^jira /rest/api/3/issue/')"
eq "stderr is clean" "" "$(cat "$T/err")"
eq "the source tree's state/ was not touched" "" "$(ls "$SRC/state/watch/DEMO-1.json" "$SRC/state/watch/DEMO-2.json" "$SRC/state/pending/DEMO-1" 2>/dev/null)"

# queued hf-task messages are delivered at the end of a pass (not in --dry)
cat > "$T/bin/hf-task" <<'EOT'
#!/bin/bash
echo "$*" >> "$FIX/task.calls"
EOT
chmod +x "$T/bin/hf-task"; export HF_TASK_BIN="$T/bin/hf-task"
mkdir -p "$H/state/pending"; echo "record the video" > "$H/state/pending/DEMO-1"; : > "$H/state/pending/DEMO-9"; : > "$FIX/task.calls"
P --dry >/dev/null; eq "pending: --dry delivers nothing" "" "$(cat "$FIX/task.calls")"
P >/dev/null; eq "pending: a pass flushes each non-empty queue" "--flush DEMO-1" "$(cat "$FIX/task.calls")"
# a saved compact draft starts hf-compact-session (detached) on a real pass, not in --dry
cat > "$T/bin/hf-compact" <<'EOT'
#!/bin/bash
echo "$*" >> "$FIX/compact.calls"
EOT
chmod +x "$T/bin/hf-compact"; export HF_COMPACT_BIN="$T/bin/hf-compact"
mkdir -p "$H/state/compact"; echo "draft" > "$H/state/compact/DEMO-1.txt"; : > "$FIX/compact.calls"
P --dry >/dev/null; eq "compact: --dry starts nothing" "" "$(cat "$FIX/compact.calls")"
P >/dev/null; has "compact: a draft starts hf-compact-session in its own hc terminal" "run --bg --no-parent --rm --name hf-compact-demo-1" "$(cat "$FIX/hc.calls" 2>/dev/null)"
rm -f "$H/state/compact/DEMO-1.txt"; unset HF_COMPACT_BIN
unset HF_TASK_BIN

# ================= review ball: who must act =================
gql() { local out='[' sep='' t; for t in "$@"; do set -- $t
    out="$out$sep{\"isResolved\":$1,\"firstC\":{\"nodes\":[{\"author\":{\"login\":\"$2\"}}]},\"lastC\":{\"nodes\":[{\"author\":{\"login\":\"$3\"},\"createdAt\":\"2026-12-03T10:00:00Z\"}]}}"; sep=','; done
  echo "{\"data\":{\"repository\":{\"pullRequest\":{\"reviewThreads\":{\"nodes\":$out]}}}}}" > "$FIX/graphql.json"; }
reset
mk DEMO-41 pr waiting prs='"#810"'
prv 810; gql "false alice alice" "false alice alice"
o=$(HF_ME=me P --forge); eq "review: first sight with answers pending is silent" "" "$(types "$o")"
eq "review: snapshot keeps the review object" '{"to_answer":2,"waiting_reviewer":0}' "$(jq -c '.prs["#810"].review | {to_answer, waiting_reviewer}' "$H/state/watch/DEMO-41.json")"
eq "review: snapshot ball=me" "me" "$(jq -r '.prs["#810"].ball' "$H/state/watch/DEMO-41.json")"
gql "false alice me" "false alice alice"
o=$(HF_ME=me P --forge); eq "review: one still unanswered -> still mine, silent" "" "$(types "$o")"
gql "false alice me" "false alice me"
o=$(HF_ME=me P --forge); eq "review_waiting: all answered -> fires" "DEMO-41:review_waiting" "$(types "$o")"
eq "review_waiting: ball reviewer" "reviewer" "$(field "$o" review_waiting ball)"
eq "review_waiting: waiting_on" '["alice"]' "$(printf '%s' "$o" | jq -c .waiting_on)"
has "review_waiting: detail" "waiting on alice" "$(field "$o" review_waiting detail)"
eq "review_waiting: ref" "#810" "$(field "$o" review_waiting ref)"
eq "review_waiting: snapshot ball=reviewer" "reviewer" "$(jq -r '.prs["#810"].ball' "$H/state/watch/DEMO-41.json")"
o=$(HF_ME=me P --forge); eq "review_waiting: once" "" "$(types "$o")"
gql "false alice alice" "false alice me"
o=$(HF_ME=me P --forge); eq "review: the reviewer replied again -> ball me, no event" "" "$(types "$o")"
gql "false alice me" "false alice me"
o=$(HF_ME=me P --forge); eq "review_waiting: fires again on the next hand-over" "DEMO-41:review_waiting" "$(types "$o")"
gql "true alice alice" "true alice me"
o=$(HF_ME=me P --forge); eq "review: resolved threads leave the ball empty, silent" "" "$(types "$o")"
# first sight already waiting: nothing to hand over
reset
mk DEMO-42 pr waiting prs='"#811"'
prv 811; gql "false alice me"
o=$(HF_ME=me P --forge); eq "review_waiting: not on first sight" "" "$(types "$o")"
eq "review_waiting: first sight snapshot ball=reviewer" "reviewer" "$(jq -r '.prs["#811"].ball' "$H/state/watch/DEMO-42.json")"
# changes requested: ball on the event
reset
mk DEMO-43 pr waiting prs='"#812"'
prv 812 '.latestReviews=[{"state":"CHANGES_REQUESTED","author":{"login":"rev"},"submittedAt":"2026-12-02T12:00:00Z"}]|.commits=[{"committedDate":"2026-12-02T11:00:00Z","authors":[{"login":"me"}]}]'
gql "false rev rev"
o=$(HF_ME=me P --forge); eq "changes_requested: first sight" "DEMO-43:changes_requested" "$(types "$o")"
eq "changes_requested: ball me (unanswered thread, no push)" "me" "$(field "$o" changes_requested ball)"
gql "false rev me"
o=$(HF_ME=me P --forge); eq "changes_requested -> everything answered: review_waiting" "DEMO-43:review_waiting" "$(types "$o")"
reset
mk DEMO-44 pr waiting prs='"#813"'
prv 813 '.latestReviews=[{"state":"CHANGES_REQUESTED","author":{"login":"rev"},"submittedAt":"2026-12-02T12:00:00Z"}]|.commits=[{"committedDate":"2026-12-02T11:00:00Z","authors":[{"login":"me"}]}]'
rm -f "$FIX/graphql.json"   # no thread data: only the push can hand the ball over
HF_ME=me P --forge >/dev/null
eq "changes_requested without a push: ball me in the snapshot" "me" "$(jq -r '.prs["#813"].ball' "$H/state/watch/DEMO-44.json")"
prv 813 '.latestReviews=[{"state":"CHANGES_REQUESTED","author":{"login":"rev"},"submittedAt":"2026-12-02T12:00:00Z"}]|.commits=[{"committedDate":"2026-12-02T11:00:00Z","authors":[{"login":"me"}]},{"committedDate":"2026-12-02T13:00:00Z","authors":[{"login":"me"}]}]|.headRefOid="h2"'
o=$(HF_ME=me P --forge); eq "review_waiting: a push after the review hands the ball over (own push is not foreign)" "DEMO-44:review_waiting" "$(types "$o")"
eq "review_waiting: waiting on the requester" '["rev"]' "$(printf '%s' "$o" | jq -c .waiting_on)"
reset
mk DEMO-45 pr waiting prs='"#814"'
prv 814 '.latestReviews=[{"state":"CHANGES_REQUESTED","author":{"login":"rev"},"submittedAt":"2026-12-02T12:00:00Z"}]|.commits=[{"committedDate":"2026-12-02T13:00:00Z","authors":[{"login":"me"}]}]'
rm -f "$FIX/graphql.json"
o=$(HF_ME=me P --forge); eq "changes_requested: already pushed on first sight -> ball reviewer" "reviewer" "$(field "$o" changes_requested ball)"
# new_comments carry the ball
reset
mk DEMO-46 pr waiting prs='"#815"'
prv 815 '.comments=[{"id":"c1","author":{"login":"ana"}}]'; gql "false bob bob"; HF_ME=me P --forge >/dev/null
prv 815 '.comments=[{"id":"c1","author":{"login":"ana"}},{"id":"c2","author":{"login":"bob"}}]'
o=$(HF_ME=me P --forge); eq "new_comments: ball me while a thread of bob waits" "me" "$(field "$o" new_comments ball)"
reset
mk DEMO-47 pr waiting prs='"#816"'
prv 816 '.comments=[{"id":"c1","author":{"login":"ana"}}]'; gql "false bob me"; HF_ME=me P --forge >/dev/null
prv 816 '.comments=[{"id":"c1","author":{"login":"ana"}},{"id":"c2","author":{"login":"bob"}}]'
o=$(HF_ME=me P --forge); eq "new_comments: ball reviewer when I hold the last word everywhere" "reviewer" "$(field "$o" new_comments ball)"
reset
mk DEMO-48 pr waiting prs='"#817"'
rm -f "$FIX/graphql.json"
prv 817 '.comments=[{"id":"c1","author":{"login":"ana"}}]'; HF_ME=me P --forge >/dev/null
prv 817 '.comments=[{"id":"c1","author":{"login":"ana"}},{"id":"c2","author":{"login":"github-actions"}}]'
o=$(HF_ME=me P --forge); eq "new_comments: nothing known -> ball defaults to me" "me" "$(field "$o" new_comments ball)"
# bots do not hold the ball: bot-only unanswered threads leave it empty (the orchestrator answers them alone)
reset
mk DEMO-49 pr waiting prs='"#818"'
prv 818; gql "false github-actions github-actions"; HF_ME=me P --forge >/dev/null
eq "review: bot-only threads: ball empty" "null" "$(jq -c '.prs["#818"].ball' "$H/state/watch/DEMO-49.json")"
eq "review: bot-only threads: counted in to_answer_bots" "1" "$(jq -r '.prs["#818"].review.to_answer_bots' "$H/state/watch/DEMO-49.json")"
rm -f "$FIX/graphql.json"

printf '%d passed, %d failed\n' "$pass" "$fail"
[ "$fail" -eq 0 ]
