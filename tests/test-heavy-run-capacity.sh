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
cleanup() { [ "$BASHPID" = "$$" ] || return 0; local p; for p in "${BGS[@]}"; do kill "$p" 2>/dev/null; done; wait 2>/dev/null; rm -rf -- "$T"; }
trap cleanup EXIT
mkdir -p -- "$T/cwd" && cd -- "$T/cwd" || { echo "FAIL: cd"; exit 1; }
export HEAVY_RUN_LOCK="$T/lock" HEAVY_RUN_POLL=1 HEAVY_RUN_QPOLL=1
export HEAVY_RUN_QPOLL_MIN=1   # a test seam: the 30 s floor between queue looks is test-heavy-run-admit.sh's; here looks stay quick
export HOME="$T/home"; mkdir -p "$HOME/.cache" "$T/dfshim"
printf '#!/bin/sh\nprintf "Type\\next4\\n"\n' > "$T/dfshim/df"; chmod +x "$T/dfshim/df"; export PATH="$T/dfshim:$PATH"
unset LANE LANE_TMP_BASE LANE_TMP_ALLOW_TMPFS AGENT_MAIL_FROM ASK_WHO CLAUDECODE HEAVY_RUN_SLOTS HEAVY_RUN_HOST_SLOTS HEAVY_RUN_MAX_HOLD HEAVY_RUN_LANE_CAP HEAVY_RUN_MEMINFO
export HEAVY_RUN_MEM_FLOOR_MB=0   # section 9 sets the floor; elsewhere the host's memory never decides
export HEAVY_RUN_MAX_LOAD=0 HEAVY_RUN_MAX_PAYLOAD=0   # the admission cap is test-heavy-run-admit.sh's; here the host's load and units never decide
export HEAVY_RUN_MIN_FREE_GB=0 HEAVY_RUN_CONFIG=/nonexistent/config.json   # the free-space preflight is test-heavy-run-disk.sh's; here the host's disk never decides
export HEAVY_RUN_SMALL_SLOTS=1   # one small slot whatever this host's overlay says (test-heavy-run-small-slots.sh covers more)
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
# the table's default is the one HEAVY_RUN_HOST_SLOTS expansion whose default names a host (has an =); an empty-default
# test of the variable would not be it, and two defaults fail here
gdef=$(sed -n 's/.*HEAVY_RUN_HOST_SLOTS-\([^}]*=[^}]*\)}.*/\1/p' "$S")
[ "$gdef" = "serialhub=2 gpu0=4 gpu1=4" ] && ok "default table: serialhub=2 gpu0=4 gpu1=4" || bad "default table: $gdef"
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

# 3b. the same rule without a race: the first waiter is stopped (alive, its ticket live, not looking), so a slot that frees
# stays free. The second waiter has one ticket ahead and one slot free: it must leave that slot alone.
hold() { bash "$S" --wait 30 --who "$1" -- bash -c "until [ -e '$T/go-$1' ]; do sleep 0.1; done"; }
queued() { waitfor "compgen -G '$L*/*.$1.*' > /dev/null"; }   # its ticket is in the queue
bg hold h3; bg hold h4
waitfor "[ -s '$L.holder' ] && [ -s '$L.2.holder' ]"
bg bash "$S" --wait 60 --who w3 -- touch "$T/w3"; wp=$!
queued "$wp" && ok "order: the first waiter is queued" || bad "order: no ticket for the first waiter"
kill -STOP "$wp"
bg bash "$S" --wait 60 --who w4 -- touch "$T/w4"; wq=$!
queued "$wq" && ok "order: the second waiter is queued" || bad "order: no ticket for the second waiter"
touch "$T/go-h3"
if waitfor "[ ! -e '$L.holder' ] || [ ! -e '$L.2.holder' ]"; then
  fs="$L.2"; [ -e "$L.holder" ] || fs=$L
  sleep 3   # three looks of the second waiter (HEAVY_RUN_QPOLL=1)
  [ ! -e "$T/w4" ] && ok "order: a free slot is left to the waiter ahead" || bad "order: the second waiter took the first one's slot"
  waitfor "flock -n '$fs' true" && ok "order: that slot really was free" || bad "order: the slot was not free, so the row above shows nothing"
else bad "order: no slot freed"; fi
kill -CONT "$wp"
waitfor "[ -e '$T/w3' ]" && ok "order: the first waiter runs once it looks again" || bad "order: the first waiter never ran"
touch "$T/go-h4"; wait; BGS=()
[ -e "$T/w4" ] && ok "order: the second waiter ran after it" || bad "order: the second waiter never ran"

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
gcap=$(sed -n 's/^ *HOLDDEF=\([0-9]*\);.*/\1/p' "$S" | head -n 1)
[ "$gcap" = 3600 ] && ok "default hold cap 3600 s" || bad "default cap: $gcap"
HEAVY_RUN_SMALL_LOCK="$T/small" HEAVY_RUN_MAX_HOLD=1 bash "$S" --small --wait 10 -- bash -c "cat '$T/small.holder' > '$T/h6s'; sleep 2; exit 6" 2>/dev/null; rc=$?
[ $rc -eq 6 ] && ok "a small job has no hold cap" || bad "small capped: rc $rc"
grep -q 'slot=1/1 long-after=[0-2][0-9]:[0-5][0-9] cwd=' "$T/h6s" && ! grep -q ' until=' "$T/h6s" && ok "a small job: one slot, no until= (only the 15-min long-after mark)" || bad "small holder: $(cat "$T/h6s")"

# 6s. the small slot's cap (Flow d573fa5a): a --small job is stopped at 900 s from inside the run, exit 76. A shim records
# every timeout call (the real 900 is what gets wired); HEAVY_RUN_SMALL_CAP=2 scales the clock (it can only lower the
# cap), so `sleep 10` stands for a 16-minute job. The shim also cuts the 30 s kill grace to 1 s.
mkdir -p "$T/clock"; RT=$(command -v timeout)
printf '#!/bin/sh\nprintf "%%s\\n" "$*" >> "%s/timeout.log"\nif [ "$1 $2" = "-k 30" ]; then shift 2; exec %s -k 1 "$@"; fi\nexec %s "$@"\n' "$T" "$RT" "$RT" > "$T/clock/timeout"
chmod +x "$T/clock/timeout"
capped() { : > "$T/timeout.log"; PATH="$T/clock:$PATH" HEAVY_RUN_SMALL_LOCK="$T/small" HEAVY_RUN_LONG_LOCK="$T/long" bash "$S" "$@" 2> "$T/e6c"; }
asked() { grep -c "^-k 30 $1 " "$T/timeout.log"; }
line76='stopped at the --small cap (2s; the 15-min rule): resubmit without --small'
t0=$SECONDS; HEAVY_RUN_SMALL_CAP=2 capped --small --wait 10 -- sleep 10; rc=$?
[ $rc -eq 76 ] && [ $((SECONDS - t0)) -lt 9 ] && ok "small cap: a job past the cap is stopped, exit 76" || bad "small cap: rc $rc after $((SECONDS - t0))s"
[ "$(grep -c "$line76" "$T/e6c")" = 1 ] && ok "small cap: one line says to resubmit without --small" || bad "small cap line: $(cat "$T/e6c")"
HEAVY_RUN_SMALL_LOCK="$T/small" bash "$S" --small --wait 0 -- true 2>/dev/null && ok "small cap: the slot is free after" || bad "small cap: slot held after"
capped --small --wait 10 -- true; rc=$?
[ $rc -eq 0 ] && [ "$(asked 900)" = 1 ] && ok "small cap: the limit wired is timeout -k 30 900" || bad "small cap wiring: $(tr '\n' '|' < "$T/timeout.log" | cut -c1-200)"
n=0; for v in 901 86400 0 '' x; do HEAVY_RUN_SMALL_CAP=$v HEAVY_RUN_MAX_HOLD=0 capped --small --wait 10 -- true; [ "$(asked 900)" = 1 ] && n=$((n + 1)); done
[ "$n" = 5 ] && ok "small cap: no value lifts or raises it (HEAVY_RUN_SMALL_CAP, HEAVY_RUN_MAX_HOLD=0)" || bad "small cap lifted: $n of 5 wired 900"
HEAVY_RUN_SMALL_CAP=2 capped --small --wait 10 -- bash -c "trap '' TERM; sleep 10"; rc=$?
[ $rc -eq 76 ] && ok "small cap: a job that ignores TERM is killed: 76" || bad "small cap, TERM ignored: rc $rc"
capped --small --wait 10 -- bash -c 'exit 124'; rc=$?
[ $rc -eq 124 ] && ! grep -q 'small cap' "$T/e6c" && ok "small cap: a job's own 124 inside the cap stays 124" || bad "small own 124: rc $rc $(cat "$T/e6c")"
capped --small --wait 10 -- bash -c 'exit 6'; rc=$?
[ $rc -eq 6 ] && ok "small cap: a job inside the cap keeps its status" || bad "small inside cap: rc $rc"
HEAVY_RUN_SMALL_CAP=2 capped --long --wait 10 -- sleep 3; rc=$?
[ $rc -eq 0 ] && [ "$(asked 900)$(asked 2)" = 00 ] && ok "small cap: --long has none" || bad "long capped: rc $rc $(cat "$T/timeout.log")"
HEAVY_RUN_SMALL_CAP=2 capped --wait 10 -- sleep 3; rc=$?
[ $rc -eq 0 ] && [ "$(asked 3600)" = 1 ] && ok "small cap: a heavy job keeps its own 3600 s hold cap" || bad "heavy cap: rc $rc $(cat "$T/timeout.log")"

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
# this host is on the list above, so the pick could come back here and be refused by the local bar; with only other hosts
# listed, --host auto itself must count as a gate host: refused before any host is asked
printf '#!/bin/sh\necho "$*" >> "%s/ssh8.log"\nexit 255\n' "$T" > "$T/ssh8"; chmod +x "$T/ssh8"
HEAVY_RUN_HOSTS="gate-b gate-c" HEAVY_RUN_SSH="$T/ssh8" bash "$S" --host auto --wait 5 -- bash tests/perturb-x.sh 2> "$T/e8a"; rc=$?
[ $rc -eq 22 ] && [ ! -e "$T/ssh8.log" ] && grep -q 'never runs on a gate host' "$T/e8a" && ok "--host auto among other hosts, a perturb: 22, no host asked" \
  || bad "--host auto among other hosts: rc $rc, $(cat "$T/ssh8.log" 2>/dev/null | wc -l) ssh calls"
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
mi 8000000
waitfor "[ -e '$T/a9i' ]" || bad "9b2: the memory waiter never ran"
# 9c. (xreview r2 of 571) ticket reads, the deadline, and what is named. Own queue (small9c) so no earlier ticket counts.
export HEAVY_RUN_SMALL_LOCK="$T/small9c"; SQ="$T/small9c.queue"; mkdir -p -m 700 "$SQ"
mi 5000000
sleep 120 & tp=$!; BGS+=($tp); tst=$(awk '{print $22}' "/proc/$tp/stat")
tk() { printf '%s/%020d.%s.%s' "$SQ" "$1" "$tp" "$tst"; }   # a ticket name of a live process (the sleep), arrival $1
# finding 3: a FIFO ticket and a symlink ticket, separately; each counts as one ordinary live ticket: busy, 75 exactly
mkfifo "$(tk 1)"
timeout 10 env HEAVY_RUN_MEM_FLOOR_MB=4096 bash "$S" --probe --small > "$T/pc1" 2>&1; rc=$?
[ $rc -eq 75 ] && grep -q '1 queued ahead' "$T/pc1" && ok "9c: a FIFO ticket: an ordinary ticket, busy 75, no hang" || bad "9c: FIFO ticket: rc $rc $(cat "$T/pc1")"
rm -f "$(tk 1)"
printf 'mem who=LINKSECRET floor=6144MB since=00:00\n' > "$T/regmem"
ln -s "$T/regmem" "$(tk 1)"
timeout 10 env HEAVY_RUN_MEM_FLOOR_MB=4096 bash "$S" --probe --small > "$T/pc2" 2>&1; rc=$?
[ $rc -eq 75 ] && grep -q '1 queued ahead' "$T/pc2" && ! grep -q LINKSECRET "$T/pc2" \
  && ok "9c: a symlink to a regular mem ticket: an ordinary ticket (busy 75), its text not reported" || bad "9c: symlink ticket: rc $rc $(cat "$T/pc2")"
rm -f "$(tk 1)"
# finding 1: a ticket swapped between any look and the read. Seam: a shim for head and python3 (the only commands that
# open a ticket) swaps the ticket the moment one of them is started on it, then runs the real command; sw.done proves it fired
mkdir -p "$T/swshim"
RHEAD=$(command -v head); RPY=$(command -v python3)
{ printf '#!/usr/bin/env bash\n'
  printf 'on=0; for a in "$@"; do [ "$a" != "${SW_T:-}" ] || on=1; done   # the ticket among the args (one reader call per look reads several)\n'
  printf 'if [ "$on" = 1 ] && [ -e "$SW_ARM" ]; then\n'
  printf '  rm -f "$SW_ARM" "$SW_T"\n'
  printf '  case "$SW_KIND" in fifo) mkfifo "$SW_T" ;; link) ln -s "$SW_SRC" "$SW_T" ;; esac\n'
  printf '  : > "$SW_DONE"\nfi\n'
  printf 'case "${0##*/}" in head) exec %q "$@" ;; python3) exec %q "$@" ;; esac\nexit 127\n' "$RHEAD" "$RPY"
} > "$T/swshim/sw"
chmod +x "$T/swshim/sw"; ln -s sw "$T/swshim/head"; ln -s sw "$T/swshim/python3"
swap() {   # swap fifo|link: a regular "mem who=racer" ticket, swapped when first opened; the probe's rc in RC, output in $T/pcs
  rm -f "$T/sw.arm" "$T/sw.done" "$(tk 1)"; printf 'mem who=racer floor=6144MB since=00:00\n' > "$(tk 1)"; : > "$T/sw.arm"
  timeout 10 env PATH="$T/swshim:$PATH" SW_T="$(tk 1)" SW_ARM="$T/sw.arm" SW_DONE="$T/sw.done" SW_KIND="$1" SW_SRC="$T/regmem" \
    HEAVY_RUN_MEM_FLOOR_MB=4096 bash "$S" --probe --small > "$T/pcs" 2>&1; RC=$?
  rm -f "$(tk 1)"
}
swap fifo
[ -e "$T/sw.done" ] && [ $RC -eq 75 ] && ok "9c: a ticket swapped for a FIFO as it is opened: no hang, an ordinary ticket (75)" \
  || bad "9c: swapped to a FIFO: rc $RC (124 = hung), swapped $([ -e "$T/sw.done" ] && echo yes || echo no): $(cat "$T/pcs")"
swap link
[ -e "$T/sw.done" ] && [ $RC -eq 75 ] && ! grep -q LINKSECRET "$T/pcs" \
  && ok "9c: a ticket swapped for a symlink as it is opened: never read through it (75, text not reported)" \
  || bad "9c: swapped to a symlink: rc $RC, swapped $([ -e "$T/sw.done" ] && echo yes || echo no): $(cat "$T/pcs")"
# finding 5: a job's own memory-wait line names ANOTHER memory waiter; a busy probe with a holder and a memory waiter names both
rm -f "$T/aA" "$T/eA" "$T/aB" "$T/eB" "$T/aH"
bg bash "$S" --small --wait 30 --who memA -- touch "$T/aA" 2> "$T/eA"
waitfor "grep -q 'waiting for memory' '$T/eA'" || bad "9c: memA never said it waits for memory: $(cat "$T/eA")"
HEAVY_RUN_MEM_FLOOR_MB=8192 bash "$S" --small --wait 2 --who memB -- touch "$T/aB" 2> "$T/eB"; rc=$?
[ $rc -eq 75 ] && [ ! -e "$T/aB" ] && grep -q 'waiting for memory.*who=memA' "$T/eB" \
  && ok "9c: a job's own memory-wait line names the other memory waiter" || bad "9c: memB's line: rc $rc $(tr '\n' '|' < "$T/eB")"
# (xreview r3 of 571, finding 3) the holder stays until relH is written AFTER the probe is judged (bounded at 30 s), so a
# scheduling pause cannot end it before the probe looks
rm -f "$T/relH"
HEAVY_RUN_MEM_FLOOR_MB=4096 bg bash "$S" --small --wait 10 --who holderH -- bash -c "touch '$T/aH'; for i in \$(seq 600); do [ -e '$T/relH' ] && break; sleep 0.05; done"
waitfor "[ -e '$T/aH' ]" || bad "9c: the holder never started"
HEAVY_RUN_MEM_FLOOR_MB=4096 bash "$S" --probe --small > "$T/pcH" 2>&1; rc=$?
[ $rc -eq 75 ] && grep -q 'who=holderH' "$T/pcH" && grep -q 'waiting for memory.*who=memA' "$T/pcH" \
  && ok "9c: a busy probe names the holder and the memory waiter" || bad "9c: busy probe: rc $rc $(cat "$T/pcH")"
: > "$T/relH"
mi 8000000
waitfor "[ -e '$T/aA' ]" || bad "9c: memA never ran"
sleep 4
# findings 2 and 4: memory read through a deterministic stub. Seam: a sed shim answers heavy-run's MemAvailable read
# (its last argument is HEAVY_RUN_MEMINFO) with the next value of MSEQ, one per read (MSEQ_CYCLE=1: round and round;
# else the last repeats); every other sed call is the real sed. The file MSEQ_N counts the reads.
mkdir -p "$T/mshim"
RSED=$(command -v sed)
{ printf '#!/usr/bin/env bash\n'
  printf 'if [ "${!#}" = "${MSEQ_TARGET:-}" ]; then\n'
  printf '  n=$(( $(cat "$MSEQ_N" 2>/dev/null || echo 0) + 1 )); echo "$n" > "$MSEQ_N"\n'
  printf '  read -r -a v <<< "$MSEQ"; k=${#v[@]}\n'
  printf '  if [ "${MSEQ_CYCLE:-0}" = 1 ]; then i=$(( (n - 1) %% k )); else i=$(( n <= k ? n - 1 : k - 1 )); fi\n'
  printf '  printf "%%s\\n" "${v[$i]}"; exit 0\nfi\n'
  printf 'exec %q "$@"\n' "$RSED"
} > "$T/mshim/sed"
chmod +x "$T/mshim/sed"
mseq() {   # mseq "<values kB>" CYCLE -- heavy-run args…: one run with the stub; rc in RC, wall seconds in SECS, reads in READS
  local sq=$1 cy=$2; shift 3
  rm -f "$T/mseq.n"; local t0=$SECONDS
  timeout 30 env PATH="$T/mshim:$PATH" MSEQ_TARGET="$T/meminfo" MSEQ_N="$T/mseq.n" MSEQ="$sq" MSEQ_CYCLE="$cy" bash "$S" "$@"; RC=$?
  SECS=$((SECONDS - t0)); READS=$(cat "$T/mseq.n" 2>/dev/null || echo 0)
}
# 2a memory under the floor until the deadline, back at the first read after it: CMD never runs after the deadline.
#    (xreview r3 of 571, finding 2) The path is pinned by its message: the memory wait slept to the deadline, the read
#    after the sleep saw memory back, and the gate before the next acquisition said "not acquired". A run whose start-up
#    alone used the budget ends in "stayed under" instead, and fails here rather than passing without the retry.
rm -f "$T/ran9m"
HEAVY_RUN_QPOLL=5 mseq "2000000 2000000 8000000" 0 -- --small --wait 2 -- touch "$T/ran9m" 2> "$T/e9m" </dev/null
[ "$READS" -ge 3 ] && [ $RC -eq 75 ] && [ ! -e "$T/ran9m" ] && grep -q 'not acquired in 2s' "$T/e9m" && ! grep -q 'stayed under' "$T/e9m" \
  && ok "9c: memory back only at the deadline: 75 from the gate after the memory wait, CMD not run ($READS reads)" \
  || bad "9c: memory at the deadline: rc $RC reads $READS ran $([ -e "$T/ran9m" ] && echo yes || echo no): $(tr '\n' '|' < "$T/e9m")"
# 2b the first post-lock check fails, memory is back only after the deadline: CMD never runs after the deadline. Path
#    pinned the same way: the release slept to the deadline, then the gate said "not acquired" (not "fell under ... each
#    time", which a run whose first post-lock check alone used the budget would say)
rm -f "$T/ran9n"
HEAVY_RUN_QPOLL=5 mseq "8000000 2000000 8000000" 0 -- --small --wait 2 -- touch "$T/ran9n" 2> "$T/e9n" </dev/null
[ "$READS" -ge 3 ] && [ $RC -eq 75 ] && [ ! -e "$T/ran9n" ] && grep -q 'not acquired in 2s' "$T/e9n" && ! grep -q 'each time the lock was taken' "$T/e9n" \
  && ok "9c: a failed post-lock check, memory back after the deadline: 75 from the gate after the release, CMD not run ($READS reads)" \
  || bad "9c: post-lock then late memory: rc $RC reads $READS ran $([ -e "$T/ran9n" ] && echo yes || echo no): $(tr '\n' '|' < "$T/e9n")"
# 4 memory above before every lock and under it after: 75 inside --wait (3 s) with slack for start-up and a loaded
#   host (6 s), CMD not run, and the flip really happened (at least 4 reads)
rm -f "$T/ran9k"
mseq "8000000 2000000" 1 -- --small --wait 3 -- touch "$T/ran9k" 2> "$T/e9k" </dev/null
[ "$READS" -ge 4 ] && [ $RC -eq 75 ] && [ ! -e "$T/ran9k" ] && [ "$SECS" -le 9 ] \
  && ok "9c: memory that falls at every lock: 75 in ${SECS}s (<= 3 + 6 slack), CMD not run ($READS reads)" \
  || bad "9c: flapping memory: rc $RC ${SECS}s reads $READS ran $([ -e "$T/ran9k" ] && echo yes || echo no): $(tr '\n' '|' < "$T/e9k" | cut -c1-300)"
# (xreview r3 of 571, finding 1) a RETRY whose queue scan crosses the deadline and then wins the lock must not run CMD.
# Seam: a python3 shim (the ticket reader ahead() starts for each live ticket) that, once armed and once its condition
# holds, releases what blocks the lock, sleeps DLY_SECS (past the deadline), writes DLY_REACHED, then runs the real
# python3. The ticket ahead is a live "mem" ticket, so the scan reads it and still returns 0 ahead. DLY_MODE=err: the
# condition is the job's own "waiting up to" line (only a retry scans after it); DLY_MODE=reads: at least 2 memory reads
# happened (the post-lock check), so only the scan after the release is slowed.
mkdir -p "$T/dshim"
RPY3=$(command -v python3)
{ printf '#!/usr/bin/env bash\n'
  printf 'go=0\n'
  printf 'case "${DLY_MODE:-}" in\n'
  printf '  err) grep -q "waiting up to" "$DLY_ERR" 2>/dev/null && go=1 ;;\n'
  printf '  reads) [ "$(cat "$MSEQ_N" 2>/dev/null || echo 0)" -ge 2 ] && go=1 ;;\n'
  printf 'esac\n'
  printf 'if [ "$go" = 1 ] && [ -e "${DLY_ARM:-/nonexistent}" ]; then\n'
  printf '  rm -f "$DLY_ARM"; [ -z "${DLY_REL:-}" ] || : > "$DLY_REL"; sleep "$DLY_SECS"; : > "$DLY_REACHED"\nfi\n'
  printf 'exec %q "$@"\n' "$RPY3"
} > "$T/dshim/python3"
chmod +x "$T/dshim/python3"
printf 'mem who=slowscan floor=6144MB since=00:00\n' > "$(tk 1)"
# 1a: the first look finds the lock held; the retry's scan lets the holder go and runs past the deadline (2 s + 3 s)
mi 8000000; rm -f "$T/rel1" "$T/hl1" "$T/arm1" "$T/reach1" "$T/ran1a" "$T/e1a"
bg flock "$T/small9c" bash -c "touch '$T/hl1'; for i in \$(seq 600); do [ -e '$T/rel1' ] && break; sleep 0.05; done"
waitfor "[ -e '$T/hl1' ]" || bad "9c 1a: the lock holder never started"
: > "$T/arm1"
timeout 30 env PATH="$T/dshim:$PATH" DLY_MODE=err DLY_ERR="$T/e1a" DLY_ARM="$T/arm1" DLY_REL="$T/rel1" DLY_SECS=3 \
  DLY_REACHED="$T/reach1" bash "$S" --small --wait 2 -- touch "$T/ran1a" 2> "$T/e1a" </dev/null; rc=$?
: > "$T/rel1"
[ -e "$T/reach1" ] && [ $rc -eq 75 ] && [ ! -e "$T/ran1a" ] && grep -q 'at or after the 2s deadline' "$T/e1a" \
  && ok "9c: a retry whose scan crosses the deadline and then wins the lock: released, 75, CMD not run" \
  || bad "9c: late retry: rc $rc ran $([ -e "$T/ran1a" ] && echo yes || echo no) scan-slowed $([ -e "$T/reach1" ] && echo yes || echo no): $(tr '\n' '|' < "$T/e1a")"
# 1b: the post-lock memory path: memory falls after the first lock, the retry's scan runs past the deadline, memory is
#     back at the late lock
rm -f "$T/arm1" "$T/reach1" "$T/ran1b" "$T/e1b" "$T/mseq.n"; : > "$T/arm1"
timeout 30 env PATH="$T/dshim:$T/mshim:$PATH" MSEQ_TARGET="$T/meminfo" MSEQ_N="$T/mseq.n" MSEQ="8000000 2000000 8000000" \
  MSEQ_CYCLE=0 HEAVY_RUN_QPOLL=1 DLY_MODE=reads DLY_ARM="$T/arm1" DLY_SECS=5 DLY_REACHED="$T/reach1" \
  bash "$S" --small --wait 4 -- touch "$T/ran1b" 2> "$T/e1b" </dev/null; rc=$?
[ -e "$T/reach1" ] && [ $rc -eq 75 ] && [ ! -e "$T/ran1b" ] && grep -q 'at or after the 4s deadline' "$T/e1b" \
  && ok "9c: after a post-lock memory release, a retry that wins the lock past the deadline: 75, CMD not run" \
  || bad "9c: late retry after the memory release: rc $rc ran $([ -e "$T/ran1b" ] && echo yes || echo no) scan-slowed $([ -e "$T/reach1" ] && echo yes || echo no): $(tr '\n' '|' < "$T/e1b")"
# 1c (xreview r4 of 571, finding 1): a holder that outlasts the deadline. With under a second left the wait truncated to
#     0 s and every later look made a non-blocking try with no sleep: a busy poll to the deadline. A flock shim counts the
#     tries; after the first look a failed try sleeps (at most to the deadline), so a 1 s wait makes a handful, not dozens
mkdir -p "$T/fshim"; RFL=$(command -v flock)
{ printf '#!/usr/bin/env bash\n'; printf 'echo "$*" >> "$FLK_LOG"\n'; printf 'exec %q "$@"\n' "$RFL"; } > "$T/fshim/flock"
chmod +x "$T/fshim/flock"
mi 8000000; rm -f "$T/rel3" "$T/hl3" "$T/flk.log" "$T/ran1c" "$T/e1c"
bg flock "$T/small9c" bash -c "touch '$T/hl3'; for i in \$(seq 600); do [ -e '$T/rel3' ] && break; sleep 0.05; done"
waitfor "[ -e '$T/hl3' ]" || bad "9c 1c: the lock holder never started"
timeout 30 env PATH="$T/fshim:$PATH" FLK_LOG="$T/flk.log" bash "$S" --small --wait 1 -- touch "$T/ran1c" 2> "$T/e1c" </dev/null; rc=$?
: > "$T/rel3"
TRIES=$(grep -c ' 9$' "$T/flk.log" 2>/dev/null); TRIES=${TRIES:-0}   # tries on the slot lock (fd 9); the queue lock's own calls are not tries
[ $rc -eq 75 ] && [ ! -e "$T/ran1c" ] && [ "$TRIES" -ge 1 ] && [ "$TRIES" -le 4 ] && grep -q 'not acquired in 1s' "$T/e1c" \
  && ok "9c: a holder past a 1s deadline: $TRIES lock tries, then 75, CMD not run (no busy poll in the last second)" \
  || bad "9c: holder past the deadline: rc $rc, $TRIES lock tries (want 1-4), ran $([ -e "$T/ran1c" ] && echo yes || echo no): $(tr '\n' '|' < "$T/e1c" | cut -c1-200)"
rm -f "$(tk 1)"
kill "$tp" 2>/dev/null
gfl=$(sed -n 's/.*HEAVY_RUN_MEM_FLOOR_MB:-\([0-9]*\)}.*/\1/p' "$S" | head -n 1)
[ "$gfl" = 6144 ] && ok "default floor 6144 MB" || bad "default floor: $gfl"

echo "heavy-run-capacity: $pass passed, $fail failed"
[ "$fail" -eq 0 ]
