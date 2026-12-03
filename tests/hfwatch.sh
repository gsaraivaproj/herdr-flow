#!/bin/bash
# hf-watch tests. Stubbed probe and sleep; sandbox HF_HOME. Run: bash tests/hfwatch.sh
set -u
SRC="${HF_HOME:-$HOME/.herdr-flow}"
T=$(cd "$(mktemp -d)" && pwd -P)
trap 'rm -rf "$T"' EXIT
pass=0; fail=0
eq()  { if [ "$2" = "$3" ]; then pass=$((pass + 1)); else fail=$((fail + 1)); printf 'FAIL %s\n  expected: [%s]\n  actual:   [%s]\n' "$1" "$2" "$3"; fi; }
has() { case "$3" in *"$2"*) pass=$((pass + 1)) ;; *) fail=$((fail + 1)); printf 'FAIL %s\n  missing:  [%s]\n  actual:   [%s]\n' "$1" "$2" "$3" ;; esac; }

H="$T/home"; FIX="$T/fix"; mkdir -p "$H" "$FIX" "$T/bin"
cp -R "$SRC/lib" "$SRC/bin" "$H/"
export FIX
cat > "$T/config.sh" <<CFG
HF_MACHINE=local
HF_TICKET_RE='DEMO-[0-9]+'
HF_SPECS_DIRS="$T/specs"
CFG
export HF_HOME="$H" HF_CONFIG="$T/config.sh" HF_PROBE_BIN="$T/bin/probe" \
  HF_NOW_FILE="$FIX/now" HF_WATCH_SLEEP="$T/bin/sleeper" HF_INTERVAL_SESSIONS=60 HF_INTERVAL_FORGE=300 HF_CHECKIN=3600 HF_WATER=0
unset HF_WATCH_MAX_PASSES HF_NOW_EPOCH
cat > "$T/bin/probe" <<'EOT'
#!/bin/bash
echo "$*" >> "$FIX/local.calls"
[ -f "$FIX/local.out" ] && cat "$FIX/local.out"; exit 0
EOT
cat > "$T/bin/sleeper" <<'EOT'
#!/bin/bash
echo "$1" >> "$FIX/sleeps"
n=$(cat "$FIX/now"); echo $((n + ${STEP:-$1})) > "$FIX/now"
EOT
chmod +x "$T/bin/"*
epoch() { date -j -f "%Y-%m-%d %H:%M:%S" "$1:00" +%s 2>/dev/null || date -d "$1" +%s; }
reset() { rm -rf "$H/state" "$FIX"/*; echo 1000000 > "$FIX/now"; }
W() { perl -e 'alarm 25; exec @ARGV' "$H/bin/hf-watch" 2>"$T/err"; }   # the alarm turns a hang into a failure
types() { printf '%s' "$1" | jq -rs '[.[] | .type] | join(" ")'; }
n() { if [ -f "$1" ]; then wc -l < "$1" | tr -d ' '; else echo 0; fi; }

# --- quiet loop, forge cadence ---
reset; export HF_WATCH_MAX_PASSES=3
o=$(W); rc=$?
eq "quiet: exits 0 at the pass limit, prints nothing" "0:" "$rc:$o"
eq "quiet: local probe ran every pass" "3" "$(n "$FIX/local.calls")"
eq "quiet: forge only on the first pass (interval 300, sleep 60)" "1" "$(grep -c -- --forge "$FIX/local.calls")"
eq "quiet: slept the session interval" "60" "$(sort -u "$FIX/sleeps")"
eq "quiet: no events.log" "false" "$([ -s "$H/state/events.log" ] && echo true || echo false)"
reset; export HF_WATCH_MAX_PASSES=4 HF_INTERVAL_FORGE=120; W >/dev/null
eq "forge every HF_INTERVAL_FORGE (passes at 0, 60, 120, 180 s -> 2)" "2" "$(grep -c -- --forge "$FIX/local.calls")"
export HF_INTERVAL_FORGE=300

# --- events end the loop ---
reset; export HF_WATCH_MAX_PASSES=5
echo '{"ts":"2026-11-25T10:00:00","machine":"local","ticket":"DEMO-1","type":"ci_failed","ref":"#1","detail":"rspec"}' > "$FIX/local.out"
echo 'not json at all' >> "$FIX/local.out"
o=$(W); rc=$?
eq "events: exit 0 after the first pass with events" "0" "$rc"
eq "events: printed" "ci_failed" "$(types "$o")"
eq "events: junk lines dropped" "1" "$(printf '%s\n' "$o" | grep -c .)"
eq "events: looped once only" "1" "$(n "$FIX/local.calls")"
eq "events: appended to state/events.log" "$o" "$(cat "$H/state/events.log")"
rm "$FIX/local.out"
echo '{"ts":"2026-11-25T10:00:01","machine":"local","ticket":"DEMO-9","type":"merged","ref":"#9","detail":"x","extra":"kept"}' > "$FIX/local.out"
o=$(W)
eq "events: extra fields kept" "merged kept" "$(types "$o") $(jq -r .extra <<<"$o")"
eq "events: log grows" "2" "$(n "$H/state/events.log")"
rm "$FIX/local.out"

# --- schedules ---
reset; export HF_WATCH_MAX_PASSES=1 HF_CHECKIN=3600
echo "$(epoch '2026-11-25 10:00')" > "$FIX/now"
o=$(W); eq "checkin: first start seeds, no event" "" "$(types "$o")"
echo "$(( $(epoch '2026-11-25 10:00') + 3599 ))" > "$FIX/now"; o=$(W); eq "checkin: 3599 s -> nothing" "" "$(types "$o")"
echo "$(( $(epoch '2026-11-25 10:00') + 3600 ))" > "$FIX/now"; o=$(W); eq "checkin: 3600 s -> checkin" "checkin" "$(types "$o")"
echo "$(( $(epoch '2026-11-25 10:00') + 3700 ))" > "$FIX/now"; o=$(W); eq "checkin: once per interval" "" "$(types "$o")"
echo "$(( $(epoch '2026-11-25 10:00') + 7200 ))" > "$FIX/now"; o=$(W); eq "checkin: again after another hour" "checkin" "$(types "$o")"
echo "$(epoch '2026-11-25 22:30')" > "$FIX/now"; o=$(W); eq "checkin: none at night (22:30)" "" "$(types "$o")"
echo "$(epoch '2026-11-26 07:40')" > "$FIX/now"; o=$(W); eq "checkin: none before work hours (07:40)" "" "$(types "$o")"
echo "$(epoch '2026-11-28 11:00')" > "$FIX/now"; o=$(W); eq "checkin: none on Saturday" "" "$(types "$o")"
echo "$(epoch '2026-11-30 09:10')" > "$FIX/now"; o=$(W); eq "checkin: first work pass on Monday 09:10 -> checkin" "checkin" "$(types "$o")"
echo "$(epoch '2026-11-30 10:10')" > "$FIX/now"; o=$(W); eq "checkin: Monday 10:10 -> checkin" "checkin" "$(types "$o")"
echo "$(epoch '2026-11-30 10:39')" > "$FIX/now"; o=$(HF_WATER=1800 W); eq "water: 29 min -> nothing" "" "$(types "$o")"
echo "$(epoch '2026-11-30 10:41')" > "$FIX/now"; o=$(HF_WATER=1800 W); eq "water: every 30 min" "water" "$(types "$o")"
echo "$(epoch '2026-11-30 21:00')" > "$FIX/now"; o=$(HF_WATER=1800 W); eq "water: none at night" "" "$(types "$o")"

# daily_summary: once per work day at HF_DAILY_AT (18)
reset; export HF_CHECKIN=999999
echo "$(epoch '2026-11-25 10:00')" > "$FIX/now"; o=$(W); eq "daily_summary: 10:00 nothing" "" "$(types "$o")"
echo "$(epoch '2026-11-25 17:59')" > "$FIX/now"; o=$(W); eq "daily_summary: 17:59 nothing" "" "$(types "$o")"
echo "$(epoch '2026-11-25 18:00')" > "$FIX/now"; o=$(W); eq "daily_summary: 18:00 fires" "daily_summary" "$(types "$o")"
has "daily_summary: detail names the day" "2026-11-25" "$(jq -rs '.[0].detail' <<<"$o")"
echo "$(epoch '2026-11-25 18:01')" > "$FIX/now"; o=$(W); eq "daily_summary: once a day" "" "$(types "$o")"
echo "$(epoch '2026-11-25 19:30')" > "$FIX/now"; o=$(W); eq "daily_summary: still once at 19:30" "" "$(types "$o")"
echo "$(epoch '2026-11-26 18:10')" > "$FIX/now"; o=$(W); eq "daily_summary: next work day fires again" "daily_summary" "$(types "$o")"
reset; echo "$(epoch '2026-11-28 18:00')" > "$FIX/now"; W >/dev/null
echo "$(epoch '2026-11-28 18:05')" > "$FIX/now"; o=$(W); eq "daily_summary: none on Saturday" "" "$(types "$o")"
reset; echo "$(epoch '2026-11-27 18:30')" > "$FIX/now"; o=$(W); eq "daily_summary: starting after 18:00 does not replay it" "" "$(types "$o")"
echo "$(epoch '2026-11-30 18:00')" > "$FIX/now"; o=$(W); eq "daily_summary: Monday 18:00 fires" "daily_summary" "$(types "$o")"
reset; echo "$(epoch '2026-11-25 10:00')" > "$FIX/now"; W >/dev/null
echo "$(epoch '2026-11-25 16:00')" > "$FIX/now"; o=$(HF_DAILY_AT=16 W); eq "daily_summary: HF_DAILY_AT=16 fires at 16:00" "daily_summary" "$(types "$o")"
export HF_CHECKIN=3600

eq "stderr is clean" "" "$(cat "$T/err")"
eq "the source tree's state/ was not touched" "false" "$([ -e "$SRC/state/events.log" ] && grep -q '"ticket":"DEMO-9"' "$SRC/state/events.log" && echo true || echo false)"

printf '%d passed, %d failed\n' "$pass" "$fail"
[ "$fail" -eq 0 ]
