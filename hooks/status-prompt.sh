#!/bin/bash
# Herdr Flow — UserPromptSubmit: put this session's STATUS in front of it on every
# user message, or ask it to create one when it is on a ticket. Never blocks: on any
# failure it prints nothing and exits 0.
. "${HF_HOME:-$HOME/.herdr-flow}/lib/turn.sh" 2>/dev/null && hf_turn_state_hook=1
. "${HF_HOME:-$HOME/.herdr-flow}/lib/status.sh" 2>/dev/null || exit 0
input=$(cat)
sid=$(jq -r '.session_id // empty' <<<"$input")
# the turn starts: record it (the Stop hook records its end); silent
[ -z "${hf_turn_state_hook:-}" ] || hf_turn_write "$sid" busy
cwd=$(jq -r '.cwd // empty' <<<"$input")
prompt=$(jq -r '.prompt // empty' <<<"$input")
[ -n "$sid" ] || exit 0

emit() {
  jq -n --arg c "$1" '{hookSpecificOutput: {hookEventName: "UserPromptSubmit", additionalContext: $c}}'
  exit 0
}

f=$(hf_find_status "$sid" "$cwd"); rc=$?
if [ "$rc" -eq 2 ]; then
  paths=$(hf_find_all "$sid" "$cwd" | paste -sd, - | sed 's/,/, /g')
  emit "[status] Session $sid is listed in several STATUS files: $paths. Keep it in exactly one (clear session: in the others) before anything else."
fi
if [ "$rc" -eq 0 ]; then
  k=$(hf_field "$f" ticket)
  emit "[status] $k · phase: $(hf_field "$f" phase) · state: $(hf_field "$f" state) · session: $sid. If this request changes the phase or state, record it first, through Bash: hf-status set $k phase=<…> state=<…> next=\"<…>\" (and hf-status log $k \"<…>\" for milestones). Never Write/Edit $f; only this session writes phase."
fi

branch=$(git -C "${cwd:-/}" branch --show-current 2>/dev/null)
# Only what the user typed counts: not <hc> messages, agent reports or system reminders.
typed=$(hf_strip_quoted "$prompt")
keys=$(hf_tickets "$branch $cwd $typed")
[ -n "$keys" ] || exit 0
msg="[status] This session ($sid, machine $HF_MACHINE) has no STATUS file."
for k in $keys; do
  if p=$(hf_status_for_key "$k" "$cwd"); then
    msg="$msg
- $k: $p already exists and belongs to session $(hf_field "$p" session). Do not edit it; only that session writes it, unless the user explicitly says this session takes the ticket over."
  else
    msg="$msg
- $k: if you are working on $k, run this first, through Bash: hf-status create $k --session $sid"
  fi
done
emit "$msg"
