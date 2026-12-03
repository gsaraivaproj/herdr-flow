#!/bin/bash
# hf-wait tests. Sandbox HF_HOME. Run: bash tests/wait.sh
set -u
SRC="${HF_HOME:-$HOME/.herdr-flow}"
T=$(cd "$(mktemp -d)" && pwd -P)
trap 'rm -rf "$T"' EXIT
pass=0; fail=0
eq()  { if [ "$2" = "$3" ]; then pass=$((pass + 1)); else fail=$((fail + 1)); printf 'FAIL %s\n  expected: [%s]\n  actual:   [%s]\n' "$1" "$2" "$3"; fi; }
has() { case "$3" in *"$2"*) pass=$((pass + 1)) ;; *) fail=$((fail + 1)); printf 'FAIL %s\n  missing:  [%s]\n  actual:   [%s]\n' "$1" "$2" "$3" ;; esac; }

export HF_HOME="$T/home" HF_CONFIG="$T/none.sh"
mkdir -p "$HF_HOME"
W="$SRC/bin/hf-wait"; F="$HF_HOME/state/waiting.json"
export HF_NOW_EPOCH=1000000

eq "empty list prints nothing" "" "$("$W" list)"
eq "empty json" "[]" "$("$W" list --json)"
"$W" add demo-1 "first question" >/dev/null; eq "add exits 0" 0 $?
eq "key upper-cased, time stored" "DEMO-1|first question|1000000" "$(jq -r '.[0] | "\(.key)|\(.question)|\(.at)"' "$F")"
HF_NOW_EPOCH=1000300 "$W" add DEMO-1 "second, with | pipe and \"quotes\"" >/dev/null
HF_NOW_EPOCH=1000600 "$W" add OPS-2 "other ticket" >/dev/null
eq "three entries" 3 "$(jq length "$F")"
eq "no tmp files left" 0 "$(ls "$HF_HOME/state" | grep -c tmp)"
eq "lock dir released" 0 "$(ls "$HF_HOME/state" | grep -c 'waiting.lock')"

out=$(HF_NOW_EPOCH=1000960 "$W" list)
eq "list: per-key index and waited time" "DEMO-1	1	16 min	first question
DEMO-1	2	11 min	second, with | pipe and \"quotes\"
OPS-2	1	6 min	other ticket" "$out"
out=$(HF_NOW_EPOCH=1000030 "$W" list | head -1)
has "list: under a minute" "<1 min" "$out"
out=$(HF_NOW_EPOCH=$((1000000 + 7800)) "$W" list | head -1)
has "list: hours and minutes" "2h 10min" "$out"
out=$(HF_NOW_EPOCH=$((1000000 + 90000)) "$W" list | head -1)
has "list: days" "1d 1h" "$out"

"$W" remove DEMO-1 2 >/dev/null
eq "remove by index keeps the other entries" "first question|other ticket" "$(jq -r '[.[].question] | join("|")' "$F")"
"$W" remove DEMO-1 5 2>/dev/null; eq "bad index exits 1" 1 $?
"$W" remove DEMO-1 abc 2>/dev/null; eq "non-numeric index exits 2" 2 $?
eq "still two entries" 2 "$(jq length "$F")"
out=$("$W" remove demo-1); has "remove all of a key" "removed 1 entry of DEMO-1" "$out"
eq "only OPS-2 left" "OPS-2" "$(jq -r '[.[].key] | join(",")' "$F")"
out=$("$W" remove DEMO-9); has "remove of an unknown key is harmless" "removed 0 entries of DEMO-9" "$out"
echo 'garbage' > "$F"; "$W" add DEMO-3 "after a corrupt file" >/dev/null
eq "corrupt file is replaced, not fatal" "DEMO-3" "$(jq -r '.[0].key' "$F")"
"$W" add --kind ticket DEMO-4 "kind ticket" >/dev/null; "$W" add DEMO-5 "default kind" >/dev/null
eq "add: --kind stored; default is orchestrator" "ticket orchestrator" "$(jq -r '[.[] | select(.key == "DEMO-4" or .key == "DEMO-5")] | map(.kind) | join(" ")' "$F")"
"$W" add --kind bogus DEMO-6 "x" 2>/dev/null; eq "add: bad --kind exits 2" 2 $?
"$W" add 2>/dev/null; eq "add without args exits 2" 2 $?
"$W" add DEMO-1 2>/dev/null; eq "add without a question exits 2" 2 $?
"$W" frob 2>/dev/null; eq "unknown command exits 2" 2 $?

echo "wait: $pass passed, $fail failed"
[ "$fail" = 0 ]
