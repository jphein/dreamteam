#!/usr/bin/env bash
# dreamteam tests — the watch-once dedupe test under induced slowness (row 13119c1f, train 85f412f9).
# Case 24 of tests/test-watch-once-dedupe.sh ran watch-once.sh under a fixed `timeout 20` and read the empty output of a
# run the bound killed as a dedupe failure: load alone turned it red, and the rc/err files went with the temp dir.
# This test runs that suite with a python3 shim first on PATH that touches ONE run only (case 24's second, found by its
# line in $STUB_LINES) and only its die-with-parent call (the watch itself):
#   stall: the watch never starts (it sleeps past any bound): the suite must name a TIMEOUT, not an empty result, and
#          keep that run's rc (124) and err after it exits;
#   empty: the watch ends at once with no line (watch-once exit 1): the suite must name "no event line", not a timeout.
# Control: with no shim the suite passes and keeps nothing.
# WOD_TEST: the suite under test (default this repo's). The red run points it at the old suite.
set -uo pipefail
HERE="$(cd "$(dirname "$0")/.." && pwd)"
SUITE="${WOD_TEST:-$HERE/tests/test-watch-once-dedupe.sh}"
T="$(mktemp -d)"
trap 'rm -rf "$T"' EXIT
PASS=0; FAIL=0
ok()  { PASS=$((PASS+1)); echo "PASS: $1"; }
bad() { FAIL=$((FAIL+1)); echo "FAIL: $1"; [ -n "${2:-}" ] && echo "      got: $2"; }

REAL_PY="$(command -v python3)" || { echo "no python3"; exit 1; }
mkdir -p "$T/shim"
cat > "$T/shim/python3" <<EOF
#!/usr/bin/env bash
# only the watch of case 24's second run; every other python3 call is the real one
if [ -n "\${STUB_LINES:-}" ] && grep -qF 'ctx 84% → go' "\$STUB_LINES" 2>/dev/null; then
  for a in "\$@"; do
    case "\$a" in
      */die-with-parent.py)
        case "\${WOB_MODE:-}" in
          stall) exec sleep 600 ;;
          empty) exit 0 ;;
        esac ;;
    esac
  done
fi
exec "$REAL_PY" "\$@"
EOF
chmod +x "$T/shim/python3"

# suite <name> [mode]: run the suite (bound 3 s where it takes one), its output to $T/<name>.out, rc to $T/<name>.rc,
# its kept files under $T/<name>.keep
suite() {
  local name=$1 mode=${2:-}
  mkdir -p "$T/$name.keep"
  if [ -n "$mode" ]; then
    WOB_MODE="$mode" PATH="$T/shim:$PATH" WO_BOUND=3 WO_KEEP_DIR="$T/$name.keep" bash "$SUITE" > "$T/$name.out" 2>&1
  else
    WO_KEEP_DIR="$T/$name.keep" bash "$SUITE" > "$T/$name.out" 2>&1
  fi
  echo $? > "$T/$name.rc"
}

# 1. control: no shim, the suite passes and leaves nothing kept
suite green
[ "$(cat "$T/green.rc")" = 0 ] && ok "1: with no induced slowness the suite passes" || bad "1: with no induced slowness the suite passes" "rc=$(cat "$T/green.rc"): $(grep -E '^(FAIL|TIMEOUT)' "$T/green.out" | head -3)"
[ -z "$(ls -A "$T/green.keep")" ] && ok "2: a green suite keeps no files" || bad "2: a green suite keeps no files" "$(ls -A "$T/green.keep")"

# 3-6. stall: the run is killed at the bound
suite stall stall
[ "$(cat "$T/stall.rc")" != 0 ] && ok "3: a run killed at the bound fails the suite" || bad "3: a run killed at the bound fails the suite" "rc 0"
grep -qE '^TIMEOUT: .*rc 124' "$T/stall.out" && ok "4: the killed run is named a TIMEOUT (rc 124)" || bad "4: the killed run is named a TIMEOUT (rc 124)" "$(grep -E '24:' "$T/stall.out" | head -2)"
grep -E '^FAIL: 24' -A2 "$T/stall.out" | grep -q 'timed out' && ok "5: case 24's failure says its run timed out, not that it printed nothing" || bad "5: case 24's failure says its run timed out" "$(grep -E '^FAIL: 24' -A2 "$T/stall.out")"
kept_rc=$(grep -rlx 124 "$T/stall.keep" --include='*.rc' 2>/dev/null | sed -n 1p)
[ -n "$kept_rc" ] && [ -f "${kept_rc%.rc}.err" ] && ok "6: the killed run's rc (124) and err outlive the suite's temp dir" || bad "6: the killed run's rc and err are kept" "$(ls -R "$T/stall.keep" | head -5)"

# 7-9. empty: the watch ends with no line: an empty result, not a timeout
suite empty empty
[ "$(cat "$T/empty.rc")" != 0 ] && ok "7: an empty result fails the suite" || bad "7: an empty result fails the suite" "rc 0"
grep -qE '^TIMEOUT:' "$T/empty.out" && bad "8: an empty result is not named a timeout" "$(grep -E '^TIMEOUT:' "$T/empty.out" | head -2)" || ok "8: an empty result is not named a timeout"
grep -E '^FAIL: 24' -A2 "$T/empty.out" | grep -q 'no event line (rc 1)' && ok "9: case 24's failure says the watch ended with no event line (rc 1)" || bad "9: case 24's failure says no event line (rc 1)" "$(grep -E '^FAIL: 24' -A2 "$T/empty.out")"

echo "watch-once dedupe bound: $PASS passed, $FAIL failed"
[ "$FAIL" = 0 ]
