#!/usr/bin/env bash
# dreamteam tests — the open-work timer units (static: this suite cannot see a host, so "installed and enabled" is a
# CHECK row's job). The schedule is the unit files: daily 07:55, a oneshot service running scripts/open-work.sh.
set -uo pipefail
ROOT="${OPEN_WORK_UNITS_ROOT:-$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)}"
pass=0; fail=0
ok() { pass=$((pass+1)); echo "PASS: $1"; }
bad() { fail=$((fail+1)); echo "FAIL: $1"; }
t() { if "${@:2}" >/dev/null 2>&1; then ok "$1"; else bad "$1"; fi; }
TM="$ROOT/systemd/dreamteam-open-work.timer"; SV="$ROOT/systemd/dreamteam-open-work.service"

t "timer and service exist and are not empty" bash -c "test -s '$TM' && test -s '$SV'"
t "timer fires daily at 07:55" grep -qx 'OnCalendar=\*-\*-\* 07:55:00' "$TM"
t "timer is Persistent (a missed 07:55 runs when the host wakes)" grep -qx 'Persistent=true' "$TM"
t "timer is wanted by timers.target" grep -qx 'WantedBy=timers.target' "$TM"
t "service is a oneshot" grep -qx 'Type=oneshot' "$SV"
t "service runs scripts/open-work.sh from the dreamteam checkout" grep -qx 'ExecStart=/usr/bin/bash %h/Projects/dreamteam/scripts/open-work.sh' "$SV"
t "the script the service runs exists in this repo" test -x "$ROOT/scripts/open-work.sh"
# 2026-12-27: a run still reading at 15 min was stopped by its own unit and left no count; the next day's took 12 min 16 s.
# Twice that is the floor; an hour is the ceiling, so a hung run ends the same morning. One limit line, in whole minutes.
limit() { [ "$(grep -c '^TimeoutStartSec=' "$SV")" = 1 ] && m=$(sed -n 's/^TimeoutStartSec=\([0-9]\{1,3\}\)min$/\1/p' "$SV") && [ -n "$m" ] && [ "$m" -ge 25 ] && [ "$m" -le 60 ]; }
t "service has one timeout, at least twice a measured 12 min 16 s run and at most an hour" limit
# 2026-12-29: the two tree walks were cut by their own 360 s cap inside the 40 min unit. Their budget (OPEN_WORK_WALK_TIMEOUT's
# default in scripts/lib/open_work.py) is read here: both walks at full budget plus 5 min for the other readers fit the unit.
walkfit() { w=$(sed -n 's/^WALK_TIMEOUT = int(os.environ.get("OPEN_WORK_WALK_TIMEOUT", "\([0-9]\{1,5\}\)"))$/\1/p' "$ROOT/scripts/lib/open_work.py") && [ -n "$w" ] && [ "$w" -ge 600 ] && m=$(sed -n 's/^TimeoutStartSec=\([0-9]\{1,3\}\)min$/\1/p' "$SV") && [ -n "$m" ] && [ $((2 * w + 300)) -le $((m * 60)) ]; }
t "the two tree walks each get at least 10 min, and both at full budget plus 5 min fit the unit's timeout" walkfit
t "service runs at idle I/O and low CPU priority" bash -c "grep -qx 'Nice=15' '$SV' && grep -qx 'IOSchedulingClass=idle' '$SV'"
echo "open-work unit tests: $pass passed, $fail failed"
[ "$fail" = 0 ]
