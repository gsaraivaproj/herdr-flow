#!/bin/bash
# hf tests. Stubs claude, jira-ro, hc, herdr-app; real lib and hf-status; a temp main repo with a
# bare origin. Never starts a real Claude session and never touches ~/code.
# Run: bash tests/hf.sh
set -u
HF_HOME="${HF_HOME:-$HOME/.herdr-flow}"
T=$(cd "$(mktemp -d)" && pwd -P)
trap 'rm -rf "$T"' EXIT
pass=0; fail=0
eq()  { if [ "$2" = "$3" ]; then pass=$((pass + 1)); else fail=$((fail + 1)); printf 'FAIL %s\n  expected: [%s]\n  actual:   [%s]\n' "$1" "$2" "$3"; fi; }
has() { case "$3" in *"$2"*) pass=$((pass + 1)) ;; *) fail=$((fail + 1)); printf 'FAIL %s\n  missing:  [%s]\n  actual:   [%s]\n' "$1" "$2" "$3" ;; esac; }
hasnt() { case "$3" in *"$2"*) fail=$((fail + 1)); printf 'FAIL %s\n  unexpected: [%s]\n' "$1" "$2" ;; *) pass=$((pass + 1)) ;; esac; }

export GIT_AUTHOR_NAME=t GIT_AUTHOR_EMAIL=t@t GIT_COMMITTER_NAME=t GIT_COMMITTER_EMAIL=t@t GIT_CONFIG_NOSYSTEM=1
G() { git -c commit.gpgsign=false -c init.defaultBranch=master "$@"; }

mkdir -p "$T/bin" "$T/jira" "$T/agents" "$T/elsewhere" "$T/roles" "$T/noroles" "$T/wt"
G init -q "$T/main"; G init -q --bare "$T/origin.git"
G -C "$T/main" commit -q --allow-empty -m base
G -C "$T/main" branch -M master
G -C "$T/main" remote add origin "$T/origin.git"
G -C "$T/main" push -q origin master
G -C "$T/main" branch develop; G -C "$T/main" push -q origin develop
# a remote-only branch DEMO-20 and a local-only branch DEMO-21, each with its own commit
G -C "$T/main" checkout -q -b DEMO-20; G -C "$T/main" commit -q --allow-empty -m remote20
G -C "$T/main" push -q origin DEMO-20; sha20=$(G -C "$T/main" rev-parse HEAD)
G -C "$T/main" checkout -q master; G -C "$T/main" branch -q -D DEMO-20
G -C "$T/main" checkout -q -b DEMO-21; G -C "$T/main" commit -q --allow-empty -m local21
sha21=$(G -C "$T/main" rev-parse HEAD); G -C "$T/main" checkout -q master
base=$(G -C "$T/main" rev-parse origin/master)
for a in demo-agent other-agent pre-order-agent; do : > "$T/agents/$a.md"; done
echo "ROLE-ANALYSIS-TEXT" > "$T/roles/analysis.md"

mkcfg() { # FILE FORGE BASE [AGENTS]
cat > "$1" <<CFGEOF
HF_MACHINE=local
HF_TICKET_RE='DEMO-[0-9]+'
HF_DEFAULT_PREFIX='DEMO-'
HF_MAIN="$T/main"
HF_SPECS_DIRS="$T/main/.claude/specs"
HF_STATUS_HOME=""
HF_WORKTREE_ROOT="$T/wt"
HF_BASE='$3'
HF_FORGE=$2
HF_AGENTS="${4:-}"
CFGEOF
}
mkcfg "$T/config.sh" github origin/master "DEMO-100=demo-agent DEMO-200=other-agent"
mkcfg "$T/config-b.sh" github origin/develop ""
sed -i.bak "s/^HF_TICKET_RE=.*/HF_TICKET_RE='OPS-[0-9]+'/; s/^HF_DEFAULT_PREFIX=.*/HF_DEFAULT_PREFIX='OPS-'/" "$T/config-b.sh"

cat > "$T/bin/claude" <<STUBEOF
#!/bin/bash
{ echo "PWD=\$PWD"; for a in "\$@"; do printf 'ARG=%s\n' "\$a"; done; } > "$T/claude.log"
STUBEOF
cat > "$T/bin/jira" <<STUBEOF
#!/bin/bash
k=\$(printf '%s' "\$1" | sed -E 's|.*/issue/([^?]*).*|\1|'); echo "\$k" >> "$T/jira.log"
[ -f "$T/jira/\$k" ] || { echo '{"fields":{}}'; exit 0; }
p=\$(cat "$T/jira/\$k"); [ "\$p" = FAIL ] && exit 1
echo "{\"fields\":{\"parent\":{\"key\":\"\$p\"}}}"
STUBEOF
cat > "$T/bin/hc" <<STUBEOF
#!/bin/bash
case "\$1" in
  ls) cat "$T/hc-ls.json" 2>/dev/null || echo '{"terminals":[]}' ;;
  get) cat "$T/hc-get-\$2.json" 2>/dev/null || echo '{}' ;;
  *) echo "\$*" >> "$T/hc.log" ;;
esac
STUBEOF
cat > "$T/bin/herdr" <<STUBEOF
#!/bin/bash
case "\$1" in
  ls) echo '{"spaces":[{"tabs":[{"id":"tbX","terminals":[{"terminal":"t5"}]}]}]}' ;;
  do) echo "\$*" >> "$T/herdr.log" ;;
esac
STUBEOF
chmod +x "$T/bin/"*
echo DEMO-10 > "$T/jira/DEMO-1"; echo DEMO-100 > "$T/jira/DEMO-10"
echo DEMO-20 > "$T/jira/DEMO-2"; echo FAIL > "$T/jira/DEMO-3"
export HF_HOME HF_CONFIG="$T/config.sh" HF_STATE_DIR="$T/state" HC_BIN="$T/bin/hc" HF_ROLES_DIR="$T/roles" \
  HF_CLAUDE_BIN="$T/bin/claude" HF_JIRA_BIN="$T/bin/jira" HF_HERDR_BIN="$T/bin/herdr" HF_AGENTS_DIR="$T/agents"
export HC_TERMINAL_ID=t5
. "$HF_HOME/lib/status.sh"
S="$T/main/.claude/specs"
run_hf() { rm -f "$T/claude.log" "$T/hc.log" "$T/herdr.log" "$T/jira.log" ; bash "$HF_HOME/bin/hf" "$@" 2> "$T/err" > "$T/out"; }
c() { cat "$T/claude.log" 2>/dev/null; }
after() { sed -n "/^ARG=$1\$/{n;s/^ARG=//p;}" "$T/claude.log"; }
hs() { hf_field "$S/$1-STATUS.md" "$2"; }

# usage and validation
run_hf; eq "no args: exit 1" "1" "$?"
run_hf a; eq "no key: exit 1" "1" "$?"
run_hf a foo-1; eq "bad key: exit 1" "1" "$?"; has "bad key: says so" "not a ticket key" "$(cat "$T/err")"
run_hf a DEMO-9 --agent nope; eq "unknown agent: exit 1" "1" "$?"
eq "failed start leaves no STATUS" "" "$(ls "$S" 2>/dev/null)"
run_hf r DEMO-1 --task; eq "--task needs a value" "1" "$?"
run_hf a DEMO-1 --task x; eq "--task refused on a" "1" "$?"

# hf a: bare number, worktree from HF_BASE, STATUS, launch
run_hf a 830; eq "a bare number: exit 0" "0" "$?"
wt="$T/wt/DEMO-830"
eq  "a: worktree created"             "true" "$([ -d "$wt" ] && echo true || echo false)"
eq  "a: worktree on branch DEMO-830" "DEMO-830" "$(G -C "$wt" rev-parse --abbrev-ref HEAD)"
eq  "a: worktree at origin/master"    "$base" "$(G -C "$wt" rev-parse HEAD)"
eq  "a: STATUS file for the full key" "true" "$([ -f "$S/DEMO-830-STATUS.md" ] && echo true || echo false)"
has "a: claude runs in the worktree"  "PWD=$wt" "$(c)"
eq  "a: --name is the number"         "830" "$(after --name)"
sid=$(after --session-id)
eq  "a: --session-id is a uuid"       "1" "$(printf '%s' "$sid" | grep -cE '^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$')"
has "a: role text sent"               "ROLE-ANALYSIS-TEXT" "$(c)"
has "a: ticket line"                  "Ticket: DEMO-830. Agent: none. Project: main." "$(c)"
eq  "a: STATUS session = launched"    "$sid" "$(hs DEMO-830 session)"
eq  "a: STATUS name"                  "830" "$(hs DEMO-830 name)"
eq  "a: STATUS launch_dir = worktree" "$wt" "$(hs DEMO-830 launch_dir)"
eq  "a: STATUS worktree"              "$wt" "$(hs DEMO-830 worktree)"
eq  "a: STATUS branch"                "DEMO-830" "$(hs DEMO-830 branch)"
eq  "a: STATUS delivery pending"      "pending" "$(hs DEMO-830 delivery)"
eq  "a: STATUS phase"                 "analysis" "$(hs DEMO-830 phase)"
eq  "a: STATUS machine"               "local" "$(hs DEMO-830 machine)"
has "a: renames the tab"              "do tab.rename --id tbX --name DEMO-830" "$(cat "$T/herdr.log")"
eq  "a: main checkout left on master" "master" "$(G -C "$T/main" rev-parse --abbrev-ref HEAD)"
run_hf a demo-830; eq "a: existing STATUS refused" "1" "$?"
has "a: points to hf r"               "hf r DEMO-830" "$(cat "$T/err")"

# existing branches and worktrees
run_hf a 20; eq "a: remote branch exit 0" "0" "$?"
eq  "a: existing remote branch reused" "$sha20" "$(G -C "$T/wt/DEMO-20" rev-parse HEAD)"
eq  "a: remote branch tracks origin"   "origin/DEMO-20" "$(G -C "$T/wt/DEMO-20" rev-parse --abbrev-ref '@{u}')"
run_hf a 21; eq "a: local branch exit 0" "0" "$?"
eq  "a: existing local branch reused"  "$sha21" "$(G -C "$T/wt/DEMO-21" rev-parse HEAD)"
G -C "$T/main" worktree add -q -b DEMO-22 "$T/wt/DEMO-22" origin/master
run_hf a 22; eq "a: existing worktree reused, exit 0" "0" "$?"
has "a: says it reuses"               "reusing worktree $T/wt/DEMO-22" "$(cat "$T/err")"
eq  "a: reused worktree is the launch dir" "$T/wt/DEMO-22" "$(hs DEMO-22 launch_dir)"
G -C "$T/main" worktree add -q -b DEMO-23 "$T/elsewhere/other23" origin/master
run_hf a 23
eq  "a: branch checked out elsewhere is reused" "$T/elsewhere/other23" "$(hs DEMO-23 launch_dir)"
eq  "a: still one worktree per branch" "1" "$(G -C "$T/main" worktree list --porcelain | grep -c 'branch refs/heads/DEMO-23$')"

# role text: missing roles/analysis.md -> placeholder, said so
HF_ROLES_DIR="$T/noroles" run_hf a 30; eq "a: no role file, exit 0" "0" "$?"
has "a: placeholder in the prompt"    "/analyze-ticket" "$(c)"
has "a: says the role is missing"     "analysis.md is missing" "$(cat "$T/err")"

# agent choice
run_hf a demo-1
eq  "a: agent from DEMO-100"           "demo-agent" "$(after --agent)"
has "a: prints the chain"             "DEMO-1 → DEMO-10 → DEMO-100 → agent demo-agent" "$(cat "$T/err")"
eq  "a: STATUS agent"                 "demo-agent" "$(hs DEMO-1 agent)"
run_hf a DEMO-200
eq  "a: ticket itself in table"       "other-agent" "$(after --agent)"
hasnt "a: no Jira call when it matches" "DEMO-200" "$(cat "$T/jira.log" 2>/dev/null)"
run_hf a DEMO-2
hasnt "a: no match, no --agent"       "ARG=--agent" "$(c)"
has "a: no match, says so"            "no agent for DEMO-2 → DEMO-20" "$(cat "$T/err")"
eq  "a: no match, STATUS agent null"  "" "$(hs DEMO-2 agent)"
run_hf a DEMO-3
hasnt "a: Jira failure, no --agent"   "ARG=--agent" "$(c)"
has "a: Jira failure, says so"        "Jira lookup failed" "$(cat "$T/err")"
run_hf a DEMO-4 --agent pre-order-agent
eq  "a: --agent used"                 "pre-order-agent" "$(after --agent)"
hasnt "a: --agent skips Jira"         "DEMO-4" "$(cat "$T/jira.log" 2>/dev/null)"

# hf r
run_hf r DEMO-404; eq "r: no STATUS refused" "1" "$?"
run_hf -r 830; eq "r: bare number, exit 0" "0" "$?"
eq  "r: resumes the session"          "$sid" "$(after --resume)"
eq  "r: --name from STATUS"           "830" "$(after --name)"
has "r: from launch_dir"              "PWD=$wt" "$(c)"
run_hf r "https://example.atlassian.net/browse/DEMO-830"; eq "r: Jira /browse/ link, exit 0" "0" "$?"
eq  "r: link resumes the same session" "$sid" "$(after --resume)"
run_hf r "https://example.atlassian.net/jira/software/projects/DEMO/boards/1?selectedIssue=demo-830&x=1"; eq "r: selectedIssue link, exit 0" "0" "$?"
run_hf a "https://x.atlassian.net/browse/ABC-1"; has "a: link with a foreign key names the key" "not a ticket key here: ABC-1" "$(cat "$T/err")"
hasnt "r: sends no message"           "ROLE-ANALYSIS" "$(c)"
hasnt "r: no agent when STATUS has none" "ARG=--agent" "$(c)"
run_hf r DEMO-1
eq  "r: same agent"                   "demo-agent" "$(after --agent)"
run_hf r 830 --task "/resolving-review-comments 101"
eq  "r: --task is the message after --resume" "/resolving-review-comments 101" "$(sed -n "/^ARG=--resume\$/{n;n;s/^ARG=//p;}" "$T/claude.log")"
eq  "r: --task is the last argument"  "ARG=/resolving-review-comments 101" "$(tail -1 "$T/claude.log")"
bash "$HF_HOME/bin/hf-status" set DEMO-1 launch_dir="$T/elsewhere" > /dev/null
run_hf r DEMO-1
has "r: follows launch_dir"           "PWD=$T/elsewhere" "$(c)"
bash "$HF_HOME/bin/hf-status" set DEMO-1 launch_dir="$T/gone" > /dev/null
run_hf r DEMO-1
has "r: a launch_dir gone from disk -> falls to its worktree (never the main checkout)" "PWD=$T/wt/DEMO-1" "$(c)"
mkdir -p "$T/wt2"
bash "$HF_HOME/bin/hf-status" set DEMO-1 launch_dir=null worktree="$T/nowhere; $T/wt2; $T/elsewhere" > /dev/null
run_hf r DEMO-1; eq "r: no launch_dir: exit 0" "0" "$?"
has "r: no launch_dir -> first worktree ON DISK (skips the missing one)" "PWD=$T/wt2" "$(c)"
# no launch_dir: the folder the session was started in, from its transcript, wins over the worktree (and is recorded)
sid1=$(hs DEMO-1 session); mkdir -p "$T/fakehome/.claude/projects/-x" "$T/started-here"
printf '{"type":"x"}\n{"cwd":"%s","type":"user"}\n{"cwd":"%s/sub","type":"user"}\n' "$T/started-here" "$T/started-here" > "$T/fakehome/.claude/projects/-x/$sid1.jsonl"
bash "$HF_HOME/bin/hf-status" set DEMO-1 launch_dir=null worktree="$T/wt2" > /dev/null
HOME="$T/fakehome" run_hf r DEMO-1; eq "r: transcript cwd: exit 0" "0" "$?"
has "r: no launch_dir -> the transcript's first cwd" "PWD=$T/started-here" "$(c)"
eq  "r: that folder is recorded as launch_dir" "$T/started-here" "$(hs DEMO-1 launch_dir)"
bash "$HF_HOME/bin/hf-status" set DEMO-1 launch_dir=null worktree=null > /dev/null
: > "$T/claude.log"
run_hf r DEMO-1; eq "r: no launch_dir, no worktree: refused (exit 1)" "1" "$?"
has "r: refusal says why and how to fix" "no existing worktree" "$(cat "$T/err")"
eq "r: refusal started nothing (not in cwd, not in the main checkout)" "" "$(c)"
bash "$HF_HOME/bin/hf-status" set DEMO-1 launch_dir="$T/gone" worktree="$T/gone2" > /dev/null
run_hf r DEMO-1; eq "r: launch_dir and worktrees all missing: refused" "1" "$?"
bash "$HF_HOME/bin/hf-status" set DEMO-1 launch_dir="$T/elsewhere" worktree=null > /dev/null

# guard: another live terminal running Claude for the ticket
echo '{"terminals":[{"address":"t5"},{"address":"t7"},{"address":"other-host/t1"}]}' > "$T/hc-ls.json"
echo '{"name":"830","status":{"app":"claude-code","state":"idle"},"labels":{}}' > "$T/hc-get-t7.json"
echo '{"name":"demo-830","status":{"app":"claude-code"},"labels":{"ticket":"DEMO-830"}}' > "$T/hc-get-t5.json"
run_hf r DEMO-830; eq "guard: live copy refused (by session name)" "1" "$?"
has "guard: names it"                 "t7" "$(cat "$T/err")"
echo '{"name":"x","status":{"app":"claude-code"},"labels":{"ticket":"DEMO-830"}}' > "$T/hc-get-t7.json"
run_hf r DEMO-830; eq "guard: by label too" "1" "$?"
echo '{"name":"x","status":{"app":"claude-code"},"labels":{"ticket":"DEMO-9999"}}' > "$T/hc-get-t7.json"
run_hf r DEMO-830; eq "guard: another ticket does not count" "0" "$?"
echo '{"name":"x","status":null,"labels":{"ticket":"DEMO-830"}}' > "$T/hc-get-t7.json"
run_hf r DEMO-830; eq "guard: a plain shell with old labels does not count" "0" "$?"
echo '{"name":"830","status":{"app":"claude-code"},"labels":{}}' > "$T/hc-get-t7.json"
run_hf a 830; eq "guard: hf a on a started ticket refused" "1" "$?"
rm -f "$T/hc-ls.json" "$T/hc-get-"*

# placement
run_hf --bg r DEMO-830
has "bg: hc run in background"        "run --bg --outlive-parent --name demo-830 --cwd $wt --" "$(cat "$T/hc.log")"
eq  "bg: claude not run here"         "" "$(c)"
run_hf r DEMO-830 --tab
has "tab: herdr tab.new"              "do tab.new --name DEMO-830 --folder $wt --argv [" "$(cat "$T/herdr.log")"
has "tab: argv carries --resume"      "\"--resume\",\"$sid\"" "$(cat "$T/herdr.log")"
run_hf a 40 --bg
has "a --bg: hc run with the prompt"  "run --bg --outlive-parent --name demo-40 --cwd $T/wt/DEMO-40 --" "$(cat "$T/hc.log")"
has "a --bg: STATUS was created"      "DEMO-40" "$(ls "$S")"
run_hf a 41 --tab
has "a --tab: tab.new in the worktree" "do tab.new --name DEMO-41 --folder $T/wt/DEMO-41 --argv [" "$(cat "$T/herdr.log")"
( unset HC_TERMINAL_ID; run_hf r DEMO-830 )
has "outside hc: hc run"              "run --bg --no-notify --name demo-830 --cwd $wt --" "$(cat "$T/hc.log")"
has "outside hc: then attach"         "attach demo-830" "$(cat "$T/hc.log")"

# the launcher words come from HF_CLAUDE_CMD when HF_CLAUDE_BIN is not set
( unset HF_CLAUDE_BIN; HF_CLAUDE_CMD="$T/bin/claude --flag 'two words'" run_hf r DEMO-830 )
eq  "HF_CLAUDE_CMD: first extra word"  "--flag" "$(sed -n 2p "$T/claude.log" | sed 's/^ARG=//')"
eq  "HF_CLAUDE_CMD: quoted word kept"  "two words" "$(sed -n 3p "$T/claude.log" | sed 's/^ARG=//')"
has "HF_CLAUDE_CMD: then hf's args"    "ARG=--resume" "$(c)"

# o / board / done: not yet
# `hf o` and `hf board` dispatch to hf-orch / hf-board next to hf: a sandbox copy with stubs, so a test never opens the
# real orchestrator tab or rewrites the real BOARD.md.
mkdir -p "$T/hfhome/bin" "$T/hfhome/lib"; cp "$HF_HOME/bin/hf" "$T/hfhome/bin/"; cp "$HF_HOME/lib/"*.sh "$T/hfhome/lib/"
printf '#!/bin/bash\necho "ORCH-STUB $*"\n' > "$T/hfhome/bin/hf-orch"; printf '#!/bin/bash\necho "BOARD-STUB $*"\n' > "$T/hfhome/bin/hf-board"
chmod +x "$T/hfhome/bin/"*
o=$(HF_HOME="$T/hfhome" bash "$T/hfhome/bin/hf" o 2>&1);       eq "o: dispatches to hf-orch" "ORCH-STUB " "$o"
o=$(HF_HOME="$T/hfhome" bash "$T/hfhome/bin/hf" board 2>&1);   eq "board: dispatches to hf-board --print" "BOARD-STUB --print" "$o"
run_hf done 830; eq "done: exit 0" "0" "$?"; has "done: dispatches to hf-done" "DEMO-830 done:" "$(cat "$T/out")"
eq  "done: worktree removed"          "false" "$([ -d "$wt" ] && echo true || echo false)"

# a second config: OPS- prefix, develop base, no agents
export HF_CONFIG="$T/config-b.sh"
G -C "$T/main" checkout -q -b develop-tip origin/develop
G -C "$T/main" commit -q --allow-empty -m develop-only; G -C "$T/main" push -q origin develop-tip:develop
G -C "$T/main" checkout -q master
dev=$(G -C "$T/origin.git" rev-parse develop)
run_hf a 7253; eq "second config: exit 0" "0" "$?"
eq  "second config: OPS- prefix from config" "true" "$([ -f "$S/OPS-7253-STATUS.md" ] && echo true || echo false)"
eq  "second config: worktree from origin/develop" "$dev" "$(G -C "$T/wt/OPS-7253" rev-parse HEAD)"
eq  "second config: --name 7253"          "7253" "$(after --name)"
hasnt "second config: no Jira lookup without HF_AGENTS" "OPS-7253" "$(cat "$T/jira.log" 2>/dev/null)"
hasnt "second config: no --agent"         "ARG=--agent" "$(c)"
run_hf r 7253 --task "hello"
eq  "second config: resume with task"     "hello" "$(tail -1 "$T/claude.log" | sed 's/^ARG=//')"

printf '%d passed, %d failed\n' "$pass" "$fail"
[ "$fail" -eq 0 ]
