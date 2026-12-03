# Herdr Flow — real turn state of a Claude session, and background-task count. Sourced, never executed.
# bash 3.2 compatible, `set -u`-safe. No dependency on config.sh (the hooks source it alone).
# Claude Code reports `working` to Herdr while background tasks run (watches, Monitor, shells, subagents), so the
# hooks record the turn itself: UserPromptSubmit writes `busy <epoch>`, Stop writes `idle <epoch>`, SessionEnd removes the file.

# hf_turn_dir -> where the per-session turn files live (per machine).
hf_turn_dir() { printf '%s\n' "${HF_TURN_DIR:-$HOME/.claude/state/turn}"; }

# hf_turn_write SESSION busy|idle -> atomic write of "<state> <epoch>"; silent, always returns 0.
hf_turn_write() {
  local sid="${1:-}" st="${2:-}" d tmp
  case "$sid" in ""|*/*|.*) return 0 ;; esac
  case "$st" in busy|idle) ;; *) return 0 ;; esac
  d=$(hf_turn_dir)
  mkdir -p "$d" 2>/dev/null || return 0
  tmp="$d/.$sid.$$"
  { printf '%s %s\n' "$st" "$(date +%s)" > "$tmp" && mv -f "$tmp" "$d/$sid"; } 2>/dev/null || rm -f "$tmp" 2>/dev/null
  return 0
}

# hf_turn_clear SESSION -> removes the turn file; silent, always returns 0.
hf_turn_clear() {
  case "${1:-}" in ""|*/*|.*) return 0 ;; esac
  rm -f "$(hf_turn_dir)/$1" 2>/dev/null
  return 0
}

# hf_turn_state SESSION [SCREEN] -> "busy|idle|unknown<TAB>age_seconds".
# The file's value wins over whatever Herdr says. `unknown` = no (or unreadable) file: the session predates the hook,
# the caller falls back to its old logic. A `busy` older than HF_TURN_STALE (default 10800 = 3 h) whose SCREEN (the
# terminal's last lines, "" when not given) has no "esc to interrupt" is a crashed or interrupted turn: it counts as idle.
hf_turn_state() {
  local sid="${1:-}" scr="${2-}" f st="" ts="" now age
  case "$sid" in ""|*/*|.*) printf 'unknown\t0\n'; return 0 ;; esac
  f="$(hf_turn_dir)/$sid"
  [ -f "$f" ] && { read -r st ts < "$f" || true; } 2>/dev/null
  case "$st" in busy|idle) ;; *) printf 'unknown\t0\n'; return 0 ;; esac
  case "$ts" in ""|*[!0-9]*) printf 'unknown\t0\n'; return 0 ;; esac
  now="${HF_NOW_EPOCH:-$(date +%s)}"; age=$((now - ts)); [ "$age" -ge 0 ] || age=0
  # An Esc interrupt ends a turn without Stop. With the screen at hand, a turn shows "esc to interrupt" the whole time:
  # busy for over HF_TURN_NOSPIN s (default 120) with no such line is over. Without a screen, only HF_TURN_STALE applies.
  if [ "$st" = busy ] && ! printf '%s' "$scr" | grep -q 'esc to interrupt'; then
    if { [ -n "$scr" ] && [ "$age" -gt "${HF_TURN_NOSPIN:-120}" ]; } || [ "$age" -gt "${HF_TURN_STALE:-10800}" ]; then st=idle; fi
  fi
  printf '%s\t%s\n' "$st" "$age"
}

# hf_bg_count SCREEN [MSG] -> integer: background tasks, best effort. Reads the footer (last 3 lines of SCREEN) and Herdr's
# status message MSG. Footer: the sum of "N shell(s)", "N agent(s)", "N background task(s)", "N task(s)" (so
# "· 2 shells · 1 agent" is 3); when none match, "⧉ N". MSG: "N shell(s) still running" and the like. The larger of the two wins
# (they describe the same tasks). 0 when nothing matches.
hf_bg_count() {
  local foot n sum=0 a b
  foot=$(printf '%s\n' "${1-}" | tail -n 3)
  for n in $(printf '%s\n' "$foot" | grep -oiE '[0-9]+ (local |background |bash |remote )?(shell|agent|task|monitor)s?\b' | grep -oE '^[0-9]+'); do sum=$((sum + n)); done
  if [ "$sum" -eq 0 ]; then
    n=$(printf '%s\n' "$foot" | grep -oE '⧉ *[0-9]+' | head -1 | grep -oE '[0-9]+')
    [ -n "$n" ] && sum=$n
  fi
  a=$sum; b=0
  n=$(printf '%s\n' "${2-}" | grep -oiE '[0-9]+ (local |background |bash |remote )?(shell|agent|task|monitor)s?\b' | grep -oE '^[0-9]+' | head -1)
  [ -n "$n" ] && b=$n
  [ "$b" -gt "$a" ] && a=$b
  printf '%s\n' "$a"
}
