#!/usr/bin/env bash
# scripts/heavy-run.sh: a WAITING client costs no CPU (Sen 2026-12-26 16:2x, friction row 5f7e122, nyx's read of 16:20: 32 waiters on gpu0 and 23 on gpu1
# each forked 20-27 times a second, 3.5-4 cores per gate host, about 45% of gpu0's load, slowing every gate the queue held). The cause: every queued
# waiter woke every HEAVY_RUN_QPOLL (2 s) and rescanned the queue, one python3 per live ticket, twice a look: O(n) forks a look, O(n squared) for n waiters.
# The wait is now a BLOCKING flock on the slot lock (zero CPU; the kernel wakes it when a holder ends) with a jittered fallback look no faster than 30 s.
# Covers, with the DEFAULT poll settings: (1) six waiters behind a holder start no python3 and burn almost no CPU over a window; (2) a release wakes the
# waiters at once (three queued jobs all run within seconds, not one fallback interval each: a bare "raise the poll to 30 s" is not a fix); (3) the
# queue order is kept; (4) the same with two slots. WAITCPU_SCRIPT runs the cases against another copy (tests/perturb-heavy-run-wait-cpu.sh).
set -uo pipefail
R="$(cd "$(dirname "$0")/.." && pwd)"; S="${WAITCPU_SCRIPT:-$R/scripts/heavy-run.sh}"
pass=0; fail=0
ok()  { echo "PASS: $*"; pass=$((pass + 1)); }
bad() { echo "FAIL: $*"; fail=$((fail + 1)); }
T=$(mktemp -d "${XDG_RUNTIME_DIR:-$HOME/.cache}/test-heavy-waitcpu.XXXXXX") || { echo "FAIL: mktemp"; exit 1; }
BGS=()
cleanup() { local p i; for i in 0 1 2 3 4 5 6 7 8 9; do touch "$T/rel.$i" 2>/dev/null; done; for p in "${BGS[@]}"; do kill "$p" 2>/dev/null; done; wait 2>/dev/null; rm -rf -- "$T"; }
trap cleanup EXIT
REALPY=$(command -v python3)
mkdir -p -- "$T/cwd" "$T/shim" && cd -- "$T/cwd" || { echo "FAIL: cd"; exit 1; }
export HOME="$T/home"; mkdir -p "$HOME/.cache"
printf '#!/bin/sh\nprintf "Type\\next4\\n"\n' > "$T/shim/df"; chmod +x "$T/shim/df"
# python3 shim: one line per start, then the real python3
printf '#!/bin/sh\necho x >> %s\nexec %s "$@"\n' "$T/pystarts" "$REALPY" > "$T/shim/python3"; chmod +x "$T/shim/python3"
export PATH="$T/shim:$PATH"
export HEAVY_RUN_LOCK="$T/lock" HEAVY_RUN_SMALL_LOCK="$T/small.lock" HEAVY_RUN_LONG_LOCK="$T/long.lock"
unset HEAVY_RUN_POLL HEAVY_RUN_QPOLL LANE LANE_TMP_BASE LANE_TMP_ALLOW_TMPFS AGENT_MAIL_FROM ASK_WHO CLAUDECODE HEAVY_RUN_HOST_SLOTS HEAVY_RUN_MAX_HOLD HEAVY_RUN_MEMINFO HEAVY_RUN_LANE_CAP
export HEAVY_RUN_SLOTS=1 HEAVY_RUN_MEM_FLOOR_MB=0 HEAVY_RUN_MIN_FREE_GB=0 HEAVY_RUN_CONFIG=/nonexistent/config.json HEAVY_RUN_HOSTS="gate-a gate-b" HEAVY_RUN_JOBLOG="$T/jobs.log"
export HEAVY_RUN_LANE_CAP=0              # the lane cap is not under test here
waitfor() { local _i; for _i in $(seq 1 600); do eval "$1" && return 0; sleep 0.05; done; return 1; }
bg() { "$@" & BGS+=($!); LASTPID=$!; }
job() { printf 'touch %q; while [ ! -e %q ]; do sleep 0.1; done' "$T/st.$1" "$T/rel.$1"; }
quick() { printf 'echo %s >> %q; touch %q' "$1" "$T/order" "$T/st.$1"; }
reset() { local p i; for i in 0 1 2 3 4 5 6 7 8 9; do touch "$T/rel.$i"; done; for p in "${BGS[@]}"; do wait "$p" 2>/dev/null; done; BGS=(); rm -f "$T"/st.* "$T"/rel.* "$T"/err.* "$T/order" "$T/pystarts"; }
cpu_ticks() { local p=$1 f; f=$(sed 's/^.*) //' "/proc/$p/stat" 2>/dev/null) || { echo 0; return; }; set -- $f; echo $(( ${12} + ${13} + ${14} + ${15} )); }   # utime stime cutime cstime

# 1. six waiters behind one holder: no python3 start and almost no CPU over a window (default poll settings)
bg bash "$S" --wait 120 --who holder -- bash -c "$(job 0)" 2> "$T/err.0"
waitfor "[ -e '$T/st.0' ]" || bad "the holder did not start"
W=()
for i in 1 2 3 4 5 6; do bg bash "$S" --wait 120 --who "w$i" -- bash -c "$(job "$i")" 2> "$T/err.$i"; W+=("$LASTPID"); sleep 0.2; done
for i in 1 2 3 4 5 6; do waitfor "grep -q 'waiting up to' '$T/err.$i' 2>/dev/null" || bad "waiter $i never said it was waiting"; done
sleep 1; : > "$T/pystarts"; b=0; for p in "${W[@]}"; do b=$((b + $(cpu_ticks "$p"))); done
sleep 10
starts=$(wc -l < "$T/pystarts"); a=0; for p in "${W[@]}"; do a=$((a + $(cpu_ticks "$p"))); done; used=$((a - b))
[ "$starts" -le 6 ] && ok "six waiters over 10 s started $starts python3 (a poll every 2 s would start about 100)" || bad "six waiters started $starts python3 in 10 s: still polling"
[ "$used" -le 15 ] && ok "six waiters burned $used clock ticks of CPU in 10 s (limit 15; the old poll burns well over 100)" || bad "six waiters burned $used clock ticks of CPU in 10 s"
reset

# 2. a release wakes the queue at once: three quick jobs behind a holder all run within seconds, in arrival order, with the default fallback interval
bg bash "$S" --wait 120 --who holder -- bash -c "$(job 0)" 2> "$T/err.0"
waitfor "[ -e '$T/st.0' ]" || bad "the holder did not start"
for i in 1 2 3; do bg bash "$S" --wait 120 --who "w$i" -- bash -c "$(quick "$i")" 2> "$T/err.$i"; sleep 0.3; done
for i in 1 2 3; do waitfor "grep -q 'waiting up to' '$T/err.$i' 2>/dev/null" || bad "waiter $i never said it was waiting"; done
sleep 2; t0=$SECONDS; touch "$T/rel.0"
waitfor "[ -e '$T/st.1' ] && [ -e '$T/st.2' ] && [ -e '$T/st.3' ]" && ok "a release ran all three queued jobs ($((SECONDS - t0)) s after it): no waiter sat out a fallback interval" || bad "the queued jobs did not all run after the release (a 30 s fallback per step would show here)"
[ "$((SECONDS - t0))" -le 12 ] && ok "all three within 12 s of the release" || bad "the chain took $((SECONDS - t0)) s"
[ "$(tr '\n' ' ' < "$T/order" 2>/dev/null)" = "1 2 3 " ] && ok "the queue order is kept: 1 2 3" || bad "the order was: $(tr '\n' ' ' < "$T/order" 2>/dev/null)"
reset

# 3. two slots: two holders, three waiters; one holder ends and the oldest waiter takes the slot at once
export HEAVY_RUN_SLOTS=2
bg bash "$S" --wait 120 --who h1 -- bash -c "$(job 8)" 2> "$T/err.8"; bg bash "$S" --wait 120 --who h2 -- bash -c "$(job 9)" 2> "$T/err.9"
waitfor "[ -e '$T/st.8' ] && [ -e '$T/st.9' ]" || bad "the two holders did not start"
W2=(); for i in 1 2 3; do bg bash "$S" --wait 120 --who "w$i" -- bash -c "$(quick "$i")" 2> "$T/err.$i"; W2+=("$LASTPID"); sleep 0.3; done
for i in 1 2 3; do waitfor "grep -q 'waiting up to' '$T/err.$i' 2>/dev/null" || bad "waiter $i never said it was waiting"; done
sleep 2; : > "$T/pystarts"; sleep 6; s2=$(wc -l < "$T/pystarts")
[ "$s2" -le 6 ] && ok "three waiters behind two slots started $s2 python3 in 6 s" || bad "three waiters behind two slots started $s2 python3 in 6 s"
b2=0; for p in "${W2[@]}"; do b2=$((b2 + $(cpu_ticks "$p"))); done; sleep 6; a2=0; for p in "${W2[@]}"; do a2=$((a2 + $(cpu_ticks "$p"))); done
[ "$((a2 - b2))" -le 15 ] && ok "three waiters behind two slots burned $((a2 - b2)) clock ticks in 6 s (limit 15)" || bad "three waiters behind two slots burned $((a2 - b2)) clock ticks in 6 s"
t0=$SECONDS; touch "$T/rel.8"
waitfor "[ -e '$T/st.1' ] && [ -e '$T/st.2' ] && [ -e '$T/st.3' ]" && ok "with two slots, a release ran the queue ($((SECONDS - t0)) s)" || bad "two slots: the queued jobs did not run after a release"
[ "$((SECONDS - t0))" -le 25 ] && ok "two slots: all three within 25 s of the release (a slot it did not watch is noticed within a 5 s slice)" || bad "two slots: the chain took $((SECONDS - t0)) s"
[ "$(tr '\n' ' ' < "$T/order" 2>/dev/null)" = "1 2 3 " ] && ok "two slots: the order is kept" || bad "two slots: the order was $(tr '\n' ' ' < "$T/order" 2>/dev/null)"
reset
export HEAVY_RUN_SLOTS=1

# 4. a FREE lock with an older live ticket that never takes it (a stopped process) is not a wake: the waiter does not spin
sleep 300 & SP=$!; BGS+=($SP)
st=$(sed 's/^.*) //' "/proc/$SP/stat" | awk '{print $20}')
mkdir -p -m 700 "$T/lock.queue"; printf 'who=stalled class=heavy\n' > "$T/lock.queue/$(printf '%020d' $(( $(date +%s%N) - 10000000000 ))).$SP.$st"
bg bash "$S" --wait 120 --who w -- bash -c "$(quick 1)" 2> "$T/err.1"; SW=$LASTPID
waitfor "grep -q 'waiting up to' '$T/err.1' 2>/dev/null" || bad "the waiter behind a stalled ticket never said it was waiting"
sleep 1; : > "$T/pystarts"; sleep 6; s4=$(wc -l < "$T/pystarts")
[ "$s4" -le 40 ] && ok "a free lock with a stalled older ticket: $s4 python3 starts in 6 s (a bare return would spin into the hundreds)" || bad "a free lock with a stalled older ticket: $s4 python3 starts in 6 s: spinning"
kill "$SW" 2>/dev/null; kill "$SP" 2>/dev/null; wait "$SW" "$SP" 2>/dev/null; rm -rf "$T/lock.queue" "$T/pystarts" "$T/st.1" "$T/order"

# 5. the --wait deadline still ends a waiter on time with the default fallback (the block is clamped to the time left)
bg bash "$S" --wait 120 --who holder -- bash -c "$(job 0)" 2> "$T/err.0"
waitfor "[ -e '$T/st.0' ]" || bad "the holder did not start"
t0=$SECONDS; bash "$S" --wait 3 --who late -- bash -c "$(quick 1)" 2> "$T/err.1"; rc=$?; el=$((SECONDS - t0))
[ "$rc" = 75 ] && [ "$el" -le 8 ] && [ ! -e "$T/st.1" ] && ok "a --wait 3 waiter behind a holder gave up with 75 after $el s and never ran CMD" || bad "a --wait 3 waiter: rc $rc after $el s (want 75 within 8 s)"
reset

echo "heavy-run wait cpu: $pass passed, $fail failed"; [ "$fail" = 0 ]
