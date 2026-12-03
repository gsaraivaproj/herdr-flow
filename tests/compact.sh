#!/bin/bash
# Compaction scripts tests: hf-compact-save, hf-compact-session, hf-compact-self.
# Stubbed hc, hf, hf-task; real hf-status; sandbox HF_HOME; no Claude, no real terminals. Run: bash tests/compact.sh
set -u
SRC="${HF_HOME:-$HOME/.herdr-flow}"
T=$(cd "$(mktemp -d)" && pwd -P)
trap 'rm -rf "$T"' EXIT
pass=0; fail=0
eq()  { if [ "$2" = "$3" ]; then pass=$((pass + 1)); else fail=$((fail + 1)); printf 'FAIL %s\n  expected: [%s]\n  actual:   [%s]\n' "$1" "$2" "$3"; fi; }
has() { case "$3" in *"$2"*) pass=$((pass + 1)) ;; *) fail=$((fail + 1)); printf 'FAIL %s\n  missing:  [%s]\n  actual:   [%s]\n' "$1" "$2" "$3" ;; esac; }
hasnt() { case "$3" in *"$2"*) fail=$((fail + 1)); printf 'FAIL %s\n  unexpected: [%s]\n' "$1" "$2" ;; *) pass=$((pass + 1)) ;; esac; }

H="$T/home"; FIX="$T/fix"; mkdir -p "$H" "$FIX" "$T/bin" "$T/specs"
cp -R "$SRC/lib" "$SRC/bin" "$SRC/status-template.md" "$H/"
cat > "$T/config.sh" <<CFG
HF_MACHINE=local
HF_TICKET_RE='DEMO-[0-9]+'
HF_DEFAULT_PREFIX='DEMO-'
HF_SPECS_DIRS="$T/specs"
HF_STATUS_HOME="$T/specs"
CFG
export HF_HOME="$H" HF_CONFIG="$T/config.sh" HC_BIN="$T/bin/hc" HF_HF_BIN="$T/bin/hf" HF_TASK_BIN="$T/bin/hf-task" FIX \
  HF_POLL=0 HF_CLOSE_TIMEOUT=3 HF_COMPACT_WAIT=0
unset HF_DRY_RUN
export HF_TURN_DIR="$T/turn"; mkdir -p "$HF_TURN_DIR"
cat > "$T/bin/hc" <<'EOT'
#!/bin/bash
echo "$*" >> "$FIX/hc.calls"
case "$1" in
  ls) cat "$FIX/ls.json" 2>/dev/null || echo '{"terminals":[]}' ;;
  get)
    if [ "$2" = orchestrator ] || [ "$2" = t-orch ]; then   # the orchestrator terminal: statuses from a script, one per call
      [ -f "$FIX/orch.statuses" ] || exit 1
      n=$(cat "$FIX/orch.n" 2>/dev/null || echo 0); n=$((n + 1)); echo "$n" > "$FIX/orch.n"
      s=$(sed -n "${n}p" "$FIX/orch.statuses"); [ -n "$s" ] || s=$(tail -1 "$FIX/orch.statuses")
      echo '{"state":"live","status":{"app":"claude-code","state":"'"$s"'"}}'
    elif [ -f "$FIX/closed" ]; then echo '{"state":"finished","status":null}'; else cat "$FIX/get.json" 2>/dev/null || exit 1; fi ;;
  read) [ -f "$FIX/closed" ] && echo "Resume this session with: claude --resume x" || echo "working..." ;;
  keys) case "$*" in *ctrl+c*) [ -f "$FIX/noclose" ] || : > "$FIX/closed" ;; esac ;;
esac
exit 0
EOT
# hf stub: a resume brings the session back, idle
cat > "$T/bin/hf" <<'EOT'
#!/bin/bash
echo "$*" >> "$FIX/hf.calls"
echo "${HF_RUN_LABELS:-}" >> "$FIX/hf.labels"
rm -f "$FIX/closed"
echo '{"terminals":[{"address":"t9","agent":"claude-code","state":"live"}]}' > "$FIX/ls.json"
echo '{"name":"demo-1","cwd":"/x","labels":{"ticket":"DEMO-1"},"state":"live","status":{"app":"claude-code","state":"done"}}' > "$FIX/get.json"
exit 0
EOT
# hf-task stub: records; HF_TEST_DRAFT writes the draft as the asked session would
cat > "$T/bin/hf-task" <<'EOT'
#!/bin/bash
echo "$*" >> "$FIX/task.calls"
case "$*" in *--flush*) exit 0 ;; esac
[ -n "${HF_TEST_DRAFT:-}" ] && printf '%s\n' "$HF_TEST_DRAFT" | "$HF_HOME/bin/hf-compact-save" DEMO-1 - >/dev/null
exit 0
EOT
chmod +x "$T/bin/"*
mkterm() { # STATE
  echo '{"terminals":[{"address":"t9","agent":"claude-code","state":"live"}]}' > "$FIX/ls.json"
  echo '{"name":"demo-1","cwd":"/x","labels":{"ticket":"DEMO-1"},"state":"live","status":{"app":"claude-code","state":"'"$1"'"}}' > "$FIX/get.json"
}
reset() { rm -rf "$FIX"/* "$H/state/compact" "$H/state/pending"; : > "$FIX/hc.calls"; : > "$FIX/hf.calls"; : > "$FIX/task.calls"; }
D="$H/state/compact"
SAVE="$H/bin/hf-compact-save"; SESS="$H/bin/hf-compact-session"; SELF="$H/bin/hf-compact-self"

# ===== hf-compact-save =====
printf 'keep the plan\nand the PR number\n' > "$T/draft.txt"
out=$("$SAVE" DEMO-1 "$T/draft.txt"); eq "save from a file: exit 0" 0 $?
eq "save: prints the path" "$D/DEMO-1.txt" "$out"
eq "save: content kept (multi-line)" "keep the plan
and the PR number" "$(cat "$D/DEMO-1.txt")"
printf 'from stdin\n' | "$SAVE" OPS-2 - >/dev/null 2>&1; eq "save: key outside HF_TICKET_RE refused" 1 $?
printf 'new draft\n' | "$SAVE" demo-1 - >/dev/null; eq "save: lowercase key, stdin, overwrites" "new draft" "$(cat "$D/DEMO-1.txt")"
printf 'orch draft\n' | "$SAVE" orchestrator - >/dev/null; eq "save: orchestrator name" "orch draft" "$(cat "$D/orchestrator.txt")"
printf '  \n\n' | "$SAVE" DEMO-1 - 2>/dev/null; eq "save: empty draft refused" 1 $?
eq "save: refusal keeps the previous draft" "new draft" "$(cat "$D/DEMO-1.txt")"
"$SAVE" DEMO-1 "$T/missing" 2>/dev/null; eq "save: missing file refused" 1 $?
"$SAVE" DEMO-1 2>/dev/null; eq "save: missing arg refused" 1 $?
eq "save: no tmp files left" 0 "$(ls "$D" | grep -c tmp)"

# ===== hf-compact-session =====
"$H/bin/hf-status" create DEMO-1 --session sess-1 --name 1 >/dev/null
reset
# no draft, nothing saves one: asks the session and exits 3
out=$("$SESS" DEMO-1 2>&1); rc=$?
eq "no draft: exit 3" 3 "$rc"
has "no draft: asked through hf-task" "--reason compact: draft requested at 85% DEMO-1" "$(cat "$FIX/task.calls")"
has "no draft: the ask names the save command" "hf-compact-save DEMO-1 -" "$(cat "$FIX/task.calls")"
has "no draft: the ask names the smart-compact skill" "smart-compact" "$(cat "$FIX/task.calls")"
eq "no draft: nothing closed or resumed" "" "$(cat "$FIX/hf.calls")$(grep -c ctrl+c "$FIX/hc.calls" | sed 's/^0$//')"

# no draft at first, the asked session saves it, then the flow continues (closed session)
reset
out=$(HF_TEST_DRAFT=$'/compact keep: ticket DEMO-1\nstep 3 of 5' "$SESS" DEMO-1 2>&1); rc=$?
eq "draft appears after the ask: exit 0" 0 "$rc"
eq "closed session: resumed with /compact <draft>" "r DEMO-1 --bg --task /compact /compact keep: ticket DEMO-1
step 3 of 5" "$(cat "$FIX/hf.calls")"
eq "closed session: no keys sent" 0 "$(grep -c '^keys' "$FIX/hc.calls")"
eq "draft kept as .used" "yes no" "$([ -e "$D/DEMO-1.txt.used" ] && echo yes) $([ -e "$D/DEMO-1.txt" ] && echo yes || echo no)"
has "flush of the pending task after the resume" "--flush DEMO-1" "$(cat "$FIX/task.calls")"
has "reports compacted" "compacted: DEMO-1" "$out"

# draft present, live idle session: closed first, then resumed
reset; mkterm done
printf 'line one\nline two\n' | "$SAVE" DEMO-1 - >/dev/null
"$SESS" DEMO-1 >/dev/null 2>&1; rc=$?
eq "live session: exit 0" 0 "$rc"
has "live session: ctrl+c ctrl+c" "keys t9 ctrl+c ctrl+c" "$(cat "$FIX/hc.calls")"
has "live session: removed once finished" "rm t9" "$(cat "$FIX/hc.calls")"
eq "live session: resumed with the draft" "r DEMO-1 --bg --task /compact line one
line two" "$(cat "$FIX/hf.calls")"
eq "draft present: hf-task not asked for a draft" "--flush DEMO-1" "$(cat "$FIX/task.calls")"

# a session mid-turn is never closed: exit 4, draft kept for the next pass
reset; mkterm working
printf 'd\n' | "$SAVE" DEMO-1 - >/dev/null
"$SESS" DEMO-1 >/dev/null 2>&1; rc=$?
eq "busy session: exit 4" 4 "$rc"
eq "busy session: nothing closed" "0" "$(grep -c ctrl+c "$FIX/hc.calls")"
eq "busy session: draft kept" "yes" "$([ -s "$D/DEMO-1.txt" ] && echo yes || echo no)"
# turn state: Herdr says working only because of background tasks; the turn is idle: it is closed and resumed
reset; mkterm working
echo "idle $(date +%s)" > "$HF_TURN_DIR/sess-1"
printf 'd\n' | "$SAVE" DEMO-1 - >/dev/null
"$SESS" DEMO-1 >/dev/null 2>&1; rc=$?
eq "turn idle with Herdr working (bg tasks): exit 0" 0 "$rc"
has "turn idle with bg: closed" "keys t9 ctrl+c ctrl+c" "$(cat "$FIX/hc.calls")"
# the turn is busy though Herdr says done: never closed
reset; mkterm done
echo "busy $(date +%s)" > "$HF_TURN_DIR/sess-1"
printf 'd\n' | "$SAVE" DEMO-1 - >/dev/null
"$SESS" DEMO-1 >/dev/null 2>&1; rc=$?
eq "turn busy with Herdr done: exit 4" 4 "$rc"
eq "turn busy with Herdr done: nothing closed" "0" "$(grep -c ctrl+c "$FIX/hc.calls")"
rm -f "$HF_TURN_DIR/sess-1"
# a session in a Herdr tab comes back in that tab
reset; mkterm done
sed -i '' 's/"labels":{"ticket":"DEMO-1"}/"labels":{"ticket":"DEMO-1","herdr.space":"sp1","herdr.tab":"tb1","phase":"pr"}/' "$FIX/get.json"
printf 'd\n' | "$SAVE" DEMO-1 - >/dev/null
"$SESS" DEMO-1 >/dev/null 2>&1
eq "tab session: resumed with its herdr labels" "herdr.space=sp1 herdr.tab=tb1" "$(head -1 "$FIX/hf.labels")"

# the session will not close: exit 2, draft kept, no resume
reset; mkterm done; touch "$FIX/noclose"
printf 'keep me\n' | "$SAVE" DEMO-1 - >/dev/null
"$SESS" DEMO-1 >/dev/null 2>&1; eq "close failure: exit 2" 2 $?
eq "close failure: no resume" "" "$(cat "$FIX/hf.calls")"
eq "close failure: draft still there" "keep me" "$(cat "$D/DEMO-1.txt")"

# resumed but not idle within the wait: pending tasks stay queued
reset; printf 'd\n' | "$SAVE" DEMO-1 - >/dev/null
cat > "$T/bin/hf" <<'EOT'
#!/bin/bash
echo "$*" >> "$FIX/hf.calls"
echo '{"terminals":[{"address":"t9","agent":"claude-code","state":"live"}]}' > "$FIX/ls.json"
echo '{"name":"demo-1","cwd":"/x","labels":{"ticket":"DEMO-1"},"state":"live","status":{"app":"claude-code","state":"working"}}' > "$FIX/get.json"
EOT
out=$("$SESS" DEMO-1 2>&1)
has "compacting session still working: says so" "pending tasks stay queued" "$out"
hasnt "compacting session still working: no flush" "--flush" "$(cat "$FIX/task.calls")"

# usage and dry run
"$SESS" 2>/dev/null; eq "session: no args exit 1" 1 $?
"$SESS" DEMO-77 2>/dev/null; eq "session: unknown ticket exit 1" 1 $?
reset; mkterm done; printf 'dry\n' | "$SAVE" DEMO-1 - >/dev/null
out=$(HF_DRY_RUN=1 "$SESS" DEMO-1 2>&1)
has "dry: prints the close" "DRY: close t9" "$out"
has "dry: prints the resume" "DRY: $T/bin/hf r DEMO-1 --bg --task /compact dry" "$out"
eq "dry: nothing ran" "" "$(cat "$FIX/hf.calls")$(grep -c '^keys' "$FIX/hc.calls" | sed 's/^0$//')"
eq "dry: draft untouched" "dry" "$(cat "$D/DEMO-1.txt")"

# ===== hf-compact-self =====
keys_of() { grep '^keys orchestrator' "$FIX/hc.calls" | sed 's/^keys orchestrator //' | tr ' ' '\n' | grep . | tr '\n' ' '; }
reset; printf 'working\nworking\ndone\ndone\n' > "$FIX/orch.statuses"
out=$("$SELF" --foreground "keep DEMO-1 ok: (a) b"); rc=$?
eq "self: exit 0" 0 "$rc"
eq "self: typed after the turn ended, shifted symbols become spaces" \
  "/ c o m p a c t space k e e p space shift+d shift+e shift+m shift+o - 1 space o k space a space b enter " "$(keys_of)"
eq "self: waited for 2 calm polls (4 status reads)" 4 "$(cat "$FIX/orch.n")"
# an apostrophe and a backslash (xargs used to choke on quotes) and more than 40 keys
reset; printf 'done\ndone\n' > "$FIX/orch.statuses"
out=$("$SELF" --foreground "Keep: this role file's path, a\\b and a long tail of words to pass forty keys easily"); rc=$?
eq "self: apostrophe text exit 0" 0 "$rc"
has "self: the apostrophe is typed" " f i l e ' s " " $(keys_of)"
eq "self: split into several hc keys calls" "yes" "$([ "$(grep -c '^keys orchestrator' "$FIX/hc.calls")" -ge 3 ] && echo yes || echo no)"
# the exact instruction the orchestrator role sends after a ticket_done (it once broke xargs on its quotes)
reset; printf 'done\ndone\n' > "$FIX/orch.statuses"
role_instr=$(sed -n 's/.*hf-compact-self "\([^"]*\)".*/\1/p' "$SRC/roles/orchestrator.md" | head -1)
eq "self: the role's instruction is found" "yes" "$([ -n "$role_instr" ] && echo yes || echo no)"
out=$("$SELF" --foreground "$role_instr"); rc=$?
eq "self: the role's instruction types without error" "0" "$rc"
hasnt "self: no xargs quote error" "unterminated quote" "$out"
eq "self: the role's instruction ends with Enter" "keys orchestrator enter" "$(grep '^keys' "$FIX/hc.calls" | tail -1)"
# never goes idle -> gives up, types nothing
reset; printf 'working\n' > "$FIX/orch.statuses"
HF_COMPACT_SELF_TIMEOUT=3 "$SELF" --foreground "x" >/dev/null; eq "self: timeout exit 2" 2 $?
eq "self: nothing typed on timeout" "" "$(keys_of)"
# a blip of idle between working turns does not count
reset; printf 'working\ndone\nworking\ndone\ndone\n' > "$FIX/orch.statuses"
"$SELF" --foreground "y" >/dev/null
eq "self: one calm poll is not enough" 5 "$(cat "$FIX/orch.n")"
# long text: chunks of 40 keys, one enter at the end
reset; printf 'done\n' > "$FIX/orch.statuses"
"$SELF" --foreground "$(printf 'word %.0s' 1 2 3 4 5 6 7 8 9 10)" >/dev/null
eq "self: chunked into calls of at most 40 keys" 0 "$(grep '^keys orchestrator' "$FIX/hc.calls" | awk 'NF > 42 { c++ } END { print c + 0 }')"
eq "self: Enter is the last call" "keys orchestrator enter" "$(grep '^keys' "$FIX/hc.calls" | tail -1)"
# terminal fallback: no hc terminal named orchestrator -> $HC_TERMINAL_ID
reset; printf 'done\n' > "$FIX/orch.statuses"
HF_ORCH_TERM=t-orch "$SELF" --foreground "z" >/dev/null
has "self: HF_ORCH_TERM picks the terminal" "keys t-orch" "$(cat "$FIX/hc.calls")"
# detached mode returns at once and still types
reset; printf 'done\n' > "$FIX/orch.statuses"
out=$("$SELF" "detached"); has "self: detached prints scheduled" "scheduled" "$out"
i=0; while [ "$i" -lt 50 ] && ! grep -q '^keys orchestrator enter' "$FIX/hc.calls"; do sleep 0.2; i=$((i + 1)); done
has "self: detached helper typed the command" "keys orchestrator enter" "$(cat "$FIX/hc.calls")"
# dry run
reset; printf 'done\n' > "$FIX/orch.statuses"
out=$(HF_DRY_RUN=1 "$SELF" --foreground "dry run"); has "self: dry prints the keys" "DRY: hc keys orchestrator / c o m p a c t space d r y space r u n enter" "$out"
eq "self: dry types nothing" 0 "$(grep -c '^keys' "$FIX/hc.calls")"
"$SELF" 2>/dev/null; eq "self: no instructions exit 1" 1 $?

echo "compact: $pass passed, $fail failed"
[ "$fail" = 0 ]
