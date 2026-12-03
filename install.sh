#!/bin/bash
# Register Herdr Flow's hooks in ~/.claude/settings.json. Idempotent:
# an entry whose command is already registered is left alone. Registers the STATUS hooks, the context guard
# (PreToolUse *), the delivery guard
# (PreToolUse Bash), SessionEnd unlabel, the Bash(hf-status:*) permission and the hf-* links in ~/.local/bin.
# Herdr Flow lives in ~/.herdr-flow (the hooks find it there). Settings and skills are optional overrides:
#   HF_SETTINGS=<path to settings.json>   (default ~/.claude/settings.json)
# Also links skills/* into ~/.claude/skills (never over an existing skill) and sets statusline/statusline.sh as the
# status line when there is none (with one, add its two "record" blocks to yours).
# Undo: copy back the newest ~/.herdr-flow/backup/settings.json.<stamp>.
set -eu
S="${HF_SETTINGS:-$HOME/.claude/settings.json}"
H="$HOME/.herdr-flow"
[ -f "$H/config.sh" ] || { echo "missing $H/config.sh (copy config.example.sh and edit it)" >&2; exit 1; }
command -v jq >/dev/null || { echo "jq is required" >&2; exit 1; }
mkdir -p "$H/backup" "$(dirname "$S")"
[ -f "$S" ] || echo '{}' > "$S"
cp "$S" "$H/backup/settings.json.$(date +%Y%m%d-%H%M%S)"
guard="bash $H/hooks/context-guard.sh"
mkdir -p "$HOME/.local/bin"
chmod +x "$H"/bin/* 2>/dev/null || true
ln -sf "$H/bin/hf-status" "$HOME/.local/bin/hf-status"
ln -sf "$H/bin/hf" "$HOME/.local/bin/hf"
for b in "$H"/bin/hf-*; do [ -f "$b" ] && ln -sf "$b" "$HOME/.local/bin/$(basename "$b")"; done
SK="${HF_SKILLS_DIR:-$HOME/.claude/skills}"
mkdir -p "$SK"
for d in "$H"/skills/*/; do
  n=$(basename "$d")
  if [ -e "$SK/$n" ]; then echo "skill $n: $SK/$n exists, left alone"; else ln -s "$H/skills/$n" "$SK/$n"; echo "skill $n: linked"; fi
done
tmp=$(mktemp)
jq --arg sl "bash $H/statusline/statusline.sh" --arg p "bash $H/hooks/status-prompt.sh" --arg l "bash $H/hooks/status-label.sh" --arg g "$guard" --arg u "bash $H/hooks/status-unlabel.sh" --arg d "bash $H/hooks/delivery-guard.sh" --argjson perms '["Bash(hf-status:*)","Bash(hf-compact-save:*)"]' '
  def add(ev; m; cmd; t):
    if cmd == "" then .
    elif any((.hooks[ev] // [])[]; any(.hooks[]?; .command == cmd)) then .
    else .hooks[ev] = ((.hooks[ev] // []) +
      [({hooks: [{type: "command", command: cmd, timeout: t}]} + (if m then {matcher: m} else {} end))])
    end;
  add("UserPromptSubmit"; null; $p; 5)
  | add("Stop"; null; $l; 5)
  | add("PostToolUse"; "Write|Edit"; $l; 5)
  | add("PreToolUse"; "*"; $g; 5)
  | add("PreToolUse"; "Bash"; $d; 5)
  | add("SessionEnd"; null; $u; 5)
  | (if .statusLine then . else .statusLine = {type: "command", command: $sl} end)
  | reduce $perms[] as $perm (.; .permissions.allow = ((.permissions.allow // []) | if any(.[]; . == $perm) then . else . + [$perm] end))
' "$S" > "$tmp"
jq -e . "$tmp" > /dev/null
mv "$tmp" "$S"
jq -r '.hooks | to_entries[] | "\(.key): \([.value[].hooks[].command] | join(" , "))"' "$S"
jq -r '"permissions.allow has hf-status: \(any(.permissions.allow[]?; . == "Bash(hf-status:*)"))"' "$S"
command -v hf-status > /dev/null && echo "hf-status on PATH: $(command -v hf-status)"
command -v hf > /dev/null && echo "hf on PATH: $(command -v hf)"
