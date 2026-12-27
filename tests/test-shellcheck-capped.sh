#!/usr/bin/env bash
# dreamteam tests — scripts/shellcheck-capped.sh (TOOLING-FRICTION 8d10c2b, 2026-12-17 13:55: shellcheck 0.11.0 grew
# past 6-7 GB RSS twice on familiar; Sen 14:4x: a capped wrapper, red-first on both paths plus a control).
#
# The stand-in shellcheck is a small python program that allocates STANDIN_ALLOC_MB and records, per run, its argv,
# its cgroup and its RLIMIT_AS. Under an address-space cap a failed allocation exits 251, as GHC's runtime does on
# heap exhaustion (real 0.11.0 measured under ulimit -v: rc 254 "malloc: failed", or 139); a python MemoryError's own
# rc 1 would read as "findings".
#
# Pins: (1) scope path: an allocation past the cap is killed, rc 137, one stderr line naming shellcheck, the cap, the
# mode and the file; the stand-in ran inside a transient run-*.scope. (2) ulimit path (systemd-run absent): same, mode
# ulimit, and the stand-in saw RLIMIT_AS = the cap. (3) controls: under the cap rc 0 on both paths, and shellcheck's
# own rc 1 passes through unchanged with no cap line; argv reaches shellcheck unchanged. (4) auto picks scope when a
# user manager answers, ulimit when systemd-run is absent. (5) no shellcheck -> 127; a malformed cap -> 2.
#
# Hermetic: all files under a mktemp dir. Pins (1) and the scope half of (3) and (4) need a real user manager: they are
# tests/probe-shellcheck-capped-scope.sh, by hand (Flow row 4fc22976). tests/perturb-shellcheck-capped.sh runs this
# suite and that probe against mutants and expects each red.
set -uo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
SUT="${SHELLCHECK_CAPPED_SH:-$ROOT/scripts/shellcheck-capped.sh}"
TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT INT TERM

PASS=0 FAIL=0 SKIP=0
ok() { PASS=$((PASS + 1)); echo "  ok   $1"; }
bad() { FAIL=$((FAIL + 1)); echo "  FAIL $1"; [ -n "${2:-}" ] && echo "$2" | sed 's/^/       /'; }

SI="$TMP/shellcheck"
cat > "$SI" <<'EOF'
#!/usr/bin/env python3
import os, resource, sys
log = os.environ["STANDIN_LOG"]
with open(log, "a") as f:
    cg = open("/proc/self/cgroup").read().strip().splitlines()[-1]
    f.write("argv=%s\ncgroup=%s\nrlimit_as=%s\n" % ("|".join(sys.argv[1:]), cg, resource.getrlimit(resource.RLIMIT_AS)[0]))
mb = int(os.environ.get("STANDIN_ALLOC_MB", "0"))
try:
    if mb:
        b = bytearray(mb * 1024 * 1024)
except MemoryError:
    sys.stderr.write("shellcheck: out of memory (requested %d MB)\n" % mb)
    sys.exit(251)
sys.exit(int(os.environ.get("STANDIN_RC", "0")))
EOF
chmod +x "$SI"
export SHELLCHECK_BIN="$SI" STANDIN_LOG="$TMP/standin.log"

run() {  # run <alloc MB> <standin rc> [env…] -- sets RC, ERR
  local mb="$1" src="$2"; shift 2
  : > "$STANDIN_LOG"
  env STANDIN_ALLOC_MB="$mb" STANDIN_RC="$src" "$@" "$SUT" -S warning "$TMP/target with space.sh" 2>"$TMP/err" >/dev/null
  RC=$?; ERR=$(cat "$TMP/err")
}
: > "$TMP/target with space.sh"

# The scope path (a real transient user scope, MemoryMax) is tests/probe-shellcheck-capped-scope.sh, run by hand:
# tests/run.sh fails any suite that calls systemd-run --user (Flow row 4fc22976).

echo "== ulimit path (systemd-run absent)"
run 600 0 SHELLCHECK_CAP=256M SHELLCHECK_CAP_SYSTEMD_RUN=
if [ "$RC" -eq 137 ]; then ok "over the cap: rc 137"; else bad "over the cap: rc $RC, want 137" "$ERR"; fi
if printf '%s' "$ERR" | grep -q 'shellcheck-capped: shellcheck stopped by the 256M memory cap (ulimit; rc 251): -S warning .*target with space\.sh'; then
  ok "over the cap: one line names shellcheck, the cap, ulimit and the file"; else bad "over the cap: no cap line" "$ERR"; fi
if grep -qx "rlimit_as=$((256 * 1024 * 1024))" "$STANDIN_LOG"; then ok "the stand-in saw RLIMIT_AS = 256M"; else bad "RLIMIT_AS not the cap" "$(cat "$STANDIN_LOG")"; fi
if ! grep -qE '^cgroup=.*/run-[^/]*\.scope$' "$STANDIN_LOG"; then ok "absent systemd-run: no scope"; else bad "a scope without systemd-run" "$(cat "$STANDIN_LOG")"; fi
run 8 0 SHELLCHECK_CAP=256M SHELLCHECK_CAP_SYSTEMD_RUN=
if [ "$RC" -eq 0 ] && [ -z "$ERR" ]; then ok "control: under the cap rc 0, no cap line"; else bad "control under the cap: rc $RC" "$ERR"; fi
run 8 1 SHELLCHECK_CAP=256M SHELLCHECK_CAP_SYSTEMD_RUN=
if [ "$RC" -eq 1 ] && [ -z "$ERR" ]; then ok "control: findings rc 1 passes through"; else bad "findings rc $RC, want 1" "$ERR"; fi
run 8 0 SHELLCHECK_CAP_SYSTEMD_RUN=
if grep -qx "rlimit_as=$((1024 * 1024 * 1024))" "$STANDIN_LOG"; then ok "default cap is 1G"; else bad "default cap not 1G" "$(cat "$STANDIN_LOG")"; fi

echo "== usage errors"
run 0 0 SHELLCHECK_BIN="$TMP/nope" SHELLCHECK_CAP_SYSTEMD_RUN=
if [ "$RC" -eq 127 ] && printf '%s' "$ERR" | grep -q 'no runnable shellcheck'; then ok "no shellcheck: 127"; else bad "no shellcheck: rc $RC" "$ERR"; fi
run 0 0 SHELLCHECK_CAP=lots SHELLCHECK_CAP_SYSTEMD_RUN=
if [ "$RC" -eq 2 ] && [ ! -s "$STANDIN_LOG" ]; then ok "malformed cap: 2, shellcheck not run"; else bad "malformed cap: rc $RC" "$ERR"; fi

echo "test-shellcheck-capped: $PASS passed, $FAIL failed, $SKIP skipped"
[ "$FAIL" -eq 0 ]
