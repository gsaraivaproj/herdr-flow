#!/bin/bash
# Herdr Flow — Stop and PostToolUse(Write|Edit).
# Stop: record that the turn ended (~/.claude/state/turn/<session_id> = "idle <epoch>"; PostToolUse never writes it), then
# mirror this session's STATUS phase and ticket onto its hc terminal labels (only when running under hc).
# It never blocks, never prints and never checks git, CI or PRs. Reads HC_TERMINAL_ID on every run (it changes on resume).
. "${HF_HOME:-$HOME/.herdr-flow}/lib/turn.sh" 2>/dev/null || exit 0
input=$(cat)
sid=$(jq -r '.session_id // empty' <<<"$input")
if [ "$(jq -r '.hook_event_name // empty' <<<"$input")" = "PostToolUse" ]; then
  case "$(jq -r '.tool_input.file_path // empty' <<<"$input")" in
    *-STATUS.md) ;;
    *) exit 0 ;;
  esac
else
  hf_turn_write "$sid" idle
fi
[ -n "${HC_TERMINAL_ID:-}" ] || exit 0
. "${HF_HOME:-$HOME/.herdr-flow}/lib/status.sh" 2>/dev/null || exit 0
cwd=$(jq -r '.cwd // empty' <<<"$input")
f=$(hf_find_status "$sid" "$cwd") || exit 0
hf_sync_label "$f"
exit 0
