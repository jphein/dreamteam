#!/usr/bin/env bash
# dreamteam — tests/test-sen-watch-log.sh: every line sen-watch prints is also kept in a dated file (friction row L271, 11-24).
# The lead's Monitors report "output at tasks/<id>.output" but no such file existed, so a lead resuming after a compaction could
# not re-read what the watch had said. lineout (the one writer every sen-watch source ends in) now also appends each line, with
# the time, to $SEN_WATCH_LOG_DIR/sen-watch-<YYYY-MM-DD>.log (dir 0700, file 0600). Pinned: the lines still reach stdout whole,
# the log has them in order with their prefix, an unset or empty dir writes nothing, an unwritable dir never costs a line,
# and sen-watch.sh sets a default dir. lineout is cut out of the script; the REAL function runs. No network.
set -uo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
W="$ROOT/scripts/sen-watch.sh"
TMP="$(mktemp -d)"; trap 'rm -rf "$TMP"' EXIT
PASS=0; FAIL=0
pass() { echo "PASS: $1"; PASS=$((PASS + 1)); }
fail() { echo "FAIL: $1"; FAIL=$((FAIL + 1)); }
source <(sed -n '/^lineout() {/,/^}/p' "$W")
declare -F lineout >/dev/null || { fail "lineout is missing"; echo "$PASS passed, $FAIL failed"; exit 1; }
day=$(date +%F)

out=$(printf 'first line\nsecond line\n' | SEN_WATCH_LOG_DIR="$TMP/log" lineout '[agent-mail] ')
[ "$out" = "$(printf '[agent-mail] first line\n[agent-mail] second line')" ] && pass "stdout is unchanged: prefix + line, one per line" || fail "stdout: $out"
f="$TMP/log/sen-watch-$day.log"
if [ -f "$f" ]; then
  [ "$(wc -l < "$f")" = 2 ] && sed -n 1p "$f" | grep -qE '^[0-9]{2}:[0-9]{2}:[0-9]{2} \[agent-mail\] first line$' && sed -n 2p "$f" | grep -qE '^[0-9]{2}:[0-9]{2}:[0-9]{2} \[agent-mail\] second line$' \
    && pass "the dated log has both lines, in order, each with the time and its prefix" || fail "log content: $(cat "$f")"
  [ "$(stat -c %a "$f")" = 600 ] && [ "$(stat -c %a "$TMP/log")" = 700 ] && pass "the log is 0600 in a 0700 directory" || fail "modes: $(stat -c %a "$f") $(stat -c %a "$TMP/log")"
else fail "no dated log file $f ($(ls "$TMP/log" 2>&1))"; fi

printf 'third\n' | SEN_WATCH_LOG_DIR="$TMP/log" lineout '[plan-chat] ' >/dev/null
[ "$(wc -l < "$f" 2>/dev/null)" = 3 ] && pass "a second writer appends to the same day's file" || fail "append: $(wc -l < "$f" 2>&1)"

long=$(python3 -I -c 'print("y"*6000)')
printf '%s\n' "$long" | SEN_WATCH_LOG_DIR="$TMP/log" lineout '[p] ' >/dev/null
tail -n 1 "$f" | grep -q 'y\[cut\]$' && [ "$(tail -n 1 "$f" | wc -c)" -lt 4200 ] && pass "a cut line is logged as it was sent (with [cut])" || fail "cut line in log"

rm -rf "$TMP/none"; out=$(printf 'x\n' | SEN_WATCH_LOG_DIR= lineout '[p] ')
[ "$out" = "[p] x" ] && [ ! -e "$TMP/none" ] && [ -z "$(find "$TMP" -newer "$f" -name 'sen-watch-*.log' 2>/dev/null)" ] && pass "an empty SEN_WATCH_LOG_DIR writes no log" || fail "empty dir: $out"
out=$(printf 'x\n' | env -u SEN_WATCH_LOG_DIR bash -c "source <(sed -n '/^lineout() {/,/^}/p' '$W'); lineout '[p] '")
[ "$out" = "[p] x" ] && pass "an unset SEN_WATCH_LOG_DIR writes no log either (lineout alone has no default)" || fail "unset: $out"

mkdir -p "$TMP/ro"; chmod 500 "$TMP/ro"
out=$(printf 'kept\n' | SEN_WATCH_LOG_DIR="$TMP/ro/sub" lineout '[p] '); rc=$?
[ "$out" = "[p] kept" ] && [ "$rc" = 0 ] && pass "an unwritable log dir never costs a line (stdout still gets it, exit 0)" || fail "unwritable: '$out' rc=$rc"
chmod 700 "$TMP/ro"

grep -q 'SEN_WATCH_LOG_DIR=' "$W" && grep -Eq 'export SEN_WATCH_LOG_DIR' "$W" && pass "sen-watch.sh exports a default SEN_WATCH_LOG_DIR" || fail "sen-watch.sh sets no default log dir"
echo "---"; echo "$PASS passed, $FAIL failed"; [ "$FAIL" -eq 0 ]
