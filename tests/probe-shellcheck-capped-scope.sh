#!/usr/bin/env bash
# dreamteam - tests/probe-shellcheck-capped-scope.sh: BY HAND, never under tests/run.sh (Flow row 4fc22976). The scope
# path of scripts/shellcheck-capped.sh against the REAL user manager: an allocation past the cap is killed inside a
# transient run-*.scope (rc 137, one line naming the cap), the controls under the cap, argv unchanged, and auto picking
# the scope when a user manager answers. Moved verbatim from tests/test-shellcheck-capped.sh (its lines 57-77, with
# the harness above them copied as it is); tests/run.sh fails any suite that calls systemd-run --user. Skips, by name,
# where no user manager answers. The stand-in shellcheck allocates up to 400 MB for a moment: run it on a lane host.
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

HAVE_SCOPE=0
SR=$(command -v systemd-run 2>/dev/null || true)
if [ -n "$SR" ] && "$SR" --user --scope -q true >/dev/null 2>&1; then HAVE_SCOPE=1; fi

echo "== scope path (systemd-run --user --scope, MemoryMax)"
if [ "$HAVE_SCOPE" = 1 ]; then
  run 400 0 SHELLCHECK_CAP=64M SHELLCHECK_CAP_MODE=scope
  if [ "$RC" -eq 137 ]; then ok "over the cap: rc 137"; else bad "over the cap: rc $RC, want 137" "$ERR"; fi
  if printf '%s' "$ERR" | grep -q 'shellcheck-capped: shellcheck stopped by the 64M memory cap (scope; rc 137): -S warning .*target with space\.sh'; then
    ok "over the cap: one line names shellcheck, the cap, scope and the file"; else bad "over the cap: no cap line" "$ERR"; fi
  if grep -qE '^cgroup=.*/run-[^/]*\.scope$' "$STANDIN_LOG"; then ok "the stand-in ran inside a transient scope"; else bad "not in a scope" "$(cat "$STANDIN_LOG")"; fi
  run 8 0 SHELLCHECK_CAP=64M SHELLCHECK_CAP_MODE=scope
  if [ "$RC" -eq 0 ] && [ -z "$ERR" ]; then ok "control: under the cap rc 0, no cap line"; else bad "control under the cap: rc $RC" "$ERR"; fi
  run 8 1 SHELLCHECK_CAP=64M SHELLCHECK_CAP_MODE=scope
  if [ "$RC" -eq 1 ] && [ -z "$ERR" ]; then ok "control: findings rc 1 passes through"; else bad "findings rc $RC, want 1" "$ERR"; fi
  if grep -qx 'argv=-S|warning|'"$TMP"'/target with space.sh' "$STANDIN_LOG"; then ok "argv reaches shellcheck unchanged"; else bad "argv changed" "$(cat "$STANDIN_LOG")"; fi
  run 8 0 SHELLCHECK_CAP=64M
  if [ "$RC" -eq 0 ] && grep -qE '^cgroup=.*/run-[^/]*\.scope$' "$STANDIN_LOG"; then ok "auto picks the scope when a user manager answers"; else bad "auto did not use a scope (rc $RC)" "$(cat "$STANDIN_LOG")"; fi
else
  SKIP=$((SKIP + 5)); echo "  skip scope path: no systemd user manager answers here (5 checks)"
fi

echo "probe-shellcheck-capped-scope: $PASS passed, $FAIL failed, $SKIP skipped"
[ "$FAIL" -eq 0 ]
