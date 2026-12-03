#!/bin/bash
# hf-board tests. Fixtures in tests/fixtures/board/ (tickets in every phase and state, snapshots, waiting list,
# notices, events). Golden file: tests/fixtures/board/golden.md. TZ is pinned to UTC.
# Run: bash tests/board.sh        Refresh the golden file: BOARD_UPDATE=1 bash tests/board.sh
set -u
SRC="${HF_HOME:-$HOME/.herdr-flow}"
FX="$SRC/tests/fixtures/board"
T=$(cd "$(mktemp -d)" && pwd -P)
trap 'rm -rf "$T"' EXIT
pass=0; fail=0
eq()  { if [ "$2" = "$3" ]; then pass=$((pass + 1)); else fail=$((fail + 1)); printf 'FAIL %s\n  expected: [%s]\n  actual:   [%s]\n' "$1" "$2" "$3"; fi; }
has() { case "$3" in *"$2"*) pass=$((pass + 1)) ;; *) fail=$((fail + 1)); printf 'FAIL %s\n  missing:  [%s]\n  actual:   [%s]\n' "$1" "$2" "$3" ;; esac; }
hasnt() { case "$3" in *"$2"*) fail=$((fail + 1)); printf 'FAIL %s\n  unexpected: [%s]\n' "$1" "$2" ;; *) pass=$((pass + 1)) ;; esac; }

export TZ=UTC HF_NOW_EPOCH=1795617120   # 2026-11-25 14:32:00 UTC
HA="$T/a"
mkdir -p "$HA/state/watch"
cp -R "$SRC/lib" "$SRC/bin" "$HA/"
cp -R "$FX/a/specs" "$T/a-specs"
cp "$FX/a/watch/"* "$HA/state/watch/"; cp "$FX/a/state/"* "$HA/state/"
cp -R "$FX/ctx" "$T/ctx"
cat > "$T/a.sh" <<CFG
HF_TICKET_RE='DEMO-[0-9]+'
HF_SPECS_DIRS="$T/a-specs"
CFG
export HF_CTX_DIR="$T/ctx"
BA() { HF_HOME="$HA" HF_CONFIG="$T/a.sh" bash "$HA/bin/hf-board" "$@"; }

# --- golden file ---
out=$(BA --print); rc=$?
eq "render exits 0" 0 "$rc"
if [ "${BOARD_UPDATE:-0}" = 1 ]; then printf '%s\n' "$out" > "$FX/golden.md"; echo "golden updated"; fi
eq "board equals the golden file" "$(cat "$FX/golden.md")" "$out"
eq "BOARD.md written, same as printed" "$out" "$(cat "$HA/BOARD.md")"
out2=$(BA); eq "no --print: silent" "" "$out2"

# --- content checks (independent of the golden file) ---
first=$(printf '%s\n' "$out" | grep -n '^## ' | head -1)
has "Waiting for you comes first" "Waiting for you" "$first"
has "waiting shows elapsed time" "1h 32min ago · push the stacked PR now?" "$out"
has "waiting second item" "5 min ago" "$out"
wt=$(printf '%s\n' "$out" | sed -n '/^## ⏳/,/^## 🔄/p')
has "ticket blocker: age is the earlier of STATUS updated and the snapshot's first sight" "- **DEMO-828** · 52 min ago · ⛔ waiting for the ok to push" "$wt"
has "orchestrator question kept while its ticket is still blocked" "push the stacked PR now?" "$wt"
has "a non-ticket key is never auto-dropped" "**GENERAL**" "$wt"
has "entry newer than its ticket's STATUS is kept" "reanalyse after the Jira description change?" "$wt"
hasnt "stale entry dropped: STATUS updated after it and no longer blocked" "CI failure is from master" "$wt"
hasnt "stale entry dropped: ticket gone" "ticket is gone" "$wt"
eq "waiting.json rewritten without the dropped entries" "DEMO-830 DEMO-828 GENERAL" "$(jq -r '[.[].key] | join(" ")' "$HA/state/waiting.json")"
hasnt "no ticket blocker for a ticket that is not blocked" "DEMO-827** ·" "$wt"
has "CI failing on the PR" "#101 open · CI ✗ · no approval" "$out"
has "base PR real state" "base #104 (own) merged" "$out"
has "context percent" "72%" "$out"
has "lost session marked" "working (lost)" "$out"
has "blocker with its state" "blocker DEMO-828 #103 open" "$out"
has "decision blocker" "decision: Which base?" "$out"
has "blocked shows the blocker text" "⛔ waiting for the ok to push" "$out"
has "pipe escaped inside a cell" 'fix rspec failure \| then re-run CI' "$out"
has "notices" "14:05 · closed idle session DEMO-831 after 30 min" "$out"
has "last events" "14:18 · ci_failed · DEMO-827 #101 · rspec spec/x_spec.rb" "$out"
has "done within 7 days" "**DEMO-800**" "$out"
hasnt "done older than 7 days left out" "DEMO-700" "$out"
active=$(printf '%s\n' "$out" | sed -n '/^## 🔄/,/^## 📰/p')
hasnt "done tickets not in In progress" "DEMO-800" "$active"

# --- --json ---
ja=$(HF_HOME="$HA" HF_CONFIG="$T/a.sh" bash "$HA/bin/hf-board" --json)
eq "json: tickets (done older excluded, recent done kept)" "DEMO-800 DEMO-827 DEMO-828 DEMO-829 DEMO-830" "$(jq -r '[.tickets[].ticket] | sort | join(" ")' <<<"$ja")"
eq "json: lost flag" true "$(jq -r '.tickets[] | select(.ticket == "DEMO-829") | .lost' <<<"$ja")"

# --- empty home ---
E="$T/empty"; mkdir -p "$E/state"; cp -R "$SRC/lib" "$SRC/bin" "$E/"
printf 'HF_TICKET_RE="DEMO-[0-9]+"\nHF_SPECS_DIRS="%s/nospecs"\n' "$T" > "$T/e.sh"
o=$(HF_HOME="$E" HF_CONFIG="$T/e.sh" bash "$E/bin/hf-board" --print)
has "empty: nothing waiting" "_Nothing is waiting for you._" "$o"
has "empty: nothing in progress" "_No ticket in progress._" "$o"
has "empty: notices" "_No notices._" "$o"
has "empty: done" "_None._" "$o"

# --- blocked age falls back to the snapshot when STATUS has no usable `updated` ---
mkdir -p "$T/fb-specs" "$E/state/watch"
printf -- '---\nticket: DEMO-1\nphase: implementation\nstate: blocked\nblocker: "need an answer"\nupdated: null\n---\n' > "$T/fb-specs/DEMO-1-STATUS.md"
echo '{"sess":{"blk":{"text":"need an answer","since":1795613400}}}' > "$E/state/watch/DEMO-1.json"   # 13:30
printf 'HF_TICKET_RE="DEMO-[0-9]+"\nHF_SPECS_DIRS="%s/fb-specs"\n' "$T" > "$T/fb.sh"
o=$(HF_HOME="$E" HF_CONFIG="$T/fb.sh" bash "$E/bin/hf-board" --print)
has "blocked, no updated: age from the snapshot" "- **DEMO-1** · 1h 2min ago · ⛔ need an answer" "$o"
rm -f "$E/state/watch/DEMO-1.json"
o=$(HF_HOME="$E" HF_CONFIG="$T/fb.sh" bash "$E/bin/hf-board" --print)
has "blocked, nothing to date it: shown with age 0" "- **DEMO-1** · 0 min ago" "$o"

# --- review ball in the PR cell ---
mkdir -p "$T/rv-specs"
for n in 31 32 33 34 35; do
  printf -- '---\nticket: DEMO-%s\nphase: pr\nstate: waiting\nprs: "#%s"\nupdated: "2026-11-25T14:00"\n---\n' "$n" "$n" > "$T/rv-specs/DEMO-$n-STATUS.md"
done
printf 'HF_TICKET_RE="DEMO-[0-9]+"\nHF_SPECS_DIRS="%s/rv-specs"\n' "$T" > "$T/rv.sh"
rvs() { # N CHANGES REVIEW
  echo "{\"prs\":{\"#$1\":{\"state\":\"open\",\"ci\":\"success\",\"changes\":$2,\"approved\":false,\"conflict\":false,\"review\":$3}}}" > "$E/state/watch/DEMO-$1.json"
}
rvs 31 false '{"to_answer":2,"to_answer_bots":0,"waiting_reviewer":0,"waiting_on":[],"changes_pending_on":null}'
rvs 32 true '{"to_answer":0,"to_answer_bots":0,"waiting_reviewer":2,"waiting_on":["bob"],"changes_pending_on":"reviewer"}'
rvs 33 false '{"to_answer":1,"to_answer_bots":1,"waiting_reviewer":0,"waiting_on":[],"changes_pending_on":null}'
rvs 34 true '{"to_answer":0,"to_answer_bots":0,"waiting_reviewer":0,"waiting_on":[],"changes_pending_on":"me"}'
rvs 35 false 'null'
o=$(HF_HOME="$E" HF_CONFIG="$T/rv.sh" bash "$E/bin/hf-board" --print)
has "review: my turn" "#31 open · CI ✓ · no approval · 💬 2 to answer" "$o"
has "review: reviewer's turn (changes already answered)" "#32 open · CI ✓ · changes requested · ⏳ waiting on bob" "$o"
has "review: only bots" "#33 open · CI ✓ · no approval · 🤖 1 bot" "$o"
has "review: changes pending on me" "#34 open · CI ✓ · changes requested · 💬 changes to answer" "$o"
hasnt "review: no review data, no marker" "💬" "$(printf '%s\n' "$o" | grep '#35')"

# --- notice ---
HF_HOME="$E" HF_CONFIG="$T/e.sh" bash "$E/bin/hf-board" notice "did a thing"
eq "notice appended with time" "14:32	did a thing" "$(cat "$E/state/notices.log")"
o=$(HF_HOME="$E" HF_CONFIG="$T/e.sh" bash "$E/bin/hf-board" --print)
has "notice rendered" "14:32 · did a thing" "$o"
HF_HOME="$E" HF_CONFIG="$T/e.sh" bash "$E/bin/hf-board" bogus 2>/dev/null; eq "unknown arg exits 2" 2 $?

echo "board: $pass passed, $fail failed"
[ "$fail" = 0 ]
