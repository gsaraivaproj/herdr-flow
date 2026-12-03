#!/bin/bash
# hf-done tests. Temp repos with bare origins, stubbed hc and gh; a private copy of the Herdr Flow tree as
# HF_HOME. Never touches ~/code. Run: bash tests/done.sh
set -u
SRC="${HF_HOME:-$HOME/.herdr-flow}"
T=$(cd "$(mktemp -d)" && pwd -P)
pids=""
trap 'for p in $pids; do kill "$p" 2>/dev/null; done; rm -rf "$T"' EXIT
pass=0; fail=0
eq()  { if [ "$2" = "$3" ]; then pass=$((pass + 1)); else fail=$((fail + 1)); printf 'FAIL %s\n  expected: [%s]\n  actual:   [%s]\n' "$1" "$2" "$3"; fi; }
has() { case "$3" in *"$2"*) pass=$((pass + 1)) ;; *) fail=$((fail + 1)); printf 'FAIL %s\n  missing:  [%s]\n  actual:   [%s]\n' "$1" "$2" "$3" ;; esac; }
hasnt() { case "$3" in *"$2"*) fail=$((fail + 1)); printf 'FAIL %s\n  unexpected: [%s]\n' "$1" "$2" ;; *) pass=$((pass + 1)) ;; esac; }
exists() { [ -e "$1" ] && echo yes || echo no; }

export GIT_AUTHOR_NAME=t GIT_AUTHOR_EMAIL=t@t GIT_COMMITTER_NAME=t GIT_COMMITTER_EMAIL=t@t GIT_CONFIG_NOSYSTEM=1
G() { git -c commit.gpgsign=false -c init.defaultBranch=master "$@"; }

H="$T/home"; mkdir -p "$H" "$T/bin" "$T/wt" "$T/ghdata"
cp -R "$SRC/bin" "$SRC/lib" "$SRC/status-template.md" "$H/"
mkrepo() { # NAME -> $T/NAME (main checkout) with bare origin $T/NAME.git
  G init -q "$T/$1"; G init -q --bare "$T/$1.git"
  G -C "$T/$1" commit -q --allow-empty -m base; G -C "$T/$1" branch -M master
  G -C "$T/$1" remote add origin "$T/$1.git"; G -C "$T/$1" push -q origin master
}
mkrepo main; mkrepo second
cat > "$H/config.sh" <<CFG
HF_MACHINE=local
HF_TICKET_RE='DEMO-[0-9]+'
HF_DEFAULT_PREFIX='DEMO-'
HF_MAIN="$T/main"
HF_SPECS_DIRS="$T/main/.claude/specs"
HF_STATUS_HOME=""
HF_FORGE=github
HF_SERVER_LOCK=1
CFG

cat > "$T/bin/hc" <<EOT
#!/bin/bash
echo "\$*" >> "$T/hc.log"
case "\$1" in
  ls) cat "$T/hc-ls.json" 2>/dev/null || echo '{"terminals":[]}' ;;
  get) cat "$T/hc-get-\$2.json" 2>/dev/null || echo '{}' ;;
  keys) touch "$T/screen-\$2" ;;
  read) [ -f "$T/screen-\$2" ] && echo "Resume this session with: claude --resume x" ;;
esac
exit 0
EOT
cat > "$T/bin/gh" <<EOT
#!/bin/bash
case "\$1 \$2" in
  "pr view") cat "$T/ghdata/pr-\$3.json" 2>/dev/null || exit 1 ;;
  "repo view") exit 1 ;;
  *) echo '[]' ;;
esac
EOT
chmod +x "$T/bin/"*
export HF_HOME="$H" HF_CONFIG="$H/config.sh" HF_STATE_DIR="$T/state" HC_BIN="$T/bin/hc" HF_GH_BIN="$T/bin/gh" HF_DONE_WAIT=3 HF_NOW=2026-11-25T10:00
unset HF_DRY_RUN HC_TERMINAL_ID
. "$H/lib/status.sh"
S="$T/main/.claude/specs"; HS="$H/bin/hf-status"; HD="$H/bin/hf-done";
hs() { hf_field "$S/$1-STATUS.md" "$2"; }
prjson() { # NUM STATE SHA
  printf '{"state":"%s","headRefOid":"%s","baseRefName":"master","statusCheckRollup":[],"latestReviews":[],"reviewRequests":[],"comments":[],"commits":[]}\n' "$2" "${3:-abc}" > "$T/ghdata/pr-$1.json"
}
mk() { # KEY [PRS] -> worktree $T/wt/KEY on pushed branch KEY, STATUS created
  G -C "$T/main" worktree add -q -b "$1" "$T/wt/$1" master
  G -C "$T/wt/$1" push -q origin "$1" 2>/dev/null
  ( cd "$T/main" && bash "$HS" create "$1" --session "S-$1" --name "${1##*-}" --worktree "$T/wt/$1" --branch "$1" ) >/dev/null 2>&1
  bash "$HS" set "$1" phase=pr state=waiting ${2:+prs="$2"} >/dev/null 2>&1
}
run() { bash "$HD" "$@" > "$T/out" 2> "$T/err"; echo $?; }
heads() { G -C "$T/origin.git" rev-parse "$1" 2>/dev/null; }

# ---- validation ----
eq  "no args: exit 1"                  "1" "$(run)"
eq  "bad key: exit 2"                  "2" "$(run foo-1)"
eq  "no STATUS: exit 2"                "2" "$(run DEMO-999)"
has "no STATUS: says so"               "no STATUS file for DEMO-999" "$(cat "$T/err")"

# ---- each failing check blocks, and nothing is touched ----
mk DEMO-1
echo x > "$T/wt/DEMO-1/dirty.txt"
eq  "dirty: exit 2"                    "2" "$(run DEMO-1)"
has "dirty: says uncommitted"          "uncommitted changes" "$(cat "$T/err")"
eq  "dirty: worktree kept"             "yes" "$(exists "$T/wt/DEMO-1")"
eq  "dirty: phase unchanged"           "pr" "$(hs DEMO-1 phase)"
rm "$T/wt/DEMO-1/dirty.txt"
mkdir -p "$T/wt/DEMO-1/.claude/specs"; echo s > "$T/wt/DEMO-1/.claude/specs/DEMO-1-NOTE.md"
G -C "$T/wt/DEMO-1" commit -q --allow-empty -m local-only
eq  "unpushed: exit 2"                 "2" "$(run DEMO-1)"
has "unpushed: says so"                "unpushed commit" "$(cat "$T/err")"
eq  "unpushed: worktree kept"          "yes" "$(exists "$T/wt/DEMO-1")"
G -C "$T/wt/DEMO-1" push -q origin DEMO-1 2>/dev/null

mk DEMO-2 "#201; #202"
prjson 201 MERGED; prjson 202 OPEN
eq  "open PR: exit 2"                  "2" "$(run DEMO-2)"
has "open PR: names it"                "#202 is open" "$(cat "$T/err")"
hasnt "open PR: merged one not named"  "#201 is" "$(cat "$T/err")"
eq  "open PR: worktree kept"           "yes" "$(exists "$T/wt/DEMO-2")"
rm "$T/ghdata/pr-202.json"
eq  "unreadable PR: exit 2"            "2" "$(run DEMO-2)"
has "unreadable PR: says so"           "cannot read the state of #202" "$(cat "$T/err")"
prjson 202 CLOSED
eq  "closed PR is not merged: exit 2"  "2" "$(run DEMO-2)"

mk DEMO-3 "#301"; prjson 301 MERGED
mk DEMO-4
bash "$HS" set DEMO-4 base=origin/DEMO-3 phase=implementation >/dev/null 2>&1
eq  "stacked STATUS: exit 2"           "2" "$(run DEMO-3)"
has "stacked STATUS: names DEMO-4"      "DEMO-4 is not done and its base is DEMO-3" "$(cat "$T/err")"
eq  "stacked: worktree kept"           "yes" "$(exists "$T/wt/DEMO-3")"
bash "$HS" set DEMO-4 phase=done >/dev/null 2>&1
eq  "stack owner done: no longer blocks" "0" "$(run DEMO-3)"

mk DEMO-5
printf '{"name":"demo-5","labels":{"ticket":"DEMO-5"},"status":{"app":"claude-code"},"state":"live"}' > "$T/hc-get-t7.json"
echo '{"terminals":[{"address":"t7"}]}' > "$T/hc-ls.json"
eq  "own session: exit 2"              "2" "$(HC_TERMINAL_ID=t7 run DEMO-5)"
has "own session: says so"             "run hf done from another terminal" "$(cat "$T/err")"
eq  "own session: nothing closed"      "no" "$(grep -q '^keys' "$T/hc.log" 2>/dev/null && echo yes || echo no)"

# ---- dry run deletes nothing ----
mkdir -p "$T/wt/DEMO-5/.claude/specs"; echo dry > "$T/wt/DEMO-5/.claude/specs/DEMO-5-DRY.md"
: > "$T/hc.log"
out=$(HF_DRY_RUN=1 bash "$HD" DEMO-5 2>&1); code=$?
eq  "dry run: exit 0"                  "0" "$code"
has "dry run: prints the worktree removal" "DRY-RUN: git -C $T/main worktree remove --force $T/wt/DEMO-5" "$out"
has "dry run: prints the branch deletion"  "DRY-RUN: git -C $T/main branch -D DEMO-5" "$out"
has "dry run: prints the session close"    "DRY-RUN: hc keys t7 ctrl+c ctrl+c" "$out"
has "dry run: prints the spec move"        "DRY-RUN: mv $T/wt/DEMO-5/.claude/specs/DEMO-5-DRY.md" "$out"
has "dry run: prints the STATUS change"    "DRY-RUN: hf-status set DEMO-5 phase=done state=done" "$out"
eq  "dry run: worktree kept"           "yes" "$(exists "$T/wt/DEMO-5")"
eq  "dry run: spec kept in place"      "yes" "$(exists "$T/wt/DEMO-5/.claude/specs/DEMO-5-DRY.md")"
eq  "dry run: nothing rescued"         "no" "$(exists "$S/DEMO-5-DRY.md")"
eq  "dry run: branch kept"             "yes" "$(G -C "$T/main" rev-parse -q --verify refs/heads/DEMO-5 >/dev/null && echo yes || echo no)"
eq  "dry run: phase unchanged"         "pr" "$(hs DEMO-5 phase)"
eq  "dry run: hc not driven"           "" "$(grep -E '^(keys|rm|kill)' "$T/hc.log")"

# ---- success: DEMO-5 (live session, specs, servers) ----
echo mine > "$S/DEMO-5-COLLIDE.md"; echo theirs > "$T/wt/DEMO-5/.claude/specs/DEMO-5-COLLIDE.md"
echo same > "$S/DEMO-5-SAME.md"; echo same > "$T/wt/DEMO-5/.claude/specs/DEMO-5-SAME.md"
( cd "$T/wt/DEMO-5" && exec -a storybook-test sleep 300 ) & sb=$!; disown; pids="$pids $sb"
( cd "$T/wt/DEMO-5" && exec sleep 301 ) & other=$!; disown; pids="$pids $other"
( cd "$T/main" && exec -a storybook-elsewhere sleep 302 ) & elsewhere=$!; disown; pids="$pids $elsewhere"
sleep 1
remote_before=$(heads DEMO-5)
: > "$T/hc.log"
code=$(run DEMO-5); sleep 0.5
eq  "done: exit 0"                     "0" "$code"
has "done: one-line summary"           "DEMO-5 done: closed session t7, removed 1 worktree(s), deleted local branch DEMO-5 in 1 repo(s) (remote kept), rescued 2 spec file(s), stopped 1 server(s)" "$(cat "$T/out")"
eq  "done: summary is one line"        "1" "$(grep -c . "$T/out")"
eq  "done: worktree removed"           "no" "$(exists "$T/wt/DEMO-5")"
eq  "done: local branch deleted"       "no" "$(G -C "$T/main" rev-parse -q --verify refs/heads/DEMO-5 >/dev/null && echo yes || echo no)"
eq  "done: remote branch kept"         "$remote_before" "$(heads DEMO-5)"
eq  "done: spec rescued"               "dry" "$(cat "$S/DEMO-5-DRY.md" 2>/dev/null)"
eq  "done: existing spec not overwritten" "mine" "$(cat "$S/DEMO-5-COLLIDE.md")"
eq  "done: colliding spec suffixed"    "theirs" "$(cat "$S/DEMO-5-COLLIDE-from-worktree.md" 2>/dev/null)"
eq  "done: identical spec not duplicated" "no" "$(exists "$S/DEMO-5-SAME-from-worktree.md")"
eq  "done: keys sent"                  "keys t7 ctrl+c ctrl+c" "$(grep '^keys' "$T/hc.log")"
eq  "done: session removed"            "rm t7" "$(grep '^rm' "$T/hc.log")"
eq  "done: phase done"                 "done" "$(hs DEMO-5 phase)"
eq  "done: state done"                 "done" "$(hs DEMO-5 state)"
has "done: Log line"                   "· cleaned up: DEMO-5 done:" "$(cat "$S/DEMO-5-STATUS.md")"
eq  "done: storybook of the worktree stopped" "no" "$(kill -0 "$sb" 2>/dev/null && echo alive || echo no)"
eq  "done: other process of the worktree kept" "alive" "$(kill -0 "$other" 2>/dev/null && echo alive || echo no)"
eq  "done: storybook elsewhere kept"   "alive" "$(kill -0 "$elsewhere" 2>/dev/null && echo alive || echo no)"
eq  "done: rerun after cleanup is harmless" "0" "$(run DEMO-5)"
rm -f "$T/hc-ls.json"

# ---- squash merge: the local commit is not on any remote, but the merged PR's head is it ----
mk DEMO-7 "#701"
G -C "$T/wt/DEMO-7" commit -q --allow-empty -m squashed
sha=$(G -C "$T/wt/DEMO-7" rev-parse HEAD); prjson 701 MERGED "$sha"
eq  "merged head sha excuses the local commit" "0" "$(run DEMO-7)"
eq  "squash: worktree removed"         "no" "$(exists "$T/wt/DEMO-7")"
mk DEMO-8 "#801"; G -C "$T/wt/DEMO-8" commit -q --allow-empty -m other; prjson 801 MERGED "deadbeef"
eq  "merged PR with another head does not excuse it" "2" "$(run DEMO-8)"

# ---- bare number and lower case ----
mk DEMO-10
eq  "bare number gets the prefix"      "0" "$(run 10)"
eq  "bare number: worktree removed"    "no" "$(exists "$T/wt/DEMO-10")"

# ---- several worktrees in different repos, a rescue per repo, an unclean one blocks all ----
G -C "$T/main" worktree add -q -b DEMO-61 "$T/wt/DEMO-61-a" master; G -C "$T/wt/DEMO-61-a" push -q origin DEMO-61 2>/dev/null
G -C "$T/second" worktree add -q -b DEMO-61 "$T/wt/DEMO-61-b" master; G -C "$T/wt/DEMO-61-b" push -q origin DEMO-61 2>/dev/null
sed -i.bak "s/^HF_TICKET_RE=.*/HF_TICKET_RE='DEMO-[0-9]+'/" "$H/config.sh"
( cd "$T/main" && bash "$HS" create DEMO-61 --session SC --name 1 --worktree "$T/wt/DEMO-61-a; $T/wt/DEMO-61-b" --branch DEMO-61 ) >/dev/null 2>&1
mkdir -p "$T/wt/DEMO-61-b/.claude/specs"; echo second > "$T/wt/DEMO-61-b/.claude/specs/DEMO-61-X.md"
echo y > "$T/wt/DEMO-61-b/dirty"
eq  "multi: one dirty worktree blocks"  "2" "$(run DEMO-61)"
eq  "multi: the clean one is kept too"  "yes" "$(exists "$T/wt/DEMO-61-a")"
rm "$T/wt/DEMO-61-b/dirty"
eq  "multi: exit 0"                     "0" "$(run DEMO-61)"
eq  "multi: both worktrees removed"     "no no" "$(exists "$T/wt/DEMO-61-a") $(exists "$T/wt/DEMO-61-b")"
eq  "multi: branch gone in both repos"  "no no" "$(G -C "$T/main" rev-parse -q --verify refs/heads/DEMO-61 >/dev/null && echo yes || echo no) $(G -C "$T/second" rev-parse -q --verify refs/heads/DEMO-61 >/dev/null && echo yes || echo no)"
eq  "multi: rescue went to the second repo's own specs" "second" "$(cat "$T/second/.claude/specs/DEMO-61-X.md" 2>/dev/null)"
has "multi: summary counts"             "removed 2 worktree(s), deleted local branch DEMO-61 in 2 repo(s)" "$(cat "$T/out")"

printf '%d passed, %d failed\n' "$pass" "$fail"
[ "$fail" -eq 0 ]
