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
t "service has a timeout that covers a measured 270 s run" bash -c "grep -qx 'TimeoutStartSec=15min' '$SV'"
t "service runs at idle I/O and low CPU priority" bash -c "grep -qx 'Nice=15' '$SV' && grep -qx 'IOSchedulingClass=idle' '$SV'"
echo "open-work unit tests: $pass passed, $fail failed"
[ "$fail" = 0 ]
