#!/usr/bin/env bash
# scripts/heavy-run.sh gate capacity (2026-12-20: one lane held every gate host while other lanes queued): N slots per host, a hold cap, the perturb bar.
# Covers: two slots run two jobs at once and a third waits; slots come from HEAVY_RUN_SLOTS, else this host's entry in
# HEAVY_RUN_HOST_SLOTS, else 1; a bad count is 22; each slot names its holder (slot=K/N until=HH:MM) and the waiting
# line names every holder; waiters keep arrival order across slots; --probe counts free slots against the queue; a
# job's leftover process never holds its slot; an older copy's raw flock on the lock counts as slot 1; a symlinked slot
# lock is refused; the hold cap ends the whole job (124, said, the lock freed), 0 means no cap and a small job has none;
# TERM to the wrapper reaches the job's whole process group; a perturbation or mutant run aimed at a gate host is 22
# with CMD not run (by name, by a job script's non-comment line, by --host auto or a listed --host), and runs anywhere
# else; small jobs keep one slot whatever HEAVY_RUN_SLOTS says; a small job starts only at or above the memory floor
# (default 6144 MB): under it it waits, starts when memory returns, is 75 with CMD not run when it never does, an
# unreadable meminfo holds it, --probe --small says busy, 0 turns the floor off, and a heavy job never checks it.
set -uo pipefail
R="$(cd "$(dirname "$0")/.." && pwd)"; S="$R/scripts/heavy-run.sh"
pass=0; fail=0
ok()  { echo "PASS: $*"; pass=$((pass + 1)); }
bad() { echo "FAIL: $*"; fail=$((fail + 1)); }
T=$(mktemp -d "${XDG_RUNTIME_DIR:-$HOME/.cache}/test-heavy-cap.XXXXXX") || { echo "FAIL: mktemp"; exit 1; }
BGS=()
cleanup() { local p; for p in "${BGS[@]}"; do kill "$p" 2>/dev/null; done; wait 2>/dev/null; rm -rf -- "$T"; }
trap cleanup EXIT
mkdir -p -- "$T/cwd" && cd -- "$T/cwd" || { echo "FAIL: cd"; exit 1; }
export HEAVY_RUN_LOCK="$T/lock" HEAVY_RUN_POLL=1 HEAVY_RUN_QPOLL=1
export HOME="$T/home"; mkdir -p "$HOME/.cache" "$T/dfshim"
printf '#!/bin/sh\nprintf "Type\\next4\\n"\n' > "$T/dfshim/df"; chmod +x "$T/dfshim/df"; export PATH="$T/dfshim:$PATH"
unset LANE LANE_TMP_BASE LANE_TMP_ALLOW_TMPFS AGENT_MAIL_FROM ASK_WHO CLAUDECODE HEAVY_RUN_SLOTS HEAVY_RUN_HOST_SLOTS HEAVY_RUN_MAX_HOLD HEAVY_RUN_MEMINFO
export HEAVY_RUN_MEM_FLOOR_MB=0   # section 9 sets the floor; elsewhere the host's memory never decides
export HEAVY_RUN_HOSTS="gate-a gate-b"   # this host is not a gate host unless a case says so
ME=$(hostname -s 2>/dev/null || hostname); ME=${ME%%.*}
L="$T/lock"
waitfor() { local _i; for _i in $(seq 1 200); do eval "$1" && return 0; sleep 0.05; done; return 1; }
bg() { "$@" & BGS+=($!); }

# 1. two slots: two jobs at once, the third waits for one to end
export HEAVY_RUN_SLOTS=2
bg bash "$S" --wait 30 --who s1 -- bash -c "touch '$T/a1'; sleep 3"
bg bash "$S" --wait 30 --who s2 -- bash -c "touch '$T/a2'; sleep 3"
waitfor "[ -e '$T/a1' ] && [ -e '$T/a2' ]" && ok "two slots: two jobs run at once" || bad "two slots: both did not start"
grep -q '^who=s[12] .* slot=1/2 until=[0-9][0-9]:[0-9][0-9] cwd=' "$L.holder" && grep -q '^who=s[12] .* slot=2/2 until=[0-9][0-9]:[0-9][0-9] cwd=' "$L.2.holder" \
  && ok "each slot's holder line: slot=K/N until=HH:MM" || bad "slot holder lines: $(cat "$L.holder" "$L.2.holder" 2>&1)"
t0=$SECONDS
bash "$S" --wait 30 --who s3 -- bash -c "touch '$T/a3'" 2> "$T/e1"; rc=$?
el=$((SECONDS - t0))
[ $rc -eq 0 ] && [ -e "$T/a3" ] && [ $el -ge 1 ] && ok "third job waited for a slot (${el}s) and ran" || bad "third job: rc $rc after ${el}s"
grep -q 'waiting up to 30s (2 heavy jobs at once on this host): who=s.* slot=.*; who=s.* slot=' "$T/e1" && ok "waiting line names both holders" || bad "waiting line: $(cat "$T/e1")"
wait; BGS=()
[ ! -e "$L.holder" ] && [ ! -e "$L.2.holder" ] && ok "holder files gone after" || bad "holder files left"

# 2. the count: HEAVY_RUN_SLOTS, else this host's entry in HEAVY_RUN_HOST_SLOTS, else 1; bad counts are 22
unset HEAVY_RUN_SLOTS
both() {   # $1 = env assignment list; prints "together" when two jobs overlapped, "apart" when not
  rm -f "$T/o1" "$T/o2" "$T/o1e" "$T/o2e"
  env "$@" bash "$S" --wait 30 -- bash -c "touch '$T/o1'; sleep 2; touch '$T/o1e'" & local p=$!
  waitfor "[ -e '$T/o1' ]"
  env "$@" bash "$S" --wait 30 -- bash -c "[ -e '$T/o1e' ] || touch '$T/o2'"
  wait $p
  [ -e "$T/o2" ] && echo together || echo apart
}
[ "$(both HEAVY_RUN_HOST_SLOTS="$ME=2")" = together ] && ok "this host's entry in HEAVY_RUN_HOST_SLOTS: 2 slots" || bad "host table not read"
[ "$(both HEAVY_RUN_HOST_SLOTS="other-host=2")" = apart ] && ok "a host not in the table: 1 slot" || bad "a host not in the table ran two"
[ "$(both HEAVY_RUN_HOST_SLOTS="$ME=2" HEAVY_RUN_SLOTS=1)" = apart ] && ok "HEAVY_RUN_SLOTS overrides the table" || bad "HEAVY_RUN_SLOTS ignored"
gdef=$(sed -n 's/.*HEAVY_RUN_HOST_SLOTS-\([^}]*\)}.*/\1/p' "$S" | head -n 1)
[ "$gdef" = "serialhub=2 gpu0=2 gpu1=2" ] && ok "default table: serialhub=2 gpu0=2 gpu1=2" || bad "default table: $gdef"
for v in 0 9 x 2a; do
  HEAVY_RUN_SLOTS=$v bash "$S" --wait 5 -- touch "$T/ran2" 2>/dev/null; rc=$?
  [ $rc -eq 22 ] && [ ! -e "$T/ran2" ] && ok "slots '$v': 22, CMD not run" || bad "slots '$v': rc $rc"
done

# 3. arrival order across slots: with both slots held, the first waiter gets the first freed slot
export HEAVY_RUN_SLOTS=2
bg bash "$S" --wait 30 --who h1 -- sleep 2
bg bash "$S" --wait 30 --who h2 -- sleep 6
waitfor "[ -s '$L.holder' ] && [ -s '$L.2.holder' ]"
bg bash "$S" --wait 30 --who w1 -- bash -c "date +%s.%N > '$T/w1'; sleep 3"
sleep 0.5
bg bash "$S" --wait 30 --who w2 -- bash -c "date +%s.%N > '$T/w2'"
waitfor "[ -e '$T/w1' ]" && ok "first waiter ran when a slot freed" || bad "first waiter never ran"
[ ! -e "$T/w2" ] && ok "second waiter still waits (one slot was free)" || bad "second waiter jumped in beside the first"
wait; BGS=()
[ -e "$T/w2" ] && ok "second waiter ran later" || bad "second waiter never ran"

# 4. --probe: free while more slots are free than tickets queued
bash "$S" --probe > "$T/p0"; rc=$?
[ $rc -eq 0 ] && grep -q 'free (2 of 2 slots)' "$T/p0" && ok "probe: free (2 of 2 slots)" || bad "probe idle: rc $rc $(cat "$T/p0")"
bg bash "$S" --wait 30 --who p1 -- sleep 3
waitfor "[ -s '$L.holder' ] || [ -s '$L.2.holder' ]"
bash "$S" --probe > "$T/p1"; rc=$?
[ $rc -eq 0 ] && grep -q 'free (1 of 2 slots)' "$T/p1" && ok "probe: one held, free (1 of 2)" || bad "probe one held: rc $rc $(cat "$T/p1")"
bg bash "$S" --wait 30 --who p2 -- sleep 3
waitfor "[ -s '$L.holder' ] && [ -s '$L.2.holder' ]"
bash "$S" --probe > "$T/p2"; rc=$?
[ $rc -eq 75 ] && grep -q 'busy: who=p' "$T/p2" && ok "probe: both held, 75 naming the holders" || bad "probe both held: rc $rc $(cat "$T/p2")"
wait; BGS=()

# 5. a job's leftover never holds its slot; an older copy's raw flock counts as slot 1; a symlinked slot is refused
bash "$S" --wait 10 -- bash -c "sleep 4 & touch '$T/j5'" ; rc=$?
[ $rc -eq 0 ] && bash "$S" --wait 0 -- true && bash "$S" --probe | grep -q 'free (2 of 2 slots)' && ok "a leftover process holds no slot" || bad "a leftover holds a slot"
flock "$L" sleep 3 & BGS+=($!)
sleep 0.3
bash "$S" --wait 0 --who n5 -- bash -c "cat '$L.2.holder' > '$T/h5'" 2>/dev/null; rc=$?
[ $rc -eq 0 ] && grep -q '^who=n5 .* slot=2/2 ' "$T/h5" && ok "an older copy's flock on the lock is slot 1; slot 2 still runs" || bad "raw flock: rc $rc $(cat "$T/h5" 2>/dev/null)"
bash "$S" --wait 0 -- true 2> "$T/e5"; rc=$?
[ $rc -eq 0 ] && ok "slot 2 free again after" || bad "slot 2 after: rc $rc"
wait; BGS=()
rm -f "$L.2"; ln -s "$T/elsewhere" "$L.2"
bash "$S" --wait 0 -- touch "$T/ran5" 2> "$T/e5b"; rc=$?
[ $rc -eq 22 ] && [ ! -e "$T/ran5" ] && [ ! -e "$T/elsewhere" ] && ok "a symlinked slot lock: 22, target untouched" || bad "symlinked slot: rc $rc"
rm -f "$L.2"

# 6. the hold cap
unset HEAVY_RUN_SLOTS
t0=$SECONDS
HEAVY_RUN_MAX_HOLD=2 bash "$S" --wait 10 -- bash -c "sleep 30 & echo \$! > '$T/c6'; sleep 30" 2> "$T/e6"; rc=$?
el=$((SECONDS - t0))
[ $rc -eq 124 ] && ok "hold cap: 124" || bad "hold cap: rc $rc"
[ $el -le 12 ] && ok "hold cap: ended in ${el}s" || bad "hold cap took ${el}s"
grep -q 'stopped at the hold cap (2s, HEAVY_RUN_MAX_HOLD)' "$T/e6" && ok "hold cap: said" || bad "hold cap message: $(cat "$T/e6")"
c=$(cat "$T/c6" 2>/dev/null); waitfor "! kill -0 ${c:-1} 2>/dev/null" && [ -n "$c" ] && ok "hold cap: the job's whole tree ended" || bad "hold cap: a child ($c) still runs"
bash "$S" --wait 0 -- true && ok "hold cap: the lock is free after" || bad "hold cap: lock held after"
HEAVY_RUN_MAX_HOLD=0 bash "$S" --wait 10 -- bash -c 'sleep 2; exit 3'; rc=$?
[ $rc -eq 3 ] && ok "HEAVY_RUN_MAX_HOLD=0: no cap, CMD's status" || bad "no cap: rc $rc"
HEAVY_RUN_MAX_HOLD=1 bash "$S" --wait 10 --who q6 -- bash -c "cat '$L.holder' > '$T/h6'; exit 5"; rc=$?
[ $rc -eq 5 ] && ok "a short job under the cap keeps its status" || bad "short under cap: rc $rc"
gcap=$(sed -n 's/.*HEAVY_RUN_MAX_HOLD:-\([0-9]*\)}.*/\1/p' "$S" | head -n 1)
[ "$gcap" = 3600 ] && ok "default hold cap 3600 s" || bad "default cap: $gcap"
HEAVY_RUN_SMALL_LOCK="$T/small" HEAVY_RUN_MAX_HOLD=1 bash "$S" --small --wait 10 -- bash -c "cat '$T/small.holder' > '$T/h6s'; sleep 2; exit 6" 2>/dev/null; rc=$?
[ $rc -eq 6 ] && ok "a small job has no hold cap" || bad "small capped: rc $rc"
grep -q 'slot=1/1 cwd=' "$T/h6s" && ok "a small job: one slot, no until=" || bad "small holder: $(cat "$T/h6s")"

# 7. TERM to the wrapper reaches the job's whole process group
bash "$S" --wait 10 -- bash -c "sleep 30 & echo \$! > '$T/c7'; sleep 30" & wp=$!
waitfor "[ -s '$T/c7' ]"
kill -TERM "$wp"; wait "$wp" 2>/dev/null
c=$(cat "$T/c7"); waitfor "! kill -0 $c 2>/dev/null" && ok "TERM to the wrapper ends the job's tree" || bad "TERM: child $c still runs"
bash "$S" --wait 0 -- true && ok "TERM: the lock is free after" || bad "TERM: lock held"

# 8. the perturb bar
export HEAVY_RUN_HOSTS="$ME gate-b"   # this host is a gate host now
mkdir -p tests; printf 'touch "%s/ran8"\n' "$T" > tests/perturb-x.sh; cp tests/perturb-x.sh tests/mutants.sh
printf '#!/bin/sh\nbash tests/perturb-x.sh\n' > job-p.sh
# relative, not "$T": a harness may put T under a dir whose name says perturb, and the bar reads the job's text
printf '#!/bin/sh\n# perturb runs elsewhere\ntouch ../ran8c\n' > job-c.sh
bash "$S" --wait 5 -- bash tests/perturb-x.sh 2> "$T/e8"; rc=$?
[ $rc -eq 22 ] && [ ! -e "$T/ran8" ] && grep -q 'never runs on a gate host' "$T/e8" && ok "a perturb script on a gate host: 22, CMD not run" || bad "perturb on gate: rc $rc"
bash "$S" --wait 5 -- bash tests/mutants.sh 2>/dev/null; rc=$?
[ $rc -eq 22 ] && [ ! -e "$T/ran8" ] && ok "a mutant script on a gate host: 22" || bad "mutant on gate: rc $rc"
bash "$S" --wait 5 -- bash job-p.sh 2>/dev/null; rc=$?
[ $rc -eq 22 ] && [ ! -e "$T/ran8" ] && ok "a job script that runs a perturb: 22" || bad "job script with perturb: rc $rc"
bash "$S" --wait 5 -- bash job-c.sh 2>/dev/null; rc=$?
[ $rc -eq 0 ] && [ -e "$T/ran8c" ] && ok "a job script naming perturb only in a comment runs" || bad "comment-only job: rc $rc"
mkdir -p "$T/perturb-d"; bash "$S" --wait 5 -- touch "$T/perturb-d/ok" 2>/dev/null; rc=$?
[ $rc -eq 0 ] && ok "a path with perturb before its last part runs" || bad "mid-path word refused: rc $rc"
bash "$S" --host auto --wait 5 -- bash tests/perturb-x.sh 2>/dev/null; rc=$?
[ $rc -eq 22 ] && [ ! -e "$T/ran8" ] && ok "--host auto with a perturb: 22" || bad "--host auto perturb: rc $rc"
bash "$S" --host gate-b --wait 5 -- bash tests/perturb-x.sh 2>/dev/null; rc=$?
[ $rc -eq 22 ] && [ ! -e "$T/ran8" ] && ok "--host on the gate list with a perturb: 22" || bad "--host gate-b perturb: rc $rc"
HEAVY_RUN_HOSTS="gate-a gate-b" bash "$S" --wait 5 -- bash tests/perturb-x.sh; rc=$?
[ $rc -eq 0 ] && [ -e "$T/ran8" ] && ok "off the gate list, a perturb runs" || bad "off-gate perturb: rc $rc"
rm -f "$T/ran8"
HEAVY_RUN_HOSTS="gate-a" HEAVY_RUN_SMALL_LOCK="$T/small" bash "$S" --small --wait 5 -- bash tests/perturb-x.sh 2>/dev/null; rc=$?
[ $rc -eq 0 ] && [ -e "$T/ran8" ] && ok "--small runs a perturb on the lane's own host" || bad "--small perturb: rc $rc"

# 9. small jobs: one slot always, and the memory floor
export HEAVY_RUN_HOSTS="gate-a" HEAVY_RUN_SMALL_LOCK="$T/small9"
rm -f "$T/o1" "$T/o2" "$T/o1e"
HEAVY_RUN_SLOTS=2 bash "$S" --small --wait 30 -- bash -c "touch '$T/o1'; sleep 2; touch '$T/o1e'" 2>/dev/null & p9=$!
waitfor "[ -e '$T/o1' ]"
HEAVY_RUN_SLOTS=2 bash "$S" --small --wait 30 -- bash -c "[ -e '$T/o1e' ] || touch '$T/o2'" 2>/dev/null
wait $p9
[ ! -e "$T/o2" ] && ok "small jobs: one at a time even with HEAVY_RUN_SLOTS=2" || bad "two small jobs overlapped"
mi() { printf 'MemTotal:       32000000 kB\nMemFree:         1000000 kB\nMemAvailable:   %s kB\n' "$1" > "$T/meminfo"; }
export HEAVY_RUN_MEMINFO="$T/meminfo"; unset HEAVY_RUN_MEM_FLOOR_MB
mi 2000000
t0=$SECONDS
bash "$S" --small --wait 2 -- touch "$T/ran9" 2> "$T/e9"; rc=$?
[ $rc -eq 75 ] && [ ! -e "$T/ran9" ] && ok "under the floor: 75, CMD not run" || bad "under floor: rc $rc"
grep -q 'waiting for memory: MemAvailable 1953 MB, under the small-job floor of 6144 MB' "$T/e9" && ok "under the floor: said, default 6144 MB" || bad "floor message: $(cat "$T/e9")"
grep -q 'MemAvailable stayed under 6144 MB for 2s' "$T/e9" && ok "under the floor: the give-up is said" || bad "give-up message: $(cat "$T/e9")"
bash "$S" --probe --small > "$T/p9"; rc=$?
[ $rc -eq 75 ] && grep -q 'under the small-job floor' "$T/p9" && ok "probe --small under the floor: busy" || bad "probe under floor: rc $rc $(cat "$T/p9")"
mi 2000000
( sleep 2; mi 8000000 ) &
bash "$S" --small --wait 20 -- touch "$T/ran9b" 2>/dev/null; rc=$?
[ $rc -eq 0 ] && [ -e "$T/ran9b" ] && ok "memory returns inside the wait: the job runs" || bad "memory returned: rc $rc"
wait
mi 7000000
bash "$S" --small --wait 2 -- touch "$T/ran9c" 2>/dev/null; rc=$?
[ $rc -eq 0 ] && [ -e "$T/ran9c" ] && ok "above the floor: runs at once" || bad "above floor: rc $rc"
bash "$S" --probe --small | grep -q 'free (class small)' && ok "probe --small above the floor: free" || bad "probe above floor"
mi 2000000
HEAVY_RUN_MEM_FLOOR_MB=0 bash "$S" --small --wait 2 -- touch "$T/ran9d" 2>/dev/null; rc=$?
[ $rc -eq 0 ] && [ -e "$T/ran9d" ] && ok "floor 0: no floor" || bad "floor 0: rc $rc"
HEAVY_RUN_MEM_FLOOR_MB=1000 bash "$S" --small --wait 2 -- touch "$T/ran9e" 2>/dev/null; rc=$?
[ $rc -eq 0 ] && [ -e "$T/ran9e" ] && ok "HEAVY_RUN_MEM_FLOOR_MB sets the floor" || bad "custom floor: rc $rc"
HEAVY_RUN_MEMINFO="$T/no-such" bash "$S" --small --wait 2 -- touch "$T/ran9f" 2>/dev/null; rc=$?
[ $rc -eq 75 ] && [ ! -e "$T/ran9f" ] && ok "unreadable meminfo: held (75)" || bad "unreadable meminfo: rc $rc"
bash "$S" --wait 2 -- touch "$T/ran9g" 2>/dev/null; rc=$?
[ $rc -eq 0 ] && [ -e "$T/ran9g" ] && ok "a heavy job never checks the floor" || bad "heavy under floor: rc $rc"
# 9b. a job waiting for memory never blocks the line (ubox0 + friction 0a8ffd0, familiar 2026-12-20: a job at the 6144
# default took the small lock and then waited for memory with no holder line, so every later job, each at a 4096 floor
# that held, waited behind "no holder; N queued ahead" and gave up at 75). Now: under its floor a job takes no slot,
# is named in the waiting line, and a later job whose own floor holds goes first; the first job runs once memory returns.
mi 5000000
rm -f "$T/a9h" "$T/b9h" "$T/e9h" "$T/w9h" "$T/p9h"
bg bash "$S" --small --wait 30 --who hi-floor -- touch "$T/a9h" 2> "$T/e9h"
waitfor "grep -q 'waiting for memory' '$T/e9h'" || bad "9b: the 6144 job never said it waits for memory: $(cat "$T/e9h")"
HEAVY_RUN_MEM_FLOOR_MB=4096 bash "$S" --small --wait 6 --who lo-floor -- touch "$T/b9h" 2> "$T/w9h"; rc=$?
[ $rc -eq 0 ] && [ -e "$T/b9h" ] && [ ! -e "$T/a9h" ] && ok "a later job whose own floor holds runs while an earlier one waits for memory" \
  || bad "a later job behind a memory waiter: rc $rc $(tr '\n' '|' < "$T/w9h")"
bash "$S" --probe --small > "$T/p9h" 2>&1
grep -q 'who=hi-floor.*waiting for memory\|waiting for memory.*who=hi-floor' "$T/p9h" && ok "the memory waiter is named (who, floor) where people look" \
  || bad "the memory waiter not named: $(cat "$T/p9h")"
mi 8000000
waitfor "[ -e '$T/a9h' ]" && ok "the memory waiter runs once memory returns" || bad "the memory waiter never ran: $(tr '\n' '|' < "$T/e9h")"
# (xreview r1 of 571) a probe that finds the slot free for ITS floor still names the memory waiter; a ticket that is not a
# regular file (a FIFO, a symlink to one) is never opened, so it cannot hang the line or a probe
mi 5000000; rm -f "$T/a9i" "$T/e9i"
bg bash "$S" --small --wait 30 --who hi-floor2 -- touch "$T/a9i" 2> "$T/e9i"
waitfor "grep -q 'waiting for memory' '$T/e9i'" || bad "9b2: the 6144 job never said it waits for memory"
HEAVY_RUN_MEM_FLOOR_MB=4096 bash "$S" --probe --small > "$T/p9i" 2>&1
grep -q 'free (class small)' "$T/p9i" && grep -q 'who=hi-floor2' "$T/p9i" && ok "a free probe still names the memory waiter" || bad "free probe: $(cat "$T/p9i")"
SQ="${HEAVY_RUN_SMALL_LOCK:-$HOME/.cache/heavy-small.lock}.queue"; [ -d "$SQ" ] || bad "9b2: no small queue at $SQ"
sleep 30 & fp=$!; BGS+=($fp); fst=$(awk '{print $22}' "/proc/$fp/stat")
mkfifo "$SQ/00000000000000000001.$fp.$fst"
ln -s "$SQ/00000000000000000001.$fp.$fst" "$SQ/00000000000000000002.$fp.$fst"
timeout 10 env HEAVY_RUN_MEM_FLOOR_MB=4096 bash "$S" --probe --small > "$T/p9j" 2>&1; rc=$?
[ $rc -ne 124 ] && ok "a FIFO or symlink ticket never hangs a probe (rc $rc)" || bad "a FIFO ticket hung the probe"
rm -f "$SQ/00000000000000000001.$fp.$fst" "$SQ/00000000000000000002.$fp.$fst"; kill "$fp" 2>/dev/null
mi 8000000
waitfor "[ -e '$T/a9i' ]" || bad "9b2: the memory waiter never ran"
# (xreview r1 of 571) memory that reads above the floor before the lock and under it after, every time, never runs CMD
# and never outlives --wait: the release-and-retry path keeps the deadline (a FIFO meminfo that alternates the two)
mkfifo "$T/mflip"
( while :; do printf 'MemAvailable:   8000000 kB\n' > "$T/mflip"; sleep 0.2; printf 'MemAvailable:   2000000 kB\n' > "$T/mflip"; sleep 0.2; done ) 2>/dev/null & mfp=$!; BGS+=($mfp)   # the pause: each read gets one value
rm -f "$T/ran9k"; t0=$SECONDS
timeout 20 env HEAVY_RUN_MEMINFO="$T/mflip" bash "$S" --small --wait 3 -- touch "$T/ran9k" 2> "$T/e9k"; rc=$?
kill "$mfp" 2>/dev/null; wait "$mfp" 2>/dev/null
[ $rc -eq 75 ] && [ ! -e "$T/ran9k" ] && [ $((SECONDS - t0)) -le 10 ] && ok "memory that falls at every lock: 75 inside --wait, CMD not run" \
  || bad "flapping memory: rc $rc after $((SECONDS - t0))s, ran $([ -e "$T/ran9k" ] && echo yes || echo no): $(tr '\n' '|' < "$T/e9k" | cut -c1-300)"
gfl=$(sed -n 's/.*HEAVY_RUN_MEM_FLOOR_MB:-\([0-9]*\)}.*/\1/p' "$S" | head -n 1)
[ "$gfl" = 6144 ] && ok "default floor 6144 MB" || bad "default floor: $gfl"

echo "heavy-run-capacity: $pass passed, $fail failed"
[ "$fail" -eq 0 ]
