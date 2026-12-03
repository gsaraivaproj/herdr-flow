#!/bin/bash
# STATUS, hooks and hf-status tests. Builds its own config, specs and hc stub,
# so it is hermetic. Run: bash tests/run.sh
set -u
HF_HOME="${HF_HOME:-$HOME/.herdr-flow}"
T=$(cd "$(mktemp -d)" && pwd -P)   # pwd -P: git reports /private/var, not /var
trap 'rm -rf "$T"' EXIT
pass=0; fail=0

eq() { # NAME EXPECTED ACTUAL
  if [ "$2" = "$3" ]; then pass=$((pass + 1)); else
    fail=$((fail + 1)); printf 'FAIL %s\n  expected: [%s]\n  actual:   [%s]\n' "$1" "$2" "$3"; fi
}
has() { # NAME SUBSTRING ACTUAL
  case "$3" in *"$2"*) pass=$((pass + 1)) ;; *)
    fail=$((fail + 1)); printf 'FAIL %s\n  missing:  [%s]\n  actual:   [%s]\n' "$1" "$2" "$3" ;; esac
}

hasnt() { # NAME SUBSTRING ACTUAL
  case "$3" in *"$2"*)
    fail=$((fail + 1)); printf 'FAIL %s\n  unexpected: [%s]\n  actual:     [%s]\n' "$1" "$2" "$3" ;; *) pass=$((pass + 1)) ;; esac
}

mkdir -p "$T/specs" "$T/bin"
cat > "$T/config.sh" <<EOT
HF_MACHINE=test
HF_TICKET_RE='(DEMO|OPS)-[0-9]+'
HF_SPECS_DIRS="$T/specs"
HF_STATUS_HOME="$T/specs"
EOT
sed 's/^HF_STATUS_HOME=.*/HF_STATUS_HOME=""/' "$T/config.sh" > "$T/config-repo.sh"

# hc stub: `get` prints $T/labels.json, `label` appends its arguments to $T/label.log
cat > "$T/bin/hc" <<EOT
#!/bin/bash
case "\$1" in
  get) cat "$T/labels.json" 2>/dev/null || echo '{"labels":{}}' ;;
  label) shift; echo "\$*" >> "$T/label.log" ;;
esac
EOT
chmod +x "$T/bin/hc"
export HF_HOME HF_CONFIG="$T/config.sh" HC_BIN="$T/bin/hc" HF_STATE_DIR="$T/state"
export HF_TURN_DIR="$T/turn"

SID=11111111-2222-3333-4444-555555555555
OTHER=99999999-8888-7777-6666-555555555555
cat > "$T/specs/DEMO-1-STATUS.md" <<EOT
---
ticket: DEMO-1
phase: implementation   # analysis | implementation | pr | done
state: "waiting"
session: $SID
next: "fix #123 then push"
pr: null
---
## Log
- 2026-11-24 10:00 · analysis · session: $OTHER mentioned in the log only
EOT
printf 'no frontmatter\nsession: %s\n' "$OTHER" > "$T/specs/DEMO-2-STATUS.md"
DUP=dup-session-0000
printf -- '---\nticket: DEMO-3\nphase: analysis\nsession: %s\n---\n' "$DUP" > "$T/specs/DEMO-3-STATUS.md"
printf -- '---\nticket: DEMO-4\nphase: analysis\nsession: %s\n---\n' "$DUP" > "$T/specs/DEMO-4-STATUS.md"
git init -q -b ops-77-some-slug "$T/repo"

# ---- library ----
. "$HF_HOME/lib/status.sh"
F="$T/specs/DEMO-1-STATUS.md"
eq "field: value with comment"        "implementation"     "$(hf_field "$F" phase)"
eq "field: quoted value"              "waiting"            "$(hf_field "$F" state)"
eq "field: quoted value keeps #"      "fix #123 then push" "$(hf_field "$F" next)"
eq "field: null is empty"             ""                   "$(hf_field "$F" pr)"
eq "field: missing key is empty"      ""                   "$(hf_field "$F" blocker)"
eq "field: no frontmatter is empty"   ""                   "$(hf_field "$T/specs/DEMO-2-STATUS.md" session)"
eq "find: by session"                 "$F"                 "$(hf_find_status "$SID" /)"
eq "find: log mention does not match" ""                   "$(hf_find_status "$OTHER" /)"
eq "find: empty session"              ""                   "$(hf_find_status "" /)"
hf_find_status "$DUP" /; code=$?
eq "find: ambiguous returns 2"        "2"                  "$code"
eq "find: ambiguous prints nothing"   ""                   "$(hf_find_status "$DUP" /)"
eq "find_all: both, one per line"     "$T/specs/DEMO-3-STATUS.md
$T/specs/DEMO-4-STATUS.md"                                  "$(hf_find_all "$DUP" / | sort)"
hf_find_status "$OTHER" /; code=$?
eq "find: none returns 1"             "1"                  "$code"
mkdir -p "$T/emptyspecs"
printf 'HF_MACHINE=test\nHF_TICKET_RE=x\nHF_SPECS_DIRS="%s"\n' "$T/emptyspecs" > "$T/config-empty.sh"
eq "find: cache survives a cd elsewhere" "$F" "$(HF_CONFIG="$T/config-empty.sh" bash -c ". '$HF_HOME/lib/status.sh'; hf_find_status '$SID' /")"
printf 'HF_MACHINE=x\n' > "$T/config-min.sh"
eq "set -u: partial config"           "ok" "$(HF_CONFIG="$T/config-min.sh" bash -c "set -u; . '$HF_HOME/lib/status.sh'; hf_find_status abc /; hf_tickets DEMO-1; echo ok")"
eq "main specs of a repo"             "$T/repo/.claude/specs" "$(hf_main_specs "$T/repo")"
git -C "$T/repo" -c user.email=t@t -c user.name=t commit --allow-empty -qm init
git -C "$T/repo" worktree add -q "$T/wt" -b ops-88-wt
eq "main specs from a worktree"       "$T/repo/.claude/specs" "$(hf_main_specs "$T/wt")"
eq "status home: fixed"               "$T/specs"           "$(hf_status_home "$T/repo")"
eq "status home: repo main checkout"  "$T/repo/.claude/specs" "$(HF_CONFIG="$T/config-repo.sh" bash -c ". '$HF_HOME/lib/status.sh'; hf_status_home '$T/repo'")"
eq "status home: not a repo, fallback" "$T/specs"          "$(HF_CONFIG="$T/config-repo.sh" bash -c ". '$HF_HOME/lib/status.sh'; hf_status_home /")"
eq "tickets: upper, unique, ordered"  "OPS-77
DEMO-2"                                                     "$(hf_tickets "ops-77-slug demo-2 DEMO-2 XYZ-3")"

# ---- prompt hook ----
prompt_hook() { # SESSION CWD PROMPT -> the injected context ("" when none)
  jq -n --arg s "$1" --arg c "$2" --arg p "$3" \
    '{hook_event_name: "UserPromptSubmit", session_id: $s, cwd: $c, prompt: $p}' |
    bash "$HF_HOME/hooks/status-prompt.sh" | jq -r '.hookSpecificOutput.additionalContext // empty'
}
out=$(prompt_hook "$SID" / "keep going")
has "prompt: known session line"    "[status] DEMO-1 · phase: implementation · state: waiting · session: $SID" "$out"
has "prompt: teaches hf-status set"  "hf-status set DEMO-1 phase=" "$out"
has "prompt: forbids Write/Edit"     "Never Write/Edit $F" "$out"
out=$(prompt_hook "$OTHER" "$T/repo" "hello")
has "prompt: key from branch"        "hf-status create OPS-77 --session $OTHER" "$out"
hasnt "prompt: no template path"     "status-template.md" "$out"
out=$(prompt_hook "$OTHER" / "lets analyse demo-1")
has "prompt: key from prompt, STATUS of another session" "belongs to session $SID" "$out"
has "prompt: says do not edit it"   "Do not edit it" "$out"
hasnt "prompt: never offers a takeover" "set its session" "$out"
out=$(prompt_hook "$DUP" / "keep going")
has "prompt: ambiguous session"     "Session $DUP is listed in several STATUS files: " "$out"
has "prompt: ambiguous names a path" "$T/specs/DEMO-3-STATUS.md" "$out"
eq  "prompt: no key, nothing"       "" "$(prompt_hook "$OTHER" / "hello")"
eq  "prompt: no session, nothing"   "" "$(prompt_hook "" / "demo-1")"

# only what the user typed counts; run once with perl and once with the awk fallback
for mode in perl awk; do
  export HF_STRIP_MODE=$mode
  out=$(prompt_hook "$OTHER" / '<hc from="t3">report mentions OPS-55 and ops-56 here</hc>')
  eq  "prompt[$mode]: only an <hc> block, no keys" "" "$out"
  out=$(prompt_hook "$OTHER" / "$(printf '<hc from="t3">\nline OPS-55\nline two\n</hc>')")
  eq  "prompt[$mode]: multi-line <hc> block, no keys" "" "$out"
  out=$(prompt_hook "$OTHER" / "$(printf '[Subagent hand-back]\nfinished, saw OPS-55')")
  eq  "prompt[$mode]: subagent hand-back, no keys" "" "$out"
  out=$(prompt_hook "$OTHER" / "$(printf '<task-notification>\nOPS-55 done\n</task-notification>')")
  eq  "prompt[$mode]: task-notification, no keys" "" "$out"
  out=$(prompt_hook "$OTHER" / "$(printf '<agent-message from="x">\nOPS-55\n</agent-message>')")
  eq  "prompt[$mode]: agent-message, no keys" "" "$out"
  out=$(prompt_hook "$OTHER" / "$(printf '<system-reminder>\nOPS-55\n</system-reminder>')")
  eq  "prompt[$mode]: system-reminder, no keys" "" "$out"
  out=$(prompt_hook "$OTHER" / "$(printf 'look at ops-57\n<hc from="t3">about OPS-55</hc>\nthanks\n[Subagent hand-back] x\nOPS-56 appears here')")
  has   "prompt[$mode]: typed key kept" "hf-status create OPS-57 --session $OTHER" "$out"
  hasnt "prompt[$mode]: quoted <hc> key dropped" "OPS-55" "$out"
  hasnt "prompt[$mode]: key after hand-back dropped" "OPS-56" "$out"
  out=$(prompt_hook "$OTHER" / "$(printf 'OPS-58 first <hc>OPS-55</hc> and <task-notification x=\"1\">OPS-56</task-notification> then OPS-59')")
  has   "prompt[$mode]: keys around blocks kept (58)" "OPS-58" "$out"
  has   "prompt[$mode]: keys around blocks kept (59)" "OPS-59" "$out"
  hasnt "prompt[$mode]: inline blocks dropped" "OPS-55" "$out"
  out=$(prompt_hook "$OTHER" / "$(printf 'look at this:\n<pasted_content id="4260">\nDEMO-830 and OPS-55 here\n</pasted_content id="4260">\ndrop ops-60')")
  has   "prompt[$mode]: key typed after a paste kept" "OPS-60" "$out"
  hasnt "prompt[$mode]: pasted keys dropped" "OPS-55" "$out"
  out=$(prompt_hook "$OTHER" / '<pasted_content id="1">only OPS-55</pasted_content id="1">')
  eq  "prompt[$mode]: only a paste, no keys" "" "$out"
done
unset HF_STRIP_MODE

# ---- label hook ----
label_hook() { # EVENT SESSION FILE_PATH  (HC_TERMINAL_ID comes from the caller's env)
  jq -n --arg e "$1" --arg s "$2" --arg f "$3" \
    '{hook_event_name: $e, session_id: $s, cwd: "/", tool_input: {file_path: $f}}' |
    bash "$HF_HOME/hooks/status-label.sh"
}
log() { cat "$T/label.log" 2>/dev/null; }
rm -f "$T/label.log" "$T/labels.json"
( unset HC_TERMINAL_ID; label_hook Stop "$SID" "" )
eq  "label: outside hc, no call"          "" "$(log)"
( export HC_TERMINAL_ID=t9; label_hook Stop "$SID" "" )
eq  "label: Stop sets phase and ticket"   "t9 phase=implementation ticket=DEMO-1" "$(log)"
rm -f "$T/label.log"
echo '{"labels":{"phase":"implementation","ticket":"DEMO-1","where":"x"}}' > "$T/labels.json"
( export HC_TERMINAL_ID=t9; label_hook Stop "$SID" "" )
eq  "label: already equal, no call"       "" "$(log)"
rm -f "$T/labels.json"
( export HC_TERMINAL_ID=t9; label_hook PostToolUse "$SID" "/x/app.rb" )
eq  "label: PostToolUse other file, no call" "" "$(log)"
( export HC_TERMINAL_ID=t9; label_hook PostToolUse "$SID" "$F" )
eq  "label: PostToolUse STATUS edit"      "t9 phase=implementation ticket=DEMO-1" "$(log)"
rm -f "$T/label.log"
( export HC_TERMINAL_ID=t9; label_hook Stop "$OTHER" "" ); code=$?
eq  "label: no STATUS, no call"           "" "$(log)"
eq  "label: always exits 0"               "0" "$code"

rm -f "$T/label.log"
( export HC_TERMINAL_ID=t9; label_hook Stop "$DUP" "" ); code=$?
eq  "label: ambiguous session, no call" "" "$(log)"
eq  "label: ambiguous exits 0"          "0" "$code"
printf '#!/bin/bash\nsleep 10\n' > "$T/bin/hc-slow"; chmod +x "$T/bin/hc-slow"
SECONDS=0
( export HC_TERMINAL_ID=t9 HC_BIN="$T/bin/hc-slow"; label_hook Stop "$SID" "" ); code=$?
[ "$SECONDS" -lt 4 ] && slow=fast || slow="slow ($SECONDS s)"
eq  "label: slow hc is cut off"         "fast" "$slow"
eq  "label: slow hc exits 0"            "0" "$code"

# ---- hf-status ----
HS="$HF_HOME/bin/hf-status"
export HF_NOW=2026-11-24T10:00
N="$T/specs/OPS-90-STATUS.md"
( cd "$T/repo" && bash "$HS" create ops-90 --session S90 --name 90 --agent demo-agent --launch-dir "$T/repo" --worktree "$T/wt" --branch OPS-90 ) >/dev/null 2>&1; code=$?
eq  "hf-status create: exit 0"       "0"            "$code"
eq  "create: ticket upper-cased"     "OPS-90"      "$(hf_field "$N" ticket)"
eq  "create: machine from config"    "test"         "$(hf_field "$N" machine)"
eq  "create: phase"                  "analysis"     "$(hf_field "$N" phase)"
eq  "create: state"                  "working"      "$(hf_field "$N" state)"
eq  "create: session"                "S90"          "$(hf_field "$N" session)"
eq  "create: name"                   "90"           "$(hf_field "$N" name)"
eq  "create: agent"                  "demo-agent"     "$(hf_field "$N" agent)"
eq  "create: launch_dir"             "$T/repo"      "$(hf_field "$N" launch_dir)"
eq  "create: worktree"               "$T/wt"        "$(hf_field "$N" worktree)"
eq  "create: branch"                 "OPS-90"      "$(hf_field "$N" branch)"
eq  "create: delivery pending"       "pending"      "$(hf_field "$N" delivery)"
eq  "create: prs null"               ""             "$(hf_field "$N" prs)"
eq  "create: blockers null"          ""             "$(hf_field "$N" blockers)"
eq  "create: updated"                "2026-11-24T10:00" "$(hf_field "$N" updated)"
eq  "create: schema field order"     "ticket machine project name phase state session agent launch_dir worktree branch base base_pr base_sha blockers prs delivery next blocker updated" \
    "$(sed -n '2,/^---$/p' "$N" | grep -v '^---$' | cut -d: -f1 | tr '\n' ' ' | sed 's/ $//')"
has "create: first log line"         "- 2026-11-24 10:00 · analysis · STATUS created" "$(cat "$N")"
hasnt "create: no placeholder left"  "<"            "$(cat "$N")"
out=$(cd "$T/repo" && bash "$HS" create OPS-90 --session X 2>&1); code=$?
eq  "create: refuses existing"       "1"            "$code"
has "create: says it exists"         "already exists" "$out"
out=$(bash "$HS" create OPS-91 2>&1); code=$?
eq  "create: needs --session"        "1"            "$code"
bash "$HS" set OPS-90 phase=implementation state=blocked next="fix #1: a, b" blocker=null >/dev/null 2>&1
eq  "set: phase"                     "implementation" "$(hf_field "$N" phase)"
eq  "set: state"                     "blocked"      "$(hf_field "$N" state)"
eq  "set: value with # : , kept"     "fix #1: a, b" "$(hf_field "$N" next)"
eq  "set: null clears"               ""             "$(hf_field "$N" blocker)"
out=$(bash "$HS" set OPS-90 phase=nope 2>&1); code=$?
eq  "set: bad phase refused"         "1"            "$code"
eq  "set: bad phase writes nothing"  "implementation" "$(hf_field "$N" phase)"
out=$(bash "$HS" set OPS-90 state=working color=red 2>&1); code=$?
eq  "set: unknown field refused"     "1"            "$code"
eq  "set: all or nothing"            "blocked"      "$(hf_field "$N" state)"
out=$(bash "$HS" set OPS-90 session=x 2>&1); code=$?
eq  "set: session is not set by hand" "1"           "$code"
out=$(bash "$HS" set OPS-90 ticket=OPS-1 2>&1); code=$?
eq  "set: ticket is not set by hand" "1"            "$code"
out=$(bash "$HS" set OPS-90 updated=2020-01-01T00:00 2>&1); code=$?
eq  "set: updated is not set by hand" "1"           "$code"
out=$(bash "$HS" set OPS-90 phase 2>&1); code=$?
eq  "set: needs field=value"         "1"            "$code"
out=$(bash "$HS" set OPS-90 delivery=maybe 2>&1); code=$?
eq  "set: bad delivery refused"      "1"            "$code"
eq  "set: bad delivery writes nothing" "pending"    "$(hf_field "$N" delivery)"
bash "$HS" set OPS-90 delivery=approved >/dev/null 2>&1
eq  "set: delivery approved"         "approved"     "$(hf_field "$N" delivery)"
bash "$HS" set OPS-90 prs="#101; #102" blockers="ticket:OPS-5#103; decision:which key? @po slack 2026-11-24" >/dev/null 2>&1
eq  "set: prs list with '; ' kept"   "#101; #102" "$(hf_field "$N" prs)"
eq  "set: blockers list kept"        "ticket:OPS-5#103; decision:which key? @po slack 2026-11-24" "$(hf_field "$N" blockers)"
bash "$HS" set OPS-90 base=origin/develop base_pr="#104 (own)" base_sha=abc1234 name=7248 >/dev/null 2>&1
eq  "set: base"                      "origin/develop" "$(hf_field "$N" base)"
eq  "set: base_pr with owner"        "#104 (own)" "$(hf_field "$N" base_pr)"
eq  "set: base_sha"                  "abc1234"      "$(hf_field "$N" base_sha)"
eq  "set: name"                      "7248"         "$(hf_field "$N" name)"
out=$(bash "$HS" set OPS-90 pr=5 2>&1); code=$?
eq  "set: old 'pr' field is gone"    "1"            "$code"
HF_NOW=2026-11-24T11:30 bash "$HS" log OPS-90 "MR !197 opened" >/dev/null 2>&1
has "log: line with time and phase"  "- 2026-11-24 11:30 · implementation · MR !197 opened" "$(cat "$N")"
eq  "log: bumps updated"             "2026-11-24T11:30" "$(hf_field "$N" updated)"
eq  "log: frontmatter intact"        "2"            "$(grep -c '^---$' "$N")"
eq  "get: one field"                 "blocked"      "$(bash "$HS" get OPS-90 state)"
out=$(bash "$HS" set XYZ-1 phase=pr 2>&1); code=$?
eq  "not a ticket key"               "1"            "$code"
out=$(bash "$HS" set OPS-404 phase=pr 2>&1); code=$?
eq  "no STATUS for key"              "1"            "$code"
rm -f "$T/label.log" "$T/labels.json"
( export HC_TERMINAL_ID=t9; bash "$HS" set OPS-90 phase=pr >/dev/null 2>&1 )
eq  "set: mirrors the label at once" "t9 phase=pr ticket=OPS-90" "$(log)"
# role delivery: a phase change prints roles/<phase>.md
mkdir -p "$T/roles"; printf 'IMPLEMENTATION ROLE TEXT\nline two\n' > "$T/roles/implementation.md"
( cd "$T/repo" && bash "$HS" create OPS-93 --session S93 ) >/dev/null 2>&1
out=$(HF_ROLES_DIR="$T/roles" bash "$HS" set OPS-93 phase=implementation 2>&1)
has "role: header printed"           "--- instructions for phase implementation ---" "$out"
has "role: text printed"             "IMPLEMENTATION ROLE TEXT" "$out"
eq  "role: path is the first line"   "$T/specs/OPS-93-STATUS.md" "$(printf '%s\n' "$out" | sed -n 1p)"
out=$(HF_ROLES_DIR="$T/roles" bash "$HS" set OPS-93 state=waiting next=x 2>&1)
hasnt "role: state-only prints none" "ROLE TEXT" "$out"
out=$(HF_ROLES_DIR="$T/roles" bash "$HS" set OPS-93 phase=implementation 2>&1)
hasnt "role: same phase prints none" "ROLE TEXT" "$out"
out=$(HF_ROLES_DIR="$T/roles" bash "$HS" set OPS-93 phase=pr 2>&1)
hasnt "role: phase without a role file" "instructions for phase" "$out"
eq  "role: set still succeeded"      "pr" "$(hf_field "$T/specs/OPS-93-STATUS.md" phase)"
# the role is followed by the language line (HF_LANG, default English)
printf "DONE ROLE TEXT\n" > "$T/roles/done.md"
out=$(HF_ROLES_DIR="$T/roles" bash "$HS" set OPS-93 phase=done state=done 2>&1)
has "done: header printed" "--- instructions for phase done ---" "$out"
has "done: role text printed" "DONE ROLE TEXT" "$out"
has "language line: English by default" "Talk to the user in English." "$out"
eq  "done: phase set" "done" "$(hf_field "$T/specs/OPS-93-STATUS.md" phase)"
out=$(HF_LANG=Portuguese HF_ROLES_DIR="$T/roles" bash "$HS" set OPS-93 phase=pr 2>&1)
out=$(HF_LANG=Portuguese HF_ROLES_DIR="$T/roles" bash "$HS" set OPS-93 phase=done 2>&1)
has "language line: HF_LANG" "Talk to the user in Portuguese" "$out"
has "language line: code stays English" "Code, commits and PRs stay in English." "$out"
out=$(HF_ROLES_DIR="$T/nonexistent" bash "$HS" set OPS-93 phase=pr 2>&1); code=$?
eq  "phase without a role file still succeeds" "0" "$code"
hasnt "no role file, no header" "instructions for phase" "$out"
out=$(bash "$HS" set OPS-93 phase=qa 2>&1); code=$?
eq  "qa is not a phase" "1" "$code"
unset HF_NOW

# ---- SessionEnd unlabel hook ----
rm -f "$T/label.log"
( unset HC_TERMINAL_ID; echo '{}' | bash "$HF_HOME/hooks/status-unlabel.sh" )
eq  "unlabel: outside hc, no call"   "" "$(log)"
( export HC_TERMINAL_ID=t9; echo '{}' | bash "$HF_HOME/hooks/status-unlabel.sh" ); code=$?
eq  "unlabel: clears phase and ticket" "t9 phase= ticket=" "$(log)"
eq  "unlabel: exits 0"               "0" "$code"

# ---- status line (statusline/statusline.sh, in a throwaway HOME) ----
sl="$HF_HOME/statusline/statusline.sh"
out=$(jq -n --arg s "$SID" \
  '{session_id: $s, workspace: {current_dir: "/"}, cwd: "/", model: {display_name: "M"},
    context_window: {used_percentage: 42, remaining_percentage: 58}}' | HOME="$T/slhome" bash "$sl")
has "status line: phase segment" "▸ implementation" "$out"
eq  "status line: writes .pct" "42" "$(cut -d. -f1 "$T/slhome/.claude/state/context/$SID.pct" 2>/dev/null)"

printf 'run: %d passed, %d failed\n' "$pass" "$fail"
[ "$fail" -eq 0 ]
