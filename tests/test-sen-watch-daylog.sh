#!/usr/bin/env bash
# test-sen-watch-daylog.sh: sen-watch's lines are kept in a day file as well as sent to the Monitor.
#
# Friction row 2026-11-24 (lead Monitors): sen-watch reports "output at tasks/<id>.output", but no such file exists;
# its events arrive only as notifications, so a lead resuming after compaction cannot re-read what the watch said.
# The fix: lineout, the one writer every sen-watch line goes through, also appends each line it DELIVERED to
# $LINEOUT_LOG_DIR/sen-watch-YYYY-MM-DD.log as "HH:MM:SS <line>" (one write per line, O_APPEND). sen-watch.sh exports
# LINEOUT_LOG_DIR from SEN_WATCH_LOG_DIR, by default the repo's scratch/lead/sen-watch; SEN_WATCH_LOG_DIR= (empty)
# turns it off. A log that cannot be written never costs a delivery; a line that was not delivered is not logged.
#
# ISOLATION: lineout and the export line are cut out of the script; the REAL code runs. No network.
# Run standalone:  bash tests/test-sen-watch-daylog.sh
set -uo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
W="$ROOT/scripts/sen-watch.sh"
TMP="$(mktemp -d)"; trap 'rm -rf "$TMP"' EXIT
PASS=0; FAIL=0
pass() { echo "PASS: $1"; PASS=$((PASS + 1)); }
fail() { echo "FAIL: $1"; FAIL=$((FAIL + 1)); }
finish() { echo "---"; echo "sen-watch-daylog: $PASS passed, $FAIL failed"; [ "$FAIL" -eq 0 ]; exit; }

# shellcheck source=/dev/null
source <(sed -n '/^lineout() {/,/^}/p' "$W")
declare -F lineout >/dev/null && pass "lineout is defined in sen-watch.sh" || { fail "lineout is missing"; finish; }
day() { date +%F; }

# 1. a delivered line is in today's file, timed, with its prefix
D="$TMP/log1"; mkdir -p "$D"
out=$(printf 'hello\nworld\n' | LINEOUT_LOG_DIR="$D" lineout '[x] '); rc=$?
[ "$rc" = 0 ] && [ "$out" = "$(printf '[x] hello\n[x] world')" ] && pass "stdout unchanged with the day log on" \
  || fail "stdout with the log on: rc=$rc out=$out"
f="$D/sen-watch-$(day).log"
if [ -f "$f" ] && [ "$(wc -l < "$f")" = 2 ] && grep -qE '^[0-2][0-9]:[0-5][0-9]:[0-5][0-9] \[x\] hello$' "$f" \
   && grep -qE '^[0-2][0-9]:[0-5][0-9]:[0-5][0-9] \[x\] world$' "$f"; then
  pass "both lines are in sen-watch-<today>.log as HH:MM:SS <prefixed line>"
else fail "day file: $(ls "$D" 2>&1 | tr '\n' ' ') :: $(head -3 "$f" 2>/dev/null | tr '\n' '|')"; fi

# 2. a second writer appends, never replaces
printf 'again\n' | LINEOUT_LOG_DIR="$D" lineout '[y] ' >/dev/null
[ "$(wc -l < "$f" 2>/dev/null)" = 3 ] && grep -q ' \[y\] again$' "$f" && pass "a second writer appends to the same day file" \
  || fail "append: $(wc -l < "$f" 2>/dev/null) lines"

# 3. unset or empty: no file, same stdout
D3="$TMP/log3"; mkdir -p "$D3"
out=$(cd "$D3" && printf 'q\n' | env -u LINEOUT_LOG_DIR bash -c "$(declare -f lineout); lineout '[z] '"); rc=$?
[ "$rc" = 0 ] && [ "$out" = "[z] q" ] && [ -z "$(ls -A "$D3")" ] && pass "LINEOUT_LOG_DIR unset: no file anywhere, stdout unchanged" \
  || fail "unset: rc=$rc out=$out files=$(ls -A "$D3")"
# shellcheck disable=SC1007  # an EMPTY LINEOUT_LOG_DIR for this one command is the case under test
out=$(cd "$D3" && printf 'q\n' | LINEOUT_LOG_DIR= lineout '[z] '); rc=$?
[ "$rc" = 0 ] && [ "$out" = "[z] q" ] && [ -z "$(ls -A "$D3")" ] && pass "LINEOUT_LOG_DIR empty: no file, stdout unchanged" \
  || fail "empty: rc=$rc out=$out files=$(ls -A "$D3")"

# 4. a log that cannot be written costs no delivery
: > "$TMP/notadir"
out=$(printf 'still\n' | LINEOUT_LOG_DIR="$TMP/notadir" lineout '[w] ' 2>"$TMP/e4"); rc=$?
[ "$rc" = 0 ] && [ "$out" = "[w] still" ] && pass "an unwritable log dir: the line is still delivered, rc 0" \
  || fail "unwritable: rc=$rc out=$out err=$(head -2 "$TMP/e4" | tr '\n' '|')"

# 5. a line that was not delivered is not logged (no stdout)
D5="$TMP/log5"; mkdir -p "$D5"
printf 'lost\n' | LINEOUT_LOG_DIR="$D5" lineout '[v] ' >&- 2>/dev/null; r5=$?
n5=$(cat "$D5"/*.log 2>/dev/null | grep -c 'lost')
[ "$r5" != 0 ] && [ "${n5:-0}" = 0 ] && pass "a line whose delivery failed (no stdout) is not in the day file, rc non-zero" \
  || fail "undelivered line logged: n=$n5 rc=$r5"

# 6. a cut line is logged as delivered (cut)
D6="$TMP/log6"; mkdir -p "$D6"
python3 -I -c 'print("y" * 5000)' | LINEOUT_LOG_DIR="$D6" LINEOUT_MAX=100 lineout '[c] ' > "$TMP/o6"
got=$(cut -d' ' -f2- "$D6/sen-watch-$(day).log" 2>/dev/null)
[ -n "$got" ] && [ "$got" = "$(cat "$TMP/o6")" ] && pass "a cut line is logged exactly as it was delivered" \
  || fail "cut line: log=${got:0:40}... out=$(head -c 40 "$TMP/o6")"

# 7. sen-watch.sh sets the default (repo scratch/lead/sen-watch) and honours an empty override
line=$(grep -m1 '^export LINEOUT_LOG_DIR=' "$W")
if [ -z "$line" ]; then fail "sen-watch.sh has no 'export LINEOUT_LOG_DIR=' line"; else
  def=$(cd "$ROOT/scripts" && env -u SEN_WATCH_LOG_DIR bash -c "$line; printf '%s' \"\$LINEOUT_LOG_DIR\"" 2>&1)
  case "$def" in */scratch/lead/sen-watch) pass "default day-log dir is <repo>/scratch/lead/sen-watch" ;; *) fail "default: '$def'" ;; esac
  # shellcheck disable=SC1007  # an EMPTY SEN_WATCH_LOG_DIR is the case under test
  off=$(cd "$ROOT/scripts" && SEN_WATCH_LOG_DIR= bash -c "$line; printf '[%s]' \"\$LINEOUT_LOG_DIR\"" 2>&1)
  [ "$off" = "[]" ] && pass "SEN_WATCH_LOG_DIR= (empty) turns the day log off" || fail "empty override: $off"
  own=$(cd "$ROOT/scripts" && SEN_WATCH_LOG_DIR=/x/y bash -c "$line; printf '%s' \"\$LINEOUT_LOG_DIR\"" 2>&1)
  [ "$own" = "/x/y" ] && pass "SEN_WATCH_LOG_DIR names the dir" || fail "override: $own"
fi
finish
