#!/usr/bin/env bash
# scripts/heavy-run.sh: one heavy job per host through one shared flock (Sen 2026-12-15 00:24).
# Covers: a free lock runs CMD and returns its status; CMD and anything it leaves behind never hold the lock; the holder file names the run while it holds and is gone after;
# a busy lock with --wait 0 is 75 and names the holder, CMD not run; a waiter runs after the holder ends, never beside
# it; a wait that runs out is 75 and CMD never runs; three concurrent runs never overlap; a lock with no holder file
# or a stale one is said as such; a SIGKILLed wrapper frees the lock; a stale holder file with a free lock does not
# block; control characters in --who and CMD never reach the holder line raw; the default path is ~/.cache/heavy-job.lock;
# a symlinked or non-regular lock path is refused (22) and its target untouched; usage errors are 22; waiters run first
# come, first served (a live ticket ahead keeps a newcomer off even a free lock; a dead, reused-pid or SIGKILLed
# waiter's ticket never blocks; four staggered waiters run in arrival order; no ticket outlives its run).
set -uo pipefail
R="$(cd "$(dirname "$0")/.." && pwd)"; S="$R/scripts/heavy-run.sh"
pass=0; fail=0
ok()  { echo "PASS: $*"; pass=$((pass + 1)); }
bad() { echo "FAIL: $*"; fail=$((fail + 1)); }
T=$(mktemp -d "${XDG_RUNTIME_DIR:-$HOME/.cache}/test-heavy-run.XXXXXX") || { echo "FAIL: mktemp"; exit 1; }
cleanup() { [ -n "${BG:-}" ] && kill $BG 2>/dev/null; wait 2>/dev/null; rm -rf -- "$T"; }
trap cleanup EXIT
export HEAVY_RUN_LOCK="$T/lock" HEAVY_RUN_POLL=1
L="$T/lock"; H="$T/lock.holder"
unset AGENT_MAIL_FROM ASK_WHO
waitfor() { local i; for i in $(seq 1 100); do eval "$1" && return 0; sleep 0.05; done; return 1; }

# 1. free lock: CMD runs, its status comes back
bash "$S" --wait 20 -- true; [ $? -eq 0 ] && ok "free lock: rc 0" || bad "free lock: rc 0"
bash "$S" --wait 20 -- bash -c 'exit 7'; [ $? -eq 7 ] && ok "CMD's own status (7)" || bad "CMD's own status (7)"

# 2. the holder file names the run while it holds, and is gone after
bash "$S" --wait 20 --who lane-a -- bash -c "cat '$H' > '$T/seen'"
grep -q '^who=lane-a host=.* pid=[0-9]* start=20.* cwd=.* cmd=bash -c cat ' "$T/seen" && ok "holder line while held" || bad "holder line while held: $(cat "$T/seen")"
[ ! -e "$H" ] && ok "holder file removed after" || bad "holder file removed after"
AGENT_MAIL_FROM=lane-env bash "$S" --wait 20 -- bash -c "cat '$H' > '$T/seen2'"
grep -q '^who=lane-env ' "$T/seen2" && ok "who from AGENT_MAIL_FROM" || bad "who from AGENT_MAIL_FROM"

# 3. busy + --wait 0: 75, names the holder, CMD not run
bash "$S" --wait 20 --who holder-one -- sleep 3 & BG=$!
waitfor "[ -s '$H' ]" || bad "holder never appeared"
bash "$S" --wait 0 -- touch "$T/ran3" 2> "$T/err3"; rc=$?
[ $rc -eq 75 ] && ok "busy, --wait 0: 75" || bad "busy, --wait 0: rc $rc"
[ ! -e "$T/ran3" ] && ok "busy: CMD not run" || bad "busy: CMD ran"
grep -q 'busy: who=holder-one ' "$T/err3" && ok "busy names the holder" || bad "busy names the holder: $(cat "$T/err3")"

# 4. a waiter runs after the holder ends, never beside it
bash "$S" --wait 30 -- bash -c "date +%s.%N > '$T/t4'" 2> "$T/err4"; rc=$?
wait $BG; BG=""; end1=$(date +%s.%N)
[ $rc -eq 0 ] && [ -s "$T/t4" ] && ok "waiter ran (rc 0)" || bad "waiter ran: rc $rc"
grep -q 'waiting up to 30s (one heavy job per host): who=holder-one' "$T/err4" && ok "waiter says who it waits on" || bad "waiter message: $(cat "$T/err4")"

# 5. a wait that runs out: 75, CMD never runs, the message names the holder
bash "$S" --wait 20 --who long-one -- sleep 6 & BG=$!
waitfor "[ -s '$H' ]"
t0=$SECONDS
bash "$S" --wait 2 -- touch "$T/ran5" 2> "$T/err5"; rc=$?
el=$((SECONDS - t0))
[ $rc -eq 75 ] && ok "timeout: 75" || bad "timeout: rc $rc"
[ ! -e "$T/ran5" ] && ok "timeout: CMD never ran" || bad "timeout: CMD ran"
[ $el -ge 1 ] && [ $el -le 4 ] && ok "timeout bounded (${el}s)" || bad "timeout took ${el}s"
grep -q 'not acquired in 2s; held by: who=long-one' "$T/err5" && ok "timeout names the holder" || bad "timeout message: $(cat "$T/err5")"
kill $BG 2>/dev/null; wait $BG 2>/dev/null; BG=""

# 6. three concurrent runs never overlap
: > "$T/log6"
job='echo "start $$" >> "$0"; sleep 0.4; echo "end $$" >> "$0"'
pids=""
for i in 1 2 3; do bash "$S" --wait 30 -- bash -c "$job" "$T/log6" 2>/dev/null & pids="$pids $!"; done
wait $pids
seq6=$(awk '{print $1}' "$T/log6" | tr '\n' ' ')
[ "$seq6" = "start end start end start end " ] && ok "three runs, never overlapping" || bad "overlap: $seq6"
paired=$(awk '$1=="start"{s=$2} $1=="end"{if ($2!=s) print "x"}' "$T/log6")
[ -z "$paired" ] && ok "each end follows its own start" || bad "interleaved pids"

# 7. a process the job leaves behind never holds the lock (serialhub 2026-12-15: a suite's stray sleep held it 45+ min)
bash "$S" --wait 20 --who leaky -- bash -c "sleep 30 & echo \$! > '$T/leak7'"; rc=$?
[ $rc -eq 0 ] && ok "leaky job: rc 0" || bad "leaky job: rc $rc"
bash "$S" --wait 0 -- true 2> "$T/err7"; rc=$?
[ $rc -eq 0 ] && ok "a leaked child does not hold the lock" || bad "leaked child holds the lock: rc $rc $(cat "$T/err7")"
LP=$(cat "$T/leak7" 2>/dev/null); [ -n "$LP" ] && kill "$LP" 2>/dev/null
bash "$S" --wait 20 -- bash -c 'ls -l /proc/$$/fd' > "$T/fds7" 2>&1
grep -qF "$L" "$T/fds7" && bad "CMD sees the lock fd" || ok "CMD runs without the lock fd"
# a lock held by something with no holder file, or a stale holder file with a dead pid: said, never guessed
flock "$L" sleep 3 & BG=$!
waitfor "! flock -n '$L' true"
rm -f "$H"
bash "$S" --wait 0 -- true 2> "$T/err7b"
grep -q 'holder unknown (no .*lock.holder: an older heavy-run, or a raw flock on the lock)' "$T/err7b" && ok "no holder file: said" || bad "no holder: $(cat "$T/err7b")"
echo "who=ghost host=x pid=999999 start=2020 cwd=/ cmd=old" > "$H"
bash "$S" --wait 0 -- true 2> "$T/err7c"
grep -q 'pid 999999 gone: a stale holder file; the lock is held by something else' "$T/err7c" && ok "stale holder while held: said" || bad "stale: $(cat "$T/err7c")"
wait $BG; BG=""; rm -f "$H"
# the trade-off, pinned: a SIGKILLed wrapper frees the lock (its job may run on)
bash "$S" --wait 20 --who killed-wrapper -- sleep 4 & W=$!
waitfor "[ -s '$H' ]"
kill -9 $W; wait $W 2>/dev/null
bash "$S" --wait 3 -- true 2>/dev/null; [ $? -eq 0 ] && ok "a SIGKILLed wrapper frees the lock" || bad "lock kept after wrapper died"

# 8. a stale holder file with a free lock does not block
echo "who=ghost host=x pid=999999 start=2020 cwd=/ cmd=old" > "$H"
bash "$S" --wait 0 -- true; [ $? -eq 0 ] && ok "stale holder file, free lock: runs" || bad "stale holder blocked"

# 9. control characters never reach the holder line raw
bash "$S" --wait 20 --who "$(printf 'evil\033[31m\nwho=fake')" -- bash -c "cat '$H' > '$T/seen9'" "$(printf 'x\ry')"
lines=$(wc -l < "$T/seen9")
if [ "$lines" -eq 1 ] && ! LC_ALL=C grep -q $'[\x01-\x08\x0b-\x1f\x7f]' "$T/seen9"; then ok "holder line: one line, no control byte"
else bad "holder line not clean: $(od -c "$T/seen9" | head -3)"; fi
grep -q '^who=evil?\[31m?who=fake host=' "$T/seen9" && ok "who cleaned in place" || bad "who: $(cat "$T/seen9")"

# 10. default path ~/.cache/heavy-job.lock (HOME in the temp dir)
mkdir -p "$T/home"
HOME="$T/home" HEAVY_RUN_LOCK= bash -c 'unset HEAVY_RUN_LOCK; bash "$0" -- true' "$S"
[ -f "$T/home/.cache/heavy-job.lock" ] && ok "default lock path" || bad "default lock path missing"

# 11. a symlinked or non-regular lock path is refused, its target untouched
echo keep > "$T/target"; ln -s "$T/target" "$T/link"
HEAVY_RUN_LOCK="$T/link" bash "$S" --wait 20 -- touch "$T/ran11" 2>/dev/null; rc=$?
[ $rc -eq 22 ] && [ ! -e "$T/ran11" ] && [ "$(cat "$T/target")" = keep ] && ok "symlinked lock refused (22)" || bad "symlink: rc $rc"
mkdir "$T/dirlock"
HEAVY_RUN_LOCK="$T/dirlock" bash "$S" --wait 20 -- touch "$T/ran11b" 2>/dev/null; rc=$?
[ $rc -eq 22 ] && [ ! -e "$T/ran11b" ] && ok "directory as lock refused (22)" || bad "dir lock: rc $rc"

# 12. usage
for args in "" "--" "true" "--wait -- true" "--wait x -- true" "--wait -1 -- true" "--wait 1234567 -- true" "--bogus -- true"; do
  # shellcheck disable=SC2086
  bash "$S" $args >/dev/null 2>&1; rc=$?
  [ $rc -eq 22 ] && ok "usage '$args': 22" || bad "usage '$args': rc $rc"
done
# --wait 009 is nine seconds, counted in base 10 (as octal it is an arithmetic error, and the wait would break)
: > "$T/log12"
bash "$S" --wait 20 --who octal-holder -- bash -c 'sleep 2; echo holder-end >> "$0"' "$T/log12" & BG=$!
waitfor "[ -s '$H' ]"
bash "$S" --wait 009 -- bash -c 'echo waiter-ran >> "$0"' "$T/log12" 2>/dev/null; rc=$?
wait $BG; BG=""
[ $rc -eq 0 ] && [ "$(tr '\n' ' ' < "$T/log12")" = "holder-end waiter-ran " ] && ok "--wait 009 waits (base 10), runs after the holder" \
  || bad "--wait 009: rc $rc, order: $(tr '\n' ' ' < "$T/log12")"

# 13. first come, first served (realmwatch-dt, serialhub 2026-12-15: queued 04:42, three later arrivals took the lock
# ahead of it, exit 75 after 2700 s). Tickets live in LOCK.queue/, named <20-digit ns>.<pid>.<pid start time>.
Q="$L.queue"
pst() { local s f; s=$(cat "/proc/$1/stat") || return 1; s=${s##*) }; read -r -a f <<<"$s"; printf '%s' "${f[19]}"; }
qcount() { local f c=0; for f in "$Q"/*; do [ -e "$f" ] && c=$((c + 1)); done; echo $c; }
rm -f "$H"
# a live run queued ahead (its pid running, its start time matching) keeps a newcomer off a FREE lock
sleep 3 & SP=$!; BG=$SP
waitfor "[ -r /proc/$SP/stat ]"
tk="$Q/00000000000000000001.$SP.$(pst $SP)"; mkdir -p "$Q"; : > "$tk"
bash "$S" --wait 0 -- touch "$T/ran13" 2> "$T/err13"; rc=$?
[ $rc -eq 75 ] && [ ! -e "$T/ran13" ] && ok "free lock, live run queued ahead, --wait 0: 75, CMD not run" || bad "jumped the queue: rc $rc"
grep -q 'busy: no holder; 1 queued ahead; not waiting' "$T/err13" && ok "says the queue ahead" || bad "queue message: $(cat "$T/err13")"
# ... and with a wait, the newcomer runs only once that run is gone
bash "$S" --wait 15 -- bash -c "date +%s.%N > '$T/t13'" 2>/dev/null; rc=$?
wait $SP 2>/dev/null; BG=""
[ $rc -eq 0 ] && [ -s "$T/t13" ] && ok "runs after the run ahead leaves" || bad "never ran after the queue cleared: rc $rc"
[ ! -e "$tk" ] && ok "the dead ticket was removed" || bad "dead ticket left in the queue"
# a dead pid, and a reused pid (live, but a different start time), are stale: never waited on, removed
: > "$Q/00000000000000000001.999999.12345"
bash "$S" --wait 0 -- true 2>/dev/null; rc=$?
[ $rc -eq 0 ] && [ ! -e "$Q/00000000000000000001.999999.12345" ] && ok "dead-pid ticket: not waited on, removed" || bad "dead-pid ticket blocked: rc $rc"
sleep 3 & SP=$!; BG=$SP
waitfor "[ -r /proc/$SP/stat ]"
: > "$Q/00000000000000000001.$SP.$(( $(pst $SP) + 1 ))"
bash "$S" --wait 0 -- true 2>/dev/null; rc=$?
[ $rc -eq 0 ] && [ "$(qcount)" -eq 0 ] && ok "reused pid (start time differs): stale, removed" || bad "reused-pid ticket blocked: rc $rc, $(qcount) left"
kill $SP 2>/dev/null; wait $SP 2>/dev/null; BG=""
# a waiter's own ticket names its pid and that pid's start time, and is gone once it holds
bash "$S" --wait 20 --who holder13 -- sleep 2 & BG=$!
waitfor "[ -s '$H' ]"
bash "$S" --wait 30 -- true 2>/dev/null & WP=$!
waitfor "[ \"\$(qcount)\" -ge 1 ]"
tn=$(cd "$Q" && echo *)
[ "$tn" = "$(printf '%s' "$tn" | grep -E '^[0-9]{20}\.'"$WP"'\.'"$(pst $WP)"'$')" ] && ok "ticket = ns.pid.start time of the waiter" || bad "ticket name: $tn (pid $WP)"
wait $WP; rc=$?; wait $BG; BG=""
[ $rc -eq 0 ] && [ "$(qcount)" -eq 0 ] && ok "queue empty after the waiter ran" || bad "after run: rc $rc, $(qcount) tickets"
# while a run holds, its own ticket is already gone (else the next in line would wait on a run that is not waiting)
bash "$S" --wait 20 -- bash -c "ls -A '$Q' > '$T/q13own'"
[ -e "$T/q13own" ] && [ ! -s "$T/q13own" ] && ok "a holding run has left the queue" || bad "holder still queued: $(cat "$T/q13own")"
# Sen 2026-12-15: a waiter SIGKILLed in line must never block the one behind it
bash "$S" --wait 20 --who holder13b -- sleep 2 & BG=$!
waitfor "[ -s '$H' ]"
bash "$S" --wait 30 -- touch "$T/ranA" 2>/dev/null & A=$!
waitfor "[ \"\$(qcount)\" -ge 1 ]"
bash "$S" --wait 30 -- bash -c "date +%s > '$T/ranB'" 2>/dev/null & B=$!
waitfor "[ \"\$(qcount)\" -ge 2 ]"
kill -9 $A; wait $A 2>/dev/null
t0=$SECONDS; wait $B; rc=$?; el=$((SECONDS - t0)); wait $BG; BG=""
[ ! -e "$T/ranA" ] && ok "the killed waiter never ran" || bad "killed waiter ran"
[ $rc -eq 0 ] && [ -s "$T/ranB" ] && [ $el -le 8 ] && ok "the next waiter proceeds past a SIGKILLed one (${el}s)" || bad "blocked behind a killed waiter: rc $rc after ${el}s"
[ "$(qcount)" -eq 0 ] && ok "no ticket left behind" || bad "$(qcount) tickets left"
# arrival order is run order: four waiters, staggered, behind one holder
: > "$T/log13"
bash "$S" --wait 20 --who holder13c -- sleep 2 & BG=$!
waitfor "[ -s '$H' ]"
pids=""
for i in 1 2 3 4; do
  bash "$S" --wait 60 -- bash -c 'echo "$1" >> "$0"; sleep 0.3' "$T/log13" "$i" 2>/dev/null & pids="$pids $!"
  waitfor "[ \"\$(qcount)\" -ge $i ]"
done
wait $pids; wait $BG; BG=""
[ "$(tr '\n' ' ' < "$T/log13")" = "1 2 3 4 " ] && ok "four waiters run in arrival order" || bad "order: $(tr '\n' ' ' < "$T/log13")"
# a wait that runs out leaves no ticket; a symlinked or non-directory queue path is refused (22)
bash "$S" --wait 20 --who holder13d -- sleep 4 & BG=$!
waitfor "[ -s '$H' ]"
bash "$S" --wait 1 -- true 2>/dev/null; rc=$?
[ $rc -eq 75 ] && [ "$(qcount)" -eq 0 ] && ok "timeout: 75 and its ticket removed" || bad "timeout: rc $rc, $(qcount) tickets"
kill $BG 2>/dev/null; wait $BG 2>/dev/null; BG=""
mkdir "$T/qtarget"; touch "$T/q2lock"; ln -s "$T/qtarget" "$T/q2lock.queue"
HEAVY_RUN_LOCK="$T/q2lock" bash "$S" --wait 20 -- touch "$T/ran13q" 2>/dev/null; rc=$?
[ $rc -eq 22 ] && [ ! -e "$T/ran13q" ] && [ -z "$(ls -A "$T/qtarget")" ] && ok "symlinked queue refused (22)" || bad "symlinked queue: rc $rc"
touch "$T/q3lock" "$T/q3lock.queue"
HEAVY_RUN_LOCK="$T/q3lock" bash "$S" --wait 20 -- touch "$T/ran13r" 2>/dev/null; rc=$?
[ $rc -eq 22 ] && [ ! -e "$T/ran13r" ] && ok "file as queue refused (22)" || bad "file queue: rc $rc"

# 14. --probe (ubox0's --host auto, Flow 2c575e47): 0 only when no live run is queued AND the lock is free; takes no
# ticket and runs nothing; PROBE in the environment never turns a run into a probe
rm -f "$H"; rm -f "$Q"/* 2>/dev/null
out=$(bash "$S" --probe 2>&1); rc=$?
[ $rc -eq 0 ] && [ "$out" = "heavy-run: free" ] && ok "probe: free host, 0" || bad "probe free: rc $rc $out"
bash "$S" --wait 20 --who probe-holder -- sleep 2 & BG=$!
waitfor "[ -s '$H' ]"
out=$(bash "$S" --probe 2>&1); rc=$?
[ $rc -eq 75 ] && [[ "$out" == "heavy-run: busy: who=probe-holder "* ]] && ok "probe: held lock, 75 and who" || bad "probe held: rc $rc $out"
wait $BG; BG=""
sleep 3 & SP=$!; BG=$SP
waitfor "[ -r /proc/$SP/stat ]"
: > "$Q/00000000000000000001.$SP.$(pst $SP)"
out=$(bash "$S" --probe 2>&1); rc=$?
[ $rc -eq 75 ] && [ "$out" = "heavy-run: busy: no holder; 1 queued ahead" ] && ok "probe: free lock but a live run queued, 75" || bad "probe queued: rc $rc $out"
[ "$(qcount)" -eq 1 ] && ok "probe takes no ticket" || bad "probe left $(qcount) tickets"
kill $SP 2>/dev/null; wait $SP 2>/dev/null; BG=""
out=$(bash "$S" --probe 2>&1); rc=$?
[ $rc -eq 0 ] && [ "$(qcount)" -eq 0 ] && ok "probe: a dead queued run does not count, and is removed" || bad "probe dead: rc $rc $out, $(qcount) left"
out=$(bash "$S" --probe 2>&1); rc=$?
bash "$S" --wait 0 -- true 2>/dev/null; rc2=$?
[ $rc -eq 0 ] && [ $rc2 -eq 0 ] && ok "a probe leaves the lock free" || bad "after probe: probe $rc, run $rc2"
bash "$S" --probe -- touch "$T/ran14" 2>/dev/null; rc=$?
[ $rc -eq 22 ] && [ ! -e "$T/ran14" ] && ok "probe with a command: 22, nothing run" || bad "probe + cmd: rc $rc"
PROBE=1 bash "$S" --wait 20 -- touch "$T/ran14b" 2>/dev/null; rc=$?
[ $rc -eq 0 ] && [ -e "$T/ran14b" ] && ok "PROBE in the environment is ignored" || bad "env PROBE: rc $rc"

echo "heavy-run: $pass passed, $fail failed"
[ $fail -eq 0 ]
