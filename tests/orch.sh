#!/bin/bash
# hf-orch (`hf o`) tests. Stubbed herdr-app: `ls` reads a fixture and `do` calls are recorded.
# Never opens a real tab or starts Claude. Run: bash tests/orch.sh
set -u
SRC="${HF_HOME:-$HOME/.herdr-flow}"
T=$(cd "$(mktemp -d)" && pwd -P)
trap 'rm -rf "$T"' EXIT
pass=0; fail=0
eq()  { if [ "$2" = "$3" ]; then pass=$((pass + 1)); else fail=$((fail + 1)); printf 'FAIL %s\n  expected: [%s]\n  actual:   [%s]\n' "$1" "$2" "$3"; fi; }
has() { case "$3" in *"$2"*) pass=$((pass + 1)) ;; *) fail=$((fail + 1)); printf 'FAIL %s\n  missing:  [%s]\n  actual:   [%s]\n' "$1" "$2" "$3" ;; esac; }
hasnt() { case "$3" in *"$2"*) fail=$((fail + 1)); printf 'FAIL %s\n  unexpected: [%s]\n' "$1" "$2" ;; *) pass=$((pass + 1)) ;; esac; }

H="$T/home"; FIX="$T/fix"; mkdir -p "$H/state" "$H/roles" "$FIX" "$T/bin"
cp -R "$SRC/lib" "$SRC/bin" "$H/"
cat > "$T/config.sh" <<CFG
HF_MACHINE=local
HF_TICKET_RE='DEMO-[0-9]+'
CFG
echo "ROLE-ORCH-TEXT" > "$H/roles/orchestrator.md"
export HF_HOME="$H" HF_CONFIG="$T/config.sh" HF_HERDR_BIN="$T/bin/herdr-app" HF_CLAUDE_BIN=claude-stub FIX HF_POLL=0 \
  HF_CORE_CONFIG="$T/core/config.toml"
unset HF_DRY_RUN HF_CLAUDE_CMD
cat > "$T/bin/herdr-app" <<'EOT'
#!/bin/bash
echo "$*" >> "$FIX/herdr.calls"
case "$1" in
  ls) cat "$FIX/ls.json" ;;
  do)
    case "$2" in
      tab.new) [ -f "$FIX/ls-after.json" ] && cp "$FIX/ls-after.json" "$FIX/ls.json" ;;
      tab.close|tab.select|terminal.pin) ;;
    esac
    echo '{"ok":true}' ;;
esac
exit 0
EOT
chmod +x "$T/bin/herdr-app"
NOTAB='{"spaces":[{"id":"sp1","name":"S","tabs":[{"id":"tb1","name":"other","terminals":[{"terminal":"t1","app":"claude-code"}]}]}]}'
LIVE='{"spaces":[{"id":"sp1","name":"S","tabs":[{"id":"tb1","name":"other","terminals":[{"terminal":"t1","app":"claude-code"}]},{"id":"tb2","name":"Orchestrator","terminals":[{"terminal":"t77","app":"claude-code","status":"working"}]}]}]}'
DEAD='{"spaces":[{"id":"sp1","name":"S","tabs":[{"id":"tb2","name":"Orchestrator","terminals":[{"terminal":"t77","app":"zsh"}]}]}]}'
reset() { rm -rf "$FIX"/* "$H/state"/* "$T/core"; : > "$FIX/herdr.calls"; }
O="$H/bin/hf-orch"

# --- first run: creates the tab, saves the id, pins ---
reset; echo "$NOTAB" > "$FIX/ls.json"; echo "$LIVE" > "$FIX/ls-after.json"
out=$("$O" 2>"$T/err"); rc=$?
eq "first run: exit 0" 0 "$rc"
calls=$(cat "$FIX/herdr.calls")
newcall=$(grep '^do tab.new' "$FIX/herdr.calls")
has "first run: tab.new named Orchestrator in the Herdr Flow folder" "do tab.new --name Orchestrator --folder $H --argv" "$calls"
argv=${newcall#*--argv }
eq "first run: argv[0] is the launcher" "claude-stub" "$(jq -r '.[0]' <<<"$argv")"
eq "first run: session name" "orchestrator" "$(jq -r '.[2]' <<<"$argv")"
eq "first run: --name flag" "--name" "$(jq -r '.[1]' <<<"$argv")"
has "first run: tool permissions for its own tools" "Bash(hf-task:*)" "$(jq -r '.[5] + " " + .[6]' <<<"$argv")"
eq "first run: -- ends the option list before the message" "--" "$(jq -r '.[-2]' <<<"$argv")"
eq "first run: --session-id flag" "--session-id" "$(jq -r '.[3]' <<<"$argv")"
sid=$(jq -r '.[4]' <<<"$argv")
eq "first run: the session id is a uuid" 1 "$(printf '%s' "$sid" | grep -cE '^[0-9a-f]{8}(-[0-9a-f]{4}){3}-[0-9a-f]{12}$')"
eq "first run: the id is saved" "$sid" "$(tr -d '[:space:]' < "$H/state/orchestrator.id")"
has "first run: the role text is the first message" "ROLE-ORCH-TEXT" "$(jq -r '.[-1]' <<<"$argv")"
has "first run: the message tells it to start hf-watch as a child" "hc run --bg --name hf-watch -- $H/bin/hf-watch" "$(jq -r '.[-1]' <<<"$argv")"
has "first run: pinned the new terminal" "do terminal.pin --terminal t77 --pinned true" "$calls"
has "first run: says started" "orchestrator: started session $sid" "$out"
hasnt "first run: nothing closed" "tab.close" "$calls"
eq "first run: core config created with the hourly check-in" "wait_timeout = 3600" "$(cat "$T/core/config.toml")"

# --- second run, terminal alive: focus and pin only ---
echo "$LIVE" > "$FIX/ls.json"; rm -f "$FIX/ls-after.json"; : > "$FIX/herdr.calls"
out=$("$O" 2>/dev/null); calls=$(cat "$FIX/herdr.calls")
has "live: tab selected" "do tab.select --id tb2" "$calls"
has "live: pinned again" "do terminal.pin --terminal t77 --pinned true" "$calls"
hasnt "live: no new tab" "tab.new" "$calls"
hasnt "live: nothing closed" "tab.close" "$calls"
has "live: says so" "already running" "$out"
eq "live: saved id unchanged" "$sid" "$(tr -d '[:space:]' < "$H/state/orchestrator.id")"
eq "live: core config not duplicated" 1 "$(grep -c wait_timeout "$T/core/config.toml")"
# a tab with a similar name in lowercase still counts
echo "${LIVE/Orchestrator/orchestrator}" > "$FIX/ls.json"; : > "$FIX/herdr.calls"; "$O" >/dev/null 2>&1
hasnt "live: tab name match ignores case" "tab.new" "$(cat "$FIX/herdr.calls")"

# --- dead terminal: closes the dead tab, resumes the saved id ---
echo "$DEAD" > "$FIX/ls.json"; echo "$LIVE" > "$FIX/ls-after.json"; : > "$FIX/herdr.calls"
out=$("$O" 2>/dev/null); calls=$(cat "$FIX/herdr.calls")
has "dead: the dead tab is closed (confirmed)" "do tab.close --id tb2 --confirmed true" "$calls"
newcall=$(grep '^do tab.new' "$FIX/herdr.calls"); argv=${newcall#*--argv }
eq "dead: resumes the saved id" "--resume $sid" "$(jq -r '.[3] + " " + .[4]' <<<"$argv")"
has "dead: the first message says it was restarted" "You were restarted" "$(jq -r '.[-1]' <<<"$argv")"
hasnt "dead: the role text is not repeated" "ROLE-ORCH-TEXT" "$(jq -r '.[-1]' <<<"$argv")"
has "dead: pinned" "do terminal.pin --terminal t77 --pinned true" "$calls"
has "dead: says resumed" "orchestrator: resumed session $sid" "$out"
eq "dead: saved id unchanged" "$sid" "$(tr -d '[:space:]' < "$H/state/orchestrator.id")"
close_n=$(grep -n 'tab.close' "$FIX/herdr.calls" | head -1 | cut -d: -f1); new_n=$(grep -n 'tab.new' "$FIX/herdr.calls" | head -1 | cut -d: -f1)
eq "dead: close happens before the new tab" yes "$([ "$close_n" -lt "$new_n" ] && echo yes)"

# --- missing role file: placeholder, still starts ---
reset; rm -f "$H/roles/orchestrator.md"; echo "$NOTAB" > "$FIX/ls.json"; echo "$LIVE" > "$FIX/ls-after.json"
"$O" >/dev/null 2>"$T/err"; rc=$?
eq "no role file: exit 0" 0 "$rc"
has "no role file: warns" "orchestrator.md is missing" "$(cat "$T/err")"
newcall=$(grep '^do tab.new' "$FIX/herdr.calls"); argv=${newcall#*--argv }
has "no role file: placeholder message" "is missing: tell the user and stop" "$(jq -r '.[-1]' <<<"$argv")"
echo "ROLE-ORCH-TEXT" > "$H/roles/orchestrator.md"

# --- the terminal never registers: starts, warns, no pin ---
reset; echo "$NOTAB" > "$FIX/ls.json"
out=$("$O" 2>"$T/err"); rc=$?
eq "no terminal in ls: still exit 0" 0 "$rc"
has "no terminal in ls: warns about the pin" "not pinned" "$(cat "$T/err")"
hasnt "no terminal in ls: no pin call" "terminal.pin" "$(cat "$FIX/herdr.calls")"

# --- core config merging ---
cfgtest() { # NAME INITIAL EXPECTED
  reset; mkdir -p "$T/core"; [ -n "$2" ] && printf '%s\n' "$2" > "$T/core/config.toml"
  echo "$LIVE" > "$FIX/ls.json"; "$O" >/dev/null 2>&1
  eq "$1" "$3" "$(cat "$T/core/config.toml")"
}
cfgtest "config: other settings kept, key added" 'notes = false' 'notes = false
wait_timeout = 3600'
cfgtest "config: a different value is replaced" 'wait_timeout = 180
notes = false' 'wait_timeout = 3600
notes = false'
cfgtest "config: the right value is left alone" 'wait_timeout = 3600
x = 1' 'wait_timeout = 3600
x = 1'
cfgtest "config: key goes before the first table" '[net]
port = 1' 'wait_timeout = 3600

[net]
port = 1'
cfgtest "config: absent file is created" '' 'wait_timeout = 3600'
eq "config: absent file, no tmp left behind" 0 "$(ls "$T/core" | grep -c tmp)"

# --- dry run: nothing written, no `do` call ---
reset; echo "$NOTAB" > "$FIX/ls.json"
out=$(HF_DRY_RUN=1 "$O" 2>/dev/null)
has "dry: prints tab.new" "DRY: $T/bin/herdr-app do tab.new --name Orchestrator" "$out"
eq "dry: herdr-app only asked to list" "ls" "$(sort -u "$FIX/herdr.calls" | tr '\n' ' ' | sed 's/ $//')"
eq "dry: no id file" "no" "$([ -e "$H/state/orchestrator.id" ] && echo yes || echo no)"
eq "dry: no core config" "no" "$([ -e "$T/core/config.toml" ] && echo yes || echo no)"

# --- `hf o` dispatches to hf-orch ---
reset; echo "$LIVE" > "$FIX/ls.json"
out=$("$H/bin/hf" o 2>/dev/null); has "hf o runs hf-orch" "already running" "$out"
out=$("$H/bin/hf" -o 2>/dev/null); has "hf -o too" "already running" "$out"

echo "orch: $pass passed, $fail failed"
[ "$fail" = 0 ]
