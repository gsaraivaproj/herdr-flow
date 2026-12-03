#!/usr/bin/env bash
# Herdr Flow status line for Claude Code. Hooks do not receive the context usage, the status line does: this one
# records it per session (~/.claude/state/context/<session_id>.pct, read by hf-probe for ctx_70/ctx_85 and by the
# context guard) and the session's cost (~/.claude/state/cost/<session_id>.usd), then prints a short line with
# the ticket and its phase when the session has a STATUS.
# Use it as your statusLine command, or copy the two "record" blocks into your own status line script.
input=$(cat)
sid=$(printf '%s' "$input" | jq -r '.session_id // empty')
pct=$(printf '%s' "$input" | jq -r '.context_window.used_percentage // empty')
cost=$(printf '%s' "$input" | jq -r '.cost.total_cost_usd // empty')
model=$(printf '%s' "$input" | jq -r '.model.display_name // empty')
dir=$(printf '%s' "$input" | jq -r '.workspace.current_dir // .cwd // empty')
# record
if [ -n "$sid" ] && [ -n "$pct" ]; then mkdir -p "$HOME/.claude/state/context"; printf '%s' "$pct" > "$HOME/.claude/state/context/$sid.pct"; fi
if [ -n "$sid" ] && [ -n "$cost" ]; then mkdir -p "$HOME/.claude/state/cost"; printf '%s' "$cost" > "$HOME/.claude/state/cost/$sid.usd"; fi
# the ticket's phase, when this session has a STATUS
phase=""
if [ -n "$sid" ] && . "${HF_HOME:-$HOME/.herdr-flow}/lib/status.sh" 2>/dev/null; then
  f=$(hf_find_status "$sid" "$dir" 2>/dev/null) && phase="$(hf_field "$f" ticket) ▸ $(hf_field "$f" phase)"
fi
# print
line="$model"
[ -n "$pct" ] && line="$line | Ctx $(LC_ALL=C awk -v p="$pct" 'BEGIN { printf "%d", p + 0.5 }')%"
branch=$(git -C "${dir:-.}" branch --show-current 2>/dev/null)
[ -n "$branch" ] && line="$line | $branch"
[ -n "$dir" ] && line="$line | $(basename "$dir")"
[ -n "$phase" ] && line="$line | $phase"
printf '%s\n' "$line"
