#!/bin/bash
# Tests for the small pieces: hf-water, hf-jira-ro (refusals only, no network), install.sh (in a fake HOME), the
# language line and config.example.sh. Run: bash tests/extras.sh
set -u
SRC="${HF_HOME:-$(cd "$(dirname "$0")/.." && pwd)}"
T=$(cd "$(mktemp -d)" && pwd -P)
trap 'rm -rf "$T"' EXIT
pass=0; fail=0
eq()  { if [ "$2" = "$3" ]; then pass=$((pass + 1)); else fail=$((fail + 1)); printf 'FAIL %s\n  expected: [%s]\n  actual:   [%s]\n' "$1" "$2" "$3"; fi; }
has() { case "$3" in *"$2"*) pass=$((pass + 1)) ;; *) fail=$((fail + 1)); printf 'FAIL %s\n  missing:  [%s]\n  actual:   [%s]\n' "$1" "$2" "$3" ;; esac; }
hasnt() { case "$3" in *"$2"*) fail=$((fail + 1)); printf 'FAIL %s\n  unexpected: [%s]\n' "$1" "$2" ;; *) pass=$((pass + 1)) ;; esac; }

# ---- hf-water ----
WH="$T/water"; mkdir -p "$WH"
W() { HF_HOME="$WH" bash "$SRC/bin/hf-water" "$@"; }
eq "water: empty day" "0 ml today (0 entries)" "$(W today)"
eq "water: add prints the day's total" "300 ml today (1 entries)" "$(W add 300)"
eq "water: adds up" "550 ml today (2 entries)" "$(W add 250)"
printf '2000-01-01 10:00 900\n' >> "$WH/state/water.log"
eq "water: other days do not count" "550 ml today (2 entries)" "$(W today)"
W add lots 2>/dev/null; eq "water: not a number -> exit 1" 1 $?
W 2>/dev/null; eq "water: no command -> exit 1" 1 $?

# ---- hf-jira-ro: refusals (it never reaches the network here) ----
J="$SRC/bin/hf-jira-ro"
python3 "$J" /rest/api/3/myself >/dev/null 2>&1; eq "jira-ro: a path outside issue/search is refused (exit 2)" 2 $?
python3 "$J" '/rest/api/3/issue/DEMO-1/transitions' >/dev/null 2>&1; eq "jira-ro: transitions refused" 2 $?
python3 "$J" '/rest/api/3/issue/DEMO-1?fields=summary;rm' >/dev/null 2>&1; eq "jira-ro: odd characters refused" 2 $?
python3 "$J" >/dev/null 2>&1; eq "jira-ro: no argument refused" 2 $?
o=$(HF_JIRA_CONFIG="$T/none.json" python3 "$J" /rest/api/3/issue/DEMO-1 2>&1); eq "jira-ro: no config -> exit 1" 1 $?
has "jira-ro: says where the config goes" "no config at $T/none.json" "$o"
printf '{"url":"https://example.atlassian.net","email":"e@example.com","token":"SECRET-TOKEN"}' > "$T/jira.json"; chmod 644 "$T/jira.json"
o=$(HF_JIRA_CONFIG="$T/jira.json" python3 "$J" /rest/api/3/issue/DEMO-1 2>&1); eq "jira-ro: config readable by others -> exit 1" 1 $?
has "jira-ro: tells how to fix the mode" "chmod 600" "$o"
hasnt "jira-ro: never prints the token" "SECRET-TOKEN" "$o"
printf '{"url":"http://example.atlassian.net","email":"e@example.com","token":"SECRET-TOKEN"}' > "$T/jira.json"; chmod 600 "$T/jira.json"
o=$(HF_JIRA_CONFIG="$T/jira.json" python3 "$J" /rest/api/3/issue/DEMO-1 2>&1); eq "jira-ro: plain http refused" 1 $?
has "jira-ro: https only" "must be https" "$o"
eq "jira-ro: GET only in the source" "0" "$(grep -c "method='POST'\|method=\"POST\"\|method='PUT'\|method='DELETE'" "$J")"

# ---- language line ----
eq "lang: default English" "Talk to the user in English. Code, commits and PRs are in English too." "$(HF_CONFIG=/dev/null bash -c ". '$SRC/lib/status.sh'; hf_lang_line")"
has "lang: another language" "Talk to the user in Portuguese" "$(HF_CONFIG=/dev/null HF_LANG=Portuguese bash -c ". '$SRC/lib/status.sh'; hf_lang_line")"

# ---- install.sh in a fake HOME ----
FH="$T/home"; mkdir -p "$FH/.claude"
cp -R "$SRC" "$FH/.herdr-flow"
cp "$SRC/config.example.sh" "$FH/.herdr-flow/config.sh"
echo '{"permissions":{"allow":["Bash(ls:*)"]},"statusLine":{"type":"command","command":"mine.sh"}}' > "$FH/.claude/settings.json"
o=$(HOME="$FH" bash "$FH/.herdr-flow/install.sh" 2>&1); eq "install: exit 0" 0 $?
S="$FH/.claude/settings.json"
eq "install: UserPromptSubmit hook" "bash $FH/.herdr-flow/hooks/status-prompt.sh" "$(jq -r '.hooks.UserPromptSubmit[0].hooks[0].command' "$S")"
eq "install: delivery guard on Bash" "bash $FH/.herdr-flow/hooks/delivery-guard.sh" "$(jq -r '.hooks.PreToolUse[] | select(.matcher == "Bash") | .hooks[0].command' "$S")"
eq "install: context guard on every tool" "bash $FH/.herdr-flow/hooks/context-guard.sh" "$(jq -r '.hooks.PreToolUse[] | select(.matcher == "*") | .hooks[0].command' "$S")"
eq "install: existing permission kept, hf-status added" "Bash(ls:*) Bash(hf-status:*) Bash(hf-compact-save:*)" "$(jq -r '.permissions.allow | join(" ")' "$S")"
eq "install: an existing status line is kept" "mine.sh" "$(jq -r .statusLine.command "$S")"
eq "install: skills linked" "analyze-ticket smart-compact" "$(ls "$FH/.claude/skills" | tr '\n' ' ' | sed 's/ $//')"
eq "install: hf on PATH dir" "true" "$([ -L "$FH/.local/bin/hf" ] && echo true || echo false)"
eq "install: a backup of settings.json" "1" "$(ls "$FH/.herdr-flow/backup" | grep -c settings.json)"
before=$(shasum "$S")
HOME="$FH" bash "$FH/.herdr-flow/install.sh" >/dev/null 2>&1
eq "install: idempotent" "$before" "$(shasum "$S")"
rm "$FH/.claude/settings.json"; rm -r "$FH/.claude/skills"
HOME="$FH" bash "$FH/.herdr-flow/install.sh" >/dev/null 2>&1; eq "install: no settings.json yet -> created" 0 $?
eq "install: status line set when there is none" "bash $FH/.herdr-flow/statusline/statusline.sh" "$(jq -r .statusLine.command "$FH/.claude/settings.json")"
rm "$FH/.herdr-flow/config.sh"
o=$(HOME="$FH" bash "$FH/.herdr-flow/install.sh" 2>&1); eq "install: no config.sh -> exit 1" 1 $?
has "install: points to config.example.sh" "config.example.sh" "$o"

# ---- status line records the context ----
o=$(printf '{"session_id":"s1","context_window":{"used_percentage":42.4},"cost":{"total_cost_usd":0.5},"model":{"display_name":"M"},"workspace":{"current_dir":"/tmp"}}' | HOME="$FH" bash "$SRC/statusline/statusline.sh")
eq "statusline: records the percentage" "42.4" "$(cat "$FH/.claude/state/context/s1.pct")"
eq "statusline: records the cost" "0.5" "$(cat "$FH/.claude/state/cost/s1.usd")"
has "statusline: prints the context" "Ctx 42%" "$o"

# ---- config.example.sh ----
eq "config example: sources cleanly" "0" "$(bash -n "$SRC/config.example.sh"; echo $?)"
eq "config example: a ticket regex" "DEMO-[0-9]+" "$(bash -c ". '$SRC/config.example.sh'; printf '%s' \"\$HF_TICKET_RE\"")"

echo "extras: $pass passed, $fail failed"
[ "$fail" = 0 ]
