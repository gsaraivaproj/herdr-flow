#!/bin/bash
# Tests for bin/hf-drop (stubbed tools; nothing real is touched).
set -u
H="$(cd "$(dirname "$0")/.." && pwd)"
T=$(mktemp -d); trap 'rm -rf "$T"' EXIT
pass=0; fail=0
eq()  { if [ "$2" = "$3" ]; then pass=$((pass+1)); else fail=$((fail+1)); echo "FAIL $1: expected [$2] got [$3]"; fi; }
has() { case "$3" in *"$2"*) pass=$((pass+1)) ;; *) fail=$((fail+1)); echo "FAIL $1: [$2] not in [$3]";; esac; }
mkdir -p "$T/home" "$T/bin"
printf 'HF_TICKET_RE="DEMO-[0-9]+"\nHF_DEFAULT_PREFIX="DEMO-"\n' > "$T/home/config.sh"
for t in hf-status hf-wait hf-board; do printf '#!/bin/bash\necho "%s $*" >> "%s/calls"\n' "$t" "$T" > "$T/bin/$t"; done
printf '#!/bin/bash\necho "hf-done $*" >> "%s/calls"\n[ -f "%s/done-fails" ] && { echo "check failed: open PR" >&2; exit 2; }\necho "$1 done: removed 1 worktree(s)"\n' "$T" "$T" > "$T/bin/hf-done"
chmod +x "$T"/bin/*
run() { HF_HOME="$T/home" HF_BIN_DIR="$T/bin" bash "$H/bin/hf-drop" "$@"; }

out=$(run 830 "taken by someone else"); rc=$?
eq  "exit 0" 0 $rc
has "local: one-line summary" "DEMO-830 dropped: taken by someone else — DEMO-830 done" "$out"
c=$(cat "$T/calls")
has "local: reason logged" "hf-status log DEMO-830 dropped: taken by someone else" "$c"
has "local: hf-done run" "hf-done DEMO-830" "$c"
has "local: waiting removed" "hf-wait remove DEMO-830" "$c"
has "local: notice" "hf-board notice DEMO-830 removed" "$c"

: > "$T/calls"; touch "$T/done-fails"
out=$(run DEMO-1); rc=$?
eq  "failed check: exit 2" 2 $rc
has "failed check: says not dropped" "DEMO-1 not dropped: check failed: open PR" "$out"
c=$(cat "$T/calls")
case "$c" in *"hf-wait remove"*) fail=$((fail+1)); echo "FAIL failed check: waiting kept";; *) pass=$((pass+1));; esac
rm -f "$T/done-fails"

: > "$T/calls"
out=$(HF_DRY_RUN=1 run DEMO-2); c=$(cat "$T/calls")
case "$c" in *"hf-wait remove"*|*"hf-status log"*) fail=$((fail+1)); echo "FAIL dry run wrote";; *) pass=$((pass+1));; esac

echo "drop: $pass passed, $fail failed"; [ $fail -eq 0 ]
