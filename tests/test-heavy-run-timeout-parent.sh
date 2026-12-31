#!/usr/bin/env bash
# scripts/heavy-run.sh started under timeout(1): the limit also counts the wait in the queue, so a run can be killed
# before its job starts, with no result (friction 2026-12-29 12:20; Sen 12-29 12:21: bound the job, never the wait).
# Covers: a run that may wait says so once, by itself, by --host on this host and by --small, and still runs CMD with
# its own status, --summary included (on stderr, not in LOG); nothing is said without timeout, for a limit on CMD, for --wait 0, --probe, --queue or --detach, or
# for heavy-run's own session cap (which runs it under timeout too).
set -uo pipefail
R="$(cd "$(dirname "$0")/.." && pwd)"; S="$R/scripts/heavy-run.sh"
pass=0; fail=0
ok()  { echo "PASS: $*"; pass=$((pass + 1)); }
bad() { echo "FAIL: $*"; fail=$((fail + 1)); }
T=$(mktemp -d "${XDG_RUNTIME_DIR:-$HOME/.cache}/test-heavy-run-tp.XXXXXX") || { echo "FAIL: mktemp"; exit 1; }
trap '[ "$BASHPID" != "$$" ] || rm -rf -- "$T"' EXIT
mkdir -p -- "$T/cwd" "$T/home/.cache" "$T/shim" && cd -- "$T/cwd" || { echo "FAIL: cd to the test's own directory"; exit 1; }
for v in ${!HEAVY_RUN_@}; do unset "$v"; done
unset CLAUDECODE LANE LANE_TMP_BASE LANE_TMP_ALLOW_TMPFS AGENT_MAIL_FROM ASK_WHO
me=$(hostname -s 2>/dev/null || hostname)
export HOME="$T/home" HEAVY_RUN_LOCK="$T/lock" HEAVY_RUN_SMALL_LOCK="$T/small" HEAVY_RUN_POLL=1 HEAVY_RUN_SLOTS=1 HEAVY_RUN_QPOLL=2 \
  HEAVY_RUN_QPOLL_MIN=1 HEAVY_RUN_MEM_FLOOR_MB=0 HEAVY_RUN_MAX_LOAD=0 HEAVY_RUN_MAX_PAYLOAD=0 HEAVY_RUN_MIN_FREE_GB=0 \
  HEAVY_RUN_CONFIG=/nonexistent/config.json HEAVY_RUN_HOSTS="$me" HEAVY_RUN_LANE_HOSTS="$me"
printf '#!/bin/sh\nprintf "Type\\next4\\n"\n' > "$T/shim/df"
printf '#!/bin/sh\nexit 0\n' > "$T/shim/sdrun"; chmod +x "$T/shim/df" "$T/shim/sdrun"; export PATH="$T/shim:$PATH"
W='heavy-run: started under timeout(1)'
# check LABEL WANT-WARNINGS WANT-RC: judge the run whose stderr is $T/e and status $rc
check() { local n; n=$(grep -cF -- "$W" "$T/e")
  [ "$rc" = "$3" ] && [ "$n" = "$2" ] && ok "$1: said $2 time(s), rc $3" || bad "$1: rc $rc (want $3), said $n (want $2): $(head -c 600 "$T/e")"; }

timeout 120 bash "$S" --wait 20 -- bash -c 'exit 7' 2> "$T/e"; rc=$?; check "under timeout, may wait" 1 7
grep -F -- "$W" "$T/e" | grep -q -- '-- timeout SECS CMD' && ok "the line gives the form that limits the job" || bad "no form in: $(grep -F -- "$W" "$T/e")"
timeout 120 bash "$S" --small --wait 20 -- bash -c 'exit 7' 2> "$T/e"; rc=$?; check "--small under timeout" 1 7
timeout 120 bash "$S" --host "$me" --wait 20 -- bash -c 'exit 7' 2> "$T/e"; rc=$?; check "--host (this host) under timeout" 1 7
bash "$S" --wait 20 -- bash -c 'exit 7' 2> "$T/e"; rc=$?; check "no timeout" 0 7
bash "$S" --wait 20 -- timeout 60 bash -c 'exit 7' 2> "$T/e"; rc=$?; check "the limit on CMD" 0 7
timeout 120 bash "$S" --wait 0 -- bash -c 'exit 7' 2> "$T/e"; rc=$?; check "--wait 0 never waits" 0 7
timeout 120 bash "$S" --probe 2> "$T/e"; rc=$?; check "--probe" 0 0
timeout 120 bash "$S" --queue > /dev/null 2> "$T/e"; rc=$?; check "--queue" 0 0
HEAVY_RUN_SYSTEMD_RUN="$T/shim/sdrun" timeout 120 bash "$S" --detach "$T/d.log" -- true 2> "$T/e"; rc=$?; check "--detach returns at once" 0 0
CLAUDECODE=1 HEAVY_RUN_ATTACHED_MAX=60 bash "$S" --wait 20 -- bash -c 'exit 7' 2> "$T/e"; rc=$?; check "its own session cap" 0 7
CLAUDECODE=1 HEAVY_RUN_ATTACHED_MAX=60 timeout 120 bash "$S" --wait 20 -- bash -c 'exit 7' 2> "$T/e"; rc=$?; check "the session cap inside a caller's timeout" 1 7
# --summary runs the script again as its own child, whose parent is not timeout: the first process says it, on stderr (a
# run that is ended while it waits writes no LOG), and stdout stays the one result line
L="$T/s.log"
out=$(timeout 120 bash "$S" --summary "$L" --wait 20 -- bash -c 'exit 7' 2> "$T/e"); rc=$?; check "--summary under timeout" 1 7
[ "$(printf '%s\n' "$out" | wc -l)" = 1 ] && [[ "$out" == "heavy-run: "*" exit 7 in "*" log $L" ]] && ok "--summary: stdout is still the one line" || bad "summary stdout: [$out]"
grep -qF -- "$W" "$L" && bad "--summary: said again in LOG" || ok "--summary: not said again in LOG"
out=$(CLAUDECODE=1 HEAVY_RUN_ATTACHED_MAX=60 timeout 120 bash "$S" --summary "$L" --wait 20 -- bash -c 'exit 7' 2> "$T/e"); rc=$?; check "--summary with the session cap under timeout" 1 7
out=$(timeout 120 bash "$S" --host "$me" --summary "$L" --wait 20 -- bash -c 'exit 7' 2> "$T/e"); rc=$?; check "--summary with --host (this host) under timeout" 1 7
out=$(bash "$S" --summary "$L" --wait 20 -- bash -c 'exit 7' 2> "$T/e"); rc=$?; check "--summary, no timeout" 0 7
out=$(timeout 120 bash "$S" --summary "$L" --wait 0 -- bash -c 'exit 7' 2> "$T/e"); rc=$?; check "--summary --wait 0 never waits" 0 7
[ "$(grep -cF -- "$W" "$L")" = 0 ] && ok "--summary: LOG never holds the line" || bad "LOG holds the line"
echo "== $pass passed, $fail failed"
[ "$fail" -eq 0 ]
