# Herdr Flow — live-terminal helpers shared by hf-task and hf-compact-*. Sourced, never executed.
# bash 3.2 compatible, `set -u`-safe. Needs jq, HC_BIN, HF_DRY_RUN (print outward actions instead of running them).
HC_BIN="${HC_BIN:-$HOME/.local/bin/hc}"
# shellcheck source=/dev/null
. "${HF_HOME:-$HOME/.herdr-flow}/lib/turn.sh"

# hft_run ARGS... -> runs ARGS (stdout dropped), or prints "DRY: ARGS" when HF_DRY_RUN=1.
hft_run() {
  if [ "${HF_DRY_RUN:-0}" = 1 ]; then printf 'DRY: %s\n' "$*"; return 0; fi
  "$@" >/dev/null
}

# hft_live_term KEY [SESSION] -> "addr<TAB>state<TAB>bg" of the live Claude terminal on THIS machine running the ticket;
# nothing when there is none. state = the real turn state (see hft_term_info), bg = background tasks (integer).
# Only the hc label `ticket=<KEY>` (the status-label hook sets it from the STATUS whose `session` is the terminal's
# session) or the session id in the terminal's argv identifies it. The name, the bare number and the cwd never match: a
# main checkout hosts unrelated Claudes. Split the result with hft_split (bash 3.2: no arrays needed).
hft_live_term() {
  local key="$1" sid="${2:-}" out a g info
  out=$("$HC_BIN" ls --json 2>/dev/null) || return 0
  for a in $(printf '%s' "$out" | jq -r '.terminals[]? | select(.agent == "claude-code" and (.state // "live") == "live") | .address' 2>/dev/null); do
    case "$a" in */*) continue ;; esac
    g=$("$HC_BIN" get "$a" --json 2>/dev/null) || continue
    if printf '%s' "$g" | jq -e --arg key "$key" --arg sid "$sid" '(.status.app == "claude-code") and (.labels.ticket == $key or ($sid != "" and ((([.argv[]?, .foreground.argv[]?] | map(tostring) | index($sid)) != null))))' >/dev/null 2>&1; then
      info=$(hft_term_info "$a" "$g" "$sid")
      printf '%s\t%s\n' "$a" "$info"
      return 0
    fi
  done
  return 0
}

# hft_split TERM -> sets HFT_ADDR HFT_STATE HFT_BG from a hft_live_term line (empty line: all empty, bg 0).
hft_split() {
  HFT_ADDR=""; HFT_STATE=""; HFT_BG=0
  [ -n "${1:-}" ] || return 0
  HFT_ADDR="${1%%$'\t'*}"; HFT_STATE="${1#*$'\t'}"; HFT_STATE="${HFT_STATE%%$'\t'*}"
  HFT_BG="${1##*$'\t'}"; case "$HFT_BG" in ""|*[!0-9]*) HFT_BG=0 ;; esac
}

# hft_term_info ADDR GET_JSON [SESSION] -> "state<TAB>bg". The state to act on:
#  - the session's turn file (lib/turn.sh) wins over Herdr's `working`: busy -> working, idle -> idle (Herdr's
#    blocked/needs-you stays while the turn is busy: a permission question; a finished turn has no question);
#  - no turn file (session predates the hook) -> Herdr's state, with the old rule: `working` with a "N shell(s) still
#    running" message and no "esc to interrupt" on screen is idle.
#  A dialog on screen (the /tasks list, a permission or trust question) is `dialog` whenever the state is not busy: typing
#  into it could press its keys (x stops a shell). bg = background tasks parsed from the footer and the status message.
hft_term_info() {
  local a="$1" g="$2" sid="${3:-}" st msg scr turn
  st=$(printf '%s' "$g" | jq -r '.status.state // ""'); msg=$(printf '%s' "$g" | jq -r '.status.msg // ""')
  scr=$("$HC_BIN" read "$a" 2>/dev/null | tail -8)
  turn=$(hf_turn_state "$sid" "$scr"); turn="${turn%%$'\t'*}"
  case "$turn" in
    busy) case "$st" in blocked|needs-you|needs_you) ;; *) st=working ;; esac ;;
    idle) st=idle ;;
    *) if [ "$st" = working ] && printf '%s' "$msg" | grep -qiE '(shell|agent|task)s? (still )?running' \
          && ! printf '%s' "$scr" | grep -q 'esc to interrupt'; then st=idle; fi ;;
  esac
  if ! hft_busy "$st" && printf '%s' "$scr" | grep -qE 'Esc to close|Enter to confirm|Esc to cancel|to navigate'; then st=dialog; fi
  printf '%s\t%s\n' "$st" "$(hf_bg_count "$scr" "$msg")"
}

# hft_real_state ADDR GET_JSON [SESSION] -> the state alone (kept for old callers).
hft_real_state() { local i; i=$(hft_term_info "$@"); printf '%s' "${i%%$'\t'*}"; }

# hft_busy STATUS -> 0 when a message must not be typed now (working, or blocked on a dialog).
hft_busy() { case "${1:-}" in working|blocked|needs-you|needs_you|dialog) return 0 ;; *) return 1 ;; esac; }

# hft_close ADDR -> closes a Claude session the way the user would: ctrl+c twice, then waits for the
# "Resume this session" line and for the terminal to finish (HF_CLOSE_TIMEOUT s, default 30; polls every HF_POLL s, default 1).
# Returns 0 when closed, 1 when it did not close in time. A finished terminal is removed (`hc rm`).
hft_close() {
  local a="$1" i=0 max poll seen=0 st
  max="${HF_CLOSE_TIMEOUT:-30}"; poll="${HF_POLL:-1}"
  if [ "${HF_DRY_RUN:-0}" = 1 ]; then printf 'DRY: close %s (ctrl+c ctrl+c)\n' "$a"; return 0; fi
  "$HC_BIN" keys "$a" ctrl+c ctrl+c >/dev/null 2>&1
  while [ "$i" -le "$max" ]; do
    "$HC_BIN" read "$a" 2>/dev/null | grep -q "Resume this session" && seen=1
    st=$("$HC_BIN" get "$a" --json 2>/dev/null | jq -r '.state // "gone"' 2>/dev/null)
    if [ "$seen" = 1 ] && [ "$st" != live ]; then
      [ "$st" = gone ] || "$HC_BIN" rm "$a" >/dev/null 2>&1
      return 0
    fi
    if [ "$st" = gone ]; then return 0; fi
    [ "$i" -ge "$max" ] && break
    sleep "$poll"; i=$((i + 1))
  done
  return 1
}
