#!/usr/bin/env bash
# dreamteam tests — tests/test-watch-orphans.sh is hermetic in fact, not only in intent. It must pass:
#   1. under a RELATIVE TMPDIR. A gate job ran it with TMPDIR=../tmp: mktemp -d gave a relative $T, every fake path
#      (HOME, PATH, the follower-shaped lock holder) broke once a script or the holder changed directory, the holder
#      never took the lock, and l1/l2 read as "exit 124, not 4" and "a watch was started", a product failure that was
#      the harness's own;
#   2. beside a live watch of the SAME tree. watch-once.sh refuses a second watch whose command line is
#      "bash <its tree>/scripts/watch-once.sh sen"; run from the tree the lead's live watch runs from, the test's own
#      watches were refused (exit 3) and c1 read "the watch did not start on a free lock". The stand-in here is a
#      process that only sleeps, its command line set to that shape; it is ended by its pid.
# Each case runs ONE case of test-watch-orphans.sh (WO_ONLY), so a red names the cause it is about.
set -uo pipefail
HERE="$(cd "$(dirname "$0")/.." && pwd)"
ROOT="${WO_ROOT:-$HERE}"
T="$(cd "$(mktemp -d)" && pwd)"
DECOY=""
trap '[ -n "$DECOY" ] && kill "$DECOY" 2>/dev/null; rm -rf "$T"' EXIT INT TERM
PASS=0; FAIL=0
ok()  { PASS=$((PASS+1)); echo "PASS: $1"; }
bad() { FAIL=$((FAIL+1)); echo "FAIL: $1"; [ -n "${2:-}" ] && echo "      got: $2"; }
sum() { grep -v '^PASS' "$1" | grep -v ' Killed ' | head -8 | cut -c1-200 | tr '\n' ' '; }

# --- 1: a relative TMPDIR ----------------------------------------------------------------------------------------------
mkdir -p "$T/rel/tmp" "$T/rel/cwd"
( cd "$T/rel/cwd" && WO_ONLY='^l1$' TMPDIR=../tmp timeout 300 bash "$ROOT/tests/test-watch-orphans.sh" ) > "$T/rel.log" 2>&1; rc=$?
[ "$rc" = 0 ] && grep -q '^watch-orphans: 5 passed, 0 failed$' "$T/rel.log" \
  && ok "relative TMPDIR: l1 passes (the gone-path holder holds the lock, watch-once refuses with 4)" \
  || bad "relative TMPDIR: l1 rc=$rc" "$(sum "$T/rel.log")"
left=$(find "$T/rel/tmp" -mindepth 1 -maxdepth 1 | wc -l)
[ "$left" = 0 ] && ok "relative TMPDIR: the run leaves nothing in it" || bad "relative TMPDIR: $left entries left in it"

# --- 2: a live watch of the same tree ----------------------------------------------------------------------------------
perl -e '$0 = "bash $ARGV[0]/scripts/watch-once.sh sen"; sleep 600' "$ROOT" &
DECOY=$!
# Wait for the REWRITTEN command line: the original `perl -e '...watch-once.sh...'` already contains "watch-once",
# so waiting on that word ended the loop before perl ran the assignment (3 of 3 runs red under the heavy-run lock).
for _ in $(seq 1 50); do [ "$(tr '\0' ' ' < "/proc/$DECOY/cmdline" 2>/dev/null)" = "bash $ROOT/scripts/watch-once.sh sen " ] && break; sleep 0.1; done
if [ "$(tr '\0' ' ' < "/proc/$DECOY/cmdline" 2>/dev/null)" = "bash $ROOT/scripts/watch-once.sh sen " ]; then
  ok "the stand-in for a live watch of this tree runs (pid $DECOY)"
  ( cd "$T" && WO_ONLY='^c1$' timeout 300 bash "$ROOT/tests/test-watch-orphans.sh" ) > "$T/live.log" 2>&1; rc=$?
  [ "$rc" = 0 ] && grep -q '^watch-orphans: 2 passed, 0 failed$' "$T/live.log" \
    && ok "beside a live watch of the same tree: c1 passes (the test's watches are its own)" \
    || bad "beside a live watch of the same tree: c1 rc=$rc" "$(sum "$T/live.log")"
  alive=0; [ -d "/proc/$DECOY" ] && alive=1
  [ "$alive" = 1 ] && ok "the stand-in is not touched by the run" || bad "the stand-in was ended by the run"
else
  bad "the stand-in did not take the command line shape" "$(tr '\0' ' ' < "/proc/$DECOY/cmdline" 2>/dev/null)"
fi
kill "$DECOY" 2>/dev/null; DECOY=""

echo "watch-orphans-harness: $PASS passed, $FAIL failed"
[ "$FAIL" -eq 0 ]
