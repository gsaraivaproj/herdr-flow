#!/bin/bash
# Herdr Flow — PreToolUse(Bash): block delivery (git push, gh pr create, any
# git commit except a local "WIP:" commit) in a ticket session until its STATUS says
# delivery: approved. Sessions without a STATUS are never affected. Always exits 0; the only
# output is a deny decision.
#
# Scanner limits (deliberate, kept simple): the command is split on && || ; | and newlines, and
# only the START of each segment is examined (after env assignments and `git -C/-c/--opt`).
# So `echo "git push"` is allowed, but so is `bash -c "git push"`; a commit message containing
# `; git push` or a heredoc message spanning lines may be denied. A WIP commit is one whose
# segment has `-m`/`--message` (also bundled as `-am`) with a message starting `WIP:`.
. "${HF_HOME:-$HOME/.herdr-flow}/lib/status.sh" 2>/dev/null || exit 0
input=$(cat)
[ "$(jq -r '.tool_name // empty' <<<"$input" 2>/dev/null)" = "Bash" ] || exit 0
sid=$(jq -r '.session_id // empty' <<<"$input")
cwd=$(jq -r '.cwd // empty' <<<"$input")
cmd=$(jq -r '.tool_input.command // empty' <<<"$input")
[ -n "$sid" ] && [ -n "$cmd" ] || exit 0
f=$(hf_find_status "$sid" "$cwd") || exit 0
[ "$(hf_field "$f" delivery)" = "approved" ] && exit 0
ticket=$(hf_field "$f" ticket)

GITOPTS='([[:space:]]+(-C|-c)[[:space:]]+[^[:space:]]+|[[:space:]]+--[a-z-]+(=[^[:space:]]+)?)*'
ENVS='([A-Za-z_][A-Za-z0-9_]*=[^[:space:]]*[[:space:]]+)*'
blocked=""
segments=$(printf '%s\n' "$cmd" | sed -e 's/&&/\
/g' -e 's/||/\
/g' -e 's/;/\
/g' -e 's/|/\
/g')
while IFS= read -r seg; do
  seg=$(printf '%s' "$seg" | sed -e 's/^[[:space:]]*//')
  [ -n "$seg" ] || continue
  if printf '%s' "$seg" | grep -qE "^${ENVS}git${GITOPTS}[[:space:]]+push([[:space:]]|\$)" ||
     printf '%s' "$seg" | grep -qE "^${ENVS}gh[[:space:]]+pr[[:space:]]+create([[:space:]]|\$)"; then
    blocked="$seg"; break
  fi
  if printf '%s' "$seg" | grep -qE "^${ENVS}git${GITOPTS}[[:space:]]+commit([[:space:]]|\$)"; then
    if printf '%s' "$seg" | grep -qE "(^|[[:space:]])(-[A-Za-z]*m|--message)[[:space:]=]*[\"']?WIP:"; then continue; fi
    blocked="$seg"; break
  fi
done <<<"$segments"
[ -n "$blocked" ] || exit 0
reason="DELIVERY GUARD: $ticket is not approved for delivery, so this is blocked: ${blocked}. Commit, push and PR creation wait for STOP 3: finish verification, set the ticket to blocked with \"ready; waiting for your ok to commit/PR\", and wait for the user's ok. Once the user approves, record it with: hf-status set $ticket delivery=approved. Only a local WIP commit (message starting \"WIP:\") is allowed before that."
jq -n --arg r "$reason" '{hookSpecificOutput: {hookEventName: "PreToolUse", permissionDecision: "deny", permissionDecisionReason: $r}}'
exit 0
