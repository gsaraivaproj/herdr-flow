#!/bin/bash
# Run every suite, hermetically: the code is copied to a temp tree that becomes HF_HOME, and HOME is a temp folder,
# so no suite can read or write your real ~/.herdr-flow, ~/.claude or this checkout's state/.
# Run: bash tests/run-all.sh [suite ...]      (default: all of tests/*.sh but this one)
set -u
ROOT="$(cd "$(dirname "$0")/.." && pwd -P)"
W=$(cd "$(mktemp -d)" && pwd -P)
trap 'rm -rf "$W"' EXIT
mkdir -p "$W/hf" "$W/home"
( cd "$ROOT" && cp -R bin lib hooks roles skills statusline tests install.sh status-template.md config.example.sh "$W/hf/" )
suites=("$@")
if [ ${#suites[@]} -eq 0 ]; then for f in "$ROOT"/tests/*.sh; do n=$(basename "$f" .sh); [ "$n" = run-all ] || suites+=("$n"); done; fi
total=0; failed=0; bad=""
for s in "${suites[@]}"; do
  out=$(cd "$W" && HOME="$W/home" HF_HOME="$W/hf" GIT_CONFIG_GLOBAL=/dev/null bash "$W/hf/tests/$s.sh" 2>&1); rc=$?
  line=$(printf '%s\n' "$out" | grep -E '[0-9]+ passed, [0-9]+ failed' | tail -1)
  p=$(printf '%s' "$line" | grep -oE '[0-9]+ passed' | grep -oE '[0-9]+'); f=$(printf '%s' "$line" | grep -oE '[0-9]+ failed' | grep -oE '[0-9]+')
  total=$((total + ${p:-0})); failed=$((failed + ${f:-0}))
  printf '%-10s %s\n' "$s" "${line:-no summary (exit $rc)}"
  if [ "$rc" -ne 0 ] || [ "${f:-1}" != 0 ]; then bad="$bad $s"; if [ -n "${CI:-}" ]; then printf '%s\n' "$out"; else printf '%s\n' "$out" | grep -A3 '^FAIL' | head -40; fi; fi
done
echo "total: $total passed, $failed failed"
[ -z "$bad" ] || { echo "failing suites:$bad"; exit 1; }
