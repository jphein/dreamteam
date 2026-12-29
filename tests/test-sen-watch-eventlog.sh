#!/usr/bin/env bash
# dreamteam — tests/test-sen-watch-eventlog.sh: every line sen-watch delivers is also kept in a dated file, so a lead that
# resumes after a compaction can re-read what the watch said.
#
# Friction row 2026-11-24 (sen): the lead's Monitors report "output at tasks/<id>.output", but no such file exists; their
# events arrive only as notifications. lineout is the ONE writer every sen-watch line goes through
# (test-sen-watch-lineatomic.sh), so it also appends each line it delivered to $SEN_WATCH_EVENTLOG_DIR/<YYYY-MM-DD>.log,
# stamped HH:MM:SS, as one write. What is pinned:
#   • the lines reach stdout unchanged AND the day's log, stamped, in order, the count exact;
#   • two concurrent writers: every log line whole (one write each), the count exact;
#   • a line that could not be delivered (the reader is gone) is not logged: the log is what the Monitor got;
#   • a log dir that cannot be written never costs a delivery (rc 0, stdout complete);
#   • unset SEN_WATCH_EVENTLOG_DIR: no log, delivery unchanged;
#   • sen-watch.sh exports SEN_WATCH_EVENTLOG_DIR (default $STATE/events) and prunes only its own <date>.log files past
#     SEN_WATCH_EVENTLOG_DAYS (default 14): never a directory, never below the top level, the window honoured;
#   • one write per log line, COUNTED (os.open/os.write wrapped), not inferred from a race;
#   • the dispatch watch's DOWN line, every one-line background loop that prints, and the python3-missing line all
#     reach the log (r1 B1: a bare printf reached stdout only).
# ISOLATION: lineout is cut out of the script; the REAL function runs. No network.
#
# Run standalone:  bash tests/test-sen-watch-eventlog.sh
set -uo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
W="$ROOT/scripts/sen-watch.sh"
TMP="$(mktemp -d)"; trap 'rm -rf "$TMP"' EXIT
PASS=0; FAIL=0
pass() { echo "PASS: $1"; PASS=$((PASS + 1)); }
fail() { echo "FAIL: $1"; FAIL=$((FAIL + 1)); }
source <(sed -n '/^lineout() {/,/^}/p' "$W")
declare -F lineout >/dev/null && pass "lineout is defined in sen-watch.sh" || { fail "lineout is missing"; echo "$PASS passed, $FAIL failed"; exit 1; }
day() { date +%F; }

# 1. delivered and logged
EV="$TMP/ev1"; mkdir -p "$EV"
out=$(printf 'alpha\nbeta\ngamma\n' | SEN_WATCH_EVENTLOG_DIR="$EV" lineout '[t] ')
[ "$out" = $'[t] alpha\n[t] beta\n[t] gamma' ] && pass "stdout is unchanged" || fail "stdout changed: $out"
log="$EV/$(day).log"
if [ -f "$log" ]; then
  n=$(wc -l < "$log"); bad=$(grep -cvE '^[0-9]{2}:[0-9]{2}:[0-9]{2} \[t\] (alpha|beta|gamma)$' "$log")
  [ "$n" = 3 ] && [ "$bad" = 0 ] && pass "the day's log holds the 3 lines, each stamped HH:MM:SS" || fail "log: $n lines, $bad malformed"
  [ "$(sed -E 's/^[0-9:]{8} //' "$log" | tr '\n' ' ')" = "[t] alpha [t] beta [t] gamma " ] && pass "log order is delivery order" || fail "log order"
  m=$(stat -c %a "$log"); [ "$m" = 600 ] && pass "the log is 0600" || fail "log mode $m"
else
  fail "no log file $log"
fi

# 2. two writers: every log line whole
EV="$TMP/ev2"; mkdir -p "$EV"
{ ( python3 -I -c 'print("\n".join("A " + "x" * 3000 + " END" for _ in range(500)))' | SEN_WATCH_EVENTLOG_DIR="$EV" lineout '[p] ' ) &
  ( python3 -I -c 'print("\n".join("B " + "y" * 3000 + " END" for _ in range(500)))' | SEN_WATCH_EVENTLOG_DIR="$EV" lineout '[p] ' ) & wait; } > /dev/null
log="$EV/$(day).log"
n=$( [ -f "$log" ] && wc -l < "$log" || echo 0 ); whole=$( [ -f "$log" ] && grep -cE '^[0-9:]{8} \[p\] (A x{3000}|B y{3000}) END$' "$log" || echo 0 )
[ "$n" = 1000 ] && [ "$whole" = 1000 ] && pass "two writers of 3000-byte lines: 1000 log lines, all whole" || fail "concurrent log: $n lines, $whole whole"

# 3. not delivered, not logged
EV="$TMP/ev3"; mkdir -p "$EV"
python3 -I -c 'import sys
for i in range(200000): sys.stdout.write("line %d\n" % i)' 2>/dev/null | SEN_WATCH_EVENTLOG_DIR="$EV" lineout '[d] ' 2>/dev/null | head -n 5 > "$TMP/head.out"
got=$( [ -f "$EV/$(day).log" ] && wc -l < "$EV/$(day).log" || echo 0 )
[ "$got" -ge 5 ] && [ "$got" -lt 200000 ] && pass "a closed reader: only delivered lines are logged ($got of 200000)" || fail "closed reader: $got logged"

# 3b. exact: the reader is closed before the first write, so nothing is delivered and nothing may be logged
EV="$TMP/ev3b"; mkdir -p "$EV"; export -f lineout
rc=$(SEN_WATCH_EVENTLOG_DIR="$EV" python3 -I -c 'import os, subprocess
r, w = os.pipe(); os.close(r)
print(subprocess.run(["bash", "-c", "printf \"a\\nb\\n\" | lineout \"[d] \""], stdout=w, stderr=subprocess.DEVNULL).returncode)')
got=$( [ -f "$EV/$(day).log" ] && wc -l < "$EV/$(day).log" || echo 0 )
[ "$rc" = 1 ] && [ "$got" = 0 ] && pass "reader closed before the first write: exit 1, 0 lines logged" || fail "closed-first reader: rc=$rc, $got logged"

# 4. an unwritable log dir never costs a delivery
out=$(printf 'one\ntwo\n' | SEN_WATCH_EVENTLOG_DIR="$TMP/no/such/dir/../x" lineout '[u] '; echo "rc=$?")
[ "$out" = $'[u] one\n[u] two\nrc=0' ] && pass "log dir unwritable: both lines delivered, rc 0" || fail "unwritable log dir: $out"
: > "$TMP/afile"
out=$(printf 'one\n' | SEN_WATCH_EVENTLOG_DIR="$TMP/afile" lineout '[u] '; echo "rc=$?")
[ "$out" = $'[u] one\nrc=0' ] && pass "log dir is a file: delivered, rc 0" || fail "log dir is a file: $out"

# 5. unset: no log, same delivery
out=$(printf 'z\n' | env -u SEN_WATCH_EVENTLOG_DIR bash -c "$(declare -f lineout); lineout '[n] '")
[ "$out" = "[n] z" ] && pass "SEN_WATCH_EVENTLOG_DIR unset: delivered as before" || fail "unset: $out"

# 6. the script exports the dir and prunes only its own dated files
grep -qE '^export SEN_WATCH_EVENTLOG_DIR="\$\{SEN_WATCH_EVENTLOG_DIR:-\$STATE/events\}"' "$W" \
  && pass "sen-watch.sh exports SEN_WATCH_EVENTLOG_DIR, default \$STATE/events" || fail "sen-watch.sh does not export SEN_WATCH_EVENTLOG_DIR with the \$STATE/events default"
src=$(sed -n '/^eventlog_prune() {/,/^}/p' "$W")
if [ -n "$src" ]; then
  eval "$src"
  P="$TMP/prune"; mkdir -p "$P"
  for f in 2026-01-01.log 2026-01-02.log keep-me.txt 2026-01-03.log.bak; do : > "$P/$f"; touch -d '40 days ago' "$P/$f"; done
  : > "$P/$(day).log"
  SEN_WATCH_EVENTLOG_DIR="$P" SEN_WATCH_EVENTLOG_DAYS=14 eventlog_prune
  left=$(ls "$P" | LC_ALL=C sort | tr '\n' ' ')
  [ "$left" = "2026-01-03.log.bak $(day).log keep-me.txt " ] && pass "prune removes only <YYYY-MM-DD>.log files past the window" || fail "prune left: $left"
  grep -q '^eventlog_prune$\|^eventlog_prune ' "$W" && pass "sen-watch.sh calls eventlog_prune at start" || fail "eventlog_prune is never called"
else
  fail "sen-watch.sh has no eventlog_prune function"
fi

# 7. ONE write per log line, counted (r1 B2: case 2 sees a split write only when two writers happen to interleave, so a
# two-write log survived it in 7 of 20 runs). python3 is shadowed by a function that runs lineout's own program with
# os.open and os.write wrapped: every open of a .log file and every write to it is recorded, in order, so a split write
# is seen on every run, not only on a lost race.
EV="$TMP/ev7"; mkdir -p "$EV"; CNT="$TMP/writes7"
WRAP='import os, sys
src, cnt = sys.argv[1], os.environ["LINEOUT_COUNT"]
real_open, real_write, real_close = os.open, os.write, os.close
logs = set()
def rec(s):
    fd = real_open(cnt, os.O_WRONLY | os.O_APPEND | os.O_CREAT, 0o600)
    try:
        real_write(fd, s.encode())
    finally:
        real_close(fd)
def o(path, flags, *a, **k):
    fd = real_open(path, flags, *a, **k)
    if str(path).endswith(".log"):
        logs.add(fd); rec("O ")
    return fd
def w(fd, b):
    n = real_write(fd, b)
    if fd in logs:
        rec("W %d " % n)
    return n
def c(fd):
    logs.discard(fd); real_close(fd)
os.open, os.write, os.close = o, w, c
sys.argv = ["-c"]
exec(compile(src, "<lineout>", "exec"), {"__name__": "__main__"})'
python3() { if [ "${1:-}" = -I ] && [ "${2:-}" = -c ] && [ -n "${LINEOUT_COUNT:-}" ]; then command python3 -I -c "$WRAP" "$3"; else command python3 "$@"; fi; }
out=$(printf 'one\ntwo\nthree\n' | LINEOUT_COUNT="$CNT" SEN_WATCH_EVENTLOG_DIR="$EV" lineout '[w] ')
unset -f python3
want=$( [ -f "$EV/$(day).log" ] && awk '{ printf "O W %d ", length($0) + 1 }' "$EV/$(day).log" )
got=$(cat "$CNT" 2>/dev/null)
[ "$out" = $'[w] one\n[w] two\n[w] three' ] && [ -n "$want" ] && [ "$got" = "$want" ] \
  && pass "one write per log line, counted: $got" || fail "log writes: got '$got', want '$want' (stdout: $out)"

# 8. r1 B1: the dispatch watch's DOWN line reaches the log, not only stdout. Its loop runs ONCE, as written in the
# script, with ps finding nothing, the hour inside its window and sleep ending the loop.
dl=$(grep -E '^\( lastwarn=""; while true; do ' "$W")
EV="$TMP/ev8"; mkdir -p "$EV"
if [ -n "$dl" ]; then
  out=$( ps() { :; }; date() { if [ "${1:-}" = +%H ]; then echo 12; else command date "$@"; fi; }; sleep() { exit 0; }
         export SEN_WATCH_EVENTLOG_DIR="$EV"; eval "${dl%&}" )
  logged=$( [ -f "$EV/$(day).log" ] && grep -cE '^[0-9:]{8} \[dispatch\] DOWN: ' "$EV/$(day).log" || echo 0 )
  [ "$(grep -c '^\[dispatch\] DOWN: ' <<<"$out")" = 1 ] && [ "$logged" = 1 ] && pass "dispatch DOWN: delivered once and logged once" \
    || fail "dispatch DOWN: stdout '$out', logged $logged"
else
  fail "the dispatch watch loop is not found in sen-watch.sh"
fi

# 9. every one-line background loop that prints sends it through lineout (directly or via emit_seen): a bare printf in one
# reaches stdout and never the log (r1 B1)
bare=$(grep -nE '^\(.*\) &$' "$W" | grep -E '\b(printf|echo)\b' | grep -vE 'lineout|emit_seen' | cut -d: -f1 | tr '\n' ' ')
[ -z "$bare" ] && pass "no background loop prints outside lineout" || fail "background loops printing outside lineout, lines: $bare"

# 10. the one line printed before lineout can run (python3 missing) is logged too
SB="$TMP/nopy"; mkdir -p "$SB"; for c in mkdir touch date; do ln -s "$(command -v "$c")" "$SB/$c"; done
out=$(env -i HOME="$TMP" PATH="$SB" SEN_WATCH_STATE="$TMP/st10" "$BASH" "$W" 2>/dev/null); rc=$?
logged=$( [ -f "$TMP/st10/events/$(day).log" ] && grep -cE '^[0-9:]{8} \[watch\] python3 is missing' "$TMP/st10/events/$(day).log" || echo 0 )
[ "$rc" = 1 ] && [ "${out#\[watch\] python3 is missing}" != "$out" ] && [ "$logged" = 1 ] && pass "python3 missing: said, exit 1, and logged" \
  || fail "python3 missing: rc=$rc out='$out' logged=$logged"

# 11. the prune's three guards (r1 rows: each mutant survived): a directory with a log's name, a log in a subdirectory,
# and the day window itself
if [ -n "$src" ]; then
  P="$TMP/prune2"; mkdir -p "$P/2026-01-04.log" "$P/sub"; : > "$P/sub/2026-01-05.log"
  touch -d '40 days ago' "$P/2026-01-04.log" "$P/sub/2026-01-05.log"
  SEN_WATCH_EVENTLOG_DIR="$P" SEN_WATCH_EVENTLOG_DAYS=14 eventlog_prune
  [ -d "$P/2026-01-04.log" ] && pass "prune keeps a directory named like a log" || fail "prune removed a directory"
  [ -f "$P/sub/2026-01-05.log" ] && pass "prune does not descend into a subdirectory" || fail "prune removed a log in a subdirectory"
  P="$TMP/prune3"; mkdir -p "$P"; : > "$P/2026-01-06.log"; touch -d '40 days ago' "$P/2026-01-06.log"
  SEN_WATCH_EVENTLOG_DIR="$P" SEN_WATCH_EVENTLOG_DAYS=60 eventlog_prune
  [ -f "$P/2026-01-06.log" ] && pass "SEN_WATCH_EVENTLOG_DAYS=60 keeps a 40-day-old log" || fail "the day window is ignored"
fi

echo "---"; echo "$PASS passed, $FAIL failed"; [ "$FAIL" -eq 0 ]
