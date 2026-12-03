#!/bin/bash
# Herdr Flow delivery-guard tests. Run: bash tests/guard.sh
set -u
HF_HOME="${HF_HOME:-$HOME/.herdr-flow}"
T=$(cd "$(mktemp -d)" && pwd -P)
trap 'rm -rf "$T"' EXIT
pass=0; fail=0
eq() { if [ "$2" = "$3" ]; then pass=$((pass + 1)); else fail=$((fail + 1)); printf 'FAIL %s\n  expected: [%s]\n  actual:   [%s]\n' "$1" "$2" "$3"; fi; }

mkdir -p "$T/specs"
cat > "$T/config.sh" <<EOT
HF_MACHINE=test
HF_TICKET_RE='DEMO-[0-9]+'
HF_SPECS_DIRS="$T/specs"
HF_STATUS_HOME="$T/specs"
EOT
export HF_HOME HF_CONFIG="$T/config.sh" HF_STATE_DIR="$T/state"
SID=aaaaaaaa-0000-0000-0000-000000000001
SID2=aaaaaaaa-0000-0000-0000-000000000002
NOS=aaaaaaaa-0000-0000-0000-000000000003
mk() { printf -- '---\nticket: %s\nphase: implementation\nsession: %s\ndelivery: %s\n---\n' "$1" "$2" "$3" > "$T/specs/$1-STATUS.md"; }
mk DEMO-1 "$SID" pending
mk DEMO-2 "$SID2" approved

# run SESSION COMMAND -> the hook's stdout (empty when it passes)
run() {
  jq -n --arg s "$1" --arg c "$2" '{hook_event_name: "PreToolUse", session_id: $s, cwd: "/", tool_name: "Bash", tool_input: {command: $c}}' |
    bash "$HF_HOME/hooks/delivery-guard.sh"
}
denied() { [ "$(run "$1" "$2" | jq -r '.hookSpecificOutput.permissionDecision // empty')" = deny ]; }
check_deny()  { if denied "$SID" "$1"; then pass=$((pass + 1)); else fail=$((fail + 1)); echo "FAIL should deny: $1"; fi; }
check_allow() { if denied "$SID" "$1"; then fail=$((fail + 1)); echo "FAIL should allow: $1"; else pass=$((pass + 1)); fi; }

check_deny  'git push'
check_deny  'git push origin DEMO-1'
check_deny  'git push --force-with-lease'
check_deny  'git -C /some/wt push'
check_deny  'gh pr create --title x --body y'
check_deny  'git commit -m "feat: x"'
check_deny  'git commit -am "fix"'
check_deny  'git commit'
check_deny  'git commit --amend'
check_deny  'git commit --amend --no-edit'
check_deny  'git commit --amend -m "feat: x"'
check_deny  'git add -A && git commit -m "x"'
check_deny  'cd /w; git push'
check_deny  'make test | git push'
check_deny  'true || git push'
check_deny  'FOO=1 git push'
check_deny  'git commit -m "x
y"'
check_allow 'git commit -m "WIP: rebase"'
check_allow "git commit -m 'WIP: rebase'"
check_allow 'git commit -m WIP:rebase'
check_allow 'git commit -am "WIP: x"'
check_allow 'git commit --amend -m "WIP: x"'
check_allow 'git commit --message="WIP: x"'
check_deny  'git commit -m "WIP: x" && git push'
check_allow 'git status'
check_allow 'git diff HEAD'
check_allow 'git log --oneline | head'
check_allow 'gh pr view 12'
check_allow 'git pushd'
check_allow 'hf-status set DEMO-1 delivery=approved'
check_allow 'ls'
# Documented behaviour: only the start of each command segment is looked at, so a mention
# inside echo or a quoted string is not denied; "bash -c 'git push'" is not caught either.
check_allow 'echo "git push"'
check_allow 'echo git commit'

eq "approved: git push allowed"       "" "$(run "$SID2" 'git push')"
eq "approved: commit allowed"         "" "$(run "$SID2" 'git commit -m "x"')"
eq "approved: pr create allowed"      "" "$(run "$SID2" 'gh pr create')"
eq "no STATUS: git push allowed"      "" "$(run "$NOS" 'git push')"
eq "no STATUS: commit allowed"        "" "$(run "$NOS" 'git commit -m x')"
eq "no session id: allowed"           "" "$(run "" 'git push')"
mk DEMO-3 "$NOS" pending; mk DEMO-4 "$NOS" pending
eq "ambiguous session: allowed"       "" "$(run "$NOS" 'git push')"
out=$(run "$SID" 'git push')
eq "deny reason names the way out"    "yes" "$(printf '%s' "$out" | jq -r '.hookSpecificOutput.permissionDecisionReason' | grep -q 'hf-status set DEMO-1 delivery=approved' && echo yes)"
eq "deny reason mentions STOP 3"      "yes" "$(printf '%s' "$out" | jq -r '.hookSpecificOutput.permissionDecisionReason' | grep -q 'STOP 3' && echo yes)"
eq "deny event name"                  "PreToolUse" "$(printf '%s' "$out" | jq -r '.hookSpecificOutput.hookEventName')"
echo 'not json' | bash "$HF_HOME/hooks/delivery-guard.sh"; eq "garbage input: exit 0" "0" "$?"
eq "non-Bash tool: allowed"           "" "$(jq -n --arg s "$SID" '{session_id: $s, cwd: "/", tool_name: "Write", tool_input: {command: "git push"}}' | bash "$HF_HOME/hooks/delivery-guard.sh")"
eq "denied call exits 0"              "0" "$(run "$SID" 'git push' >/dev/null; echo $?)"

printf '%d passed, %d failed\n' "$pass" "$fail"
[ "$fail" -eq 0 ]
