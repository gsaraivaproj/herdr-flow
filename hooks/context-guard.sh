#!/usr/bin/env bash
# Herdr Flow — PreToolUse: when context usage is above the threshold, block tool calls and
# tell the session to stop and suggest /smart-compact.
# The usage % is written per session by the status line (statusline/statusline.sh in Herdr Flow)
# (hooks don't receive context_window; the status line does).
# Snooze for one session: touch ~/.claude/state/context/<session_id>.skip
THRESHOLD=${CONTEXT_GUARD_THRESHOLD:-85}
STATE_DIR="$HOME/.claude/state/context"

input=$(cat)
session=$(printf '%s' "$input" | jq -r '.session_id // empty')
tool=$(printf '%s' "$input" | jq -r '.tool_name // empty')
skill=$(printf '%s' "$input" | jq -r '.tool_input.skill // empty')
bash_cmd=$(printf '%s' "$input" | jq -r '.tool_input.command // empty')

[ -z "$session" ] && exit 0
[ -f "$STATE_DIR/$session.skip" ] && exit 0
# Let the smart-compact skill itself run.
[ "$tool" = "Skill" ] && [ "$skill" = "smart-compact" ] && exit 0
# Let hf-compact-save (Herdr Flow) store the compact draft: it is the step after /smart-compact.
if [ "$tool" = "Bash" ]; then
  case "$bash_cmd" in hf-compact-save|hf-compact-save[[:space:]]*) exit 0 ;; esac
fi

pct_file="$STATE_DIR/$session.pct"
[ -f "$pct_file" ] || exit 0
pct=$(cut -d. -f1 < "$pct_file")
[ -z "$pct" ] && exit 0
[ "$pct" -le "$THRESHOLD" ] && exit 0

reason="CONTEXT GUARD: context usage is ${pct}% (threshold ${THRESHOLD}%). Do NOT run this or any other tool. Stop now, tell the user the context is at ${pct}%, and suggest running /smart-compact to draft a targeted /compact before continuing. (User can snooze for this session with: touch $STATE_DIR/$session.skip)"
jq -n --arg r "$reason" '{hookSpecificOutput: {hookEventName: "PreToolUse", permissionDecision: "deny", permissionDecisionReason: $r}}'
