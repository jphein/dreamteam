#!/usr/bin/env bash
# dreamteam — tests/test-sen-watch-lineatomic-control.sh: the line-atomic test's race CONTROL tells "blind" from "busy".
#
# tests/test-sen-watch-lineatomic.sh proves its race is real with a CONTROL: the old sed -u writer must lose lines in
# the same race. Under a full tests/run.sh on a busy host the old writer sometimes lost nothing (whole=6000 bad=0), and
# the control called the whole test blind and failed it, though alone it was green every time. What is pinned here,
# driving that test with stubs (no real load, no real race needed):
#   • a busy host (stubbed load) and an old writer that loses nothing: the control says "not measured (load N)" and
#     does NOT fail the test;
#   • a host at rest (stubbed load) and an old writer that loses nothing: the control still FAILS ("would not see the
#     race"), because a blind instrument at rest is a real red;
#   • a busy host and a NEW writer that loses lines: the real checks still fail, whatever the load.
# Stubs: a `sed` first on PATH that, only for the control's exact `sed -u 's/^/[p] /'`, prefixes each line under one
# shared lock, so the two racing writers never interleave (it loses nothing); every other sed call goes to the real one.
# LINEATOMIC_LOADAVG (a file read in place of /proc/loadavg), LINEATOMIC_NPROC, LINEATOMIC_W (the script under test)
# and LINEATOMIC_ONLY=race (stop after the race section) are that test's own seams.
#
# Run standalone:  bash tests/test-sen-watch-lineatomic-control.sh
set -uo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
T="$ROOT/tests/test-sen-watch-lineatomic.sh"
TMP="$(mktemp -d)"; trap 'rm -rf "$TMP"' EXIT
PASS=0; FAIL=0
pass() { echo "PASS: $1"; PASS=$((PASS + 1)); }
fail() { echo "FAIL: $1"; FAIL=$((FAIL + 1)); }

# --- the stubs -------------------------------------------------------------------------------------------------
REAL_SED="$(command -v sed)"
mkdir -p "$TMP/bin"
cat > "$TMP/bin/sed" <<EOT
#!/usr/bin/env bash
if [ "\$#" = 2 ] && [ "\$1" = -u ] && [ "\$2" = 's/^/[p] /' ]; then
  exec python3 -I -c 'import fcntl, os, sys
lk = os.open(sys.argv[1], os.O_RDWR | os.O_CREAT, 0o600)
for line in sys.stdin.buffer:
    b = b"[p] " + line if line.endswith(b"\n") else b"[p] " + line + b"\n"
    fcntl.flock(lk, fcntl.LOCK_EX)
    while b:
        b = b[os.write(1, b):]
    fcntl.flock(lk, fcntl.LOCK_UN)' "$TMP/sed.lock"
fi
exec "$REAL_SED" "\$@"
EOT
chmod 755 "$TMP/bin/sed"
printf '7.50 7.20 6.90 9/900 12345\n' > "$TMP/load-busy"
printf '0.10 0.08 0.05 1/300 12345\n' > "$TMP/load-rest"
# a sen-watch.sh whose lineout drops every 50th line and writes long lines in pieces (a writer that is NOT line-atomic)
python3 -I - "$ROOT/scripts/sen-watch.sh" "$TMP/sen-watch-lossy.sh" <<'PY'
import re, sys
s = open(sys.argv[1]).read()
lossy = "lineout() {\n  awk -v p=\"$1\" 'NR % 50 != 0 { printf \"%s\", p; fflush(); print; fflush() }'\n}\n"
t, n = re.subn(r"(?ms)^lineout\(\) \{\n.*?^\}\n", lambda m: lossy, s, count=1)
assert n == 1, "no lineout() block"
open(sys.argv[2], "w").write(t)
PY

run_t() {  # run_t <out> <env…>: the line-atomic test under the given environment; its rc in $TMP/<out>.rc
  local o=$1; shift
  env "$@" bash "$T" > "$TMP/$o" 2>&1; echo $? > "$TMP/$o.rc"
}

# --- 1. busy host, the old writer loses nothing: not measured, not failed --------------------------------------
run_t busy PATH="$TMP/bin:$PATH" LINEATOMIC_LOADAVG="$TMP/load-busy" LINEATOMIC_NPROC=8 LINEATOMIC_ONLY=race
grep -q 'CONTROL: not measured (load 7.50 on 8 CPUs' "$TMP/busy" \
  && pass "busy host, lossless old writer: the control says 'not measured (load 7.50 on 8 CPUs …)'" \
  || fail "busy host: no 'not measured' line :: $(grep CONTROL "$TMP/busy")"
! grep -q '^FAIL: CONTROL' "$TMP/busy" && [ "$(cat "$TMP/busy.rc")" = 0 ] \
  && pass "busy host, lossless old writer: the test does not fail (rc 0)" \
  || fail "busy host: rc $(cat "$TMP/busy.rc") :: $(grep -E '^FAIL' "$TMP/busy" | head -3)"
grep -q '^PASS: two writers of 6000-byte lines through lineout' "$TMP/busy" \
  && pass "busy host: the real checks still ran and passed" || fail "busy host: the real checks did not run :: $(tail -3 "$TMP/busy")"

# --- 2. host at rest, the old writer loses nothing: still a real red -------------------------------------------
run_t rest PATH="$TMP/bin:$PATH" LINEATOMIC_LOADAVG="$TMP/load-rest" LINEATOMIC_NPROC=8 LINEATOMIC_ONLY=race
grep -q '^FAIL: CONTROL: the old sed -u writer lost nothing here, so this test would not see the race' "$TMP/rest" \
  && [ "$(cat "$TMP/rest.rc")" != 0 ] \
  && pass "host at rest, lossless old writer: the control FAILS (rc $(cat "$TMP/rest.rc")): a blind instrument at rest" \
  || fail "host at rest: the control did not fail (rc $(cat "$TMP/rest.rc")) :: $(grep CONTROL "$TMP/rest")"
grep -q 'load 0.10 on 8 CPUs' "$TMP/rest" && pass "host at rest: the red names the load it read" \
  || fail "host at rest: the red does not name the load :: $(grep CONTROL "$TMP/rest")"

# --- 3. busy host, a new writer that loses lines: the real checks fail whatever the load ------------------------
run_t lossy LINEATOMIC_W="$TMP/sen-watch-lossy.sh" LINEATOMIC_LOADAVG="$TMP/load-busy" LINEATOMIC_NPROC=8 LINEATOMIC_ONLY=race
grep -q '^FAIL: long lines: ' "$TMP/lossy" && grep -q '^FAIL: short lines: ' "$TMP/lossy" && [ "$(cat "$TMP/lossy.rc")" != 0 ] \
  && pass "busy host, lossy new writer: the real checks fail (rc $(cat "$TMP/lossy.rc"))" \
  || fail "busy host, lossy new writer: not failed (rc $(cat "$TMP/lossy.rc")) :: $(grep -E '^(PASS|FAIL): (two|long|short)' "$TMP/lossy" | head -4)"

echo "---"; echo "$PASS passed, $FAIL failed"; [ "$FAIL" -eq 0 ]
