# Herdr Flow — STATUS helpers. Sourced, never executed.
# bash 3.2 compatible, and safe under `set -u` (a status line can source it).
HF_HOME="${HF_HOME:-$HOME/.herdr-flow}"
# Launched by a herdr-app mod or launchd, a tool gets a minimal PATH: make the usual bin dirs visible.
case ":$PATH:" in *":$HOME/.local/bin:"*) ;; *) PATH="$HOME/.local/bin:/opt/homebrew/bin:/usr/local/bin:$PATH"; export PATH ;; esac
# shellcheck source=/dev/null
. "${HF_CONFIG:-$HF_HOME/config.sh}"
HC_BIN="${HC_BIN:-$HOME/.local/bin/hc}"

# hf_field FILE KEY -> the KEY value in FILE's frontmatter; "" when missing or null.
# Unquoted values lose a trailing "  # comment"; quoted values are taken as is.
hf_field() {
  awk -v k="${2:-}" '
    NR == 1 { if ($0 != "---") exit; next }
    $0 == "---" { exit }
    index($0, k ":") == 1 {
      v = substr($0, length(k) + 2)
      sub(/^[ \t]+/, "", v)
      if (substr(v, 1, 1) == "\"") {
        v = substr(v, 2); i = index(v, "\""); if (i > 0) v = substr(v, 1, i - 1)
      } else {
        sub(/[ \t]+#.*$/, "", v); sub(/[ \t]+$/, "", v)
      }
      if (v == "null") v = ""
      print v; exit
    }' "${1:-/dev/null}" 2>/dev/null
}

# hf_main_specs DIR -> <main checkout of DIR's repo>/.claude/specs (also from a worktree).
# The main worktree is the first one `git worktree list` prints (works for submodules too).
hf_main_specs() {
  local main
  [ -n "${1:-}" ] || return 1
  main=$(git -C "$1" worktree list --porcelain 2>/dev/null | sed -n '1s/^worktree //p')
  [ -n "$main" ] || return 1
  printf '%s/.claude/specs\n' "$main"
}

# hf_state_dir -> where the session -> STATUS path cache lives.
hf_state_dir() { printf '%s\n' "${HF_STATE_DIR:-$HOME/.claude/state/herdr-flow}"; }

# hf_find_all SESSION_ID [CWD] -> every STATUS path whose frontmatter session is SESSION_ID,
# one per line, deduplicated. Sources: the cached path, HF_SPECS_DIRS, the main checkout of CWD's repo.
hf_find_all() {
  local sid="${1:-}" dirs dir f c
  [ -n "$sid" ] || return 1
  dirs="${HF_SPECS_DIRS:-} $(hf_main_specs "${2:-}")"
  {
    case "$sid" in
      */*) ;;
      *)
        c=$(cat "$(hf_state_dir)/$sid.path" 2>/dev/null)
        if [ -n "$c" ] && [ -f "$c" ] && [ "$(hf_field "$c" session)" = "$sid" ]; then
          printf '%s\n' "$c"
        fi
        ;;
    esac
    for dir in $dirs; do
      for f in $(grep -l -F -- "$sid" "$dir"/*-STATUS.md 2>/dev/null); do
        if [ "$(hf_field "$f" session)" = "$sid" ]; then printf '%s\n' "$f"; fi
      done
    done
  } | awk '!seen[$0]++'
}

# hf_find_status SESSION_ID [CWD] -> prints the one STATUS path of SESSION_ID and returns 0;
# returns 1 when there is none, 2 (printing nothing) when several match.
# A single match is cached so a later `cd` elsewhere does not lose it.
hf_find_status() {
  local sid="${1:-}" all n sd
  [ -n "$sid" ] || return 1
  all=$(hf_find_all "$sid" "${2:-}")
  [ -n "$all" ] || return 1
  n=$(printf '%s\n' "$all" | grep -c .)
  [ "$n" -eq 1 ] || return 2
  case "$sid" in
    */*) ;;
    *) sd=$(hf_state_dir); { mkdir -p "$sd" && printf '%s\n' "$all" > "$sd/$sid.path"; } 2>/dev/null ;;
  esac
  printf '%s\n' "$all"
}

# hf_hc ARGS... -> runs "$HC_BIN" ARGS with a 2 s limit (no `timeout` on macOS); prints its stdout.
hf_hc() {
  local tmp pid wd rc
  tmp=$(mktemp "${TMPDIR:-/tmp}/hf-hc.XXXXXX") || return 1
  "$HC_BIN" "$@" >"$tmp" 2>/dev/null &
  pid=$!
  ( sleep 2; kill "$pid" 2>/dev/null ) >/dev/null 2>&1 &
  wd=$!
  wait "$pid" 2>/dev/null; rc=$?
  kill "$wd" 2>/dev/null
  wait "$wd" 2>/dev/null
  cat "$tmp"
  rm -f "$tmp"
  return $rc
}

# hf_status_home [CWD] -> folder where a new STATUS goes:
# HF_STATUS_HOME, else the main checkout of CWD's repo, else the first of HF_SPECS_DIRS.
hf_status_home() {
  local d
  if [ -n "${HF_STATUS_HOME:-}" ]; then printf '%s\n' "$HF_STATUS_HOME"; return 0; fi
  if d=$(hf_main_specs "${1:-}"); then printf '%s\n' "$d"; return 0; fi
  for d in ${HF_SPECS_DIRS:-}; do printf '%s\n' "$d"; return 0; done
  return 1
}

# hf_tickets TEXT -> ticket keys in TEXT matching HF_TICKET_RE, upper-cased, first seen first.
hf_tickets() {
  [ -n "${HF_TICKET_RE:-}" ] || return 0
  printf '%s\n' "${1:-}" | grep -oiE "$HF_TICKET_RE" | tr '[:lower:]' '[:upper:]' | awk '!seen[$0]++'
}

# hf_status_for_key KEY [CWD] -> path of KEY's existing STATUS: HF_SPECS_DIRS, the main
# checkout of CWD's repo, then the folder a new STATUS would go to.
hf_status_for_key() {
  local k="${1:-}" d
  [ -n "$k" ] || return 1
  for d in ${HF_SPECS_DIRS:-} $(hf_main_specs "${2:-}") $(hf_status_home "${2:-}"); do
    if [ -f "$d/$k-STATUS.md" ]; then printf '%s\n' "$d/$k-STATUS.md"; return 0; fi
  done
  return 1
}

# hf_sync_label FILE -> mirror FILE's phase and ticket onto $HC_TERMINAL_ID.
# No-op outside hc; at most one watchdog-bounded hc call when hc is down; always returns 0.
hf_sync_label() {
  local f="${1:-}" phase ticket got current
  [ -n "${HC_TERMINAL_ID:-}" ] && [ -f "$f" ] || return 0
  phase=$(hf_field "$f" phase)
  ticket=$(hf_field "$f" ticket)
  [ -n "$phase" ] && [ -n "$ticket" ] || return 0
  got=$(hf_hc get "$HC_TERMINAL_ID" --json 2>/dev/null) || return 0
  current=$(printf '%s' "$got" | jq -r '"\(.labels.phase // "")|\(.labels.ticket // "")"' 2>/dev/null)
  [ "$current" = "$phase|$ticket" ] && return 0
  hf_hc label "$HC_TERMINAL_ID" "phase=$phase" "ticket=$ticket" >/dev/null 2>&1
  return 0
}

# hf_strip_quoted TEXT -> TEXT without what the user did not type: <hc …>…</hc>,
# <agent-message …>…</agent-message>, <task-notification>…</task-notification>,
# <system-reminder>…</system-reminder>, <pasted_content …>…</pasted_content …>, and everything from a line containing
# "[Subagent hand-back]" to the end. perl when present (HF_STRIP_MODE=awk forces the fallback).
hf_strip_quoted() {
  if [ "${HF_STRIP_MODE:-}" != awk ] && command -v perl >/dev/null 2>&1; then
    printf '%s' "${1:-}" | perl -0pe '
      s/^[^\n]*\[Subagent hand-back\].*\z//ms;
      s/<hc\b[^>]*>.*?<\/hc>//gs;
      s/<agent-message\b[^>]*>.*?<\/agent-message>//gs;
      s/<task-notification\b[^>]*>.*?<\/task-notification>//gs;
      s/<system-reminder\b[^>]*>.*?<\/system-reminder>//gs;
      s/<pasted_content\b[^>]*>.*?<\/pasted_content\b[^>]*>//gs;'
  else
    printf '%s\n' "${1:-}" | awk '
      function strip(line,   i, o, c, e, t, rest, n) {
        for (n = 1; n <= 5; n++) {
          t = tags[n]
          while (match(line, "<" t "([ \t][^>]*)?>")) {
            o = RSTART; rest = substr(line, RSTART + RLENGTH)
            if (match(rest, "</" t "([ \t][^>]*)?>")) line = substr(line, 1, o - 1) substr(rest, RSTART + RLENGTH)
            else { line = substr(line, 1, o - 1); skip = t; return line }
          }
        }
        return line
      }
      BEGIN { tags[1] = "hc"; tags[2] = "agent-message"; tags[3] = "task-notification"; tags[4] = "system-reminder"; tags[5] = "pasted_content" }
      skip != "" {
        if (!match($0, "</" skip "([ \t][^>]*)?>")) next
        $0 = substr($0, RSTART + RLENGTH); skip = ""
      }
      index($0, "[Subagent hand-back]") { exit }
      { print strip($0) }'
  fi
}

# hf_lang_line -> the language rule appended to every role prompt. HF_LANG (config.sh) is the language the sessions
# talk to the user in (default English); code, commits and PRs always stay in English.
hf_lang_line() {
  local l="${HF_LANG:-English}"
  case "$l" in
    [Ee]nglish|en|EN|"") printf 'Talk to the user in English. Code, commits and PRs are in English too.\n' ;;
    *) printf 'Talk to the user in %s: every chat message, question and summary, and the ANALYSIS/PLAN files. Code, commits and PRs stay in English.\n' "$l" ;;
  esac
}
