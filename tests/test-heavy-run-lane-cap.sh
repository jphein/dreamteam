#!/usr/bin/env bash
# scripts/heavy-run.sh per-lane running cap (Sen 2026-12-24 12:39, Flow row 61837b19: one lane ran SIX units at once on serialhub, load 72,
# and the plan's JP-facing gate waited two hours). A lane (the --who name) may have at most HEAVY_RUN_LANE_CAP (default 2) units RUNNING on
# this host, across the heavy, small and long classes; a submit above it waits without a slot or a place ahead of other lanes, and runs
# when one of the lane's units ends. Covers: 3 submits give 2 running and 1 queued, a finish releases the next; another lane is not held; the
# cap is per host and counts all classes; HEAVY_RUN_LANE_CAP 1 / 3 / 0 (off); a bad value is 22; a wait that runs out is 75 with CMD never run
# and the lane cap named; a stale holder file (dead pid) is not a running unit; the waiting submit holds no slot and is not counted.
# LANE_CAP_SCRIPT runs these cases against another copy of the script (tests/perturb-heavy-run-lane-cap.sh).
set -uo pipefail
R="$(cd "$(dirname "$0")/.." && pwd)"; S="${LANE_CAP_SCRIPT:-$R/scripts/heavy-run.sh}"
pass=0; fail=0
ok()  { echo "PASS: $*"; pass=$((pass + 1)); }
bad() { echo "FAIL: $*"; fail=$((fail + 1)); }
T=$(mktemp -d "${XDG_RUNTIME_DIR:-$HOME/.cache}/test-heavy-lanecap.XXXXXX") || { echo "FAIL: mktemp"; exit 1; }
BGS=()
cleanup() { [ "$BASHPID" = "$$" ] || return 0; local p i; for i in 1 2 3 4 5 6 7 8 9 91 92 93 94; do touch "$T/rel.$i" 2>/dev/null; done; for p in "${BGS[@]}"; do kill "$p" 2>/dev/null; done; wait 2>/dev/null; rm -rf -- "$T"; }
trap cleanup EXIT
mkdir -p -- "$T/cwd" && cd -- "$T/cwd" || { echo "FAIL: cd"; exit 1; }
export HOME="$T/home"; mkdir -p "$HOME/.cache" "$T/dfshim"
printf '#!/bin/sh\nprintf "Type\\next4\\n"\n' > "$T/dfshim/df"; chmod +x "$T/dfshim/df"; export PATH="$T/dfshim:$PATH"
export HEAVY_RUN_LOCK="$T/lock" HEAVY_RUN_SMALL_LOCK="$T/small.lock" HEAVY_RUN_LONG_LOCK="$T/long.lock" HEAVY_RUN_POLL=1 HEAVY_RUN_QPOLL=1
unset LANE LANE_TMP_BASE LANE_TMP_ALLOW_TMPFS AGENT_MAIL_FROM ASK_WHO CLAUDECODE HEAVY_RUN_HOST_SLOTS HEAVY_RUN_MAX_HOLD HEAVY_RUN_MEMINFO HEAVY_RUN_LANE_CAP
export HEAVY_RUN_SLOTS=4                 # more slots than the cap: only the lane cap can hold a third job
export HEAVY_RUN_MEM_FLOOR_MB=0 HEAVY_RUN_MIN_FREE_GB=0 HEAVY_RUN_CONFIG=/nonexistent/config.json HEAVY_RUN_HOSTS="gate-a gate-b" HEAVY_RUN_JOBLOG="$T/jobs.log"
export HEAVY_RUN_SMALL_SLOTS=1   # one small slot whatever this host's overlay says (test-heavy-run-small-slots.sh covers more)
export HEAVY_RUN_MAX_LOAD=0 HEAVY_RUN_MAX_PAYLOAD=0   # the admission cap is test-heavy-run-admit.sh's; here the host's load and units never decide
export HEAVY_RUN_QPOLL_MIN=1   # a test seam: the 30 s floor between queue looks is test-heavy-run-admit.sh's
waitfor() { local _i; for _i in $(seq 1 400); do eval "$1" && return 0; sleep 0.05; done; return 1; }
bg() { "$@" & BGS+=($!); }
# job N: marks it started, then waits for its release file
job() { printf 'touch %q; while [ ! -e %q ]; do sleep 0.1; done' "$T/st.$1" "$T/rel.$1"; }
reset() { local p i; for i in 1 2 3 4 5 6 7 8 9 91 92 93 94; do touch "$T/rel.$i"; done; for p in "${BGS[@]}"; do wait "$p" 2>/dev/null; done; BGS=(); rm -f "$T"/st.* "$T"/rel.* "$T"/err.*; }
# neg N: job N was held by the lane cap: its own stderr says so (a deterministic sign, no clock), and it has NOT started
neg() { waitfor "grep -q 'lane cap' '$T/err.$1' 2>/dev/null" && [ ! -e "$T/st.$1" ]; }
J() { bg bash "$S" --wait 60 --who "${WHO:-lane1}" ${CLS:-} -- bash -c "$(job "$1")" 2> "$T/err.$1"; }

# 1. three submits: 2 running + 1 queued; a finish releases the next
J 1; J 2; waitfor "[ -e '$T/st.1' ] && [ -e '$T/st.2' ]" && ok "the first two submits of a lane run at once" || bad "two did not start"
J 3
neg 3 && ok "the third submit is queued, not running (2 running, cap 2): it says lane cap and has not started" || bad "the third was not held by the lane cap"
touch "$T/rel.1"
waitfor "[ -e '$T/st.3' ]" && ok "a finish releases the next: the third starts when one of the two ends" || bad "the third never started after a finish"
reset

# 2. another lane is not held by this lane's cap
J 1; J 2; waitfor "[ -e '$T/st.1' ] && [ -e '$T/st.2' ]"; WHO=other J 4
waitfor "[ -e '$T/st.4' ]" && ok "another lane's job runs while lane1 is at its cap" || bad "another lane was held by lane1's cap"
reset

# 3. all classes count: one heavy + one small running = two
CLS="--small" J 1; sleep 1; J 2; waitfor "[ -e '$T/st.1' ] && [ -e '$T/st.2' ]" && ok "a small and a heavy unit of one lane run together" || bad "small+heavy did not start"
J 3
neg 3 && ok "the cap counts the small class too: a third unit (heavy) is queued" || bad "third ran beside small+heavy"
reset

# 4. the cap is a setting
export HEAVY_RUN_LANE_CAP=1
J 1; waitfor "[ -e '$T/st.1' ]"; J 2
neg 2 && ok "HEAVY_RUN_LANE_CAP=1: the second submit waits" || bad "cap 1 let a second run"
reset
export HEAVY_RUN_LANE_CAP=3
J 1; J 2; J 3; waitfor "[ -e '$T/st.1' ] && [ -e '$T/st.2' ] && [ -e '$T/st.3' ]" && ok "HEAVY_RUN_LANE_CAP=3: three run at once" || bad "cap 3 held a third"
J 4
neg 4 && ok "cap 3: the fourth waits" || bad "cap 3 let a fourth run"
reset
export HEAVY_RUN_LANE_CAP=0
J 1; J 2; J 3; waitfor "[ -e '$T/st.1' ] && [ -e '$T/st.2' ] && [ -e '$T/st.3' ]" && ok "HEAVY_RUN_LANE_CAP=0: no cap (three run)" || bad "cap 0 still held a job"
reset
unset HEAVY_RUN_LANE_CAP
for bad_v in x 9 -1 "" 1.5; do
  HEAVY_RUN_LANE_CAP="$bad_v" bash "$S" --wait 0 --who lane1 -- true > "$T/o" 2>&1; rc=$?
  [ "$rc" = 22 ] && ok "HEAVY_RUN_LANE_CAP='$bad_v' is 22 (usage)" || bad "HEAVY_RUN_LANE_CAP='$bad_v': rc $rc"
done

# 5. a wait that runs out: 75, CMD never ran, the lane cap is named
J 1; J 2; waitfor "[ -e '$T/st.1' ] && [ -e '$T/st.2' ]"
bash "$S" --wait 3 --who lane1 -- bash -c "touch '$T/never'" > "$T/o" 2>&1; rc=$?
[ "$rc" = 75 ] && [ ! -e "$T/never" ] && grep -qi 'lane cap' "$T/o" && ok "a wait that runs out is 75, CMD not run, the lane cap is named" || bad "cap timeout: rc $rc $(cat "$T/o")"
grep -q 'lane1 has 2 units running' "$T/o" && grep -q 'cap 2' "$T/o" && ok "the waiting line names the lane, its running count and the cap" || bad "waiting line: $(cat "$T/o")"
reset

# 6. a queued submit holds no slot and is not counted as running: another lane takes a slot beside lane1's two
J 1; J 2; waitfor "[ -e '$T/st.1' ] && [ -e '$T/st.2' ]"; J 3
waitfor "grep -q 'lane cap' '$T/err.3' 2>/dev/null"            # lane1's third job is queued (its ticket exists) BEFORE the other lane submits: no start-up race
WHO=other J 4; WHO=other J 5
waitfor "[ -e '$T/st.4' ] && [ -e '$T/st.5' ]" && ok "a queued submit takes no slot: two other-lane jobs run beside lane1's two" || bad "a queued submit held a slot"
reset

# 7. a stale holder file (dead pid) is not a running unit
printf 'who=lane1 host=h class=heavy pid=999999 start=2026-12-24T00:00:00-0800 slot=1/4 until=01:00 cwd=/ cmd=true\n' > "$T/lock.holder"
printf 'who=lane1 host=h class=heavy pid=999998 start=2026-12-24T00:00:00-0800 slot=2/4 until=01:00 cwd=/ cmd=true\n' > "$T/lock.2.holder"
J 1; waitfor "[ -e '$T/st.1' ]" && ok "two stale holder files (dead pids) are not running units" || bad "stale holders counted"
reset; rm -f "$T/lock.holder" "$T/lock.2.holder"

# 8. Sen 12-24 17:13: the cap is per lane per host ACROSS classes. A lane at two units that submits with --long (the class that has its own idle
#    lock) stays queued: moving a job to --long is no way round the cap
J 1; J 2; waitfor "[ -e '$T/st.1' ] && [ -e '$T/st.2' ]"
CLS="--long" J 3
neg 3 && ok "a lane at 2 units that submits --long stays queued (says lane cap, has not started): --long is no loophole" || bad "a --long submit above the cap started or was not held by the cap"
touch "$T/rel.1"
waitfor "[ -e '$T/st.3' ]" && ok "...and that --long job starts when one of the lane's two ends" || bad "the queued --long job never started after a finish"
reset
# 9. a --long unit counts as a running unit: one heavy + one long running = two, so a third (small) waits
J 1; CLS="--long" J 2; waitfor "[ -e '$T/st.1' ] && [ -e '$T/st.2' ]" && ok "a heavy and a long unit of one lane run together" || bad "heavy+long did not start"
CLS="--small" J 3
neg 3 && ok "the cap counts the long class: heavy + long running, a third (small) unit is queued" || bad "third ran beside heavy+long"
reset

# 10. The 2026-12-26 17:40 rule: one heavy slot per lane per host while ANOTHER lane waits. Two slots: lane x and lane1 hold one each;
#     lane1's second job queues for a slot first, then another lane's job queues behind it. When x ends, lane1 (one unit running) steps
#     aside: the other lane takes the slot, and lane1's second waits, saying why, until its first ends.
export HEAVY_RUN_SLOTS=2
WHO=x J 91; J 1; waitfor "[ -e '$T/st.91' ] && [ -e '$T/st.1' ]"
J 2; waitfor "grep -q 'waiting up to' '$T/err.2' 2>/dev/null"
WHO=other J 4; waitfor "grep -q 'waiting up to' '$T/err.4' 2>/dev/null"
touch "$T/rel.91"
waitfor "[ -e '$T/st.4' ] || [ -e '$T/st.2' ]"
[ -e "$T/st.4" ] && [ ! -e "$T/st.2" ] && ok "another lane waits: lane1 (one unit running) gets no second slot, the other lane's job takes it" \
  || bad "lane1 took a second slot while another lane waited (st.2 $([ -e "$T/st.2" ] && echo yes || echo no), st.4 $([ -e "$T/st.4" ] && echo yes || echo no))"
grep -q 'lane cap: lane1 has 1 units running on this host (cap 1 while another lane waits' "$T/err.2" \
  && ok "the held job says its cap is 1 while another lane waits" || bad "lane-cap-1 line: $(tr '\n' '|' < "$T/err.2")"
touch "$T/rel.1"
waitfor "[ -e '$T/st.2' ]" && ok "...and lane1's second job starts when its first ends" || bad "lane1's second never started"
reset

# 11. a ticket marked "mem" (waiting for memory, or on its own lane cap) is not waiting for a slot: another lane with NO unit running
#     whose only ticket waits for memory does not lower lane1's cap, so lane1 runs two (a slot taken from lane1 would not help it)
export HEAVY_RUN_SLOTS=4
HEAVY_RUN_MEM_FLOOR_MB=9999999 bg bash "$S" --wait 60 --who other --small -- bash -c "$(job 5)" 2> "$T/err.5"
waitfor "grep -q 'waiting for memory' '$T/err.5' 2>/dev/null" || bad "the other lane's small job never waited for memory: $(tr '\n' '|' < "$T/err.5")"
J 1; waitfor "[ -e '$T/st.1' ]"; J 2; waitfor "[ -e '$T/st.1' ] && [ -e '$T/st.2' ]" \
  && ok "another lane's ticket waiting for memory does not lower lane1's cap: lane1 runs two" || bad "a memory-waiting ticket of another lane held lane1 at one"
[ ! -e "$T/st.5" ] && ok "...and that ticket is still waiting for memory (a real waiter, not a finished one)" || bad "the memory waiter ran"
reset

# 11b. (2026-12-30) a job held by its LANE CAP was listed as "waiting for memory ... floor=6144MB" in every line, --probe and --queue, so a
#      host with plenty of memory looked short of it. It is named by what holds it; a real memory waiter beside it still reads as memory.
J 1; J 2; waitfor "[ -e '$T/st.1' ] && [ -e '$T/st.2' ]"
J 3; neg 3 || bad "11b: the third was not held by the lane cap"
export HEAVY_RUN_SLOTS=2                 # both slots taken: another lane's job waits in line and says who else waits
WHO=other J 4; waitfor "grep -q 'waiting up to' '$T/err.4' 2>/dev/null"
grep -q '1 waiting for its lane cap: who=lane1 since=' "$T/err.4" && ! grep -q 'waiting for memory' "$T/err.4" \
  && ok "a lane-cap waiter is named as one in another job's waiting line, never as waiting for memory" || bad "11b waiting line: $(tr '\n' '|' < "$T/err.4" | cut -c1-400)"
qj=$(bash "$S" --queue --json 2>/dev/null)
[ "$(python3 -c 'import json,sys; print([(q["who"], q["memory"], q["lane_cap"]) for q in json.loads(sys.argv[1])["queue"]])' "$qj" 2>&1)" = "[('lane1', False, True), ('other', False, False)]" ] \
  && ok "--queue --json: memory false and lane_cap true for it, both false for a job in line" || bad "11b json: $qj"
reset
export HEAVY_RUN_SLOTS=2
HEAVY_RUN_MEM_FLOOR_MB=9999999 bg bash "$S" --wait 60 --who other --small -- bash -c "$(job 5)" 2> "$T/err.5"
waitfor "grep -q 'waiting for memory' '$T/err.5' 2>/dev/null"
qj=$(bash "$S" --small --queue --json 2>/dev/null)
[ "$(python3 -c 'import json,sys; print([(q["who"], q["memory"], q["lane_cap"]) for q in json.loads(sys.argv[1])["queue"]])' "$qj" 2>&1)" = "[('other', True, False)]" ] \
  && bash "$S" --small --probe 2>&1 | grep -q '1 waiting for memory: who=other floor=9999999MB' \
  && ok "control: a job under its memory floor still reads as waiting for memory" || bad "11b memory control: $qj"
echo "mem who=other floor=0MB since=20:00 on=next" > "$(ls "$T/small.lock.queue"/*)"   # the same live ticket, as one that let the lead's next mark go first
qj=$(bash "$S" --small --queue --json 2>/dev/null)
[ "$(python3 -c 'import json,sys; print([(q["who"], q["memory"], q["lane_cap"]) for q in json.loads(sys.argv[1])["queue"]])' "$qj" 2>&1)" = "[('other', False, False)]" ] \
  && ok "--queue --json: a ticket set aside for the lead's next mark reads as neither memory nor lane cap" || bad "11b next: $qj"
reset
export HEAVY_RUN_SLOTS=4

# 14. a stale ticket (its pid gone) of another lane is no waiter: lane1 runs two beside it
mkdir -p "$T/lock.queue"; sp=$(sh -c 'echo $$')   # the pid of a process that has exited (never a kill of a fresh child: it would run this EXIT trap)
printf 'who=other class=heavy since=2026-12-26T00:00:00-0800\n' > "$T/lock.queue/99999999999999999999.$sp.1"
J 1; waitfor "[ -e '$T/st.1' ]"; J 2; waitfor "[ -e '$T/st.1' ] && [ -e '$T/st.2' ]" && ok "a stale ticket of another lane (pid gone) does not lower lane1's cap" || bad "a stale ticket held lane1 at one"
reset; rm -f "$T/lock.queue/99999999999999999999.$sp.1"

# 12. with nobody else waiting the cap stays 2 (case 1), and HEAVY_RUN_LANE_CAP=0 stays off even while another lane waits
export HEAVY_RUN_SLOTS=2 HEAVY_RUN_LANE_CAP=0
WHO=x J 91; J 1; waitfor "[ -e '$T/st.91' ] && [ -e '$T/st.1' ]"
J 2; waitfor "grep -q 'waiting up to' '$T/err.2' 2>/dev/null"
WHO=other J 4; waitfor "grep -q 'waiting up to' '$T/err.4' 2>/dev/null"
touch "$T/rel.91"
waitfor "[ -e '$T/st.2' ]" && [ ! -e "$T/st.4" ] && ok "HEAVY_RUN_LANE_CAP=0: no cap, so arrival order holds (lane1's second goes first)" || bad "cap 0 still stepped aside"
reset
unset HEAVY_RUN_LANE_CAP; export HEAVY_RUN_SLOTS=4

# 13. lane1 steps aside only for a waiting lane with FEWER units running than lane1: with one unit each and both waiting for a second,
#     a freed slot is taken (arrival order: lane1's second, queued first), never left idle by two lanes each stepping aside
export HEAVY_RUN_SLOTS=3
WHO=x J 91; J 1; WHO=other J 4; waitfor "[ -e '$T/st.91' ] && [ -e '$T/st.1' ] && [ -e '$T/st.4' ]"
J 2; waitfor "grep -q 'waiting up to' '$T/err.2' 2>/dev/null"
WHO=other J 5; waitfor "grep -q 'waiting up to' '$T/err.5' 2>/dev/null"
touch "$T/rel.91"
waitfor "[ -e '$T/st.2' ] || [ -e '$T/st.5' ]" && [ -e "$T/st.2" ] && [ ! -e "$T/st.5" ] \
  && ok "one unit each, both waiting: the freed slot goes to the first in line, not left idle" \
  || bad "equal lanes: st.2 $([ -e "$T/st.2" ] && echo yes || echo no), st.5 $([ -e "$T/st.5" ] && echo yes || echo no)"
reset
# 13b. the same rule from the other side, in the order case 13 cannot see: the other lane's second job is ALREADY waiting for a
#      slot (one unit running, like lane1) when lane1's second arrives. lane1 does not step aside for an equal lane: its job waits
#      in line for a slot like any other and never says "lane cap" (a "<=" in lane_behind would hold it here)
WHO=x J 91; J 1; WHO=other J 4; waitfor "[ -e '$T/st.91' ] && [ -e '$T/st.1' ] && [ -e '$T/st.4' ]"
WHO=other J 5; waitfor "grep -q 'waiting up to' '$T/err.5' 2>/dev/null"
J 2
waitfor "grep -q 'waiting up to' '$T/err.2' 2>/dev/null" && ! grep -q 'lane cap' "$T/err.2" \
  && ok "one unit each, the other lane already waiting: lane1's second waits in line for a slot, no lane cap" \
  || bad "equal lanes, other first: err.2 says: $(tr '\n' ' ' < "$T/err.2" | cut -c1-200)"
reset
export HEAVY_RUN_SLOTS=4

# 15. (incident 2026-12-26 20:0x) the cap check and the slot take are ONE step for a lane: N submits of one lane at cap 1, started
#     together against free slots, run one at a time. Each job records how many of the lane's jobs run as it starts; the peak must be 1,
#     and every job must still run. (Before the lane lock each waiter counted the lane's holder files, then took a free slot, and the
#     holder file came later: waiters that looked in that gap all saw 0 running and all took slots.)
export HEAVY_RUN_SLOTS=4 HEAVY_RUN_LANE_CAP=1
cj() { printf 'mkdir %q; ls -d %q/run.* | wc -l >> %q; sleep 1; rmdir %q; touch %q' "$T/run.$1" "$T" "$T/conc" "$T/run.$1" "$T/st.$1"; }
rm -f "$T/conc"
for i in 1 2 3 4; do bg bash "$S" --wait 120 --who lane1 -- bash -c "$(cj "$i")" 2> "$T/err.$i"; done
waitfor "[ -e '$T/st.1' ] && [ -e '$T/st.2' ] && [ -e '$T/st.3' ] && [ -e '$T/st.4' ]" || waitfor "[ -e '$T/st.1' ] && [ -e '$T/st.2' ] && [ -e '$T/st.3' ] && [ -e '$T/st.4' ]"
peak=$(sort -n "$T/conc" 2>/dev/null | tail -n 1)
[ "$(wc -l < "$T/conc" 2>/dev/null)" = 4 ] && ok "four submits of one lane at cap 1 all ran" || bad "not every submit ran: $(wc -l < "$T/conc" 2>/dev/null) of 4 ($(cat "$T"/err.* | tr '\n' '|' | cut -c1-300))"
[ "$peak" = 1 ] && ok "...one at a time: at most 1 of the lane's jobs ran at once (cap 1, 4 free slots)" || bad "the lane cap did not hold: $peak of the lane's jobs ran at once (cap 1; starts saw: $(tr '\n' ' ' < "$T/conc"))"
reset; unset HEAVY_RUN_LANE_CAP

# 16. (#772 r1 row 2) the lane lock takes a free descriptor: a caller's fd 8 still reaches CMD with the cap on (the default, 2)
rm -f "$T/fd8"
bash "$S" --wait 20 --who lane1 -- bash -c 'echo via-fd8 >&8' 8> "$T/fd8" 2> "$T/err.16"; rc=$?
[ "$rc" = 0 ] && [ "$(cat "$T/fd8" 2>/dev/null)" = via-fd8 ] && ok "a caller's fd 8 reaches CMD with the lane cap on" \
  || bad "the caller's fd 8 was lost with the lane cap on: rc $rc, file [$(cat "$T/fd8" 2>/dev/null)] $(tr '\n' '|' < "$T/err.16" | cut -c1-200)"
rm -f "$T/err.16"

# 17-18. (#772 r1 row 1) races that hold the lane LOCK itself, not only the recount: a recount without the flock (mutant L22) or a
#     lock per class (L23) lets two waiters of one lane in at once. race CAP CLASS... : one submit per CLASS word (heavy, small or
#     long), all started together; each job records how many of the lane's jobs run as it starts. Sets ran and peak (no subshell:
#     the jobs stay in BGS for reset and the EXIT trap).
race() {
  local cap=$1 i=0 c o; shift; rm -f "$T/conc" "$T"/run.*
  for c in "$@"; do i=$((i + 1)); o=""; [ "$c" = heavy ] || o="--$c"
    HEAVY_RUN_LANE_CAP=$cap bg bash "$S" --wait 180 --who lane1 $o -- bash -c "$(cj "r$i")" 2> "$T/err.r$i"
  done
  local all="true"; for c in $(seq 1 "$i"); do all="$all && [ -e '$T/st.r$c' ]"; done
  waitfor "$all" || waitfor "$all" || waitfor "$all" || waitfor "$all"
  ran=$(wc -l < "$T/conc" 2>/dev/null || echo 0); peak=$(sort -n "$T/conc" 2>/dev/null | tail -n 1)
}
race 2 heavy heavy heavy heavy heavy heavy heavy heavy
[ "$ran" = 8 ] && ok "17. eight submits of one lane at cap 2 all ran" || bad "17. not every submit ran: $ran of 8 ($(cat "$T"/err.r* | tr '\n' '|' | cut -c1-300))"
[ "$peak" -le 2 ] 2>/dev/null && ok "...at most 2 of the lane's jobs at once (cap 2, 4 free slots)" || bad "17. the lane cap did not hold: $peak ran at once (cap 2; starts saw: $(tr '\n' ' ' < "$T/conc"))"
reset
race 1 heavy small long heavy small long
[ "$ran" = 6 ] && ok "18. six submits of one lane in three classes at cap 1 all ran" || bad "18. not every submit ran: $ran of 6 ($(cat "$T"/err.r* | tr '\n' '|' | cut -c1-300))"
[ "$peak" = 1 ] && ok "...one at a time across the classes: the lane lock is one per lane, not per class" || bad "18. the lane cap did not hold across classes: $peak ran at once (cap 1; starts saw: $(tr '\n' ' ' < "$T/conc"))"
reset

# 19. the lane lock itself, without a race: the races above let a claim that skips the lock through when its waiters happen not to meet.
#     Here the test holds lane1's lock. A submit of lane1 with free slots must be seen WAITING on that lock (/proc/locks lists a blocked
#     flock with "->"), must not have started, and runs when the lock is let go. Another lane is not held by it.
LK="$T/heavy-lane.lane1.lock"; : >> "$LK"; ino=$(stat -c %i "$LK")
exec 7>>"$LK"; flock -n 7 || bad "19. the test could not take the lane lock"
J 1 7>&-
waitfor "grep -qE -- '-> FLOCK .*:$ino ' /proc/locks" && [ ! -e "$T/st.1" ] && ok "19. a submit waits on its lane's lock while another holds it, not started" \
  || bad "19. the claim did not wait for the lane lock: started=$([ -e "$T/st.1" ] && echo yes || echo no) $(tr '\n' '|' < "$T/err.1" | cut -c1-200)"
WHO=other J 2 7>&-; waitfor "[ -e '$T/st.2' ]" && ok "19. another lane is not held by lane1's lock" || bad "19. lane1's lock held another lane"
exec 7>&-
waitfor "[ -e '$T/st.1' ]" && ok "19. and it starts when the lock is let go" || bad "19. it never started after the lock was let go: $(tr '\n' '|' < "$T/err.1" | cut -c1-200)"
reset

# 20-22. (2027-01-01) a slot freed while the lead's next mark named a lane's ticket, but that lane had one unit running and another lane
#     waited with none: the marked ticket stepped down to cap 1 (set aside on=lane, so it counted nowhere) and an older ticket of
#     another lane took the slot. The marked ticket skips the step-down; it stays under the plain cap, and the lane's other tickets
#     still step down. markj PID WHO: the lead's mark on the live ticket of waiter PID, written as --next writes it.
markj() { local lk=${3:-$T/lock} t; t=$(cd "$lk.queue" 2>/dev/null && ls | grep -E "^[0-9]{20}\.$1\.[0-9]+$"); [ -n "$t" ] || return 1
  printf 'ticket=%s who=%s by=lead at=%s reason=%s\n' "$t" "$2" "$(date +%Y-%m-%dT%H:%M:%S%z)" "lane test" > "$lk.next"; }
qis() { [ "$(bash "$S" ${2:-} --queue --json 2>/dev/null | python3 -I -c 'import json,sys; print([(q["who"], q["lane_cap"], q["next"]) for q in json.load(sys.stdin)["queue"]])' 2>&1)" = "$1" ]; }
export HEAVY_RUN_SLOTS=2
# 20. one unit running, another lane waits with none: the marked ticket is not set aside (--queue --json) and takes the freed slot
WHO=x J 91; J 1; waitfor "[ -e '$T/st.91' ] && [ -e '$T/st.1' ]"
J 2; p2=${BGS[-1]}; waitfor "grep -q 'waiting up to' '$T/err.2' 2>/dev/null"
WHO=other J 4; waitfor "grep -q 'waiting up to' '$T/err.4' 2>/dev/null"
waitfor "grep -q 'lane cap: lane1 has 1 units running on this host (cap 1 while another lane waits' '$T/err.2' 2>/dev/null" || bad "20: lane1's second never stepped down before the mark"
markj "$p2" lane1 || bad "20: no ticket of waiter $p2 to mark"
waitfor "qis \"[('lane1', False, 'lane test'), ('other', False, None)]\"" \
  && ok "20. --queue --json: the marked ticket of a lane with one unit running is not set aside (lane_cap false)" \
  || bad "20. the marked ticket stays set aside: $(bash "$S" --queue --json 2>&1 | cut -c1-300)"
touch "$T/rel.91"
waitfor "[ -e '$T/st.2' ] || [ -e '$T/st.4' ]"
[ -e "$T/st.2" ] && [ ! -e "$T/st.4" ] && ok "20. the marked ticket takes the freed slot although another lane waits with none running" \
  || bad "20. the freed slot went past the mark (st.2 $([ -e "$T/st.2" ] && echo yes || echo no), st.4 $([ -e "$T/st.4" ] && echo yes || echo no))"
reset; rm -f "$T/lock.next"
# 21. the same with two tickets of the lane waiting: only the marked one skips the step-down; the unmarked one stays set aside
WHO=x J 91; J 1; waitfor "[ -e '$T/st.91' ] && [ -e '$T/st.1' ]"
J 2; waitfor "grep -q 'waiting up to' '$T/err.2' 2>/dev/null"
J 3; p3=${BGS[-1]}; waitfor "grep -q 'waiting up to' '$T/err.3' 2>/dev/null"
WHO=other J 4; waitfor "grep -q 'waiting up to' '$T/err.4' 2>/dev/null"
waitfor "grep -q 'cap 1 while another lane waits' '$T/err.2' 2>/dev/null && grep -q 'cap 1 while another lane waits' '$T/err.3' 2>/dev/null" || bad "21: lane1's two waiters never stepped down"
markj "$p3" lane1 || bad "21: no ticket of waiter $p3 to mark"
waitfor "qis \"[('lane1', False, 'lane test'), ('lane1', True, None), ('other', False, None)]\"" \
  && ok "21. only the marked ticket skips the step-down: the lane's unmarked ticket stays set aside (on=lane)" \
  || bad "21. queue: $(bash "$S" --queue --json 2>&1 | cut -c1-300)"
touch "$T/rel.91"
waitfor "[ -e '$T/st.3' ] || [ -e '$T/st.2' ] || [ -e '$T/st.4' ]"
[ -e "$T/st.3" ] && [ ! -e "$T/st.2" ] && [ ! -e "$T/st.4" ] && ok "21. the marked ticket takes the slot; the unmarked one and the other lane's wait" \
  || bad "21. st.3 $([ -e "$T/st.3" ] && echo yes || echo no), st.2 $([ -e "$T/st.2" ] && echo yes || echo no), st.4 $([ -e "$T/st.4" ] && echo yes || echo no)"
reset; rm -f "$T/lock.next"
# 22. at the plain cap (two units running, free slots) the marked ticket still waits: the mark never gives a lane a third unit
export HEAVY_RUN_SLOTS=4
J 1; J 2; waitfor "[ -e '$T/st.1' ] && [ -e '$T/st.2' ]"
J 3; p3=${BGS[-1]}; neg 3 || bad "22: the third was not held by the lane cap"
markj "$p3" lane1 || bad "22: no ticket of waiter $p3 to mark"
sleep 4   # several looks (QPOLL 1 s) with the mark on it
[ ! -e "$T/st.3" ] && ok "22. a marked ticket of a lane at its plain cap (2 running, free slots) does not start" || bad "22. the mark gave the lane a third unit"
touch "$T/rel.1"
waitfor "[ -e '$T/st.3' ]" && ok "22. ...and it starts when one of the lane's two ends" || bad "22. the marked ticket never started after a finish"
reset; rm -f "$T/lock.next"
# 23. the same across classes: the lane's one running unit is a --long one, its marked ticket is --small (the small lock's own mark),
#     and another lane's small ticket waits with none running. The marked small ticket takes the freed small slot (one small slot)
WHO=x CLS=--small J 91; CLS=--long J 1; waitfor "[ -e '$T/st.91' ] && [ -e '$T/st.1' ]"
CLS=--small J 2; p2=${BGS[-1]}; waitfor "grep -q 'waiting up to' '$T/err.2' 2>/dev/null"
WHO=other CLS=--small J 4; waitfor "grep -q 'waiting up to' '$T/err.4' 2>/dev/null"
waitfor "grep -q 'lane cap: lane1 has 1 units running on this host (cap 1 while another lane waits' '$T/err.2' 2>/dev/null" || bad "23: lane1's small ticket never stepped down before the mark"
markj "$p2" lane1 "$T/small.lock" || bad "23: no small ticket of waiter $p2 to mark"
waitfor "qis \"[('lane1', False, 'lane test'), ('other', False, None)]\" --small" \
  && ok "23. a long unit running, the marked small ticket is not set aside (--small --queue --json lane_cap false)" \
  || bad "23. the marked small ticket stays set aside: $(bash "$S" --small --queue --json 2>&1 | cut -c1-300)"
touch "$T/rel.91"
waitfor "[ -e '$T/st.2' ] || [ -e '$T/st.4' ]"
[ -e "$T/st.2" ] && [ ! -e "$T/st.4" ] && ok "23. the marked small ticket takes the freed small slot while the lane's long unit runs" \
  || bad "23. the small slot went past the mark (st.2 $([ -e "$T/st.2" ] && echo yes || echo no), st.4 $([ -e "$T/st.4" ] && echo yes || echo no))"
reset; rm -f "$T/small.lock.next"

echo "heavy-run lane cap: $pass passed, $fail failed"
[ "$fail" = 0 ]
