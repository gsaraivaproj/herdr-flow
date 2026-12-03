#!/bin/bash
# Herdr Flow: hooks/context-guard.sh lets smart-compact and hf-compact-save through above the threshold and
# still blocks everything else. Uses a throwaway HOME, so the real ~/.claude/state/context is never touched.
# Run: bash tests/ctxguard.sh
set -u
GUARD="${CTX_GUARD:-${HF_HOME:-$(cd "$(dirname "$0")/.." && pwd)}/hooks/context-guard.sh}"
T=$(cd "$(mktemp -d)" && pwd -P)
trap 'rm -rf "$T"' EXIT
pass=0; fail=0
eq() { if [ "$2" = "$3" ]; then pass=$((pass + 1)); else fail=$((fail + 1)); printf 'FAIL %s\n  expected: [%s]\n  actual:   [%s]\n' "$1" "$2" "$3"; fi; }
[ -f "$GUARD" ] || { echo "missing $GUARD"; exit 1; }
mkdir -p "$T/.claude/state/context"
SID=fake-ctxguard-session
verdict() { # PCT TOOL_INPUT_JSON TOOL -> deny|allow
  if [ -n "$1" ]; then echo "$1" > "$T/.claude/state/context/$SID.pct"; else rm -f "$T/.claude/state/context/$SID.pct"; fi
  out=$(jq -n --arg s "$SID" --arg t "$3" --argjson i "$2" '{session_id: $s, tool_name: $t, tool_input: $i}' | HOME="$T" bash "$GUARD")
  [ "$(printf '%s' "$out" | jq -r '.hookSpecificOutput.permissionDecision // empty' 2>/dev/null)" = deny ] && echo deny || echo allow
}
eq "90%: plain Bash denied"                  deny  "$(verdict 90 '{"command":"ls"}' Bash)"
eq "90%: hf-compact-save allowed"            allow "$(verdict 90 '{"command":"hf-compact-save DEMO-1 <<EOF\ndraft\nEOF"}' Bash)"
eq "90%: bare hf-compact-save allowed"       allow "$(verdict 90 '{"command":"hf-compact-save"}' Bash)"
eq "90%: lookalike command denied"           deny  "$(verdict 90 '{"command":"hf-compact-saver x"}' Bash)"
eq "90%: command mentioning it denied"       deny  "$(verdict 90 '{"command":"echo hf-compact-save"}' Bash)"
eq "90%: Read tool denied"                   deny  "$(verdict 90 '{"file_path":"/x"}' Read)"
eq "90%: smart-compact skill still allowed"  allow "$(verdict 90 '{"skill":"smart-compact"}' Skill)"
eq "90%: other skill denied"                 deny  "$(verdict 90 '{"skill":"other"}' Skill)"
eq "50%: plain Bash allowed"                 allow "$(verdict 50 '{"command":"ls"}' Bash)"
eq "no pct file: allowed"                    allow "$(verdict "" '{"command":"ls"}' Bash)"
printf 'ctxguard: %d passed, %d failed\n' "$pass" "$fail"
[ "$fail" -eq 0 ]
