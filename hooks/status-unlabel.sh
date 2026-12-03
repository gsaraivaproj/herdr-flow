#!/bin/bash
# Herdr Flow — SessionEnd: remove this session's turn file, and drop the phase and ticket labels from this hc terminal
# when Claude exits, so a pane back at its shell shows no ticket. Always exits 0, prints nothing.
. "${HF_HOME:-$HOME/.herdr-flow}/lib/turn.sh" 2>/dev/null || exit 0
input=$(cat)
hf_turn_clear "$(jq -r '.session_id // empty' <<<"$input" 2>/dev/null)"
[ -n "${HC_TERMINAL_ID:-}" ] || exit 0
. "${HF_HOME:-$HOME/.herdr-flow}/lib/status.sh" 2>/dev/null || exit 0
hf_hc label "$HC_TERMINAL_ID" phase= ticket= > /dev/null 2>&1
exit 0
