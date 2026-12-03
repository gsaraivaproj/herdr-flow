#!/bin/bash
# hf-task tests. Stubbed hc and hf; real hf-status in a sandbox HF_HOME.
# Never starts Claude. Run: bash tests/task.sh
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
export HF_HOME="$H" HF_CONFIG="$T/config.sh" HC_BIN="$T/bin/hc" HF_HF_BIN="$T/bin/hf" FIX HF_POLL=0 HF_CLOSE_TIMEOUT=3
unset HF_DRY_RUN
export HF_TURN_DIR="$T/turn"; mkdir -p "$HF_TURN_DIR"
# hc stub: ls/get from fixtures; send/keys/rm recorded; keys ctrl+c closes the terminal
cat > "$T/bin/hc" <<'EOT'
#!/bin/bash
echo "$*" >> "$FIX/hc.calls"
case "$1" in
  ls) cat "$FIX/ls.json" 2>/dev/null || echo '{"terminals":[]}' ;;
  get) if [ -f "$FIX/closed" ]; then echo '{"state":"finished","status":null}'; else cat "$FIX/get.json" 2>/dev/null || exit 1; fi ;;
  read) if [ -f "$FIX/closed" ]; then echo "Resume this session with: claude --resume x"; elif [ -f "$FIX/screen" ]; then cat "$FIX/screen"; else echo "working..."; fi ;;
  keys) case "$*" in *ctrl+c*) [ -f "$FIX/noclose" ] || : > "$FIX/closed" ;; esac ;;
  send) [ -f "$FIX/send.fail" ] && exit 1 ;;
esac
exit 0
EOT
cat > "$T/bin/hf" <<'EOT'
#!/bin/bash
echo "$*" >> "$FIX/hf.calls"
[ -f "$FIX/hf.fail" ] && exit 1
exit 0
EOT
chmod +x "$T/bin/hc" "$T/bin/hf"
mkterm() { # STATE -> a live claude terminal t9 named demo-1 in that state
  echo '{"terminals":[{"address":"t9","agent":"claude-code","state":"live","status":"'"$1"'"}]}' > "$FIX/ls.json"
  echo '{"name":"demo-1","cwd":"/x","labels":{"ticket":"DEMO-1"},"state":"live","status":{"app":"claude-code","state":"'"$1"'"}}' > "$FIX/get.json"
}
reset() { rm -rf "$FIX"/* "$H/state"; : > "$FIX/hc.calls"; : > "$FIX/hf.calls"; }
log() { sed -n '/^## Log/,$p' "$T/specs/DEMO-1-STATUS.md"; }
K="$H/bin/hf-task"

"$H/bin/hf-status" create DEMO-1 --session sess-1 --name 1 >/dev/null
reset

# --- live and idle: hc send ---
mkterm done
out=$("$K" DEMO-1 "please reproduce the bug"); rc=$?
eq "idle: exit 0" 0 "$rc"
has "idle: says sent" "sent to t9" "$out"
has "idle: hc send with the text" "send t9 please reproduce the bug" "$(cat "$FIX/hc.calls")"
eq "idle: hf r not called" "" "$(cat "$FIX/hf.calls")"
has "idle: Log line" "task sent by the orchestrator: please reproduce the bug" "$(log)"
eq "idle: nothing queued" "no" "$([ -e "$H/state/pending/DEMO-1" ] && echo yes || echo no)"

# --- bare number and --reason ---
reset; mkterm idle
"$K" --reason "ci_failed on #101" 1 "fix the CI" >/dev/null
has "bare number gets the prefix; reason in the Log" "task sent by the orchestrator: ci_failed on #101" "$(log)"

# --- working only because of background shells (a dev server): idle, sent ---
reset; mkterm working
sed -i '' 's/"state":"working"}/"state":"working","msg":"2 shells still running"}/' "$FIX/get.json"
printf '❯ \n  Opus 5.5 | Ctx 21%%\n  ⏵⏵ auto mode on · 2 shells\n' > "$FIX/screen"
out=$("$K" DEMO-1 "record the video")
has "background shells only: sent" "sent to t9" "$out"
# ... but a turn in progress is still working
reset; mkterm working
sed -i '' 's/"state":"working"}/"state":"working","msg":"1 shell still running"}/' "$FIX/get.json"
printf '✻ Thinking… (5s)\n  ⏵⏵ auto mode on · esc to interrupt\n' > "$FIX/screen"
out=$("$K" DEMO-1 "record the video")
has "background shells + a turn in progress: queued" "queued" "$out"
# ... and a dialog on screen (the /tasks list: x would stop a shell) is never typed into
reset; mkterm done
printf '  ❯ ⏺ pnpm exec nx run ui:storybook   running\n  ↑/↓ to navigate · x to stop · Enter to view · Esc to close\n' > "$FIX/screen"
out=$("$K" DEMO-1 "record the video")
has "dialog on screen: queued" "queued" "$out"
case "$(cat "$FIX/hc.calls")" in *"send t9"*) fail=$((fail+1)); echo "FAIL dialog: something was typed";; *) pass=$((pass+1));; esac

# --- turn state from the hooks beats Herdr's `working` (background tasks) ---
reset; mkterm working
printf '❯ \n  Opus 5.5 | Ctx 21%%\n  ⏵⏵ auto mode on · ⧉ 2\n' > "$FIX/screen"
echo "idle $(date +%s)" > "$HF_TURN_DIR/sess-1"
out=$("$K" DEMO-1 "run the tests")
has "turn idle, Herdr working, 2 background tasks: delivered" "sent to t9" "$out"
has "turn idle with bg: hc send typed it" "send t9 run the tests" "$(cat "$FIX/hc.calls")"
eq "turn idle with bg: nothing queued" "no" "$([ -e "$H/state/pending/DEMO-1" ] && echo yes || echo no)"
reset; mkterm working
printf '  ❯ ⏺ pnpm exec nx run ui:storybook   running\n  ↑/↓ to navigate · x to stop · Enter to view · Esc to close\n' > "$FIX/screen"
echo "idle $(date +%s)" > "$HF_TURN_DIR/sess-1"
out=$("$K" DEMO-1 "run the tests")
has "turn idle with bg but a dialog on screen: queued (never typed into a dialog)" "queued" "$out"
case "$(cat "$FIX/hc.calls")" in *"send t9"*) fail=$((fail+1)); echo "FAIL dialog+bg: something was typed";; *) pass=$((pass+1));; esac
reset; mkterm done
printf '✻ Thinking…\n  ⏵⏵ auto mode on · esc to interrupt\n' > "$FIX/screen"
echo "busy $(date +%s)" > "$HF_TURN_DIR/sess-1"
out=$("$K" DEMO-1 "run the tests")
has "turn busy, Herdr says done: queued" "queued (session working)" "$out"
# flush: a turn-idle session with bg takes the first queued message
reset; mkterm working
printf '❯ \n  ⏵⏵ auto mode on · 1 shell\n' > "$FIX/screen"
echo "busy $(date +%s)" > "$HF_TURN_DIR/sess-1"
"$K" DEMO-1 "queued one" >/dev/null
echo "idle $(date +%s)" > "$HF_TURN_DIR/sess-1"
out=$("$K" --flush DEMO-1)
has "flush: turn idle with bg delivers" "sent to t9" "$out"
rm -f "$HF_TURN_DIR/sess-1"

# --- a just-resumed session has no ticket label yet: its argv carries the session id ---
reset
echo '{"terminals":[{"address":"t9","agent":"claude-code","state":"live","status":"done"}]}' > "$FIX/ls.json"
echo '{"name":null,"cwd":"/x","labels":{},"argv":["zsh","-ic","claude","--resume","sess-1"],"state":"live","status":{"app":"claude-code","state":"done"}}' > "$FIX/get.json"
out=$("$K" DEMO-1 "hello")
has "unlabelled but argv has the session id: sent" "sent to t9" "$out"
reset
echo '{"terminals":[{"address":"t9","agent":"claude-code","state":"live","status":"done"}]}' > "$FIX/ls.json"
echo '{"name":null,"cwd":"/x","labels":{},"argv":["zsh","-ic","claude","--resume","other"],"state":"live","status":{"app":"claude-code","state":"done"}}' > "$FIX/get.json"
out=$("$K" DEMO-1 "hello")
case "$out" in *"sent to t9"*) fail=$((fail+1)); echo "FAIL another session's terminal was used";; *) pass=$((pass+1));; esac

# --- live and working: queued ---
reset; mkterm working
out=$("$K" DEMO-1 "first queued")
has "working: queued" "queued (session working)" "$out"
"$K" DEMO-1 'second "quoted" line
with newline' >/dev/null
eq "working: nothing typed" "" "$(grep -c '^send' "$FIX/hc.calls" | sed 's/^0$//')"
eq "working: two queued" 2 "$(grep -c . "$H/state/pending/DEMO-1")"
eq "working: queue keeps text intact" 'second "quoted" line
with newline' "$(sed -n 2p "$H/state/pending/DEMO-1" | jq -r .)"
has "working: Log line" "task queued by the orchestrator" "$(log)"
# blocked on a dialog counts as busy too
mkterm blocked; "$K" DEMO-1 "third" >/dev/null
eq "blocked: queued (3)" 3 "$(grep -c . "$H/state/pending/DEMO-1")"

# --- flush ---
out=$("$K" --flush DEMO-1); has "flush while blocked: still busy" "still busy (3 pending)" "$out"
mkterm done
out=$("$K" --flush DEMO-1); has "flush when idle: sent" "sent to t9" "$out"
has "flush sends the first message" "send t9 first queued" "$(cat "$FIX/hc.calls")"
eq "flush keeps the rest" 2 "$(grep -c . "$H/state/pending/DEMO-1")"
"$K" --flush DEMO-1 >/dev/null; "$K" --flush DEMO-1 >/dev/null
eq "flush drains the queue and removes the file" "no" "$([ -e "$H/state/pending/DEMO-1" ] && echo yes || echo no)"
out=$("$K" --flush DEMO-1); has "flush with nothing pending" "nothing pending" "$out"
# flush with no live terminal resumes with the first message
reset; mkdir -p "$H/state/pending"; jq -n --arg m "queued while open" '$m' > "$H/state/pending/DEMO-1"
"$K" --flush DEMO-1 >/dev/null
has "flush, closed session: hf r with the message" "r DEMO-1 --bg --task queued while open" "$(cat "$FIX/hf.calls")"

# --- closed: hf r --bg --task ---
reset
out=$("$K" --reason "reproduce, as asked" DEMO-1 "reproduce hypothesis 2"); rc=$?
eq "closed: exit 0" 0 "$rc"
has "closed: says resumed" "resumed in background" "$out"
eq "closed: hf r --bg --task" "r DEMO-1 --bg --task reproduce hypothesis 2" "$(cat "$FIX/hf.calls")"
eq "closed: hc send never used" 0 "$(grep -c '^send' "$FIX/hc.calls")"
has "closed: Log line with the reason" "resumed by the orchestrator: reproduce, as asked" "$(log)"
# a terminal for another ticket does not count as live
echo '{"terminals":[{"address":"t3","agent":"claude-code","state":"live"}]}' > "$FIX/ls.json"
echo '{"name":"demo-2","cwd":"/other","labels":{},"state":"live","status":{"app":"claude-code","state":"done"}}' > "$FIX/get.json"
: > "$FIX/hf.calls"; "$K" DEMO-1 "go" >/dev/null
eq "other ticket's terminal ignored: resumed" "r DEMO-1 --bg --task go" "$(cat "$FIX/hf.calls")"
# an unlabelled Claude named like the ticket (or sitting in its cwd) is NOT its terminal: only the ticket= label counts
echo '{"terminals":[{"address":"t3","agent":"claude-code","state":"live"}]}' > "$FIX/ls.json"
echo '{"name":"demo-1","cwd":"/x","labels":{},"state":"live","status":{"app":"claude-code","state":"done"}}' > "$FIX/get.json"
: > "$FIX/hf.calls"; : > "$FIX/hc.calls"; "$K" DEMO-1 "go2" >/dev/null
eq "unlabelled terminal named demo-1: not matched, resumed" "r DEMO-1 --bg --task go2" "$(cat "$FIX/hf.calls")"
eq "unlabelled terminal: nothing typed into it" 0 "$(grep -c '^send' "$FIX/hc.calls")"
echo '{"name":"zzz","cwd":"/y","labels":{"ticket":"DEMO-1"},"state":"live","status":{"app":"claude-code","state":"done"}}' > "$FIX/get.json"
: > "$FIX/hf.calls"; : > "$FIX/hc.calls"; "$K" DEMO-1 "go3" >/dev/null
eq "labelled terminal (any name, any cwd): matched, message typed" "1" "$(grep -c '^send t3' "$FIX/hc.calls")"
eq "labelled terminal: no resume" "" "$(cat "$FIX/hf.calls")"
echo '{"name":"demo-2","cwd":"/other","labels":{},"state":"live","status":{"app":"claude-code","state":"done"}}' > "$FIX/get.json"
# hf r failing
touch "$FIX/hf.fail"; "$K" DEMO-1 "go" >/dev/null 2>&1; eq "hf r failure: exit 2" 2 $?

# --- slash commands never go through hc send ---
reset; mkterm done
out=$("$K" DEMO-1 "/resolving-review-comments 101"); rc=$?
eq "slash on an idle live session: exit 0" 0 "$rc"
has "slash: the session is closed first (ctrl+c ctrl+c)" "keys t9 ctrl+c ctrl+c" "$(cat "$FIX/hc.calls")"
eq "slash: resumed with the command as the task" "r DEMO-1 --bg --task /resolving-review-comments 101" "$(cat "$FIX/hf.calls")"
eq "slash: hc send never used" 0 "$(grep -c '^send' "$FIX/hc.calls")"
has "slash: finished terminal removed" "rm t9" "$(cat "$FIX/hc.calls")"
reset; mkterm working; "$K" DEMO-1 "/compact x" >/dev/null
eq "slash on a working session: queued, not closed" 0 "$(grep -c 'ctrl+c' "$FIX/hc.calls")"
reset; mkterm done; touch "$FIX/noclose"; "$K" DEMO-1 "/compact x" >/dev/null 2>&1; eq "slash: a session that will not close: exit 2" 2 $?
eq "slash: no resume when closing failed" "" "$(cat "$FIX/hf.calls")"
reset; "$K" DEMO-1 "/compact y" >/dev/null
eq "slash on a closed session: plain resume" "r DEMO-1 --bg --task /compact y" "$(cat "$FIX/hf.calls")"

# --- dry run ---
reset; mkterm done
out=$(HF_DRY_RUN=1 "$K" DEMO-1 "dry message")
has "dry: prints the hc send" "DRY: $T/bin/hc send t9 dry message" "$out"
eq "dry: hc send not run" 0 "$(grep -c '^send' "$FIX/hc.calls")"
reset; out=$(HF_DRY_RUN=1 "$K" DEMO-1 "dry resume")
has "dry: prints the hf r" "DRY: $T/bin/hf r DEMO-1 --bg --task dry resume" "$out"
eq "dry: hf not run" "" "$(cat "$FIX/hf.calls")"
n=$(grep -c . "$T/specs/DEMO-1-STATUS.md"); HF_DRY_RUN=1 "$K" DEMO-1 "x" >/dev/null
eq "dry: STATUS untouched" "$n" "$(grep -c . "$T/specs/DEMO-1-STATUS.md")"

# --- errors ---
"$K" DEMO-77 "x" 2>/dev/null; eq "unknown ticket: exit 1" 1 $?
"$K" OTHER-1 "x" 2>/dev/null; eq "not a ticket key here: exit 1" 1 $?
"$K" DEMO-1 2>/dev/null; eq "missing message: exit 1" 1 $?
"$K" 2>/dev/null; eq "no args: exit 1" 1 $?
"$K" --bogus DEMO-1 x 2>/dev/null; eq "unknown option: exit 1" 1 $?

echo "task: $pass passed, $fail failed"
[ "$fail" = 0 ]
