#!/usr/bin/env bash
# dreamteam tests — scripts/host/lanehost-prune (the root orchestrator of the lane-host prune; xreview r2 of #667):
# what it does as ROOT (getuid patched: the child environment is built, every seam ignored, every user-mode step wrapped
# in setpriv with every capability set emptied, never for root, the acceptance flag root's only), the /proc scan's
# rules on a fake /proc (unreadable = blind whatever the name; zombie, gone, kernel thread exe not; nothing seen = blind;
# the real /proc must show the scan itself), and the lock opened without following a symlink or blocking on a fifo.
# The installer and the acceptance script: tests/test-lanehost-prune-install.sh. End to end: test-lanehost-cache-prune.sh.
set -uo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
TMP="$(mktemp -d)"; trap 'chmod -R u+rwx "$TMP" 2>/dev/null; rm -rf "$TMP"' EXIT
out=$(python3 -I "$ROOT/tests/lanehost_prune_unit.py" "$ROOT/scripts/host/lanehost-prune" "$TMP" 2>&1); rc=$?
pass=$(printf '%s\n' "$out" | grep -c '^PASS: '); fail=$(printf '%s\n' "$out" | grep -c '^FAIL: ')
printf '%s\n' "$out" | head -80
[ "$pass" -ge 15 ] || { echo "FAIL: only $pass unit checks passed (15 expected): the module did not load or a check is missing"; fail=$((fail+1)); }
echo "--- $pass passed, $fail failed"
[ "$rc" = 0 ] && [ "$fail" = 0 ]
