#!/bin/bash
# Turn-state tests: the hooks write/remove ~/.claude/state/turn/<session_id> (sandbox HOME), the helper in lib/turn.sh
# (hf_turn_state precedence, stale busy, hf_bg_count on real-looking footers) and hft_term_info / hft_live_term with a stubbed hc.
# The real state/ and ~/.claude are never touched. Run: bash tests/turn.sh
set -u
SRC="${HF_HOME:-$HOME/.herdr-flow}"
T=$(cd "$(mktemp -d)" && pwd -P)
trap 'rm -rf "$T"' EXIT
pass=0; fail=0
eq()  { if [ "$2" = "$3" ]; then pass=$((pass + 1)); else fail=$((fail + 1)); printf 'FAIL %s\n  expected: [%s]\n  actual:   [%s]\n' "$1" "$2" "$3"; fi; }
has() { case "$3" in *"$2"*) pass=$((pass + 1)) ;; *) fail=$((fail + 1)); printf 'FAIL %s\n  missing:  [%s]\n  actual:   [%s]\n' "$1" "$2" "$3" ;; esac; }

H="$T/home"; mkdir -p "$H" "$T/bin" "$T/fix" "$T/specs" "$T/fakehome"
cp -R "$SRC/lib" "$SRC/hooks" "$SRC/bin" "$SRC/status-template.md" "$H/"
cat > "$T/config.sh" <<CFG
HF_MACHINE=local
HF_TICKET_RE='DEMO-[0-9]+'
HF_SPECS_DIRS="$T/specs"
CFG
FIX="$T/fix"; export FIX
export HF_HOME="$H" HF_CONFIG="$T/config.sh" HC_BIN="$T/bin/hc"
unset HF_TURN_DIR HF_NOW_EPOCH HC_TERMINAL_ID
TD="$T/fakehome/.claude/state/turn"

# ---- hooks, in a sandbox HOME (the default turn dir is under it) ----
run_hook() { # HOOK JSON -> stdout; HOME is the sandbox
  printf '%s' "$2" | HOME="$T/fakehome" bash "$H/hooks/$1" 2>"$T/hook.err"
}
out=$(run_hook status-prompt.sh '{"session_id":"s-1","cwd":"/nonexistent","prompt":"hello"}'); rc=$?
eq "prompt hook: exit 0" 0 "$rc"
eq "prompt hook: prints nothing without a ticket" "" "$out"
eq "prompt hook: silent on stderr" "" "$(cat "$T/hook.err")"
eq "prompt hook: writes busy" busy "$(cut -d' ' -f1 "$TD/s-1")"
case "$(cut -d' ' -f2 "$TD/s-1")" in ''|*[!0-9]*) fail=$((fail + 1)); echo "FAIL prompt hook: epoch is not a number" ;; *) pass=$((pass + 1)) ;; esac
eq "prompt hook: no temp file left" "s-1" "$(ls -A "$TD")"
out=$(run_hook status-prompt.sh '{"session_id":"s-2","cwd":"/x","prompt":"work on DEMO-5"}')
has "prompt hook keeps its output (ticket nudge)" "hf-status create DEMO-5" "$out"
eq "prompt hook with a ticket: busy written too" busy "$(cut -d' ' -f1 "$TD/s-2")"
run_hook status-prompt.sh '{"cwd":"/x","prompt":"no session"}' >/dev/null; rc=$?
eq "prompt hook without session_id: exit 0" 0 "$rc"
eq "prompt hook without session_id: nothing new written" "s-1 s-2" "$(ls "$TD" | tr '\n' ' ' | sed 's/ $//')"

run_hook status-label.sh '{"hook_event_name":"Stop","session_id":"s-1","cwd":"/x"}' >/dev/null; rc=$?
eq "stop hook: exit 0 (no hc terminal)" 0 "$rc"
eq "stop hook: writes idle even without HC_TERMINAL_ID" idle "$(cut -d' ' -f1 "$TD/s-1")"
run_hook status-prompt.sh '{"session_id":"s-1","cwd":"/x","prompt":"again"}' >/dev/null
eq "prompt after stop: busy again" busy "$(cut -d' ' -f1 "$TD/s-1")"
run_hook status-label.sh '{"hook_event_name":"PostToolUse","session_id":"s-1","cwd":"/x","tool_input":{"file_path":"/x/DEMO-1-STATUS.md"}}' >/dev/null
eq "PostToolUse never writes: still busy" busy "$(cut -d' ' -f1 "$TD/s-1")"
run_hook status-label.sh '{"hook_event_name":"PostToolUse","session_id":"s-1","cwd":"/x","tool_input":{"file_path":"/x/a.rb"}}' >/dev/null
eq "PostToolUse of another file: still busy" busy "$(cut -d' ' -f1 "$TD/s-1")"
out=$(run_hook status-label.sh '{"hook_event_name":"Stop","session_id":"s-3"}'); eq "stop hook prints nothing" "" "$out"
run_hook status-unlabel.sh '{"session_id":"s-1"}' >/dev/null; rc=$?
eq "session end: exit 0" 0 "$rc"
eq "session end removes the file" "no" "$([ -e "$TD/s-1" ] && echo yes || echo no)"
eq "session end leaves the others" yes "$([ -e "$TD/s-2" ] && echo yes || echo no)"
run_hook status-unlabel.sh '{"session_id":"s-nope"}' >/dev/null; eq "session end of an unknown session: exit 0" 0 $?
run_hook status-label.sh 'not json' >/dev/null; eq "garbage input: exit 0" 0 $?
run_hook status-prompt.sh '../../etc/x' >/dev/null; eq "garbage prompt input: exit 0" 0 $?
run_hook status-label.sh '{"hook_event_name":"Stop","session_id":"../evil"}' >/dev/null
eq "session id with a slash is ignored" "no" "$([ -e "$T/fakehome/.claude/state/evil" ] && echo yes || echo no)"
# HF_TURN_DIR overrides the dir (per machine, local)
printf '%s' '{"hook_event_name":"Stop","session_id":"s-9"}' | HF_TURN_DIR="$T/alt" HOME="$T/fakehome" bash "$H/hooks/status-label.sh"
eq "HF_TURN_DIR is honoured" idle "$(cut -d' ' -f1 "$T/alt/s-9")"

# ---- helper ----
. "$H/lib/turn.sh"
export HF_TURN_DIR="$T/td"; mkdir -p "$HF_TURN_DIR"
st() { hf_turn_state "$@" | cut -f1; }
eq "no file: unknown" unknown "$(st nosuch)"
eq "no session id: unknown" unknown "$(st "")"
echo "busy 1000" > "$HF_TURN_DIR/a"; echo "idle 1000" > "$HF_TURN_DIR/b"; echo "garbage" > "$HF_TURN_DIR/c"; echo "busy xx" > "$HF_TURN_DIR/d"
export HF_NOW_EPOCH=1060
eq "busy file: busy" busy "$(st a)"
eq "busy file: age" 60 "$(hf_turn_state a | cut -f2)"
eq "idle file: idle" idle "$(st b)"
eq "unreadable file: unknown" unknown "$(st c)"
eq "bad epoch: unknown" unknown "$(st d)"
export HF_NOW_EPOCH=$((1000 + 10800))
eq "busy exactly at the limit: still busy" busy "$(st a)"
export HF_NOW_EPOCH=$((1000 + 10801))
eq "stale busy, no screen given: idle" idle "$(st a)"
eq "stale busy, screen without esc to interrupt: idle" idle "$(st a "❯ 
  ⏵⏵ auto mode on · 2 shells")"
eq "stale busy but 'esc to interrupt' on screen: still busy" busy "$(st a "✻ Thinking… 
  ⏵⏵ auto mode on · esc to interrupt")"
eq "idle stays idle when old" idle "$(st b)"
# an Esc interrupt never fires Stop: busy with a screen that has no "esc to interrupt" is over after HF_TURN_NOSPIN
export HF_NOW_EPOCH=1100
eq "interrupted turn: 100 s, no spinner -> still busy (grace)" busy "$(st a "❯ 
  ⏵⏵ auto mode on")"
export HF_NOW_EPOCH=1121
eq "interrupted turn: 121 s, no spinner -> idle" idle "$(st a "❯ 
  ⏵⏵ auto mode on · ⧉ 2")"
eq "long turn still spinning -> busy" busy "$(st a "✻ Working… 
  · esc to interrupt")"
eq "no screen: only the 3 h limit" busy "$(st a)"
HF_TURN_STALE=60 HF_NOW_EPOCH=1100 eq "HF_TURN_STALE is configurable" idle "$(HF_TURN_STALE=60 HF_NOW_EPOCH=1100 bash -c ". '$H/lib/turn.sh'; hf_turn_state a | cut -f1")"

# ---- background-task parsing ----
bg() { hf_bg_count "$@"; }
eq "footer: ⧉ 2" 2 "$(bg '❯ 
  Opus | Ctx 21%
  ⏵⏵ auto mode on · ⧉ 2')"
eq "footer: · 2 shells · esc to interrupt" 2 "$(bg '✻ Working…
  ⏵⏵ auto mode on · 2 shells · esc to interrupt')"
eq "footer: 1 shell" 1 "$(bg '  ⏵⏵ auto mode on · 1 shell')"
eq "footer: shells and agent add up" 3 "$(bg '  ⏵⏵ auto mode on · 2 shells · 1 agent')"
eq "footer: N background tasks" 4 "$(bg '  4 background tasks')"
eq "footer: N local agents" 2 "$(bg '  2 local agents · esc to interrupt')"
eq "footer: N shells still running" 3 "$(bg '  3 shells still running')"
eq "footer: nothing" 0 "$(bg '❯ 
  ⏵⏵ auto mode on')"
eq "empty screen" 0 "$(bg '')"
eq "a mention above the footer does not count" 0 "$(bg 'we stopped 5 shells yesterday
a
b
c
  ⏵⏵ auto mode on')"
eq "msg: 1 shell still running" 1 "$(bg '❯ ' '1 shell still running')"
eq "msg: 2 background tasks" 2 "$(bg '❯ ' '2 background tasks')"
eq "msg larger than footer wins" 3 "$(bg '  · 1 shell' '3 shells still running')"
eq "footer larger than msg wins" 2 "$(bg '  · ⧉ 2' '1 shell still running')"
eq "msg with no number" 0 "$(bg '❯ ' 'Thinking')"

# ---- hft_term_info / hft_live_term with a stub hc ----
. "$H/lib/hfterm.sh"
cat > "$T/bin/hc" <<'EOT'
#!/bin/bash
case "$1" in
  ls) cat "$FIX/ls.json" ;;
  get) cat "$FIX/get.json" ;;
  read) cat "$FIX/screen" 2>/dev/null ;;
esac
EOT
chmod +x "$T/bin/hc"
term() { # RAW_STATE [MSG] -> a live terminal labelled DEMO-1 (session sess-1)
  echo '{"terminals":[{"address":"t9","agent":"claude-code","state":"live"}]}' > "$FIX/ls.json"
  jq -cn --arg s "$1" --arg m "${2:-}" '{name:"x",cwd:"/x",labels:{ticket:"DEMO-1"},argv:["claude","--resume","sess-1"],state:"live",status:{app:"claude-code",state:$s,msg:$m}}' > "$FIX/get.json"
}
export HF_NOW_EPOCH=2000
live() { hft_live_term DEMO-1 sess-1 | tr '\t' '|'; }
rm -f "$HF_TURN_DIR"/*
printf '❯ \n  ⏵⏵ auto mode on · ⧉ 2\n' > "$FIX/screen"
term working
eq "no turn file, Herdr working, no msg: working (old logic)" "t9|working|2" "$(live)"
term working "2 shells still running"
eq "no turn file, working with 'shells still running' and no esc: idle (old logic)" "t9|idle|2" "$(live)"
echo "idle 1990" > "$HF_TURN_DIR/sess-1"; term working
eq "turn idle beats Herdr working (background tasks): idle, bg 2" "t9|idle|2" "$(live)"
echo "busy 1990" > "$HF_TURN_DIR/sess-1"; term done
printf '✻ Thinking…\n  ⏵⏵ auto mode on · esc to interrupt\n' > "$FIX/screen"
eq "turn busy beats Herdr done: working" "t9|working|0" "$(live)"
term blocked
eq "turn busy keeps Herdr blocked (a permission question)" "t9|blocked|0" "$(live)"
echo "idle 1990" > "$HF_TURN_DIR/sess-1"; term blocked
eq "turn idle: a stale blocked is idle" "t9|idle|0" "$(live)"
printf '  ❯ ⏺ pnpm exec nx run ui:storybook   running\n  ↑/↓ to navigate · x to stop · Enter to view · Esc to close\n' > "$FIX/screen"
term working
eq "turn idle with a dialog on screen: dialog" "t9|dialog|0" "$(live)"
export HF_TURN_STALE=60; echo "busy 100" > "$HF_TURN_DIR/sess-1"; printf '❯ \n  ⏵⏵ auto mode on · 1 shell\n' > "$FIX/screen"; term working
eq "stale busy (crashed turn) and no esc to interrupt: idle, bg 1" "t9|idle|1" "$(live)"
printf '✻ x\n  ⏵⏵ auto mode on · 1 shell · esc to interrupt\n' > "$FIX/screen"
eq "stale busy but esc to interrupt on screen: working" "t9|working|1" "$(live)"
unset HF_TURN_STALE
hft_split "$(printf 't9\tidle\t2')"; eq "hft_split" "t9 idle 2" "$HFT_ADDR $HFT_STATE $HFT_BG"
hft_split ""; eq "hft_split of nothing" "  0" "$HFT_ADDR $HFT_STATE $HFT_BG"

echo "turn: $pass passed, $fail failed"
[ "$fail" = 0 ]
