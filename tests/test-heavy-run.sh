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
# --host (stub ssh): auto takes the first free host, skips busy, unreachable, DIR-less and script-less hosts and says
# so, waits on the first busy host when none is free, is 75 with CMD not run when no host is usable; --dir; arguments
# arrive exactly; the job holds the remote host's lock with ~/.local/bin and the mise shims first on PATH; this host
# in the list runs here without ssh; bad names and an empty list are 22.
# Inside a Claude Code session (CLAUDECODE): an attached run past HEAVY_RUN_ATTACHED_MAX is stopped (124, lock freed,
# job gone), --attached and no CLAUDECODE are uncapped, a short job keeps its status, a bad cap is 60, --queue is never
# capped (friction 214a367), --probe and
# this host by --host cap at most once; --detach returns at once and its log ends with the job's status, the unit
# gets only PATH (without the entries under ~/.claude) and HEAVY_RUN_*; a relative or dir-less log, --attached or --probe with it are 22; no unit is 75.
# --small: this host only, under ionice -c3 nice -n 15 (stubbed), on its own lock apart from the heavy one (default
# ~/.cache/heavy-small.lock), --probe --small; 22 with --host or on a gate host (by short name, the default list too); the
# class is named on the pick line, in the holder file and on a detached unit's first log line; cap and detach stay small.
# A gate host that is also a lane host (HEAVY_RUN_LANE_HOSTS, default serialhub) runs --small, perturb jobs included; a
# gate-only host still refuses; the heavy perturb bar is unchanged there; an empty lane list restores the refusal.
# Host lists (18i, 18j): both read before any class runs, names checked label by label, gate hosts found by the
# lowercased short name, and a heavy run with no host name is 22. 18k: this host's name counts only from a hostname
# call that succeeded and only when all of it is a host name. 18l: routing keeps the domain (another domain is ssh).
# --long (19): --small's twin on its own lock (default ~/.cache/heavy-long.lock), apart from small and heavy; 22 with
# --small, --host, --dir or on a gate-only host; a small job past HEAVY_RUN_SMALL_WARN (default 900) is warned once and
# its holder line says long-after=HH:MM; long and heavy jobs never are; 0 turns it off; no warner outlives the run.
# --queue [--json] [--small] (20): the holder and the live waiters in order with who, class and since, no cwd or command; a
# ticket names who queued it; an older empty ticket is who unknown; a dead one is not listed; nothing taken or removed.
# The job record: one line per job (end, host, who, class, queue at entry, holder at entry, wait, run, exit, cmd) in
# HEAVY_RUN_JOBLOG (default ~/.local/state/heavy-run/jobs.log), a give-up (75) too, once for a capped run, nothing for
# --probe; control characters cleaned; a symlinked or unwritable log is said and never changes the status.
set -uo pipefail
R="$(cd "$(dirname "$0")/.." && pwd)"; S="$R/scripts/heavy-run.sh"
pass=0; fail=0
ok()  { echo "PASS: $*"; pass=$((pass + 1)); }
bad() { echo "FAIL: $*"; fail=$((fail + 1)); }
T=$(mktemp -d "${XDG_RUNTIME_DIR:-$HOME/.cache}/test-heavy-run.XXXXXX") || { echo "FAIL: mktemp"; exit 1; }
cleanup() { [ "$BASHPID" = "$$" ] || return 0; [ -n "${BG:-}" ] && kill $BG 2>/dev/null; wait 2>/dev/null; rm -rf -- "$T"; }
trap cleanup EXIT
# run from a private directory: a mutant that mangles a command line ("args not quoted") once wrote a stray file into the repo
mkdir -p -- "$T/cwd" && cd -- "$T/cwd" || { echo "FAIL: cd to the test's own directory"; exit 1; }
export HEAVY_RUN_LOCK="$T/lock" HEAVY_RUN_POLL=1
# every job runs through scripts/lane-tmp-run.sh (a private TMPDIR, ~/.cache/hr/<id>): HOME is this test's own,
# so no run directory is made in a real home, and df is a shim saying ext4, since $T may sit on a tmpfs
export HOME="$T/home"; mkdir -p "$HOME/.cache" "$T/dfshim"
printf '#!/bin/sh\nprintf "Type\\next4\\n"\n' > "$T/dfshim/df"; chmod +x "$T/dfshim/df"; export PATH="$T/dfshim:$PATH"
unset LANE LANE_TMP_BASE LANE_TMP_ALLOW_TMPFS
L="$T/lock"; H="$T/lock.holder"
unset AGENT_MAIL_FROM ASK_WHO
unset CLAUDECODE   # the suite runs inside a session too; section 17 sets it where it means to
# one slot, whatever host runs the suite: the gate hosts default to two (tests/test-heavy-run-capacity.sh covers slots)
unset HEAVY_RUN_HOST_SLOTS HEAVY_RUN_MAX_HOLD HEAVY_RUN_LANE_CAP; export HEAVY_RUN_SLOTS=1   # a gate submitter's lane cap (cap 1 serial gates) reaches the suite through the unit; the order rows assume the default
export HEAVY_RUN_MEM_FLOOR_MB=0   # the small-job memory floor is test-heavy-run-capacity.sh's; here the host's memory never decides
export HEAVY_RUN_MAX_LOAD=0 HEAVY_RUN_MAX_PAYLOAD=0   # the admission cap is test-heavy-run-admit.sh's; here the host's load and units never decide
export HEAVY_RUN_QPOLL=2 HEAVY_RUN_QPOLL_MIN=1   # the old 2 s look (a test seam: the 30 s floor is test-heavy-run-admit.sh's)
export HEAVY_RUN_MIN_FREE_GB=0 HEAVY_RUN_CONFIG=/nonexistent/config.json   # the free-space preflight is test-heavy-run-disk.sh's; here the host's disk never decides
export HEAVY_RUN_SMALL_SLOTS=1   # one small slot whatever this host's overlay says (test-heavy-run-small-slots.sh covers more)
waitfor() { local i; for i in $(seq 1 100); do eval "$1" && return 0; sleep 0.05; done; return 1; }

# 1. free lock: CMD runs, its status comes back
bash "$S" --wait 20 -- true; [ $? -eq 0 ] && ok "free lock: rc 0" || bad "free lock: rc 0"
bash "$S" --wait 20 -- bash -c 'exit 7'; [ $? -eq 7 ] && ok "CMD's own status (7)" || bad "CMD's own status (7)"
# a job's own 127 (a missing script or command) is its status, not "no such child": it must never read as 0
bash "$S" --wait 20 -- bash -c 'exit 127'; rc=$?; [ $rc -eq 127 ] && ok "CMD's own status 127 comes back" || bad "CMD's own 127 came back as $rc"
bash "$S" --wait 20 -- bash "$T/no-such-job.sh" 2>/dev/null; rc=$?; [ $rc -eq 127 ] && ok "a missing job script: 127, not 0" || bad "a missing job script came back as $rc"
# a signal passed on while waiting (xreview r1 and r2 of 570): the job's own final status comes back, 127 included. A copy
# of the script with no lane-tmp-run.sh beside it and the hold cap off (its timeout answers a passed-on TERM with 124), so
# the job itself gets the TERM. The job says ready only once its parent (the wrapper) catches TERM (SigCgt bit 15), and
# acks each TERM it handles; solo_end bounds the wait at 10 s and KILLs the wrapper and the job if either is left.
mkdir -p "$T/solo"; cp "$S" "$T/solo/heavy-run.sh"
cat > "$T/solo/job.sh" <<'JOB'
echo $$ > "$1.pid"; n=0
trap 'n=$((n+1)); : > "$1.ack$n"; [ "$n" -ge "$2" ] && exit "$3"' TERM
for i in $(seq 1 200); do m=$(awk '/^SigCgt:/{print $2}' "/proc/$PPID/status"); [ $((0x$m & 0x4000)) != 0 ] && break; sleep 0.05; done
: > "$1"; while :; do sleep 0.1; done
JOB
solo_end() {   # solo_end <wrapper pid> <job pid file>: rc= the wrapper's status, or "hung" (both then KILLed and reaped);
  local i      # not in $( ): a subshell cannot wait for this shell's child
  for i in $(seq 1 200); do kill -0 "$1" 2>/dev/null || break; sleep 0.05; done
  if kill -0 "$1" 2>/dev/null; then kill -KILL "$1" 2>/dev/null; wait "$1" 2>/dev/null; rc=hung; else wait "$1"; rc=$?; fi
  [ -s "$2" ] && kill -KILL "$(cat "$2")" 2>/dev/null; return 0
}
HEAVY_RUN_LOCK="$T/solo.lock" HEAVY_RUN_MAX_HOLD=0 bash "$T/solo/heavy-run.sh" --wait 20 -- bash "$T/solo/job.sh" "$T/r127" 1 127 2>/dev/null & hp=$!
waitfor '[ -e "$T/r127" ]' && kill -TERM "$hp"; solo_end "$hp" "$T/r127.pid"
[ "$rc" = 127 ] && ok "TERM passed on, the job answers 127: 127 comes back, not the interrupted wait's 143" || bad "TERM then a job's 127 came back as $rc"
HEAVY_RUN_LOCK="$T/solo.lock" HEAVY_RUN_MAX_HOLD=0 bash "$T/solo/heavy-run.sh" --wait 20 -- bash "$T/solo/job.sh" "$T/r9" 2 9 2>/dev/null & hp=$!
waitfor '[ -e "$T/r9" ]' && kill -TERM "$hp" && waitfor '[ -e "$T/r9.ack1" ]' && kill -TERM "$hp"; solo_end "$hp" "$T/r9.pid"
[ "$rc" = 9 ] && ok "two TERMs passed on (the second after the job acked the first), the job exits 9: 9 comes back" || bad "two TERMs then a job's 9 came back as $rc"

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
waitfor "[ -s '$H' ] && [ \"\$(qcount)\" -eq 0 ]"   # and out of the queue: the holder file is written before the holder's own ticket goes, and a count must not take that ticket for the waiter's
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
waitfor "[ -s '$H' ] && [ \"\$(qcount)\" -eq 0 ]"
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
waitfor "[ -s '$H' ] && [ \"\$(qcount)\" -eq 0 ]"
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
# 15. --host: the job runs on a lane host. A stub ssh plays the hosts: each host is a HOME under $T/hosts (so each has
# its own default lock), a host named in STUB_DOWN answers 255, and every call is logged by host.
SB="$T/stub"; mkdir -p "$SB" "$T/hosts" "$T/d15"
cat > "$SB/ssh" <<'EOF'
#!/usr/bin/env bash
while [ "${1:-}" = -o ]; do shift 2; done
h=$1; shift
echo "$h" >> "$STUB_LOG"
case " ${STUB_DOWN:-} " in *" $h "*) exit 255 ;; esac
mkdir -p "$STUB_HOSTS/$h"
exec env -u HEAVY_RUN_LOCK -u CLAUDECODE HOME="$STUB_HOSTS/$h" bash -c "$*"   # ssh carries no CLAUDECODE
EOF
chmod +x "$SB/ssh"
export HEAVY_RUN_SSH="$SB/ssh" STUB_HOSTS="$T/hosts" STUB_LOG="$T/sshlog" HEAVY_RUN_HOSTS="ha hb hc"
hl() { mkdir -p "$T/hosts/$1/.cache"; echo "$T/hosts/$1/.cache/heavy-job.lock"; }
where='echo "$HOME" > "$0"'

# 15a. all free: the first host, CMD's own status, the choice said
bash "$S" --host auto -- bash -c "$where; exit 7" "$T/w15a" 2> "$T/e15a"; rc=$?
[ $rc -eq 7 ] && [ "$(cat "$T/w15a")" = "$T/hosts/ha" ] && ok "--host auto: first free host, CMD's status" || bad "15a: rc $rc on $(cat "$T/w15a" 2>/dev/null)"
grep -q '^heavy-run: on ha (ha free), class heavy$' "$T/e15a" && ok "--host auto says its choice and the class" || bad "15a said: $(cat "$T/e15a")"
# 15b. the first host busy: the next free one, never the busy one
flock "$(hl ha)" sleep 5 & BG=$!; waitfor "! flock -n '$(hl ha)' true"
bash "$S" --host auto -- bash -c "$where" "$T/w15b" 2> "$T/e15b"
[ "$(cat "$T/w15b")" = "$T/hosts/hb" ] && ok "--host auto skips a busy host" || bad "15b ran on $(cat "$T/w15b" 2>/dev/null)"
grep -q 'on hb (ha busy; hb free)' "$T/e15b" && ok "busy host said" || bad "15b said: $(cat "$T/e15b")"
kill $BG 2>/dev/null; wait $BG 2>/dev/null; BG=""
# 15c. a host that does not answer is skipped and said
STUB_DOWN=ha bash "$S" --host auto -- bash -c "$where" "$T/w15c" 2> "$T/e15c"
[ "$(cat "$T/w15c")" = "$T/hosts/hb" ] && grep -q 'ha unreachable (rc 255); hb free' "$T/e15c" && ok "unreachable host skipped and said" || bad "15c: $(cat "$T/e15c")"
# 15d. all busy: waits on the first busy host; --wait 0 there is 75 and CMD never runs
flock "$(hl ha)" sleep 3 & B1=$!; flock "$(hl hb)" sleep 8 & B2=$!; flock "$(hl hc)" sleep 8 & B3=$!
waitfor "! flock -n '$(hl ha)' true && ! flock -n '$(hl hb)' true && ! flock -n '$(hl hc)' true"
bash "$S" --host auto --wait 0 -- touch "$T/ran15d" 2> "$T/e15d"; rc=$?
[ $rc -eq 75 ] && [ ! -e "$T/ran15d" ] && ok "all busy, --wait 0: 75, CMD not run" || bad "15d: rc $rc"
grep -q 'on ha (ha busy; hb busy; hc busy)' "$T/e15d" && ok "all busy: waits on the first" || bad "15d said: $(cat "$T/e15d")"
bash "$S" --host auto --wait 30 -- bash -c "$where" "$T/w15d" 2>/dev/null; rc=$?
[ $rc -eq 0 ] && [ "$(cat "$T/w15d")" = "$T/hosts/ha" ] && ok "all busy: runs on the first once it frees" || bad "15d wait: rc $rc on $(cat "$T/w15d" 2>/dev/null)"
kill $B1 $B2 $B3 2>/dev/null; wait $B1 $B2 $B3 2>/dev/null
# 15e. no host answers: 75, CMD never runs, each host said
STUB_DOWN="ha hb hc" bash "$S" --host auto -- touch "$T/ran15e" 2> "$T/e15e"; rc=$?
[ $rc -eq 75 ] && [ ! -e "$T/ran15e" ] && ok "no host: 75, CMD not run" || bad "15e: rc $rc"
grep -q 'no host can run it (ha unreachable (rc 255); hb unreachable (rc 255); hc unreachable (rc 255)); CMD not run' "$T/e15e" && ok "no host: each said" || bad "15e said: $(cat "$T/e15e")"
# 15f. --dir: the job runs there; a DIR no host has is skipped everywhere (75)
bash "$S" --host auto --dir "$T/d15" -- bash -c 'pwd > "$0"' "$T/w15f" 2>/dev/null
[ "$(cat "$T/w15f")" = "$T/d15" ] && ok "--dir: the job runs there" || bad "15f pwd: $(cat "$T/w15f" 2>/dev/null)"
bash "$S" --host auto --dir "$T/nope" -- touch "$T/ran15f" 2> "$T/e15f"; rc=$?
[ $rc -eq 75 ] && [ ! -e "$T/ran15f" ] && grep -q "ha has no $T/nope" "$T/e15f" && ok "missing DIR: skipped, 75" || bad "15f: rc $rc $(cat "$T/e15f")"
# 15g. no copy of the script on the host: skipped
HEAVY_RUN_REMOTE_SCRIPT="$T/none.sh" bash "$S" --host auto -- touch "$T/ran15g" 2> "$T/e15g"; rc=$?
[ $rc -eq 75 ] && [ ! -e "$T/ran15g" ] && grep -q "hb has no $T/none.sh" "$T/e15g" && ok "missing script: skipped, 75" || bad "15g: rc $rc $(cat "$T/e15g")"
# 15h. an explicit host
bash "$S" --host hc -- bash -c "$where" "$T/w15h" 2>/dev/null
[ "$(cat "$T/w15h")" = "$T/hosts/hc" ] && ok "--host NAME runs there" || bad "15h on $(cat "$T/w15h" 2>/dev/null)"
# 15i. arguments reach the host exactly (spaces, quotes, $, globs)
bash "$S" --host hb -- bash -c 'printf "%s|" "$@" > "$0"' "$T/w15i" "a b" "c'd" '$HOME' '*' 2>/dev/null
[ "$(cat "$T/w15i")" = "a b|c'd|\$HOME|*|" ] && ok "arguments arrive exactly" || bad "15i: $(cat "$T/w15i" 2>/dev/null)"
# 15j. on the host the job takes THAT host's lock, and finds ~/.local/bin and the mise shims first on PATH
bash "$S" --host hb --who lane-remote -- bash -c 'cat "$HOME/.cache/heavy-job.lock.holder" > "$0"; echo "$PATH" >> "$0"' "$T/w15j" 2>/dev/null
grep -q '^who=lane-remote ' "$T/w15j" && ok "the remote job holds the remote lock" || bad "15j holder: $(cat "$T/w15j")"
grep -q "^$T/hosts/hb/.local/bin:$T/hosts/hb/.local/share/mise/shims:" "$T/w15j" && ok "remote PATH: ~/.local/bin and mise shims first" || bad "15j PATH: $(tail -n 1 "$T/w15j")"
# 15k. this host in the list runs here, without ssh, under this host's lock
: > "$STUB_LOG"
HEAVY_RUN_HOSTS="$(hostname -s 2>/dev/null || hostname) ha" bash "$S" --host auto -- bash -c "cat '$H' > \"\$0\"" "$T/w15k" 2>/dev/null
[ ! -s "$STUB_LOG" ] && grep -q '^who=' "$T/w15k" && ok "this host: run here, no ssh, local lock" || bad "15k: ssh log [$(cat "$STUB_LOG")] holder [$(cat "$T/w15k" 2>/dev/null)]"
# 15l. usage: a bad host name, an empty list, --dir without --host
for args in "--host a;b -- true" "--host -x -- true" "--dir /tmp -- true" "--host"; do
  # shellcheck disable=SC2086
  bash "$S" $args >/dev/null 2>&1; rc=$?
  [ $rc -eq 22 ] && ok "usage '$args': 22" || bad "usage '$args': rc $rc"
done
HEAVY_RUN_HOSTS="ok -bad" bash "$S" --host auto -- touch "$T/ran15l" 2>/dev/null; rc=$?
[ $rc -eq 22 ] && [ ! -e "$T/ran15l" ] && ok "a bad name in HEAVY_RUN_HOSTS: 22" || bad "bad list: rc $rc"
HEAVY_RUN_HOSTS="" bash "$S" --host auto -- touch "$T/ran15l" 2>/dev/null; rc=$?
[ $rc -eq 22 ] && [ ! -e "$T/ran15l" ] && ok "an empty HEAVY_RUN_HOSTS: 22" || bad "empty list: rc $rc"
# 15m. --host auto reads the list as the --small refusal and the perturb bar do: commas and newlines separate, case folds
STUB_DOWN=ha HEAVY_RUN_HOSTS=$'HA,\nhb' bash "$S" --host auto -- bash -c "$where" "$T/w15m" 2> "$T/e15m"; rc=$?
[ $rc -eq 0 ] && [ "$(cat "$T/w15m" 2>/dev/null)" = "$T/hosts/hb" ] && grep -q 'ha unreachable (rc 255); hb free' "$T/e15m" \
  && ok "--host auto: a comma and newline list, upper case, read entry by entry" || bad "15m: rc $rc $(cat "$T/e15m")"
# 15m. the look is the host's own --probe, so a live run QUEUED there (lock free) makes it busy, never a free pick.
# The output file from the case above is removed first: it holds a path under $T, and the perturb bar reads a readable
# CMD word as a job script, so a $T whose path names perturb (the mutant runner's own temp dir) made this case refused
rm -f -- "$T/w15m"
sleep 4 & SP=$!; BG=$SP
waitfor "[ -r /proc/$SP/stat ]"
mkdir -p "$T/hosts/ha/.cache/heavy-job.lock.queue"; : > "$T/hosts/ha/.cache/heavy-job.lock"
: > "$T/hosts/ha/.cache/heavy-job.lock.queue/00000000000000000001.$SP.$(pst $SP)"
bash "$S" --host auto -- bash -c "$where" "$T/w15m" 2> "$T/e15m"
[ "$(cat "$T/w15m")" = "$T/hosts/hb" ] && grep -q 'on hb (ha busy; hb free)' "$T/e15m" && ok "--host auto: a live run queued on a host (lock free) is busy" \
  || bad "15m ran on $(cat "$T/w15m" 2>/dev/null): $(cat "$T/e15m")"
kill $SP 2>/dev/null; wait $SP 2>/dev/null; BG=""
# 15n. a copy older than the queue (no --probe: usage, 22) is skipped and said, never taken as free
printf '#!/usr/bin/env bash\nexit 22\n' > "$T/old-heavy-run.sh"
HEAVY_RUN_REMOTE_SCRIPT="$T/old-heavy-run.sh" bash "$S" --host auto -- touch "$T/ran15n" 2> "$T/e15n"; rc=$?
[ $rc -eq 75 ] && [ ! -e "$T/ran15n" ] && grep -q 'ha refuses --probe (an older heavy-run, or a bad lock path)' "$T/e15n" \
  && ok "an older copy (no --probe): skipped and said, 75" || bad "15n: rc $rc $(cat "$T/e15n")"
# 15o. --probe asks this host; with --host it is a usage error
: > "$STUB_LOG"
bash "$S" --probe --host auto >/dev/null 2> "$T/e15o"; rc=$?
[ $rc -eq 22 ] && [ ! -s "$STUB_LOG" ] && grep -q 'does not go with --host' "$T/e15o" \
  && ok "--probe with --host: 22, said, no host asked" || bad "15o: rc $rc ssh log [$(cat "$STUB_LOG")] $(cat "$T/e15o")"
unset HEAVY_RUN_SSH STUB_HOSTS STUB_LOG HEAVY_RUN_HOSTS

# 16. the job starts with SIGHUP and SIGINT at their default (friction 36a929a, Sen 16:3x 2026-12-17): a gate launched
# detached (nohup … &, setsid … & from a script) hands this wrapper both ignored, bash cannot reset an ignore it
# inherits, and dreamteam's own signal suites then failed for the launch (#488, #490). Positive control first: the
# same probe outside heavy-run, under the same ignores, sees both bits set, or a clear mask below proves nothing.
# 16, 16d and 16b run with HEAVY_RUN_MAX_HOLD=0, so no hold-cap timeout sits between env and the job: GNU timeout
# (coreutils 9.4) installs its own HUP/INT handlers, so its child starts with both at default whatever env did, and on a
# GNU host these cases could not see the env reset go (measured 2026-12-21: mutants "inherited ignores kept" and "only
# HUP reset" NOT RED on a GNU host, red on a uutils-timeout host, which keeps inherited ignores). 16e keeps one capped case.
sigbits() { local v; v=$(sed -n 's/^SigIgn:[[:space:]]*//p' "$1"); [ -n "$v" ] || { echo x; return; }; echo $(( 0x$v & 3 )); }
bash -c 'trap "" HUP INT; exec grep ^SigIgn: /proc/self/status' > "$T/ign-ctl"
c=$(sigbits "$T/ign-ctl")
HEAVY_RUN_MAX_HOLD=0 bash -c "trap '' HUP INT; exec bash '$S' --wait 20 -- grep ^SigIgn: /proc/self/status" > "$T/ign16" 2> "$T/e16"; rc=$?
j=$(sigbits "$T/ign16")
[ "$c" = 3 ] && [ $rc -eq 0 ] && [ "$j" = 0 ] && [ ! -s "$T/e16" ] \
  && ok "inherited HUP+INT ignores are reset to default in the job (control saw both set)" \
  || bad "16: control bits $c, rc $rc, job bits $j, stderr [$(cat "$T/e16")]"
# 16d. the reset reaches the lane-tmp-run.sh wrapper too (the job's parent): bash cannot trap a signal it inherits ignored,
# so a wrapper given INT ignored would neither stop nor remove its private TMPDIR on an INT (the job itself is reset by
# the wrapper either way, so 16 alone cannot see this)
HEAVY_RUN_MAX_HOLD=0 bash -c "trap '' HUP INT; exec bash '$S' --wait 20 -- sh -c 'tr \"\\\\0\" \" \" < /proc/\$PPID/cmdline; echo; grep ^SigIgn: /proc/\$PPID/status'" > "$T/ign16d" 2> "$T/e16d"; rc=$?
j=$(sigbits "$T/ign16d")
[ $rc -eq 0 ] && grep -q 'lane-tmp-run\.sh' "$T/ign16d" && [ "$j" = 0 ] \
  && ok "inherited HUP+INT ignores are reset in the lane-tmp-run wrapper too" \
  || bad "16d: rc $rc, wrapper bits $j, out [$(tr '\n' ' ' < "$T/ign16d")] stderr [$(cat "$T/e16d")]"
# 16f. SIGPIPE too (friction 2026-12-27 06:03): a systemd user unit, so every --detach job, starts with SIGPIPE ignored
# (IgnoreSIGPIPE= defaults to yes), and a Claude Code session's shell hands it on ignored as well; a suite that tests
# SIGPIPE was then red only through heavy-run. Control first, as in 16; uncapped, capped and --small.
pipebit() { local v; v=$(sed -n 's/^SigIgn:[[:space:]]*//p' "$1"); [ -n "$v" ] || { echo x; return; }; echo $(( (0x$v >> 12) & 1 )); }
bash -c 'trap "" PIPE; exec grep ^SigIgn: /proc/self/status' > "$T/ign-ctl-pipe"
c=$(pipebit "$T/ign-ctl-pipe")
# The --small case runs only where --small runs at all: a gate host that is not a lane host refuses --small by design
# (#555), so there the case is SKIPPED with a line naming why, never forced through a HEAVY_RUN_LANE_HOSTS override
# (gpu0 read this row red after #796, Sen 2026-12-27 22:31). The lists are heavy-run's own defaults unless set.
me16f=$(hostname -s 2>/dev/null || hostname); me16f=$(printf '%s' "${me16f%%.*}" | tr 'A-Z' 'a-z')
gates16f=${HEAVY_RUN_HOSTS-$(sed -n 's/.*HEAVY_RUN_HOSTS-\([^}]*\)}.*/\1/p' "$S" | head -n 1)}
lanes16f=${HEAVY_RUN_LANE_HOSTS-$(sed -n 's/.*HEAVY_RUN_LANE_HOSTS-\([^}]*\)}.*/\1/p' "$S" | head -n 1)}
gates16f=$(printf '%s' "$gates16f" | tr ',\n' '  ' | tr 'A-Z' 'a-z'); lanes16f=$(printf '%s' "$lanes16f" | tr ',\n' '  ' | tr 'A-Z' 'a-z')
gateonly16f=0
case " $gates16f " in *" $me16f "*) case " $lanes16f " in *" $me16f "*) ;; *) gateonly16f=1 ;; esac ;; esac
for how in "0" "60" "0 --small"; do
  read -r hold cls <<< "$how"
  if [ "$cls" = --small ] && [ "$gateonly16f" = 1 ]; then
    echo "SKIP: 16f ($how): this host ($me16f) is a gate host (HEAVY_RUN_HOSTS: $gates16f) and not a lane host (HEAVY_RUN_LANE_HOSTS: $lanes16f), where --small never runs (#555); the case runs on a lane host"
    continue
  fi
  HEAVY_RUN_MAX_HOLD=$hold bash -c "trap '' PIPE; exec bash '$S' --wait 20 $cls -- grep ^SigIgn: /proc/self/status" > "$T/ign16f" 2> "$T/e16f"; rc=$?
  j=$(pipebit "$T/ign16f")
  [ "$c" = 1 ] && [ $rc -eq 0 ] && [ "$j" = 0 ] \
    && ok "an inherited SIGPIPE ignore is reset to default in the job (hold $hold${cls:+, $cls}; control saw it set)" \
    || bad "16f ($how): control bit $c, rc $rc, job bit $j, stderr [$(cat "$T/e16f")]"
done
# 16b. the reset keeps the job's own status and its arguments exactly (a dash-led one among them)
HEAVY_RUN_MAX_HOLD=0 bash -c "trap '' HUP INT; exec bash '$S' --wait 20 -- bash -c 'printf \"%s|\" \"\$@\"; exit 9' x -i 'a b'" > "$T/o16b" 2>&1; rc=$?
[ $rc -eq 9 ] && [ "$(cat "$T/o16b")" = "-i|a b|" ] && ok "after the reset: CMD's status (9) and its arguments arrive exactly" \
  || bad "16b: rc $rc out [$(cat "$T/o16b")]"
# 16e. the capped path (the default for a heavy job) still starts the job with both at default: a hold-cap timeout sits
# between env and the job here (on a uutils host this is the env reset seen through timeout; on a GNU host timeout's own)
HEAVY_RUN_MAX_HOLD=60 bash -c "trap '' HUP INT; exec bash '$S' --wait 20 -- grep ^SigIgn: /proc/self/status" > "$T/ign16e" 2> "$T/e16e"; rc=$?
j=$(sigbits "$T/ign16e")
[ $rc -eq 0 ] && [ "$j" = 0 ] && [ ! -s "$T/e16e" ] \
  && ok "capped (HEAVY_RUN_MAX_HOLD=60): the job still starts with HUP+INT at default" \
  || bad "16e: rc $rc, job bits $j, stderr [$(cat "$T/e16e")]"
# 16c. an env with no --default-signal: said on stderr, the job still runs with its own status
mkdir -p "$T/oldenv"
printf '#!/bin/sh\ncase "$1" in --default-signal*) echo "env: unrecognized option" >&2; exit 125 ;; esac\nexec /usr/bin/env "$@"\n' > "$T/oldenv/env"
chmod +x "$T/oldenv/env"
PATH="$T/oldenv:$PATH" bash "$S" --wait 20 -- bash -c 'exit 6' 2> "$T/e16c"; rc=$?
[ $rc -eq 6 ] && grep -q 'no --default-signal; the job keeps the signal dispositions it inherited' "$T/e16c" \
  && ok "an env without --default-signal: said, the job still runs (6)" || bad "16c: rc $rc $(cat "$T/e16c")"

# 17. detached, or capped (friction ffbb05b, 2026-12-19): Claude Code reaps a session's background shells under memory
# pressure, so inside a session (CLAUDECODE set) an attached run is stopped after HEAVY_RUN_ATTACHED_MAX seconds
# unless --attached, and --detach LOG hands the run to a transient user unit. A stub systemd-run plays the user
# manager: it logs its arguments, keeps only the -E variables (as a unit would), appends stdout and stderr to the
# StandardOutput= file and returns at once with the job still running.
cat > "$SB/systemd-run" <<'EOF'
#!/usr/bin/env bash
printf '%s\n' "$@" > "$STUB_SDR_LOG"
[ -z "${STUB_SDR_FAIL:-}" ] || exit 1
envs=(); out=""; wd=""
while [ $# -gt 0 ]; do
  case "$1" in
    -E) envs+=("$2"); shift 2 ;;
    -p) case "$2" in StandardOutput=append:*) out=${2#StandardOutput=append:} ;; esac; shift 2 ;;
    --working-directory=*) wd=${1#--working-directory=}; shift ;;
    --) shift; break ;;
    *) shift ;;
  esac
done
[ -n "$out" ] && [ -n "$wd" ] || exit 9
( cd "$wd" && setsid env -i HOME="$HOME" "${envs[@]}" "$@" >> "$out" 2>&1 < /dev/null & )   # a user unit has HOME
exit 0
EOF
chmod +x "$SB/systemd-run"
export HEAVY_RUN_SYSTEMD_RUN="$SB/systemd-run" STUB_SDR_LOG="$T/sdrlog"

# 17a. inside a session, attached, longer than the cap: stopped, 124, the way out said; the lock is free after
t0=$SECONDS
CLAUDECODE=1 HEAVY_RUN_ATTACHED_MAX=2 bash "$S" --wait 20 -- bash -c "sleep 4; touch '$T/ran17a'" 2> "$T/e17a"; rc=$?
el=$((SECONDS - t0))
[ $rc -eq 124 ] && [ $el -lt 4 ] && ok "inside a session, attached past the cap: stopped (124) after ${el}s" || bad "17a: rc $rc after ${el}s $(cat "$T/e17a")"
grep -q 'stopped after 2s (attached inside a Claude Code session); run it again with --detach LOG' "$T/e17a" \
  && ok "the stop names the cap and --detach" || bad "17a message: $(cat "$T/e17a")"
sleep 4; [ ! -e "$T/ran17a" ] && ok "the stopped job did not run on" || bad "17a: the job ran on after the stop"
bash "$S" --wait 0 -- true; [ $? -eq 0 ] && ok "the lock is free after a stop" || bad "17a: the lock is held after a stop"
# 17b. --attached lifts the cap; outside a session (no CLAUDECODE) there is none (negative controls)
CLAUDECODE=1 HEAVY_RUN_ATTACHED_MAX=1 bash "$S" --attached --wait 20 -- bash -c 'sleep 3; exit 5' 2> "$T/e17b"; rc=$?
[ $rc -eq 5 ] && ! grep -q 'limited to' "$T/e17b" && ok "--attached: no cap, CMD's own status (5)" || bad "17b: rc $rc $(cat "$T/e17b")"
HEAVY_RUN_ATTACHED_MAX=1 bash "$S" --wait 20 -- bash -c 'sleep 3; exit 5' 2> "$T/e17b2"; rc=$?
[ $rc -eq 5 ] && ! grep -q 'limited to' "$T/e17b2" && ok "no CLAUDECODE: no cap (5)" || bad "17b2: rc $rc $(cat "$T/e17b2")"
# 17c. under the cap a short job keeps its own status and its arguments exactly, and the limit is said once
CLAUDECODE=1 HEAVY_RUN_ATTACHED_MAX=20 bash "$S" --wait 20 -- bash -c 'printf "%s|" "$@"; exit 7' x -i 'a b' > "$T/o17c" 2> "$T/e17c"; rc=$?
[ $rc -eq 7 ] && [ "$(cat "$T/o17c")" = "-i|a b|" ] && [ "$(grep -c 'limited to 20s' "$T/e17c")" = 1 ] \
  && ok "under the cap: CMD's status (7), arguments exact, said once" || bad "17c: rc $rc out [$(cat "$T/o17c")] $(cat "$T/e17c")"
# 17d. a bad HEAVY_RUN_ATTACHED_MAX is the default, never no cap; --probe is never capped
CLAUDECODE=1 HEAVY_RUN_ATTACHED_MAX=0 bash "$S" --wait 20 -- true 2> "$T/e17d"
grep -q 'limited to 60s' "$T/e17d" && ok "a bad cap value is 60" || bad "17d: $(cat "$T/e17d")"
CLAUDECODE=1 HEAVY_RUN_ATTACHED_MAX=1 bash "$S" --probe 2> "$T/e17d2"; rc=$?
[ $rc -eq 0 ] && ! grep -q 'limited to' "$T/e17d2" && ok "--probe: never capped (0)" || bad "17d2: rc $rc $(cat "$T/e17d2")"
# 17d3. --queue is a read, never capped (friction 214a367: inside a session it printed the cap line and the usage text, no queue)
for qa in "--queue" "--queue --json" "--queue --json --small" "--queue --long"; do
  CLAUDECODE=1 HEAVY_RUN_ATTACHED_MAX=1 bash "$S" $qa > "$T/o17d3" 2> "$T/e17d3"; rc=$?
  [ $rc -eq 0 ] && ! grep -q 'limited to' "$T/e17d3" && ! grep -q '^usage:' "$T/e17d3" && [ -s "$T/o17d3" ] \
    && ok "$qa inside a session: never capped, answers (0)" || bad "17d3 $qa: rc $rc out [$(head -c 200 "$T/o17d3")] err [$(head -c 200 "$T/e17d3")]"
done
CLAUDECODE=1 HEAVY_RUN_ATTACHED_MAX=1 bash "$S" --queue --json > "$T/o17d4" 2>/dev/null
jq -e '.class == "heavy"' "$T/o17d4" >/dev/null 2>&1 && ok "--queue --json inside a session is JSON" || bad "17d4: [$(head -c 200 "$T/o17d4")]"
# 17e. this host picked by --host, inside a session: capped once, never twice (the inner run is --attached)
CLAUDECODE=1 HEAVY_RUN_ATTACHED_MAX=20 HEAVY_RUN_HOSTS="$(hostname -s 2>/dev/null || hostname)" bash "$S" --host auto -- bash -c 'exit 4' 2> "$T/e17e"; rc=$?
[ $rc -eq 4 ] && [ "$(grep -c 'limited to' "$T/e17e")" = 1 ] && ok "this host by --host: capped once (4)" || bad "17e: rc $rc $(cat "$T/e17e")"
CLAUDECODE=1 HEAVY_RUN_ATTACHED_MAX=1 HEAVY_RUN_HOSTS="$(hostname -s 2>/dev/null || hostname)" bash "$S" --attached --host auto -- bash -c 'sleep 3; exit 4' 2> "$T/e17e2"; rc=$?
[ $rc -eq 4 ] && ! grep -q 'limited to' "$T/e17e2" && ok "this host by --host: --attached carried to the inner run (4)" || bad "17e2: rc $rc $(cat "$T/e17e2")"
# 17i. a run inside a capped run (HEAVY_RUN_CAPPED) is not capped again: the outer limit bounds it
CLAUDECODE=1 HEAVY_RUN_CAPPED=1 HEAVY_RUN_ATTACHED_MAX=1 bash "$S" --wait 20 -- bash -c 'sleep 3; exit 3' 2> "$T/e17i"; rc=$?
[ $rc -eq 3 ] && ! grep -q 'limited to' "$T/e17i" && ok "inside a capped run: not capped again (3)" || bad "17i: rc $rc $(cat "$T/e17i")"
# 17f. --detach: returns at once (0) while the job runs; the log gets the job's output and, last, its status
mkdir -p "$T/d17"
t0=$SECONDS
CLAUDECODE=1 NOT_PASSED=x bash "$S" --detach "$T/d17/job.log" --who 'lane x' --wait 20 -- bash -c 'sleep 2; echo "cc=${CLAUDECODE:-none} np=${NOT_PASSED:-none} lock=${HEAVY_RUN_LOCK:-none}"; exit 7' 2> "$T/e17f"; rc=$?
el=$((SECONDS - t0))
[ $rc -eq 0 ] && [ $el -lt 2 ] && ok "--detach: back at once (0, ${el}s)" || bad "17f: rc $rc after ${el}s $(cat "$T/e17f")"
grep -q 'detached as heavy-run-lane_x-[0-9]*-[0-9]*\.service' "$T/e17f" && ok "--detach names the unit" || bad "17f message: $(cat "$T/e17f")"
waitfor "grep -q '^heavy-run: exit' '$T/d17/job.log' 2>/dev/null" || sleep 5
tail -n 1 "$T/d17/job.log" | grep -q '^heavy-run: exit 7 at 20' && ok "the log's last line is the job's status (7)" || bad "17f log: $(cat "$T/d17/job.log")"
grep -qx "cc=none np=none lock=$T/lock" "$T/d17/job.log" && ok "the unit gets PATH and HEAVY_RUN_*, not CLAUDECODE or the rest" \
  || bad "17f env: $(cat "$T/d17/job.log")"
grep -qx -- '--user' "$STUB_SDR_LOG" && grep -qx -- '--collect' "$STUB_SDR_LOG" && grep -qx -- '--attached' "$STUB_SDR_LOG" \
  && ok "a collected user unit, its inner run --attached" || bad "17f args: $(tr '\n' ' ' < "$STUB_SDR_LOG")"
# 17f2. a unit that starts with SIGPIPE ignored, as systemd's do: the detached job still has it at default (see 16f)
bash -c "trap '' PIPE; exec bash '$S' --detach '$T/d17/pipe.log' --who pipe --wait 20 -- grep ^SigIgn: /proc/self/status" 2> "$T/e17f2"; rc=$?
waitfor "grep -q '^heavy-run: exit' '$T/d17/pipe.log' 2>/dev/null" || sleep 5
j=$(pipebit "$T/d17/pipe.log")
[ $rc -eq 0 ] && [ "$j" = 0 ] && ok "--detach: a unit's SIGPIPE ignore is reset to default in the job" \
  || bad "17f2: rc $rc, job bit $j, log [$(cat "$T/d17/pipe.log")] $(cat "$T/e17f2")"
# 17j. --detach: the unit's PATH has no entry under ~/.claude (a session's rm-guard shim, 2026-12-20: a suite that forbids
# touching ~/.claude read 87 setup errors); every other entry stays, in order. An attached run keeps the caller's PATH.
c17=$HOME/.claude; p17=$PATH   # the test's own PATH, with its df stub
PATH="$c17/rm-guard/ab12:$T/x dir:$c17:$HOME/.claude-other/bin:$c17/plugins/bin:$p17:$HOME/x/.claude/bin:$c17/last" \
  bash "$S" --detach "$T/d17/path.log" --wait 20 -- bash -c 'echo "path=$PATH"' 2> "$T/e17j"; rc=$?
[ $rc -eq 0 ] && grep -qxF "PATH=$T/x dir:$HOME/.claude-other/bin:$p17:$HOME/x/.claude/bin" "$STUB_SDR_LOG" \
  && ok "--detach: ~/.claude and its subdirectories dropped from the unit's PATH, the rest kept in order" \
  || bad "17j: rc $rc $(grep '^PATH=' "$STUB_SDR_LOG") $(cat "$T/e17j")"
waitfor "grep -q '^heavy-run: exit' '$T/d17/path.log' 2>/dev/null" || sleep 5
grep -q '^path=' "$T/d17/path.log" && ! grep '^path=' "$T/d17/path.log" | tr ':=' '\n\n' | grep -qE "^$c17(/|\$)" \
  && ok "the detached job itself sees no ~/.claude entry" || bad "17j job: $(cat "$T/d17/path.log")"
PATH="$p17:/opt/a b/bin" bash "$S" --detach "$T/d17/path2.log" --wait 20 -- true 2>/dev/null
grep -qxF "PATH=$p17:/opt/a b/bin" "$STUB_SDR_LOG" && ok "control: a PATH with no ~/.claude entry is passed as it is" \
  || bad "17j control: $(grep '^PATH=' "$STUB_SDR_LOG")"
waitfor "grep -q '^heavy-run: exit' '$T/d17/path2.log' 2>/dev/null" || sleep 5
o17=$(PATH="$c17/rm-guard/ab12:$p17" bash "$S" --wait 20 -- bash -c 'echo "$PATH"' 2>/dev/null)
case $o17 in "$c17/rm-guard/ab12:$p17"*) ok "control: an attached run keeps the caller's PATH" ;; *) bad "17j attached: $o17" ;; esac
# 17g. --detach refusals: a relative log, a log with no directory, with --attached, with --probe (22); CMD never runs
for args in "--detach rel.log" "--detach $T/nodir/x.log" "--detach $T/d17/y.log --attached"; do
  bash "$S" $args --wait 20 -- touch "$T/ran17g" 2>/dev/null; rc=$?
  [ $rc -eq 22 ] && [ ! -e "$T/ran17g" ] && ok "refused (22): $args" || bad "17g: rc $rc for $args"
done
for args in "--probe --detach $T/d17/z.log" "--probe --attached"; do
  bash "$S" $args 2>/dev/null; rc=$?; [ $rc -eq 22 ] && ok "refused (22): $args" || bad "17g: rc $rc for $args"
done
# 17h. systemd-run cannot start the unit: 75, CMD not run, said
STUB_SDR_FAIL=1 bash "$S" --detach "$T/d17/f.log" --wait 20 -- touch "$T/ran17h" 2> "$T/e17h"; rc=$?
sleep 1; [ $rc -eq 75 ] && [ ! -e "$T/ran17h" ] && grep -q 'could not start the job' "$T/e17h" \
  && ok "systemd-run failing: 75, CMD not run" || bad "17h: rc $rc $(cat "$T/e17h")"

# 18. --small (Flow bf75f578): a short job runs on THIS host, never on a gate host, always under ionice -c3 nice -n 15,
# one at a time on its own lock (HEAVY_RUN_SMALL_LOCK, default ~/.cache/heavy-small.lock), apart from the heavy lock. A
# job needing seconds per mutant sat a day in a gate host's heavy queue and gave up (75); run here it took 9 min. Stub
# ionice and nice (first on PATH, as 16c stubs env) log their arguments and run the rest: no test reads real priorities.
export HEAVY_RUN_SMALL_LOCK="$T/small" HEAVY_RUN_HOSTS="gate-a gate-b"   # this host is not a gate host here
export HEAVY_RUN_LANE_HOSTS=""   # no lane hosts until 18h: 18e's refusals must not depend on which host runs the suite
SH="$T/small.holder"; ME=$(hostname -s 2>/dev/null || hostname)
mkdir -p "$T/prio" "$T/hn"
cat > "$T/prio/ionice" <<'EOF'
#!/usr/bin/env bash
printf 'ionice %s\n' "$*" >> "$STUB_PRIO_LOG"
while [ "${1#-}" != "$1" ]; do shift; done
exec "$@"
EOF
cat > "$T/prio/nice" <<'EOF'
#!/usr/bin/env bash
printf 'nice %s\n' "$*" >> "$STUB_PRIO_LOG"
[ "${1:-}" = -n ] && shift 2
[ "${1:-}" = -- ] && shift
exec "$@"
EOF
cat > "$T/hn/hostname" <<'EOF'
#!/usr/bin/env bash
case "${1:-}" in -s) echo "${STUB_HOSTNAME%%.*}" ;; *) echo "$STUB_HOSTNAME" ;; esac
EOF
chmod +x "$T/prio/ionice" "$T/prio/nice" "$T/hn/hostname"
export STUB_PRIO_LOG="$T/priolog"

# 18a. a small job: CMD's status and arguments exact, run as ionice -c3 nice -n 15 -- CMD, the pick line names the class
: > "$STUB_PRIO_LOG"
PATH="$T/prio:$PATH" bash "$S" --small --wait 20 -- bash -c 'printf "%s|" "$@"; exit 7' x -i 'a b' > "$T/o18a" 2> "$T/e18a"; rc=$?
[ $rc -eq 7 ] && [ "$(cat "$T/o18a")" = "-i|a b|" ] && ok "--small: CMD's status (7), arguments exact" || bad "18a: rc $rc out [$(cat "$T/o18a")] $(cat "$T/e18a")"
sed -n 1p "$STUB_PRIO_LOG" | grep -q '^ionice -c3 nice -n 15 -- bash -c ' && sed -n 2p "$STUB_PRIO_LOG" | grep -q '^nice -n 15 -- bash -c ' \
  && ok "--small: the job runs under ionice -c3 nice -n 15" || bad "18a priority: [$(tr '\n' ' ' < "$STUB_PRIO_LOG")]"
grep -qx "heavy-run: on this host ($ME), class small" "$T/e18a" && ok "--small: the pick line names this host and the class" || bad "18a said: $(cat "$T/e18a")"
# a heavy run adds neither (nothing else about it changes)
: > "$STUB_PRIO_LOG"
PATH="$T/prio:$PATH" bash "$S" --wait 20 -- true 2> "$T/e18a2"; rc=$?
[ $rc -eq 0 ] && [ ! -s "$STUB_PRIO_LOG" ] && [ ! -s "$T/e18a2" ] && ok "a heavy run: no ionice or nice added, nothing said" || bad "18a2: rc $rc [$(cat "$STUB_PRIO_LOG")] $(cat "$T/e18a2")"
# 18b. the holder file names the class (real ionice and nice here)
bash "$S" --small --wait 20 --who small-a -- bash -c "cat '$SH' > '$T/s18b'" 2>/dev/null; rc=$?
[ $rc -eq 0 ] && grep -q '^who=small-a host=[^ ]* class=small pid=[0-9]* start=20' "$T/s18b" && ok "--small: holder line says class=small" || bad "18b small: rc $rc $(cat "$T/s18b" 2>/dev/null)"
bash "$S" --wait 20 --who heavy-a -- bash -c "cat '$H' > '$T/h18b'"
grep -q '^who=heavy-a host=[^ ]* class=heavy pid=[0-9]* start=20' "$T/h18b" && ok "a heavy run: holder line says class=heavy" || bad "18b heavy: $(cat "$T/h18b")"
# 18c. its own lock: the heavy lock held, a small job runs; the small lock held, the next small job waits or is 75, a heavy one runs
flock "$L" sleep 3 & BG=$!; waitfor "! flock -n '$L' true"
bash "$S" --small --wait 0 -- touch "$T/ran18c" 2>/dev/null; rc=$?
[ $rc -eq 0 ] && [ -e "$T/ran18c" ] && ok "--small: runs while the heavy lock is held" || bad "18c: rc $rc with the heavy lock held"
out=$(bash "$S" --probe --small 2>&1); rc=$?
[ $rc -eq 0 ] && [ "$out" = "heavy-run: free (class small)" ] && ok "--probe --small: free while the heavy lock is held" || bad "18c probe: rc $rc $out"
wait $BG 2>/dev/null; BG=""   # never kill flock(1) here: its sleep child would keep the heavy lock
bash "$S" --small --wait 20 --who small-hold -- sleep 3 & BG=$!; waitfor "[ -s '$SH' ]"
bash "$S" --small --wait 0 -- touch "$T/ran18c2" 2> "$T/e18c"; rc=$?
[ $rc -eq 75 ] && [ ! -e "$T/ran18c2" ] && grep -q 'busy: who=small-hold host=[^ ]* class=small ' "$T/e18c" \
  && ok "--small: the small lock held, --wait 0 is 75 and names the holder" || bad "18c busy: rc $rc $(cat "$T/e18c")"
out=$(bash "$S" --probe --small 2>&1); rc=$?
[ $rc -eq 75 ] && [[ "$out" == "heavy-run: busy: who=small-hold "* ]] && ok "--probe --small: busy, names the holder (75)" || bad "18c probe busy: rc $rc $out"
bash "$S" --wait 0 -- touch "$T/ran18c3" 2>/dev/null; rc=$?
[ $rc -eq 0 ] && [ -e "$T/ran18c3" ] && ok "a heavy job runs while a small one holds" || bad "18c heavy: rc $rc"
bash "$S" --small --wait 20 -- true 2> "$T/e18c4"; rc=$?
[ $rc -eq 0 ] && grep -q 'waiting up to 20s (one small job per host): who=small-hold ' "$T/e18c4" && ok "--small: waits its turn on the small lock" || bad "18c wait: rc $rc $(cat "$T/e18c4")"
wait $BG 2>/dev/null; BG=""
# 18d. the default small lock is ~/.cache/heavy-small.lock, never the heavy one
mkdir -p "$T/home18"
HOME="$T/home18" bash -c 'unset HEAVY_RUN_SMALL_LOCK HEAVY_RUN_LOCK; bash "$0" --small -- true' "$S" 2>/dev/null
[ -f "$T/home18/.cache/heavy-small.lock" ] && [ ! -e "$T/home18/.cache/heavy-job.lock" ] && ok "--small: default lock ~/.cache/heavy-small.lock" \
  || bad "18d: $(ls -A "$T/home18/.cache" 2>/dev/null | tr '\n' ' ')"
# 18e. refusals (22, CMD never run, nothing started): with --host; on a gate host, by short name; on a host of the default list
for args in "--small --host auto" "--small --host gate-a" "--small --dir $T/d15"; do
  # shellcheck disable=SC2086
  bash "$S" $args -- touch "$T/ran18e" 2>/dev/null; rc=$?
  [ $rc -eq 22 ] && [ ! -e "$T/ran18e" ] && ok "refused (22): $args" || bad "18e: rc $rc for $args"
done
: > "$STUB_SDR_LOG"
for hl in "gate-a $ME gate-b" "$ME.example.lan"; do
  HEAVY_RUN_HOSTS="$hl" bash "$S" --small --detach "$T/d17/g.log" -- touch "$T/ran18e" 2> "$T/e18e"; rc=$?
  [ $rc -eq 22 ] && [ ! -e "$T/ran18e" ] && [ ! -s "$STUB_SDR_LOG" ] && grep -q "this host ($ME) is in HEAVY_RUN_HOSTS" "$T/e18e" \
    && ok "--small on a gate host ($hl): 22, said, no unit" || bad "18e gate [$hl]: rc $rc $(cat "$T/e18e")"
done
gate1=$(sed -n 's/.*HEAVY_RUN_HOSTS-\([^}]*\)}.*/\1/p' "$S" | head -n 1 | awk '{print $1}')
env -u HEAVY_RUN_HOSTS PATH="$T/hn:$PATH" STUB_HOSTNAME="$gate1.example" bash "$S" --small -- touch "$T/ran18e" 2>/dev/null; rc=$?
[ -n "$gate1" ] && [ $rc -eq 22 ] && [ ! -e "$T/ran18e" ] && ok "--small on a host of the default gate list: 22" || bad "18e default list [$gate1]: rc $rc"
env -u HEAVY_RUN_HOSTS PATH="$T/hn:$PATH" STUB_HOSTNAME= bash "$S" --small -- touch "$T/ran18e" 2> "$T/e18e2"; rc=$?
[ $rc -eq 22 ] && [ ! -e "$T/ran18e" ] && grep -q "cannot read this host's name" "$T/e18e2" && ok "--small with no host name: 22, said" || bad "18e no name: rc $rc $(cat "$T/e18e2")"
env -u HEAVY_RUN_HOSTS PATH="$T/hn:$PATH" STUB_HOSTNAME=not-a-gate bash "$S" --small -- touch "$T/ran18e" 2>/dev/null; rc=$?
[ $rc -eq 0 ] && [ -e "$T/ran18e" ] && ok "--small off the default gate list: runs (negative control)" || bad "18e control: rc $rc"
u=$(bash "$S" 2>&1); [[ "$u" == *"[--small | --long | --host"*"--probe [--small | --long]"* ]] && ok "the usage line names --small and --long" || bad "usage line: $u"
# 18f. under the cap the inner run is small too (its lock, its class), capped once
CLAUDECODE=1 HEAVY_RUN_ATTACHED_MAX=20 bash "$S" --small --wait 20 -- bash -c "cat '$SH' > '$T/s18f'; exit 4" 2> "$T/e18f"; rc=$?
[ $rc -eq 4 ] && grep -q ' class=small ' "$T/s18f" && [ "$(grep -c 'limited to' "$T/e18f")" = 1 ] \
  && ok "--small under the cap: still small, capped once (4)" || bad "18f: rc $rc [$(cat "$T/s18f" 2>/dev/null)] $(cat "$T/e18f")"
# 18g. --detach: the unit's run is small, and the log's first line names the unit and the class (heavy for 17f's log)
CLAUDECODE=1 bash "$S" --detach "$T/d17/small.log" --small --who small-d --wait 20 -- bash -c 'cat "$HEAVY_RUN_SMALL_LOCK.holder"; exit 3' 2> "$T/e18g"; rc=$?
[ $rc -eq 0 ] && grep -q 'detached as heavy-run-small-d-[0-9]*-[0-9]*\.service, class small;' "$T/e18g" && grep -qx -- '--small' "$STUB_SDR_LOG" \
  && ok "--detach --small: the unit's run is --small, the class said" || bad "18g: rc $rc $(cat "$T/e18g") [$(tr '\n' ' ' < "$STUB_SDR_LOG")]"
waitfor "grep -q '^heavy-run: exit' '$T/d17/small.log' 2>/dev/null" || sleep 5
head -n 1 "$T/d17/small.log" | grep -q '^heavy-run: unit heavy-run-small-d-[0-9]*-[0-9]*\.service, class small, started 20' \
  && grep -q '^who=small-d host=[^ ]* class=small ' "$T/d17/small.log" && tail -n 1 "$T/d17/small.log" | grep -q '^heavy-run: exit 3 at 20' \
  && ok "the small unit's log: first line the class, the job small, last line its status (3)" || bad "18g log: $(cat "$T/d17/small.log")"
head -n 1 "$T/d17/job.log" | grep -q '^heavy-run: unit heavy-run-lane_x-[0-9]*-[0-9]*\.service, class heavy, started 20' \
  && ok "a heavy unit's log: first line names class heavy" || bad "18g heavy log: $(head -n 1 "$T/d17/job.log")"
# 18h. a lane host that is also a gate host (HEAVY_RUN_LANE_HOSTS, default "serialhub"; 2026-12-21): --small runs there,
# a perturb or mutant job included, under the same priority and small lock; a gate-only host still refuses (22); a heavy
# perturb job there is still barred; an empty lane list restores the refusal; a lane host off the gate list is as before.
# The host name is the stub's (STUB_HOSTNAME), never this machine's. Job files are relative: the bar reads their text,
# and a harness may put $T under a directory whose name says perturb.
mkdir -p t18h
printf 'touch t18h/ran-p\n' > t18h/perturb-y.sh
printf '#!/bin/sh\nbash t18h/perturb-y.sh\n' > t18h/job-m.sh
hn() { PATH="$T/prio:$T/hn:$PATH" STUB_HOSTNAME=$1 env "${@:2}"; }   # NAME [VAR=val...] CMD...: as host NAME, priorities stubbed
: > "$STUB_PRIO_LOG"
hn lh.example HEAVY_RUN_HOSTS="go lh" HEAVY_RUN_LANE_HOSTS="lh" bash "$S" --small --wait 20 --who lane-h -- bash t18h/perturb-y.sh 2> "$T/e18h1"; rc=$?
[ $rc -eq 0 ] && [ -e t18h/ran-p ] && grep -qx 'heavy-run: on this host (lh), class small' "$T/e18h1" \
  && ok "--small on a lane host that is also a gate host: a perturb job runs" || bad "18h lane+gate perturb: rc $rc $(cat "$T/e18h1")"
sed -n 1p "$STUB_PRIO_LOG" | grep -q '^ionice -c3 nice -n 15 -- bash t18h/perturb-y.sh' \
  && ok "--small on a lane+gate host: still under ionice -c3 nice -n 15" || bad "18h priority: [$(tr '\n' ' ' < "$STUB_PRIO_LOG")]"
rm -f t18h/ran-p
hn lh HEAVY_RUN_HOSTS="go lh.example.lan" HEAVY_RUN_LANE_HOSTS="lh.example.lan" bash "$S" --small --wait 20 -- bash t18h/job-m.sh 2> "$T/e18h2"; rc=$?
[ $rc -eq 0 ] && [ -e t18h/ran-p ] && ok "--small on a lane+gate host (dotted entries): a job script that runs a perturb runs" || bad "18h job script: rc $rc $(cat "$T/e18h2")"
rm -f t18h/ran-p
hn lh HEAVY_RUN_HOSTS="go lh" HEAVY_RUN_LANE_HOSTS="lh" bash "$S" --small --wait 20 --who lane-h -- bash -c "cat '$SH' > '$T/s18h'" 2>/dev/null; rc=$?
[ $rc -eq 0 ] && grep -q '^who=lane-h host=lh class=small ' "$T/s18h" && ok "--small on a lane+gate host: the small lock, class=small" || bad "18h holder: rc $rc $(cat "$T/s18h" 2>/dev/null)"
hn go HEAVY_RUN_HOSTS="go lh" HEAVY_RUN_LANE_HOSTS="lh" bash "$S" --small --wait 20 -- bash t18h/perturb-y.sh 2> "$T/e18h3"; rc=$?
[ $rc -eq 22 ] && [ ! -e t18h/ran-p ] && grep -q 'this host (go) is in HEAVY_RUN_HOSTS and not in HEAVY_RUN_LANE_HOSTS' "$T/e18h3" \
  && ok "--small on a gate-only host beside a lane host: 22, said, CMD not run" || bad "18h gate-only: rc $rc $(cat "$T/e18h3")"
for w in "--wait 5 --" "--host lh --wait 5 --" "--host auto --wait 5 --"; do
  # shellcheck disable=SC2086
  hn lh HEAVY_RUN_HOSTS="go lh" HEAVY_RUN_LANE_HOSTS="lh" bash "$S" $w bash t18h/perturb-y.sh 2> "$T/e18h4"; rc=$?
  [ $rc -eq 22 ] && [ ! -e t18h/ran-p ] && grep -q 'never runs on a gate host' "$T/e18h4" \
    && ok "a heavy perturb job aimed at a lane+gate host ($w): still barred (22)" || bad "18h heavy bar [$w]: rc $rc $(cat "$T/e18h4")"
done
hn lh HEAVY_RUN_HOSTS="go lh" HEAVY_RUN_LANE_HOSTS="" bash "$S" --small --wait 20 -- bash t18h/perturb-y.sh 2> "$T/e18h5"; rc=$?
[ $rc -eq 22 ] && [ ! -e t18h/ran-p ] && grep -q 'this host (lh) is in HEAVY_RUN_HOSTS' "$T/e18h5" \
  && ok "an empty HEAVY_RUN_LANE_HOSTS: --small on a gate host is 22 again" || bad "18h empty lane list: rc $rc $(cat "$T/e18h5")"
hn lo HEAVY_RUN_HOSTS="go lh" HEAVY_RUN_LANE_HOSTS="lo" bash "$S" --small --wait 20 -- bash t18h/perturb-y.sh 2>/dev/null; rc=$?
[ $rc -eq 0 ] && [ -e t18h/ran-p ] && ok "a lane host off the gate list: --small runs, as before" || bad "18h lane only, small: rc $rc"
rm -f t18h/ran-p
hn lo HEAVY_RUN_HOSTS="go lh" HEAVY_RUN_LANE_HOSTS="lo" bash "$S" --wait 20 -- bash t18h/perturb-y.sh 2>/dev/null; rc=$?
[ $rc -eq 0 ] && [ -e t18h/ran-p ] && ok "a lane host off the gate list: a heavy perturb runs here, as before" || bad "18h lane only, heavy: rc $rc"
rm -f t18h/ran-p
# the defaults: the first default gate host that is not a default lane host refuses; one on both lists runs
lane1=$(sed -n 's/.*HEAVY_RUN_LANE_HOSTS-\([^}]*\)}.*/\1/p' "$S" | head -n 1)
gonly=$(sed -n 's/.*HEAVY_RUN_HOSTS-\([^}]*\)}.*/\1/p' "$S" | head -n 1 | tr ' ' '\n' | grep -m1 -vxF -- "${lane1:-none}")
[ "$lane1" = serialhub ] && ok "default HEAVY_RUN_LANE_HOSTS: serialhub" || bad "default lane list: '$lane1'"
hn "$lane1" env -u HEAVY_RUN_HOSTS -u HEAVY_RUN_LANE_HOSTS bash "$S" --small --wait 20 -- bash t18h/perturb-y.sh 2>/dev/null; rc=$?
[ -n "$lane1" ] && [ $rc -eq 0 ] && [ -e t18h/ran-p ] && ok "--small on a host of both default lists ($lane1): runs" || bad "18h default lane: rc $rc"
rm -f t18h/ran-p
hn "$gonly" env -u HEAVY_RUN_HOSTS -u HEAVY_RUN_LANE_HOSTS bash "$S" --small --wait 20 -- bash t18h/perturb-y.sh 2>/dev/null; rc=$?
[ -n "$gonly" ] && [ $rc -eq 22 ] && [ ! -e t18h/ran-p ] && ok "--small on a default gate-only host ($gonly): 22" || bad "18h default gate-only [$gonly]: rc $rc"
hn "$lane1" env -u HEAVY_RUN_HOSTS HEAVY_RUN_LANE_HOSTS="" bash "$S" --small --wait 20 -- bash t18h/perturb-y.sh 2>/dev/null; rc=$?
[ -n "$lane1" ] && [ $rc -eq 22 ] && [ ! -e t18h/ran-p ] && ok "an empty HEAVY_RUN_LANE_HOSTS is empty, not the default: $lane1 refuses (22)" || bad "18h empty is default: rc $rc"
# 18i. the boundary, with hosts written out (never read from the script), and the host lists (HOST LISTS in the header):
# spaces, tabs, newlines, commas and semicolons separate; case folds on both sides; an entry that is not a host name is 22.
# 18i's bar is the one with no mutant-ok set (hermetic, CLAUDE.md: no test names a real state path). The script's
# MUTOK_FILE is the host's real /etc/heavy-run/mutant-ok-hosts, and a gate host that lists itself there lifts the bar
# for its own name, so 18i runs a copy whose MUTOK_FILE is an absent path under $T (18m tests the file itself).
M18I="$T/m18i"; mkdir -p "$M18I/scripts"; ln -s "$R/scripts/lib" "$M18I/scripts/lib"
awk -v f="MUTOK_FILE=$T/m18i-no-mutok" '/^MUTOK_FILE=/ { print f; nf++; next } { print } END { exit !(nf == 1) }' \
  "$S" > "$M18I/scripts/heavy-run.sh"; rc=$?
S18I="$M18I/scripts/heavy-run.sh"
[ $rc -eq 0 ] && [ ! -e "$T/m18i-no-mutok" ] && grep -qx "MUTOK_FILE=$T/m18i-no-mutok" "$S18I" \
  && ok "18i fixture: the script copy reads no mutant-ok file (an absent path under \$T)" || bad "18i fixture: no single MUTOK_FILE line pointed at an absent path (awk rc $rc)"
printf 'touch t18h/ran-m\n' > t18h/mutant-z.sh
nojob() { [ ! -e t18h/ran-p ] && [ ! -e t18h/ran-m ]; }
hn0() { rm -f t18h/ran-p t18h/ran-m; hn "$@"; }   # hn with no job marker left from an earlier check (a red one leaves it)
dflt() { local h=$1; shift; hn0 "$h" env -u HEAVY_RUN_HOSTS -u HEAVY_RUN_LANE_HOSTS "$@"; }   # as host h, both lists unset
for h in gpu0 gpu1; do
  for j in t18h/perturb-y.sh t18h/mutant-z.sh; do
    dflt "$h" bash "$S18I" --small --wait 5 -- bash "$j" 2> "$T/e18i"; rc=$?
    [ $rc -eq 22 ] && nojob && grep -q "this host ($h) is in HEAVY_RUN_HOSTS" "$T/e18i" \
      && ok "default lists, $h: --small $j is 22" || bad "18i $h small $j: rc $rc $(cat "$T/e18i")"
    dflt "$h" bash "$S18I" --wait 5 -- bash "$j" 2> "$T/e18i"; rc=$?
    [ $rc -eq 22 ] && nojob && grep -q 'never runs on a gate host' "$T/e18i" \
      && ok "default lists, $h: a heavy $j is barred (22)" || bad "18i $h heavy $j: rc $rc $(cat "$T/e18i")"
  done
done
dflt serialhub bash "$S18I" --wait 5 -- bash t18h/job-m.sh 2> "$T/e18i"; rc=$?
[ $rc -eq 22 ] && nojob && grep -q 'never runs on a gate host' "$T/e18i" \
  && ok "default lists, serialhub: a heavy job script whose text runs a perturb is barred (22)" || bad "18i serialhub script text: rc $rc $(cat "$T/e18i")"
dflt serialhub bash "$S18I" --wait 5 -- bash t18h/mutant-z.sh 2>/dev/null; rc=$?
[ $rc -eq 22 ] && nojob && ok "default lists, serialhub: a heavy mutant job is barred (22)" || bad "18i serialhub heavy mutant: rc $rc"
dflt serialhub bash "$S18I" --small --wait 5 -- bash t18h/mutant-z.sh 2>/dev/null; rc=$?
[ $rc -eq 0 ] && [ -e t18h/ran-m ] && ok "default lists, serialhub: --small runs a mutant job (control)" || bad "18i serialhub small mutant: rc $rc"
rm -f t18h/ran-m
# case: an upper-case host name, upper-case entries
dflt GPU0 bash "$S18I" --small --wait 5 -- bash t18h/perturb-y.sh 2> "$T/e18i"; rc=$?
[ $rc -eq 22 ] && nojob && grep -q 'this host (gpu0) is in HEAVY_RUN_HOSTS' "$T/e18i" && ok "host name GPU0: --small is 22" || bad "18i GPU0 small: rc $rc $(cat "$T/e18i")"
dflt GPU0 bash "$S18I" --wait 5 -- bash t18h/perturb-y.sh 2>/dev/null; rc=$?
[ $rc -eq 22 ] && nojob && ok "host name GPU0: a heavy perturb is barred (22)" || bad "18i GPU0 heavy: rc $rc"
dflt SERIALHUB bash "$S18I" --small --wait 5 -- bash t18h/perturb-y.sh 2>/dev/null; rc=$?
[ $rc -eq 0 ] && [ -e t18h/ran-p ] && ok "host name SERIALHUB: --small runs (the lane entry matches by case too)" || bad "18i SERIALHUB small: rc $rc"
rm -f t18h/ran-p
dflt gpu1 HEAVY_RUN_HOSTS="SERIALHUB GPU1" bash "$S18I" --small --wait 5 -- bash t18h/perturb-y.sh 2> "$T/e18i"; rc=$?
[ $rc -eq 22 ] && nojob && grep -q 'this host (gpu1) is in HEAVY_RUN_HOSTS' "$T/e18i" && ok "upper-case entries: gpu1 --small is 22" || bad "18i upper entries: rc $rc $(cat "$T/e18i")"
# separators: a multi-line list, a comma list, semicolons, a tab and an empty entry
for spec in $'gpu1|serialhub\ngpu0 gpu1' 'gpu0|serialhub,gpu0,gpu1' $'gpu1|serialhub;;\tgpu1'; do
  h=${spec%%|*}; gl=${spec#*|}
  dflt "$h" HEAVY_RUN_HOSTS="$gl" bash "$S18I" --small --wait 5 -- bash t18h/perturb-y.sh 2> "$T/e18i"; rc=$?
  [ $rc -eq 22 ] && nojob && grep -q "this host ($h) is in HEAVY_RUN_HOSTS" "$T/e18i" \
    && ok "list [$(printf '%s' "$gl" | tr '\n\t' '/>')], $h: --small is 22" || bad "18i sep small [$gl]: rc $rc $(cat "$T/e18i")"
  dflt "$h" HEAVY_RUN_HOSTS="$gl" bash "$S18I" --wait 5 -- bash t18h/perturb-y.sh 2> "$T/e18i"; rc=$?
  [ $rc -eq 22 ] && nojob && grep -q 'never runs on a gate host' "$T/e18i" \
    && ok "list [$(printf '%s' "$gl" | tr '\n\t' '/>')], $h: a heavy perturb is barred (22)" || bad "18i sep heavy [$gl]: rc $rc $(cat "$T/e18i")"
done
hn0 lh HEAVY_RUN_HOSTS="go,lh" HEAVY_RUN_LANE_HOSTS="x;lh" bash "$S18I" --small --wait 5 -- bash t18h/perturb-y.sh 2>/dev/null; rc=$?
[ $rc -eq 0 ] && [ -e t18h/ran-p ] && ok "a comma gate list and a semicolon lane list: the lane host runs --small" || bad "18i sep lane: rc $rc"
rm -f t18h/ran-p
# an entry that is not a host name: 22, said, on any host (never dropped)
hn0 lo HEAVY_RUN_HOSTS="go bad/name" HEAVY_RUN_LANE_HOSTS="lo" bash "$S18I" --small --wait 5 -- bash t18h/perturb-y.sh 2> "$T/e18i"; rc=$?
[ $rc -eq 22 ] && nojob && grep -q 'HEAVY_RUN_HOSTS holds an entry that is not a host name: bad/name' "$T/e18i" \
  && ok "a gate entry that is not a host name: --small is 22, said" || bad "18i bad gate small: rc $rc $(cat "$T/e18i")"
hn0 lo HEAVY_RUN_HOSTS="go bad/name" bash "$S18I" --wait 5 -- touch t18h/ran-p 2>/dev/null; rc=$?
[ $rc -eq 22 ] && nojob && ok "a gate entry that is not a host name: a heavy job is 22" || bad "18i bad gate heavy: rc $rc"
hn0 lh HEAVY_RUN_HOSTS="go lh" HEAVY_RUN_LANE_HOSTS="lh -x" bash "$S18I" --small --wait 5 -- bash t18h/perturb-y.sh 2> "$T/e18i"; rc=$?
[ $rc -eq 22 ] && nojob && grep -q 'HEAVY_RUN_LANE_HOSTS holds an entry that is not a host name: -x' "$T/e18i" \
  && ok "a lane entry that is not a host name: 22, said" || bad "18i bad lane: rc $rc $(cat "$T/e18i")"
# --host auto finds this host in the list by case too: it runs here, never over ssh
hn LH HEAVY_RUN_HOSTS="lh" HEAVY_RUN_SSH="$T/no-ssh" bash "$S18I" --host auto --wait 5 -- bash -c 'echo "$HOME" > "$0"' "$T/w18i" 2> "$T/e18i"; rc=$?
[ $rc -eq 0 ] && [ "$(cat "$T/w18i" 2>/dev/null)" = "$HOME" ] && ok "--host auto: host name LH matches entry lh, runs here" || bad "18i auto case: rc $rc $(cat "$T/e18i")"
# 18j. both lists are read before anything starts, for every class: a heavy job here, --host auto, --host NAME, --detach,
# and a probe (heavy or small). A bad entry in either list is 22: no job, no ssh, no unit. Controls: the same runs with
# good lists answer 0. The stub ssh logs every host it is asked for (STUB_LOG), the stub systemd-run every unit.
SL="$T/sshlog18j"
SSHV=(HEAVY_RUN_SSH="$SB/ssh" STUB_HOSTS="$T/hosts" STUB_LOG="$SL")   # env words: through the stub ssh
for cls in "--wait 5" "--host auto --wait 5" "--host go --wait 5" "--detach $T/d17/j18.log --wait 5"; do
  for lists in "HEAVY_RUN_HOSTS=go HEAVY_RUN_LANE_HOSTS=lo,bad/name" "HEAVY_RUN_HOSTS=go,bad/name HEAVY_RUN_LANE_HOSTS=lo"; do
    : > "$SL"; : > "$STUB_SDR_LOG"; rm -f t18h/ran-d
    # shellcheck disable=SC2086
    hn0 lo $lists "${SSHV[@]}" bash "$S" $cls -- touch "$PWD/t18h/ran-d" 2> "$T/e18j"; rc=$?
    sleep 0.2   # a unit the stub started runs on its own: give a wrongly started one time to leave its marker
    [ $rc -eq 22 ] && nojob && [ ! -e t18h/ran-d ] && [ ! -s "$SL" ] && [ ! -s "$STUB_SDR_LOG" ] \
      && grep -q 'holds an entry that is not a host name: bad/name' "$T/e18j" \
      && ok "a bad list entry ($lists), a heavy job [$cls]: 22, no job, no ssh, no unit" || bad "18j [$cls] [$lists]: rc $rc ssh [$(cat "$SL")] $(cat "$T/e18j")"
  done
done
for cls in "--probe" "--probe --small"; do
  for lists in "HEAVY_RUN_HOSTS=go HEAVY_RUN_LANE_HOSTS=lo,bad/name" "HEAVY_RUN_HOSTS=go,bad/name HEAVY_RUN_LANE_HOSTS=lo"; do
    # shellcheck disable=SC2086
    hn lo $lists bash "$S" $cls > "$T/o18j" 2> "$T/e18j"; rc=$?
    [ $rc -eq 22 ] && grep -q 'holds an entry that is not a host name: bad/name' "$T/e18j" \
      && ok "a bad list entry ($lists), $cls: 22" || bad "18j [$cls] [$lists]: rc $rc $(cat "$T/o18j" "$T/e18j")"
  done
  # shellcheck disable=SC2086
  hn lo HEAVY_RUN_HOSTS=go HEAVY_RUN_LANE_HOSTS=lo bash "$S" $cls > /dev/null 2>&1; rc=$?
  [ $rc -eq 0 ] && ok "good lists, $cls: 0 (control)" || bad "18j control [$cls]: rc $rc"
done
rm -f t18h/ran-d
# a host name is checked label by label (each 1-63 of a-z, 0-9 and -, no edge hyphen), one root dot allowed at the end,
# 253 at most without it. Positive controls: a name longer than 63 in all, a name of 253, a trailing root dot.
l63=$(printf 'a%.0s' $(seq 1 63)); l61=$(printf 'b%.0s' $(seq 1 61)); l62=$(printf 'b%.0s' $(seq 1 62)); l64=$(printf 'c%.0s' $(seq 1 64))
long="$l63.$l61.example"; n253="$l63.$l63.$l63.$l61"; n254="$l63.$l63.$l63.$l62"
[ ${#n253} -eq 253 ] && [ ${#n254} -eq 254 ] && [ ${#long} -gt 63 ] || bad "18j: the test's own names are not the lengths it says"
for e in "$long" "$n253" "$n253." "lh.example." "lh."; do
  hn0 lo HEAVY_RUN_HOSTS="go $e" bash "$S" --small --wait 5 -- touch t18h/ran-p 2> "$T/e18j"; rc=$?
  [ $rc -eq 0 ] && [ -e t18h/ran-p ] && ok "a gate entry of ${#e} chars (${e:0:12}...${e: -6}): a host name (--small elsewhere runs)" || bad "18j good name [$e]: rc $rc $(cat "$T/e18j")"
done
hn0 lh HEAVY_RUN_HOSTS="go lh.example." bash "$S" --small --wait 5 -- touch t18h/ran-p 2> "$T/e18j"; rc=$?
[ $rc -eq 22 ] && nojob && grep -q 'this host (lh) is in HEAVY_RUN_HOSTS' "$T/e18j" && ok "gate entry lh.example. (root dot): host lh refuses --small" || bad "18j root-dot gate: rc $rc $(cat "$T/e18j")"
hn0 lh HEAVY_RUN_HOSTS="go lh" HEAVY_RUN_LANE_HOSTS="lh." bash "$S" --small --wait 5 -- touch t18h/ran-p 2> "$T/e18j"; rc=$?
[ $rc -eq 0 ] && [ -e t18h/ran-p ] && ok "lane entry lh. (root dot): host lh runs --small" || bad "18j root-dot lane: rc $rc $(cat "$T/e18j")"
for t in "$long" "$n253."; do   # the look and the run each call ssh, both to the name as written
  : > "$SL"; rm -f "$T/w18j"
  env "${SSHV[@]}" bash "$S" --host "$t" --wait 5 -- bash -c 'echo "$HOME" > "$0"' "$T/w18j" 2> "$T/e18j"; rc=$?
  [ $rc -eq 0 ] && [ "$(cat "$T/w18j" 2>/dev/null)" = "$T/hosts/$t" ] && [ "$(sort -u "$SL")" = "$t" ] \
    && ok "--host of ${#t} chars: a host name, run there over ssh as written" || bad "18j --host long [$t]: rc $rc $(cat "$T/e18j")"
done
for e in gpu0- gpu0..example gpu0.-example gpu0.example- -gpu0 gpu0.. . "$l64" "$l64.example" "$n254" "$n254." "gpu_0"; do
  hn0 lo HEAVY_RUN_HOSTS="go $e" bash "$S" --small --wait 5 -- touch t18h/ran-p 2> "$T/e18j"; rc=$?
  [ $rc -eq 22 ] && nojob && grep -q 'HEAVY_RUN_HOSTS holds an entry that is not a host name' "$T/e18j" \
    && ok "gate entry '${e:0:16}' (${#e} chars): not a host name, 22" || bad "18j bad name [$e]: rc $rc $(cat "$T/e18j")"
  : > "$SL"
  hn0 lo "${SSHV[@]}" bash "$S" --host "$e" --wait 5 -- touch t18h/ran-p 2> "$T/e18j"; rc=$?
  [ $rc -eq 22 ] && nojob && [ ! -s "$SL" ] && ok "--host '${e:0:16}': not a host name, 22, no ssh" || bad "18j bad --host [$e]: rc $rc ssh [$(cat "$SL")] $(cat "$T/e18j")"
done
# routing (--host NAME, --host auto): this host is its own name as read, lowercased, no root dot, or its bare short
# name. Each runs here (this test's HOME), never over ssh. (The stub's -s gives the short name, so its own name is lh.)
for c in "lh|--host LH" "lh|--host lh." "LH|--host LH" "LH|--host lh" "lh|--host auto|LH." "LH|--host auto|lh,go"; do
  IFS='|' read -r me opt gl <<< "$c"; : > "$SL"; rm -f "$T/w18j"
  # shellcheck disable=SC2086
  hn "$me" HEAVY_RUN_HOSTS="${gl:-go}" "${SSHV[@]}" bash "$S" $opt --wait 5 -- bash -c 'echo "$HOME" > "$0"' "$T/w18j" 2> "$T/e18j"; rc=$?
  [ $rc -eq 0 ] && [ "$(cat "$T/w18j" 2>/dev/null)" = "$HOME" ] && [ ! -s "$SL" ] \
    && ok "host $me, $opt${gl:+ (list $gl)}: runs here, no ssh" || bad "18j here [$c]: rc $rc ssh [$(cat "$SL")] $(cat "$T/e18j")"
done
: > "$SL"; rm -f "$T/w18j"   # control: another host is still reached over ssh, by the name as written
hn lh HEAVY_RUN_HOSTS=go "${SSHV[@]}" bash "$S" --host Go.Example. --wait 5 -- bash -c 'echo "$HOME" > "$0"' "$T/w18j" 2> "$T/e18j"; rc=$?
[ $rc -eq 0 ] && [ "$(sort -u "$SL")" = "Go.Example." ] && [ "$(cat "$T/w18j" 2>/dev/null)" = "$T/hosts/Go.Example." ] \
  && ok "host lh, --host Go.Example.: over ssh, the name as written (control)" || bad "18j ssh control: rc $rc ssh [$(cat "$SL")] $(cat "$T/e18j")"
# a name with a domain is not this host's own name (lh) nor its bare short name: over ssh, never run here. --host
# NAME gets ssh by the name as written; --host auto by the list's entry (lists are lowercased).
for c in "lh|--host lh.example||lh.example" "lh|--host LH.Example.||LH.Example." "lh|--host auto|lh.example.|lh.example." \
         "LH|--host auto|Lh.Example.,go|lh.example."; do
  IFS='|' read -r me opt gl want <<< "$c"; : > "$SL"; rm -f "$T/w18j"
  # shellcheck disable=SC2086
  hn "$me" HEAVY_RUN_HOSTS="${gl:-go}" "${SSHV[@]}" bash "$S" $opt --wait 5 -- bash -c 'echo "$HOME" > "$0"' "$T/w18j" 2> "$T/e18j"; rc=$?
  [ $rc -eq 0 ] && [ "$(sort -u "$SL")" = "$want" ] && [ "$(cat "$T/w18j" 2>/dev/null)" = "$T/hosts/$want" ] \
    && ok "host $me, $opt${gl:+ (list $gl)}: another domain, over ssh to $want" || bad "18j there [$c]: rc $rc ssh [$(cat "$SL")] $(cat "$T/e18j")"
done
# the perturb bar finds a gate host by the same identity: a perturb job aimed at --host LH.Example. is barred (gate lh)
: > "$SL"
hn0 lo HEAVY_RUN_HOSTS="go lh" "${SSHV[@]}" bash "$S" --host LH.Example. --wait 5 -- bash t18h/perturb-y.sh 2> "$T/e18j"; rc=$?
[ $rc -eq 22 ] && nojob && [ ! -s "$SL" ] && grep -q 'never runs on a gate host' "$T/e18j" \
  && ok "a heavy perturb job, --host LH.Example. (gate lh): barred (22), no ssh" || bad "18j bar identity: rc $rc ssh [$(cat "$SL")] $(cat "$T/e18j")"
# a heavy run that cannot read this host's name is 22, as --small is: it cannot tell whether the perturb bar applies
for opt in "--wait 5" "--host auto --wait 5" "--host go --wait 5"; do
  for me in "" "."; do
    : > "$SL"
    # shellcheck disable=SC2086
    hn0 "$me" HEAVY_RUN_HOSTS=go "${SSHV[@]}" bash "$S" $opt -- touch t18h/ran-p 2> "$T/e18j"; rc=$?
    [ $rc -eq 22 ] && nojob && [ ! -s "$SL" ] && grep -q "cannot read this host's name" "$T/e18j" \
      && ok "no host name ('$me'), a heavy job [$opt]: 22, said, no ssh" || bad "18j no name [$opt] ['$me']: rc $rc $(cat "$T/e18j")"
  done
done
hn "" HEAVY_RUN_HOSTS=go bash "$S" --probe > /dev/null 2>&1; rc=$?
[ $rc -eq 0 ] && ok "no host name: a heavy --probe still answers (it runs nothing)" || bad "18j probe no name: rc $rc"
# 18k. this host's name counts only when a hostname call succeeded and the WHOLE of what it gave is a host name (HOST
# LISTS). A stub hostname answers -s and the plain call each with its own output and status.
mkdir -p "$T/hn2"
cat > "$T/hn2/hostname" <<'EOF'
#!/usr/bin/env bash
if [ "${1:-}" = -s ]; then o=${STUB_HN_S_OUT-}; r=${STUB_HN_S_RC:-0}; else o=${STUB_HN_OUT-}; r=${STUB_HN_RC:-0}; fi
[ -z "$o" ] || printf '%s\n' "$o"
exit "$r"
EOF
chmod +x "$T/hn2/hostname"
hk() { rm -f t18h/ran-p t18h/ran-m; PATH="$T/prio:$T/hn2:$PATH" env "$@"; }   # [STUB_HN_*=...] [VAR=val...] CMD...
# the fallback: -s fails, the plain call succeeds with a good name, and that name is the one used
hk STUB_HN_S_RC=1 STUB_HN_OUT=lo HEAVY_RUN_HOSTS=go HEAVY_RUN_LANE_HOSTS="" bash "$S" --small --wait 5 -- touch t18h/ran-p 2> "$T/e18k"; rc=$?
[ $rc -eq 0 ] && [ -e t18h/ran-p ] && grep -qx 'heavy-run: on this host (lo), class small' "$T/e18k" \
  && ok "-s fails, hostname gives lo: --small runs here as lo" || bad "18k fallback: rc $rc $(cat "$T/e18k")"
hk STUB_HN_S_RC=1 STUB_HN_OUT=gpu0.example env -u HEAVY_RUN_HOSTS -u HEAVY_RUN_LANE_HOSTS bash "$S" --small --wait 5 -- touch t18h/ran-p 2> "$T/e18k"; rc=$?
[ $rc -eq 22 ] && nojob && grep -q 'this host (gpu0) is in HEAVY_RUN_HOSTS' "$T/e18k" \
  && ok "-s fails, hostname gives gpu0.example: default lists, --small is 22 (the fallback name is read)" || bad "18k fallback gpu0: rc $rc $(cat "$T/e18k")"
# both calls fail, with text on stdout (from both, from the fallback only, from -s only): no name, 22 for every
# gate-relevant path; a heavy --probe still answers
for outs in "lo|lo" "|lo" "lo|"; do
  so=${outs%%|*}; po=${outs#*|}
  for cls in "--small --wait 5 --" "--wait 5 --" "--host go --wait 5 --" "--host auto --wait 5 --"; do
    : > "$SL"
    # shellcheck disable=SC2086
    hk STUB_HN_S_RC=1 STUB_HN_S_OUT="$so" STUB_HN_RC=1 STUB_HN_OUT="$po" HEAVY_RUN_HOSTS=go HEAVY_RUN_LANE_HOSTS="" "${SSHV[@]}" bash "$S" $cls touch t18h/ran-p 2> "$T/e18k"; rc=$?
    [ $rc -eq 22 ] && nojob && [ ! -s "$SL" ] && grep -q "cannot read this host's name" "$T/e18k" \
      && ok "both hostname calls fail, stdout [-s '$so', plain '$po'] [$cls]: 22, said, no job, no ssh" || bad "18k both fail [$outs] [$cls]: rc $rc ssh [$(cat "$SL")] $(cat "$T/e18k")"
  done
done
hk STUB_HN_S_RC=1 STUB_HN_S_OUT=lo STUB_HN_RC=1 STUB_HN_OUT=lo HEAVY_RUN_HOSTS=go bash "$S" --probe --small > /dev/null 2> "$T/e18k"; rc=$?
[ $rc -eq 22 ] && grep -q "cannot read this host's name" "$T/e18k" && ok "both hostname calls fail: --probe --small is 22" || bad "18k both fail probe small: rc $rc $(cat "$T/e18k")"
hk STUB_HN_S_RC=1 STUB_HN_S_OUT=lo STUB_HN_RC=1 STUB_HN_OUT=lo HEAVY_RUN_HOSTS=go bash "$S" --probe > /dev/null 2>&1; rc=$?
[ $rc -eq 0 ] && ok "both hostname calls fail: a heavy --probe still answers (it runs nothing)" || bad "18k both fail heavy probe: rc $rc"
# malformed text from a call that succeeded (a space, an underscore, an empty label), by -s or by the fallback: no
# name, 22, under the default lists too (gpu0's real name inside it never lets --small or a job through)
for spec in "s|gpu0 x" "s|gpu0_x" "s|gpu0..example" "s|lo x" "p|gpu0_x" "p|gpu0..example"; do
  how=${spec%%|*}; nm=${spec#*|}
  if [ "$how" = s ]; then hv=(STUB_HN_S_OUT="$nm"); by="-s"; else hv=(STUB_HN_S_RC=1 STUB_HN_OUT="$nm"); by="the fallback"; fi
  for cls in "--small --wait 5 --" "--wait 5 --"; do
    # shellcheck disable=SC2086
    hk "${hv[@]}" env -u HEAVY_RUN_HOSTS -u HEAVY_RUN_LANE_HOSTS bash "$S" $cls touch t18h/ran-p 2> "$T/e18k"; rc=$?
    [ $rc -eq 22 ] && nojob && grep -q "cannot read this host's name" "$T/e18k" \
      && ok "hostname ($by) gives '$nm' [$cls]: not a host name, 22" || bad "18k malformed [$spec] [$cls]: rc $rc $(cat "$T/e18k")"
  done
done
# 18l. routing keeps the domain (HOST LISTS): on host lh.site-a.example (-s fails, the plain call gives the full name)
# a name in another domain is another host, over ssh by the name as written; the same name in another case or with a
# root dot, and the bare short name, are this host. The gate class stays the short name (a negative control).
LA=(STUB_HN_S_RC=1 STUB_HN_OUT=lh.site-a.example)
for c in "--host lh.site-b.example||lh.site-b.example" "--host auto|lh.site-b.example|lh.site-b.example" \
         "--host auto|LH.SITE-B.EXAMPLE.,go|lh.site-b.example."; do
  IFS='|' read -r opt gl want <<< "$c"; : > "$SL"; rm -f "$T/w18k"
  # shellcheck disable=SC2086
  hk "${LA[@]}" HEAVY_RUN_HOSTS="${gl:-go}" "${SSHV[@]}" bash "$S" $opt --wait 5 -- bash -c 'echo "$HOME" > "$0"' "$T/w18k" 2> "$T/e18k"; rc=$?
  [ $rc -eq 0 ] && [ "$(sort -u "$SL")" = "$want" ] && [ "$(cat "$T/w18k" 2>/dev/null)" = "$T/hosts/$want" ] \
    && ok "host lh.site-a.example, $opt${gl:+ (list $gl)}: another domain, over ssh to $want" || bad "18l there [$c]: rc $rc ssh [$(cat "$SL")] $(cat "$T/e18k")"
done
: > "$SL"; rm -f "$T/w18k"   # the same collision when -s gives the short name lh
hk STUB_HN_S_OUT=lh HEAVY_RUN_HOSTS=go "${SSHV[@]}" bash "$S" --host lh.site-b.example --wait 5 -- bash -c 'echo "$HOME" > "$0"' "$T/w18k" 2> "$T/e18k"; rc=$?
[ $rc -eq 0 ] && [ "$(sort -u "$SL")" = lh.site-b.example ] && [ "$(cat "$T/w18k" 2>/dev/null)" = "$T/hosts/lh.site-b.example" ] \
  && ok "host lh (-s), --host lh.site-b.example: over ssh" || bad "18l there short: rc $rc ssh [$(cat "$SL")] $(cat "$T/e18k")"
for c in "--host LH.Site-A.Example." "--host lh.site-a.example" "--host lh" "--host LH" "--host auto|LH.SITE-A.EXAMPLE." "--host auto|lh,go"; do
  IFS='|' read -r opt gl <<< "$c"; : > "$SL"; rm -f "$T/w18k"
  # shellcheck disable=SC2086
  hk "${LA[@]}" HEAVY_RUN_HOSTS="${gl:-go}" "${SSHV[@]}" bash "$S" $opt --wait 5 -- bash -c 'echo "$HOME" > "$0"' "$T/w18k" 2> "$T/e18k"; rc=$?
  [ $rc -eq 0 ] && [ "$(cat "$T/w18k" 2>/dev/null)" = "$HOME" ] && [ ! -s "$SL" ] \
    && ok "host lh.site-a.example, $opt${gl:+ (list $gl)}: this host, runs here, no ssh" || bad "18l here [$c]: rc $rc ssh [$(cat "$SL")] $(cat "$T/e18k")"
done
hk "${LA[@]}" HEAVY_RUN_HOSTS="go lh.site-b.example" HEAVY_RUN_LANE_HOSTS="" bash "$S" --small --wait 5 -- touch t18h/ran-p 2> "$T/e18k"; rc=$?
[ $rc -eq 22 ] && nojob && grep -q 'this host (lh) is in HEAVY_RUN_HOSTS' "$T/e18k" \
  && ok "host lh.site-a.example, gate entry lh.site-b.example: --small still 22 (gate class by short name)" || bad "18l gate class: rc $rc $(cat "$T/e18k")"
unset HEAVY_RUN_SMALL_LOCK HEAVY_RUN_HOSTS HEAVY_RUN_LANE_HOSTS STUB_PRIO_LOG
# lane-tmp. The job runs through scripts/lane-tmp-run.sh beside this script: its TMPDIR is a private directory,
# ~/.cache/hr/<id> (short: headroom for a unix socket under it), gone after the run, whatever --who or LANE. A --host run is
# wrapped on the far side, by that tree's copy, under that host's HOME (the stub ssh's per-host HOME).
LANE=not-this bash "$S" --wait 20 --who lt-who -- bash -c 'echo "$TMPDIR" > "$0"; touch "$TMPDIR/x"; exit 5' "$T/lt1" 2> "$T/elt1"; rc=$?
t=$(cat "$T/lt1" 2>/dev/null)
[ $rc -eq 5 ] && ok "lane-tmp: the job's status comes back through the wrapper (5)" || bad "lane-tmp: rc $rc $(cat "$T/elt1")"
[[ "$t" =~ ^"$HOME"/\.cache/hr/[A-Za-z0-9]{6}$ ]] && ok "lane-tmp: the job's TMPDIR is ~/.cache/hr/<id>" || bad "lane-tmp: TMPDIR '$t'"
[ -n "$t" ] && [ ! -e "$t" ] && ok "lane-tmp: the job's dir is gone after the run" || bad "lane-tmp: '$t' left"
[ ! -e "$HOME/.cache/not-this" ] && [ ! -e "$HOME/.cache/lt-who" ] && ok "lane-tmp: nothing made for --who or the caller's LANE" || bad "lane-tmp: a dir for --who or LANE"
mkdir -p "$T/hosts2"
HEAVY_RUN_SSH="$SB/ssh" STUB_HOSTS="$T/hosts2" STUB_LOG="$T/sshlog2" HEAVY_RUN_HOSTS="lt-host" \
  bash "$S" --host auto --who lt-remote -- bash -c 'echo "$TMPDIR" > "$0"; touch "$TMPDIR/x"' "$T/lt2" 2> "$T/elt2"; rc=$?
t=$(cat "$T/lt2" 2>/dev/null)
case "$t" in "$T/hosts2/lt-host/.cache/hr/"??????) ok "lane-tmp: a --host job is wrapped on the far side, under that host's HOME" ;; *) bad "lane-tmp --host: rc $rc TMPDIR '$t' $(cat "$T/elt2")" ;; esac
[ -n "$t" ] && [ ! -e "$t" ] && ok "lane-tmp: the --host job's dir is gone after" || bad "lane-tmp --host: '$t' left"
# a --small job is wrapped too (no job writes to /tmp), and CMD is still the job ionice and nice run (18a's contract)
PATH="$T/prio:$PATH" STUB_PRIO_LOG="$T/priolt" HEAVY_RUN_SMALL_LOCK="$T/small-lt" HEAVY_RUN_HOSTS="gate-a" \
  bash "$S" --small --wait 20 --who lt-small -- bash -c 'echo "$TMPDIR" > "$0"; touch "$TMPDIR/x"' "$T/lt3" 2> "$T/elt3"; rc=$?
t=$(cat "$T/lt3" 2>/dev/null)
case "$t" in "$HOME/.cache/hr/"??????) ok "lane-tmp: a --small job's TMPDIR is ~/.cache/hr/<id>" ;; *) bad "lane-tmp --small: rc $rc TMPDIR '$t' $(cat "$T/elt3")" ;; esac
[ -n "$t" ] && [ ! -e "$t" ] && ok "lane-tmp: the --small job's dir is gone after" || bad "lane-tmp --small: '$t' left"
sed -n 1p "$T/priolt" 2>/dev/null | grep -q '^ionice -c3 nice -n 15 -- bash -c ' \
  && ok "lane-tmp: a --small job is still CMD under ionice -c3 nice -n 15" || bad "lane-tmp --small priority: [$(tr '\n' ' ' < "$T/priolt" 2>/dev/null)]"

# 18m. a mutant-ok gate host (Flow 654c8f86; r2: the set is HOST-OWNED): a heavy perturb or mutant job aimed by name at
# a gate host runs there only when the host that checks the bar lists it in its OWN mutant-ok file (MUTOK_FILE, a
# constant in the script, owned by MUTOK_OWNER and writable by that owner only), never from a caller's environment and
# never over ssh. HEAVY_RUN_MUTANT_HOSTS only NARROWS: an entry the file does not list is ignored and said; set and
# empty turns mutant runs off. The host the lead gates on (MUTOK_NEVER) refuses even when its file lists it. The job
# takes the same lock and queue as any heavy job; every other gate host keeps the bar (22), and so does --host auto.
# Host names are the stub's. The fixture is a copy of the script whose file is $T/mutok/<stub short name>, owned by us.
M18="$T/m18"; mkdir -p "$M18/scripts" "$T/mutok"; ln -s "$R/scripts/lib" "$M18/scripts/lib"
awk -v f="MUTOK_FILE=$T/mutok/\$(hostname -s)" -v u="MUTOK_OWNER=$(id -u)" '
  /^MUTOK_FILE=/ { print f; nf++; next } /^MUTOK_OWNER=/ { print u; no++; next } { print }
  END { exit !(nf == 1 && no == 1) }' "$S" > "$M18/scripts/heavy-run.sh"; rc=$?
S18="$M18/scripts/heavy-run.sh"
[ $rc -eq 0 ] && ok "18m fixture: one MUTOK_FILE line and one MUTOK_OWNER line, pointed at the stub hosts' files" || bad "18m fixture: no single MUTOK_FILE and MUTOK_OWNER line in the script (awk rc $rc)"
# the path and the owner are literal constants in the script itself: nothing a caller sets can move them
grep -qx 'MUTOK_FILE=/etc/heavy-run/mutant-ok-hosts' "$S" && ok "18m: MUTOK_FILE is a literal constant, /etc/heavy-run/mutant-ok-hosts" || bad "18m: no literal MUTOK_FILE=/etc/heavy-run/mutant-ok-hosts line"
grep -qx 'MUTOK_OWNER=0' "$S" && ok "18m: MUTOK_OWNER is a literal constant, 0" || bad "18m: no literal MUTOK_OWNER=0 line"
mf() { printf '%s\n' "$2" > "$T/mutok/$1"; chmod 644 "$T/mutok/$1"; }   # a stub host's own file: host, text
mfclear() { rm -f "$T/mutok/"*; }
rm -f t18h/ran-p; mfclear
mf gm "gm"
hn gm HEAVY_RUN_HOSTS="go gm" HEAVY_RUN_LANE_HOSTS="" bash "$S18" --wait 20 -- bash t18h/perturb-y.sh 2> "$T/e18m1"; rc=$?
[ $rc -eq 0 ] && [ -e t18h/ran-p ] && ok "18m: a heavy perturb job on a gate host its own mutant-ok file lists: runs" || bad "18m flagged: rc $rc $(cat "$T/e18m1")"
rm -f t18h/ran-p
mf gm "go;GM.example.lan."
hn gm HEAVY_RUN_HOSTS="go gm.example.lan" HEAVY_RUN_LANE_HOSTS="" bash "$S18" --wait 20 -- bash t18h/job-m.sh 2> "$T/e18m2"; rc=$?
[ $rc -eq 0 ] && [ -e t18h/ran-p ] && ok "18m: by its gate identity (case, domain, root dot, a ; list), a job script that runs a perturb" || bad "18m identity: rc $rc $(cat "$T/e18m2")"
rm -f t18h/ran-p
mf go "gm"; mf gm "gm"
for c in "go|--wait 5 --" "gm|--host go --wait 5 --" "gm|--host auto --wait 5 --"; do
  IFS='|' read -r me w <<< "$c"
  # shellcheck disable=SC2086
  hn "$me" HEAVY_RUN_HOSTS="go gm" HEAVY_RUN_LANE_HOSTS="" bash "$S18" $w bash t18h/perturb-y.sh 2> "$T/e18m3"; rc=$?
  [ $rc -eq 22 ] && [ ! -e t18h/ran-p ] && grep -q 'never runs on a gate host' "$T/e18m3" \
    && ok "18m: an unflagged target beside a mutant-ok host (on $me, $w): still barred (22)" || bad "18m unflagged [$me $w]: rc $rc $(cat "$T/e18m3")"
done
mfclear
hn gm HEAVY_RUN_HOSTS="go gm" HEAVY_RUN_LANE_HOSTS="" bash "$S18" --wait 5 -- bash t18h/perturb-y.sh 2> "$T/e18m4"; rc=$?
[ $rc -eq 22 ] && [ ! -e t18h/ran-p ] && ok "18m: no file (the default): every gate host keeps the bar" || bad "18m default: rc $rc $(cat "$T/e18m4")"
# the caller's environment never adds a host: no file there, or a file that lists another host
hn gm HEAVY_RUN_HOSTS="go gm" HEAVY_RUN_LANE_HOSTS="" HEAVY_RUN_MUTANT_HOSTS="gm" bash "$S18" --wait 5 -- bash t18h/perturb-y.sh 2> "$T/e18m8"; rc=$?
[ $rc -eq 22 ] && [ ! -e t18h/ran-p ] && grep -q 'HEAVY_RUN_MUTANT_HOSTS names gm, which this host.s mutant-ok file does not list: ignored' "$T/e18m8" \
  && ok "18m: caller env adds a host (no file on it): still 22, the entry said ignored" || bad "18m env adds (no file): rc $rc $(cat "$T/e18m8")"
mf gm "go"
hn gm HEAVY_RUN_HOSTS="go gm" HEAVY_RUN_LANE_HOSTS="" HEAVY_RUN_MUTANT_HOSTS="go gm" bash "$S18" --wait 5 -- bash t18h/perturb-y.sh 2> "$T/e18m9"; rc=$?
[ $rc -eq 22 ] && [ ! -e t18h/ran-p ] && grep -q 'HEAVY_RUN_MUTANT_HOSTS names gm, which' "$T/e18m9" \
  && ok "18m: caller env adds a host its file does not list (the file lists another): still 22, said" || bad "18m env adds (other listed): rc $rc $(cat "$T/e18m9")"
# the caller's environment narrows: honoured (another host only, or set and empty: off); naming the host keeps it
mf gm "go gm"
for v in "go" ""; do
  hn gm HEAVY_RUN_HOSTS="go gm" HEAVY_RUN_LANE_HOSTS="" HEAVY_RUN_MUTANT_HOSTS="$v" bash "$S18" --wait 5 -- bash t18h/perturb-y.sh 2> "$T/e18m10"; rc=$?
  [ $rc -eq 22 ] && [ ! -e t18h/ran-p ] && grep -q 'never runs on a gate host' "$T/e18m10" \
    && ok "18m: caller narrows (HEAVY_RUN_MUTANT_HOSTS='$v'): honoured, 22" || bad "18m narrow '$v': rc $rc $(cat "$T/e18m10")"
done
hn gm HEAVY_RUN_HOSTS="go gm" HEAVY_RUN_LANE_HOSTS="" HEAVY_RUN_MUTANT_HOSTS="gm" bash "$S18" --wait 20 -- bash t18h/perturb-y.sh 2> "$T/e18m11"; rc=$?
[ $rc -eq 0 ] && [ -e t18h/ran-p ] && ok "18m: caller env names a host its file lists: it runs" || bad "18m narrow keeps: rc $rc $(cat "$T/e18m11")"
rm -f t18h/ran-p
mf gm "gm"
hn gm HEAVY_RUN_HOSTS="go gm" HEAVY_RUN_LANE_HOSTS="" HEAVY_RUN_MUTANT_HOSTS="gm,bad/name" bash "$S18" --wait 5 -- bash t18h/perturb-y.sh 2> "$T/e18m5"; rc=$?
[ $rc -eq 22 ] && [ ! -e t18h/ran-p ] && grep -q 'HEAVY_RUN_MUTANT_HOSTS holds an entry that is not a host name: bad/name' "$T/e18m5" \
  && ok "18m: a bad entry in the mutant list: 22, said, CMD not run" || bad "18m bad entry: rc $rc $(cat "$T/e18m5")"
# a bad entry in the host's own file: the file is ignored (an empty set, said when the bar is read); every other run
# on that host goes on as before, never 22 for a file that only mutant runs read
mf gm "gm bad/name"; rm -f t18h/ran-g
hn gm HEAVY_RUN_HOSTS="go gm" HEAVY_RUN_LANE_HOSTS="" bash "$S18" --wait 20 -- touch t18h/ran-g 2> "$T/e18m18"; rc=$?
[ $rc -eq 0 ] && [ -e t18h/ran-g ] && ok "18m: a bad entry in the host's own file: a gate run on that host still runs" || bad "18m bad file entry, gate run: rc $rc $(cat "$T/e18m18")"
rm -f t18h/ran-g
hn gm HEAVY_RUN_HOSTS="go gm" HEAVY_RUN_LANE_HOSTS="" bash "$S18" --wait 5 -- bash t18h/perturb-y.sh 2> "$T/e18m12"; rc=$?
[ $rc -eq 22 ] && [ ! -e t18h/ran-p ] && grep -qF "mutant-ok file $T/mutok/gm is ignored: it holds an entry that is not a host name: bad/name" "$T/e18m12" \
  && ok "18m: a bad entry in the host's own file: the file ignored, said, the mutant run 22" || bad "18m bad file entry: rc $rc $(cat "$T/e18m12")"
# not a regular file: a symlink to a good file, and a directory, are ignored and said
printf 'gm\n' > "$T/mutok-target"; chmod 644 "$T/mutok-target"; rm -f "$T/mutok/gm"; ln -s "$T/mutok-target" "$T/mutok/gm"
hn gm HEAVY_RUN_HOSTS="go gm" HEAVY_RUN_LANE_HOSTS="" bash "$S18" --wait 5 -- bash t18h/perturb-y.sh 2> "$T/e18m19"; rc=$?
[ $rc -eq 22 ] && [ ! -e t18h/ran-p ] && grep -q 'mutant-ok file .* ignored: not a regular file' "$T/e18m19" \
  && ok "18m: a symlink to a good file at MUTOK_FILE: ignored, said, 22" || bad "18m symlink: rc $rc $(cat "$T/e18m19")"
rm -f "$T/mutok/gm"; mkdir -m 755 "$T/mutok/gm"
hn gm HEAVY_RUN_HOSTS="go gm" HEAVY_RUN_LANE_HOSTS="" bash "$S18" --wait 5 -- bash t18h/perturb-y.sh 2> "$T/e18m20"; rc=$?
[ $rc -eq 22 ] && [ ! -e t18h/ran-p ] && grep -q 'mutant-ok file .* ignored: not a regular file' "$T/e18m20" \
  && ok "18m: a directory at MUTOK_FILE: ignored, said, 22" || bad "18m directory: rc $rc $(cat "$T/e18m20")"
rmdir "$T/mutok/gm"
# a file its owner is not alone in writing is not the host's: ignored, said
mf gm "gm"; chmod 664 "$T/mutok/gm"
hn gm HEAVY_RUN_HOSTS="go gm" HEAVY_RUN_LANE_HOSTS="" bash "$S18" --wait 5 -- bash t18h/perturb-y.sh 2> "$T/e18m13"; rc=$?
[ $rc -eq 22 ] && [ ! -e t18h/ran-p ] && grep -q 'mutant-ok file .* ignored' "$T/e18m13" \
  && ok "18m: a group-writable mutant-ok file: ignored, said, 22" || bad "18m not host-owned: rc $rc $(cat "$T/e18m13")"
# a file owned by another uid than MUTOK_OWNER is not the host's either (a second copy whose owner is not us)
awk -v u="MUTOK_OWNER=$(( $(id -u) + 1 ))" '/^MUTOK_OWNER=/ { print u; next } { print }' "$S18" > "$M18/scripts/heavy-run-o.sh"
mf gm "gm"
hn gm HEAVY_RUN_HOSTS="go gm" HEAVY_RUN_LANE_HOSTS="" bash "$M18/scripts/heavy-run-o.sh" --wait 5 -- bash t18h/perturb-y.sh 2> "$T/e18m17"; rc=$?
[ $rc -eq 22 ] && [ ! -e t18h/ran-p ] && grep -q 'mutant-ok file .* ignored: not owned by uid' "$T/e18m17" \
  && ok "18m: a mutant-ok file another uid owns: ignored, said, 22" || bad "18m wrong owner: rc $rc $(cat "$T/e18m17")"
# MUTOK_NEVER (serialhub) refuses even when its own file lists it: the lane host's heavy slot stays for gates
mf serialhub "serialhub"
hn serialhub HEAVY_RUN_HOSTS="go serialhub" HEAVY_RUN_LANE_HOSTS="" bash "$S18" --wait 5 -- bash t18h/perturb-y.sh 2> "$T/e18m14"; rc=$?
[ $rc -eq 22 ] && [ ! -e t18h/ran-p ] && grep -q "the lane host's heavy slot stays for gates; its mutants use --small and --long" "$T/e18m14" \
  && ok "18m: MUTOK_NEVER refuses though its own file lists it (22), the reason said" || bad "18m pinned: rc $rc $(cat "$T/e18m14")"
# the same queue: with the heavy lock held, a mutant job there waits its turn (--wait 0: 75), never ahead of it
mf gm "gm"
flock "$L" sleep 3 & BG=$!; waitfor "! flock -n '$L' true"
hn gm HEAVY_RUN_HOSTS="go gm" HEAVY_RUN_LANE_HOSTS="" bash "$S18" --wait 0 -- bash t18h/perturb-y.sh 2> "$T/e18m6"; rc=$?
[ $rc -eq 75 ] && [ ! -e t18h/ran-p ] && ok "18m: the heavy lock held: a mutant job on a mutant-ok host is 75 at --wait 0, not run ahead" || bad "18m queue: rc $rc $(cat "$T/e18m6")"
wait $BG 2>/dev/null; BG=""   # never kill flock(1) here: its sleep child would keep the heavy lock
# ssh carries no list: the far side reads its own file. The stub drops the environment as ssh does and logs each
# command it is given, so a list written into the command would show.
cat > "$T/ssh18m" <<'EOF'
#!/usr/bin/env bash
while [ "${1:-}" = -o ]; do shift 2; done
h=$1; shift
echo "$h" >> "$STUB_LOG"; printf '%s\n' "$*" >> "$STUB_CMDS"
mkdir -p "$STUB_HOSTS/$h"
exec env -u HEAVY_RUN_MUTANT_HOSTS -u HEAVY_RUN_LOCK -u CLAUDECODE STUB_HOSTNAME="$h" HOME="$STUB_HOSTS/$h" bash -c "$*"
EOF
chmod +x "$T/ssh18m"
sshrun() {   # caller env value, log tag: runs from stub host lo with --host gm
  : > "$T/sshlog18m"; : > "$T/sshcmd18m"
  hn lo HEAVY_RUN_HOSTS="go gm" HEAVY_RUN_LANE_HOSTS="" HEAVY_RUN_MUTANT_HOSTS="$1" HEAVY_RUN_SSH="$T/ssh18m" STUB_HOSTS="$T/hosts" \
    STUB_LOG="$T/sshlog18m" STUB_CMDS="$T/sshcmd18m" bash "$S18" --host gm --wait 20 -- bash t18h/perturb-y.sh 2> "$T/e18m$2"; rc=$?
}
mf lo "gm"; mf gm "gm"
sshrun gm 7
# two ssh calls to gm, both by design: the host's --probe, then the run (12-31 05:54 gate: the row wanted one)
[ $rc -eq 0 ] && [ -e t18h/ran-p ] && [ "$(tr '\n' ' ' < "$T/sshlog18m")" = "gm gm " ] && ! grep -q HEAVY_RUN_MUTANT_HOSTS "$T/sshcmd18m" \
  && ok "18m: --host to a host whose own file lists it: runs there, and no list goes over ssh" || bad "18m ssh: rc $rc ssh [$(cat "$T/sshlog18m")] cmds [$(cat "$T/sshcmd18m")] $(cat "$T/e18m7")"
rm -f t18h/ran-p; rm -f "$T/mutok/gm"
sshrun gm 15
[ $rc -eq 22 ] && [ ! -e t18h/ran-p ] && [ -s "$T/sshlog18m" ] && ! grep -q HEAVY_RUN_MUTANT_HOSTS "$T/sshcmd18m" && grep -q 'never runs on a gate host' "$T/e18m15" \
  && ok "18m: ssh does not carry the list: the far side has no file, so 22 there, though the caller's file and env name it" || bad "18m ssh far side: rc $rc ssh [$(cat "$T/sshlog18m")] cmds [$(cat "$T/sshcmd18m")] $(cat "$T/e18m15")"
rm -f t18h/ran-p; mf gm "gm"
sshrun go 16
[ $rc -eq 22 ] && [ ! -e t18h/ran-p ] && [ ! -s "$T/sshlog18m" ] \
  && ok "18m: --host gm with the caller narrowed to go: 22 at the caller, nothing sent over ssh" || bad "18m ssh narrow: rc $rc ssh [$(cat "$T/sshlog18m")] $(cat "$T/e18m16")"
rm -f t18h/ran-p; mfclear
# 19. --long (Flow 5400d0a0, Sen 12:1x 2026-12-22: a 9000-s job held familiar's small slot 2.5 h): --small's twin on its
# own lock (HEAVY_RUN_LONG_LOCK, default ~/.cache/heavy-long.lock), never the small slot; and the 15-min rule: a small job
# past HEAVY_RUN_SMALL_WARN is warned once in its log and its holder line says long-after=HH:MM; it runs on.
export HEAVY_RUN_SMALL_LOCK="$T/small19" HEAVY_RUN_LONG_LOCK="$T/long19" HEAVY_RUN_HOSTS="gate-a gate-b" HEAVY_RUN_LANE_HOSTS=""
LH="$T/long19.holder"; SH19="$T/small19.holder"
export STUB_PRIO_LOG="$T/priolog19"
# 19a. a long job: status and arguments exact, ionice -c3 nice -n 15, the pick line and the holder line say class long
: > "$STUB_PRIO_LOG"
PATH="$T/prio:$PATH" bash "$S" --long --wait 20 --who long-a -- bash -c 'cat "$0" > "$1"; printf "%s|" "$@"; exit 6' "$LH" "$T/l19a" 'a b' > "$T/o19a" 2> "$T/e19a"; rc=$?
[ $rc -eq 6 ] && [ "$(cat "$T/o19a")" = "$T/l19a|a b|" ] && ok "--long: CMD's status (6), arguments exact" || bad "19a: rc $rc out [$(cat "$T/o19a")] $(cat "$T/e19a")"
sed -n 1p "$STUB_PRIO_LOG" | grep -q '^ionice -c3 nice -n 15 -- bash -c ' && ok "--long: the job runs under ionice -c3 nice -n 15" || bad "19a priority: [$(tr '\n' ' ' < "$STUB_PRIO_LOG")]"
grep -qx "heavy-run: on this host ($ME), class long" "$T/e19a" && ok "--long: the pick line names this host and the class" || bad "19a said: $(cat "$T/e19a")"
grep -q '^who=long-a host=[^ ]* class=long pid=[0-9]* start=20' "$T/l19a" && ! grep -q 'long-after=' "$T/l19a" \
  && ok "--long: holder line class=long, no long-after mark" || bad "19a holder: $(cat "$T/l19a" 2>/dev/null)"
# 19b. its own lock: a long job holding never keeps a small one waiting, nor a small one a long one
bash "$S" --long --wait 20 --who long-hold -- sleep 3 2>/dev/null & BG=$!; waitfor "[ -s '$LH' ]"
t0=$SECONDS; bash "$S" --small --wait 0 -- touch "$T/ran19b" 2>/dev/null; rc=$?
[ $rc -eq 0 ] && [ -e "$T/ran19b" ] && [ $((SECONDS - t0)) -lt 3 ] && ok "--small runs at once while a long job holds" || bad "19b small: rc $rc"
bash "$S" --long --wait 0 -- touch "$T/ran19b2" 2> "$T/e19b"; rc=$?
[ $rc -eq 75 ] && [ ! -e "$T/ran19b2" ] && grep -q 'busy: who=long-hold host=[^ ]* class=long ' "$T/e19b" \
  && ok "--long: the long lock held, --wait 0 is 75 and names the holder" || bad "19b busy: rc $rc $(cat "$T/e19b")"
out=$(bash "$S" --probe --long 2>&1); rc=$?
[ $rc -eq 75 ] && [[ "$out" == "heavy-run: busy: who=long-hold "* ]] && ok "--probe --long: busy, names the holder (75)" || bad "19b probe: rc $rc $out"
out=$(bash "$S" --probe --small 2>&1); rc=$?
[ $rc -eq 0 ] && [ "$out" = "heavy-run: free (class small)" ] && ok "--probe --small: free while a long job holds" || bad "19b probe small: rc $rc $out"
wait $BG 2>/dev/null; BG=""
out=$(bash "$S" --probe --long 2>&1); rc=$?
[ $rc -eq 0 ] && [ "$out" = "heavy-run: free (class long)" ] && ok "--probe --long: free" || bad "19b probe free: rc $rc $out"
bash "$S" --small --wait 20 --who small-hold19 -- sleep 3 2>/dev/null & BG=$!; waitfor "[ -s '$SH19' ]"
bash "$S" --long --wait 0 -- touch "$T/ran19b3" 2>/dev/null; rc=$?
[ $rc -eq 0 ] && [ -e "$T/ran19b3" ] && ok "--long runs at once while a small job holds" || bad "19b long: rc $rc"
wait $BG 2>/dev/null; BG=""
# 19c. the default long lock is ~/.cache/heavy-long.lock, neither of the others
mkdir -p "$T/home19"
HOME="$T/home19" bash -c 'unset HEAVY_RUN_LONG_LOCK HEAVY_RUN_SMALL_LOCK HEAVY_RUN_LOCK; bash "$0" --long -- true' "$S" 2>/dev/null
[ -f "$T/home19/.cache/heavy-long.lock" ] && [ ! -e "$T/home19/.cache/heavy-small.lock" ] && [ ! -e "$T/home19/.cache/heavy-job.lock" ] \
  && ok "--long: default lock ~/.cache/heavy-long.lock" || bad "19c: $(ls -A "$T/home19/.cache" 2>/dev/null | tr '\n' ' ')"
# 19d. refusals (22, CMD not run): both classes, --host, --dir, a gate-only host
for args in "--small --long" "--long --small" "--long --host auto" "--long --host gate-a" "--long --dir $T/d15"; do
  # shellcheck disable=SC2086
  bash "$S" $args -- touch "$T/ran19d" 2> "$T/e19d"; rc=$?
  [ $rc -eq 22 ] && [ ! -e "$T/ran19d" ] && ok "refused (22): $args" || bad "19d: rc $rc for $args $(cat "$T/e19d")"
done
bash "$S" --long --long --wait 20 -- true 2>/dev/null; [ $? -eq 0 ] && ok "--long given twice: one class, runs" || bad "19d twice"
HEAVY_RUN_HOSTS="gate-a $ME" bash "$S" --long -- touch "$T/ran19d" 2> "$T/e19d2"; rc=$?
[ $rc -eq 22 ] && [ ! -e "$T/ran19d" ] && grep -q -- "--long never runs on a gate host, and this host ($ME) is in HEAVY_RUN_HOSTS" "$T/e19d2" \
  && ok "--long on a gate-only host: 22, said" || bad "19d gate: rc $rc $(cat "$T/e19d2")"
HEAVY_RUN_HOSTS="gate-a $ME" HEAVY_RUN_LANE_HOSTS="$ME" bash "$S" --long -- touch "$T/ran19d" 2>/dev/null; rc=$?
[ $rc -eq 0 ] && [ -e "$T/ran19d" ] && ok "--long on a lane+gate host: runs (negative control)" || bad "19d lane: rc $rc"
rm -f "$T/ran19d"
# 19e. the small warn: past the mark, said once, the job runs on to its own status; the holder line has the mark
HEAVY_RUN_SMALL_WARN=1 bash "$S" --small --wait 20 --who warn-a -- bash -c 'cat "$0" > "$1"; sleep 3; exit 5' "$SH19" "$T/s19e" 2> "$T/e19e"; rc=$?
[ $rc -eq 5 ] && [ "$(grep -c 'heavy-run: past 1s on a small slot (HEAVY_RUN_SMALL_WARN; the 15-min rule): a small slot is held past 15 min' "$T/e19e")" = 1 ] \
  && grep -q 'run a job this long with --long' "$T/e19e" && ! grep -q 'every small job on this host waits behind this one' "$T/e19e" \
  && ok "--small past HEAVY_RUN_SMALL_WARN: warned once, ran on to its status (5)" || bad "19e: rc $rc $(cat "$T/e19e")"
grep -q ' class=small pid=[0-9]* start=20[^ ]* submitted=20[^ ]* slot=1/1 long-after=[0-2][0-9]:[0-5][0-9] cwd=' "$T/s19e" && ok "--small: the holder line says long-after=HH:MM" || bad "19e holder: $(cat "$T/s19e" 2>/dev/null)"
# a job shorter than the mark: no warn, and the run does not wait out the mark
t0=$SECONDS; HEAVY_RUN_SMALL_WARN=30 bash "$S" --small --wait 20 -- true 2> "$T/e19e2"; rc=$?
[ $rc -eq 0 ] && [ $((SECONDS - t0)) -lt 10 ] && ! grep -q 'past ' "$T/e19e2" && ok "--small under the mark: no warn, returns at once" || bad "19e short: rc $rc $((SECONDS - t0))s $(cat "$T/e19e2")"
# the default mark is 900 s (the 15-min rule), and 0 turns it off
HEAVY_RUN_SMALL_WARN= bash "$S" --small --wait 20 -- bash -c 'cat "$0" > "$1"' "$SH19" "$T/s19e3" 2>/dev/null
t15=$(date -d '+900 seconds' +%H:%M); t15b=$(date -d '+840 seconds' +%H:%M)
grep -q " long-after=$t15 \| long-after=$t15b " "$T/s19e3" && ok "--small: the default mark is 900 s" || bad "19e default: $(cat "$T/s19e3") (want $t15)"
HEAVY_RUN_SMALL_WARN=0 bash "$S" --small --wait 20 -- bash -c 'cat "$0" > "$1"; sleep 2' "$SH19" "$T/s19e4" 2> "$T/e19e4"; rc=$?
[ $rc -eq 0 ] && ! grep -q 'long-after=' "$T/s19e4" && ! grep -q 'past ' "$T/e19e4" && ok "HEAVY_RUN_SMALL_WARN=0: no mark, no warn" || bad "19e off: rc $rc $(cat "$T/s19e4") $(cat "$T/e19e4")"
# a long job and a heavy one never get the warn
HEAVY_RUN_SMALL_WARN=1 bash "$S" --long --wait 20 -- sleep 2 2> "$T/e19e5"; rc=$?
[ $rc -eq 0 ] && ! grep -q 'past ' "$T/e19e5" && ok "--long past the small mark: no warn" || bad "19e long: rc $rc $(cat "$T/e19e5")"
HEAVY_RUN_SMALL_WARN=1 bash "$S" --wait 20 -- sleep 2 2> "$T/e19e6"; rc=$?
[ $rc -eq 0 ] && ! grep -q 'past ' "$T/e19e6" && ok "a heavy job past the small mark: no warn" || bad "19e heavy: rc $rc $(cat "$T/e19e6")"
# no warner outlives the run (xreview r1 of 595, 1+3): five jobs that end at once, each with its own mark value, leave
# no sleep of that value behind; a TERM and a HUP to a holding wrapper (a background job here has SIGINT ignored) leave none either, say no warn, and the
# small lock is free at once after
# a leftover sleep is killed (by pid) once seen: it would hold the caller's stdout pipe open for its whole mark, so a
# gate reading this suite's output through $( ) stalls ~2 h on a red here (the 595 mutant gate, 12-22 13:04)
reap_mark() { local p; for p in $(pgrep -x sleep -a 2>/dev/null | awk -v w="$1" '$3 == w {print $1}'); do kill "$p" 2>/dev/null; done; }
# the marks are this run's own (from its pid): pgrep reads the whole host, and two runs of this suite at once saw each
# other's sleeps when the values were fixed (serialhub 2026-12-27)
M19=$((100000 + $$ % 90000 * 10))
left=""
for k in 1 2 3 4 5; do
  HEAVY_RUN_SMALL_WARN=$((M19 + k)) bash "$S" --small --wait 20 -- true 2>/dev/null
  pgrep -x sleep -a 2>/dev/null | grep -q " $((M19 + k))\$" && left="$left $((M19 + k))"
done
for k in $left; do reap_mark "$k"; done
[ -z "$left" ] && ok "the mark's sleep is gone with the job (5 immediate jobs)" || bad "19e warner left:$left"
for sg in TERM HUP; do
  w=$([ "$sg" = TERM ] && echo $((M19 + 6)) || echo $((M19 + 7)))
  # the mark's sleep up means the trap is set (it is set first); the pause lets the wrapper reach its wait, the place
  # a signal must not be read as the mark (L13 of the 595 gate survived when the signal came before it, 12-22)
  HEAVY_RUN_SMALL_WARN=$w bash "$S" --small --wait 20 --who sig-$sg -- sleep 30 2> "$T/e19s$sg" & BG=$!; waitfor "[ -s '$SH19' ]"
  waitfor "pgrep -x sleep -a 2>/dev/null | grep -q ' $w\$'"; sleep 0.5
  kill -$sg $BG; wait $BG 2>/dev/null; BG=""
  out=$(bash "$S" --probe --small 2>&1); prc=$?
  if ! pgrep -x sleep -a 2>/dev/null | grep -q " $w\$" && [ $prc -eq 0 ] && ! grep -q 'past ' "$T/e19s$sg"; then ok "$sg to a holding small job: its mark's sleep gone, no warn, the slot free at once"
  else bad "19e $sg: probe rc $prc $out; $(pgrep -x sleep -a | grep " $w\$"); $(cat "$T/e19s$sg")"; reap_mark "$w"; fi
done
# a job ending right at the mark: whatever is said is said before the run's own end, never after it
for k in 1 2 3; do
  HEAVY_RUN_SMALL_WARN=1 bash "$S" --small --wait 20 -- sleep 1 2> "$T/e19r$k"; n1=$(wc -c < "$T/e19r$k"); sleep 1.5; n2=$(wc -c < "$T/e19r$k")
  [ "$n1" = "$n2" ] || { bad "19e race $k: the log grew after the run ended ($n1 -> $n2)"; continue; }
  ok "a job ending at the mark ($k): nothing said after the run ended"
done
# 19f. --detach --long: the unit's run is --long, the class said
: > "$STUB_SDR_LOG"
CLAUDECODE=1 bash "$S" --detach "$T/d17/long.log" --long --who long-d --wait 20 -- true 2> "$T/e19f"; rc=$?
[ $rc -eq 0 ] && grep -q 'detached as heavy-run-long-d-[0-9]*-[0-9]*\.service, class long;' "$T/e19f" && grep -qx -- '--long' "$STUB_SDR_LOG" \
  && ok "--detach --long: the unit's run is --long, the class said" || bad "19f: rc $rc $(cat "$T/e19f") [$(tr '\n' ' ' < "$STUB_SDR_LOG")]"
waitfor "grep -q '^heavy-run: exit' '$T/d17/long.log' 2>/dev/null" || sleep 5
# 19g (xreview r1 of 595, 4). --long keeps its class under the attached cap's re-run, is never held to the heavy cap, and
# waits on the memory floor like --small (probe busy and named, 75 with CMD not run)
CLAUDECODE=1 HEAVY_RUN_ATTACHED_MAX=20 bash "$S" --long --wait 20 -- bash -c "cat '$LH' > '$T/l19g'; exit 4" 2> "$T/e19g"; rc=$?
[ $rc -eq 4 ] && grep -q ' class=long ' "$T/l19g" && [ "$(grep -c 'limited to' "$T/e19g")" = 1 ] \
  && ok "--long under the cap: still long (its lock, its class), capped once (4)" || bad "19g: rc $rc [$(cat "$T/l19g" 2>/dev/null)] $(cat "$T/e19g")"
HEAVY_RUN_MAX_HOLD=1 bash "$S" --long --wait 20 -- bash -c 'sleep 2; exit 9' 2> "$T/e19g2"; rc=$?
[ $rc -eq 9 ] && ! grep -q 'hold cap' "$T/e19g2" && ok "--long: never held to the heavy hold cap (9 after 2 s under a 1-s cap)" || bad "19g cap: rc $rc $(cat "$T/e19g2")"
printf 'MemTotal: 16000000 kB\nMemAvailable: 1024000 kB\n' > "$T/meminfo19"
out=$(HEAVY_RUN_MEMINFO="$T/meminfo19" HEAVY_RUN_MEM_FLOOR_MB=6144 bash "$S" --probe --long 2>&1); rc=$?
[ $rc -eq 75 ] && [[ "$out" == *"under the long-job floor of 6144 MB"* ]] && ok "--probe --long: busy under the memory floor, the class named" || bad "19g probe floor: rc $rc $out"
HEAVY_RUN_MEMINFO="$T/meminfo19" HEAVY_RUN_MEM_FLOOR_MB=6144 bash "$S" --long --wait 0 -- touch "$T/ran19g" 2> "$T/e19g3"; rc=$?
[ $rc -eq 75 ] && [ ! -e "$T/ran19g" ] && ok "--long under the memory floor: 75, CMD not run" || bad "19g floor: rc $rc $(cat "$T/e19g3")"
unset HEAVY_RUN_SMALL_LOCK HEAVY_RUN_LONG_LOCK HEAVY_RUN_HOSTS HEAVY_RUN_LANE_HOSTS STUB_PRIO_LOG
# 20. --queue [--json] (a read for a gate-hosts card): the holder and the live waiting runs in arrival order, each with
# who, class and since, never a working directory or a command; it takes no ticket, removes nothing and runs nothing.
# Each ticket now says who queued it (who=, class=, since=); a ticket from an older copy (empty) is who unknown; a dead
# waiter's ticket is not listed. With a command, with --host, or --json alone: 22.
rm -f "$H"; rm -f "$Q"/* 2>/dev/null
out=$(bash "$S" --queue 2>&1); rc=$?
[ $rc -eq 0 ] && [ "$out" = "heavy-run: free; nothing queued" ] && ok "queue: a free host, nothing queued" || bad "20 free: rc $rc $out"
j=$(bash "$S" --queue --json 2>&1); rc=$?
printf '%s' "$j" | python3 -c 'import json,sys; d=json.load(sys.stdin); assert d["free"] is True and d["holder"] is None and d["queue"] == [] and d["class"] == "heavy" and d["host"], d' 2>/dev/null \
  && [ $rc -eq 0 ] && ok "queue --json: a free host" || bad "20 json free: rc $rc $j"
bash "$S" --wait 30 --who q-holder -- bash -c 'while [ ! -e "$0" ]; do sleep 0.1; done' "$T/rel20" & BG=$!
waitfor "[ -s '$H' ] && [ \"\$(qcount)\" -eq 0 ]" || bad "20: holder never appeared"
bash "$S" --wait 30 --who q-first -- true 2>/dev/null & W1=$!
waitfor "grep -qs '^who=q-first ' '$Q'/*" || bad "20: first waiter never queued"   # its own ticket, not any file in the queue
bash "$S" --wait 30 --who q-second -- true 2>/dev/null & W2=$!
waitfor "[ \$(qcount) -ge 2 ]" || bad "20: second waiter never queued"
grep -qh '^who=q-first class=heavy since=20' "$Q"/* && ok "a ticket says who queued it, the class and since" || bad "20 ticket: $(cat "$Q"/* 2>&1)"
sleep 30 & SP=$!                                   # a live waiter from an older copy: an empty ticket
waitfor "[ -r /proc/$SP/stat ]"
: > "$Q/09999999999999999990.$SP.$(pst $SP)"
sleep 30 & DP=$!; waitfor "[ -r /proc/$DP/stat ]"; dpst=$(pst $DP); kill $DP; wait $DP 2>/dev/null
: > "$Q/09999999999999999991.$DP.$dpst"           # a dead waiter's ticket
n0=$(qcount)
j=$(bash "$S" --queue --json 2>&1); rc=$?
printf '%s' "$j" | python3 -c '
import json, sys
d = json.load(sys.stdin)
assert d["free"] is False and d["holder"]["who"] == "q-holder" and d["holder"]["since"].startswith("20"), d
q = d["queue"]
assert [x["who"] for x in q] == ["q-first", "q-second", None], q
assert [x["position"] for x in q] == [1, 2, 3] and q[0]["class"] == "heavy" and q[0]["since"].startswith("20"), q
s = json.dumps(d)
assert "cwd" not in s and "cmd" not in s and "rel20" not in s and "while" not in s, s
' 2>"$T/e20" && [ $rc -eq 0 ] && ok "queue --json: the holder, then the waiters in arrival order with who; an empty ticket is who null; a dead one not listed" \
  || bad "20 json busy: rc $rc $j $(cat "$T/e20")"
[ "$(qcount)" -eq "$n0" ] && ok "queue: removes nothing and takes no ticket" || bad "20: tickets $n0 -> $(qcount)"
out=$(bash "$S" --queue 2>&1); rc=$?
[ $rc -eq 0 ] && [[ "$out" == "heavy-run: held by q-holder since 20"*"; 3 queued: 1 q-first since 20"*", 2 q-second since 20"*", 3 unknown since "* ]] \
  && ok "queue: one line, the holder then each waiter" || bad "20 text: rc $rc $out"
[[ "$out" != *rel20* ]] && [[ "$out" != *while* ]] && ok "queue: no command in the line" || bad "20: a command shown: $out"
touch "$T/rel20"; kill $SP 2>/dev/null; wait $SP 2>/dev/null; wait $BG $W1 $W2 2>/dev/null; BG=""; rm -f "$Q"/* 2>/dev/null
# 20t. arrival order within one second (Flow 4b609ff6): a ticket's name is its arrival time; one whose `date +%s%N` fails
# (a fork that fails under load, a date with no %N) used to be named <second>000000000, the START of its second, and so
# went ahead of every run that arrived earlier in that second. The stub date fails %N and says the first waiter's second.
mkdir -p "$T/nons"; RDATE=$(command -v date)
printf '#!/bin/sh\ncase "$1" in +%%s%%N) echo "${STUB_SEC}N"; exit 0 ;; +%%s) echo "$STUB_SEC"; exit 0 ;; esac\nexec %s "$@"\n' "$RDATE" > "$T/nons/date"; chmod +x "$T/nons/date"
rm -f "$H"
bash "$S" --wait 30 --who t-holder -- bash -c 'while [ ! -e "$0" ]; do sleep 0.1; done' "$T/rel20t" & BG=$!
waitfor "[ -s '$H' ] && [ \"\$(qcount)\" -eq 0 ]" || bad "20t: holder never appeared"
bash "$S" --wait 30 --who t-first -- true 2>/dev/null & W1=$!
waitfor "grep -qs '^who=t-first ' '$Q'/*" || bad "20t: first waiter never queued"
t1=$(grep -ls '^who=t-first ' "$Q"/*); t1=${t1##*/}
STUB_SEC=$((10#${t1:0:11})) PATH="$T/nons:$PATH" bash "$S" --wait 30 --who t-second -- true 2>/dev/null & W2=$!
waitfor "grep -qs '^who=t-second ' '$Q'/*" || bad "20t: second waiter never queued"
j=$(bash "$S" --queue --json 2>&1)
printf '%s' "$j" | python3 -c 'import json,sys; q=json.load(sys.stdin)["queue"]; assert [x["who"] for x in q] == ["t-first", "t-second"], q' 2>/dev/null \
  && ok "queue: a same-second arrival whose date has no %N stays behind the earlier one" || bad "20t order: $j"
out=$(bash "$S" --queue 2>&1)
[[ "$out" == *"2 queued: 1 t-first since "*", 2 t-second since "* ]] && ok "queue: the line keeps arrival order too" || bad "20t text: $out"
touch "$T/rel20t"; wait $BG $W1 $W2 2>/dev/null; BG=""; rm -f "$Q"/* 2>/dev/null
# 20u. the arrival's fallbacks: bash 5 always has EPOCHREALTIME, so 20t never reaches the date path. A waiter run in a
# shell where EPOCHREALTIME was unset (the script sourced, so $0 is still the script) and whose date has no %N is named
# at the END of its second (<second>999999999); with no clock at all, last (09223372036854775807); an EPOCHREALTIME
# that is not bash 5's 16 or 17 digits is not taken (8 digits used to become a name that sorts first). All three run
# (their deadline reads date +%s; a date with no %N used to read as a passed deadline: 75 at once); a run with no clock
# for its deadline either, queued behind a holder, leaves with 75 at its next look, CMD not run (a free lock on the
# first look runs at once, clock or not: the deadline is only checked after a wait).
mkdir -p "$T/noclk"
# NOCLOCK=always: +%s fails too; NOCLOCK=<file>: +%s fails until that file exists, and the first failure makes it (the
# arrival has no clock; the deadline, read after it, has one, so the waiter stays queued long enough to read its name)
printf '#!/bin/sh\ncase "$1" in +%%s%%N) exit 1 ;; +%%s) case "$NOCLOCK" in "") ;; always) exit 1 ;; *) [ -e "$NOCLOCK" ] || { : > "$NOCLOCK"; exit 1; } ;; esac ;; esac\nexec %s "$@"\n' "$RDATE" > "$T/noclk/date"; chmod +x "$T/noclk/date"
rm -f "$H"
bash "$S" --wait 30 --who u-holder -- bash -c 'while [ ! -e "$0" ]; do sleep 0.1; done' "$T/rel20u" & BG=$!
waitfor "[ -s '$H' ] && [ \"\$(qcount)\" -eq 0 ]" || bad "20u: holder never appeared"
s0=$(date +%s)
PATH="$T/noclk:$PATH" bash -c 'unset EPOCHREALTIME; . "$0" "$@"' "$S" --wait 30 --who u-end -- touch "$T/ran20u1" 2>/dev/null & W1=$!
PATH="$T/noclk:$PATH" bash -c 'unset EPOCHREALTIME; EPOCHREALTIME=1234567.8; . "$0" "$@"' "$S" --wait 30 --who u-short -- touch "$T/ran20u2" 2>/dev/null & W2=$!
NOCLOCK="$T/noclk/once" PATH="$T/noclk:$PATH" bash -c 'unset EPOCHREALTIME; . "$0" "$@"' "$S" --wait 30 --who u-none -- touch "$T/ran20u3" 2>/dev/null & W3=$!
for w in u-end u-short u-none; do waitfor "grep -qs '^who=$w ' '$Q'/*" || bad "20u: $w never queued"; done
s1=$(date +%s)
tn() { local t; t=$(grep -ls "^who=$1 " "$Q"/* 2>/dev/null); t=${t##*/}; printf '%s' "${t%%.*}"; }
e=$(tn u-end); sh=$(tn u-short); nn=$(tn u-none)
[ "${e:11}" = 999999999 ] && [ "$((10#${e:0:11}))" -ge "$s0" ] && [ "$((10#${e:0:11}))" -le "$s1" ] \
  && ok "arrival with no EPOCHREALTIME and a date with no %N: the end of its own second" || bad "20u end: '$e' ($s0..$s1)"
[ "${sh:11}" = 999999999 ] && [ "$((10#${sh:0:11}))" -ge "$s0" ] && [ "$((10#${sh:0:11}))" -le "$s1" ] \
  && ok "arrival: an EPOCHREALTIME of 8 digits is not taken" || bad "20u short: '$sh' ($s0..$s1)"
[ "$nn" = 09223372036854775807 ] && ok "arrival with no clock at all: the end of the line" || bad "20u none: '$nn'"
touch "$T/rel20u"; wait $BG 2>/dev/null; BG=""
wait $W1; r1=$?; wait $W2; r2=$?; wait $W3; r3=$?
[ "$r1$r2$r3" = 000 ] && [ -e "$T/ran20u1" ] && [ -e "$T/ran20u2" ] && [ -e "$T/ran20u3" ] \
  && ok "the waiters without EPOCHREALTIME keep a working deadline (date +%s) and run" || bad "20u ran: rc $r1 $r2 $r3"
rm -f "$Q"/* 2>/dev/null
bash "$S" --wait 30 --who u-holder2 -- bash -c 'while [ ! -e "$0" ]; do sleep 0.1; done' "$T/rel20u2" & BG=$!
waitfor "[ -s '$H' ] && [ \"\$(qcount)\" -eq 0 ]" || bad "20u: second holder never appeared"
t0=$SECONDS
NOCLOCK=always PATH="$T/noclk:$PATH" bash -c 'unset EPOCHREALTIME; . "$0" "$@"' "$S" --wait 30 --who u-dead -- touch "$T/ran20u4" 2>/dev/null; rc=$?
[ $rc -eq 75 ] && [ ! -e "$T/ran20u4" ] && [ $((SECONDS - t0)) -lt 25 ] \
  && ok "a waiter with no clock at all for its deadline: 75 at its next look, CMD not run" || bad "20u no clock: rc $rc in $((SECONDS - t0))s"
touch "$T/rel20u2"; wait $BG 2>/dev/null; BG=""; rm -f "$Q"/* 2>/dev/null
rm -f "$Q"/* 2>/dev/null
# 20v. a tie on the 20 digits falls to .pid.start, compared in BYTE order whatever the caller's locale: en_US.UTF-8
# collation skips the dots, so a waiter in that locale and one in C could each count the other ahead and idle a free
# slot until a deadline. Pids cannot be chosen, so the C-side waiter is a ticket the test plants for a live process,
# with the en_US waiter's own 20 digits and a pid and start that byte order puts first and en_US puts after (about one
# waiter pid in three has such a partner here, so the waiter is relaunched until one does). The en_US waiter must count
# it ahead and not take the free slot (exit 75 at its deadline), and --queue in en_US must list it first.
# The planted ticket appears AFTER the waiter queued, so the waiter is first in line until its next look: it waits on the
# lock with a 5 s poll, the ticket is planted while it blocks there, and the holder ends at once. (A 5x run at a low load
# failed 2 of 5 this way: the waiter took the slot inside a flock it began before the plant.) So the holder ends only once
# the waiter's own line says 1 queued ahead. A partner exists only when
# the waiter's pid has a live prefix pid with the right start digits, and pids of one burst share their leading digits,
# so between tries the test spends 1100 pids to move on to other leading digits.
if ! locale -a 2>/dev/null | grep -qix 'en_us\.utf-\{0,1\}8'; then echo "SKIP: 20v needs the en_US.UTF-8 locale"
else
  rm -f "$H"
  bash "$S" --wait 60 --who v-holder -- bash -c 'while [ ! -e "$0" ]; do sleep 0.1; done' "$T/rel20v" & BG=$!
  waitfor "[ -s '$H' ] && [ \"\$(qcount)\" -eq 0 ]" || bad "20v: holder never appeared"
  f=""; W1=""
  for try in $(seq 1 15); do
    HEAVY_RUN_POLL=5 LC_ALL=en_US.UTF-8 bash "$S" --wait 12 --who v-en -- touch "$T/ran20v" 2> "$T/e20v" & W1=$!
    waitfor "grep -qs '^who=v-en ' '$Q'/*" || { bad "20v: the en_US waiter never queued"; break; }
    me=$(grep -ls '^who=v-en ' "$Q"/*); me=${me##*/}
    f=$(python3 -I -c '
import locale, os, sys
me = sys.argv[1]; d = me.split(".")[0]
locale.setlocale(locale.LC_COLLATE, "en_US.UTF-8")
for p in sorted(int(x) for x in os.listdir("/proc") if x.isdigit()):
    try:
        st = open("/proc/%d/stat" % p).read().rsplit(") ", 1)[1].split()[19]
    except (OSError, IndexError):
        continue
    for s in (st, "0"):
        c = "%s.%d.%s" % (d, p, s)
        if c.encode() < me.encode() and locale.strcoll(c, me) > 0:
            print(c); sys.exit(0)' "$me" 2>/dev/null)
    [ -z "$f" ] || break
    kill "$W1" 2>/dev/null; wait "$W1" 2>/dev/null; rm -f "$Q/$me"; W1=""
    for i in $(seq 1 1100); do /bin/true; done   # other leading digits for the next waiter's pid
  done
  if [ -z "$f" ]; then echo "SKIP: 20v found no live process whose ticket orders differently in C and en_US (15 waiters)"
  else
    pp=${f#*.}; pp=${pp%%.*}; pc=$(cat "/proc/$pp/comm" 2>/dev/null)
    waitfor "grep -q 'waiting up to' '$T/e20v'" || bad "20v: the en_US waiter never said it waits"
    sleep 0.5   # it now blocks on the lock (its 5 s poll), first in line by the look before this plant
    printf 'who=v-c class=heavy since=%s\n' "$(date +%Y-%m-%dT%H:%M:%S%z)" > "$Q/$f"
    j=$(LC_ALL=en_US.UTF-8 bash "$S" --queue --json 2>&1)
    printf '%s' "$j" | python3 -c 'import json,sys; q=json.load(sys.stdin)["queue"]; assert [x["who"] for x in q] == ["v-c", "v-en"], q' 2>/dev/null \
      && ok "queue in en_US.UTF-8: a tie on the 20 digits listed in byte order" || bad "20v queue order ($f vs $me): $j"
    # the waiter must have SEEN the planted ticket (its line says 1 queued ahead) before the holder ends: a look made
    # before the plant may be a flock that takes the slot, which a tie from the past is the only way to meet
    for i in $(seq 1 100); do grep -q '; 1 queued ahead' "$T/e20v" && break; sleep 0.2; done
    grep -q '; 1 queued ahead' "$T/e20v" || bad "20v: the en_US waiter never counted the planted ticket ahead: $(tr '\n' '|' < "$T/e20v" | cut -c1-300)"
    touch "$T/rel20v"; wait $BG 2>/dev/null; BG=""
    wait "$W1"; rc=$?
    [ $rc -eq 75 ] && [ ! -e "$T/ran20v" ] && ok "a waiter in en_US.UTF-8 counts a byte-order-earlier tie ahead and leaves the slot to it" \
      || bad "20v: the en_US waiter took the slot (rc $rc; $f ($pc, alive after: $([ -r "/proc/$pp/stat" ] && echo yes || echo no)) vs $me; its lines: $(tr '\n' '|' < "$T/e20v" | cut -c1-300))"
  fi
  [ -z "$BG" ] || { touch "$T/rel20v"; wait $BG 2>/dev/null; BG=""; }
  rm -f "$Q"/* 2>/dev/null
fi
bash "$S" --queue -- touch "$T/ran20" 2>/dev/null; rc=$?
[ $rc -eq 22 ] && [ ! -e "$T/ran20" ] && ok "queue with a command: 22, nothing run" || bad "20 cmd: rc $rc"
bash "$S" --queue --host auto >/dev/null 2>&1; rc=$?
[ $rc -eq 22 ] && ok "queue with --host: 22" || bad "20 host: rc $rc"
bash "$S" --json -- true >/dev/null 2>&1; rc=$?
[ $rc -eq 22 ] && ok "--json without --queue: 22" || bad "20 json alone: rc $rc"
j=$(HEAVY_RUN_SMALL_LOCK="$T/small20" HEAVY_RUN_HOSTS="gate-a" bash "$S" --queue --json --small 2>&1); rc=$?
printf '%s' "$j" | python3 -c 'import json,sys; d=json.load(sys.stdin); assert d["class"] == "small" and d["free"] is True, d' 2>/dev/null \
  && [ $rc -eq 0 ] && ok "queue --small reads the small lock" || bad "20 small: rc $rc $j"

# 19b. --queue on a host with N slots (gate capacity, #555): every slot's holder is listed, in slot order, and the line
# says how many slots are free; the JSON keeps "free" (any slot free) and "holder" (the first held slot), and adds
# "slots", "free_slots" and "holders".
rm -f "$Q"/* "$L".holder "$L".2.holder 2>/dev/null
HEAVY_RUN_SLOTS=2 bash "$S" --wait 30 --who q-h1 -- bash -c 'while [ ! -e "$0" ]; do sleep 0.1; done' "$T/rel19b1" & B1=$!
waitfor "[ -s '$L.holder' ]" || bad "19b: slot 1 holder never appeared"
HEAVY_RUN_SLOTS=2 bash "$S" --wait 30 --who q-h2 -- bash -c 'while [ ! -e "$0" ]; do sleep 0.1; done' "$T/rel19b2" & B2=$!
waitfor "[ -s '$L.2.holder' ]" || bad "19b: slot 2 holder never appeared"
j=$(HEAVY_RUN_SLOTS=2 bash "$S" --queue --json 2>&1); rc=$?
printf '%s' "$j" | python3 -c '
import json, sys
d = json.load(sys.stdin)
assert d["slots"] == 2 and d["free_slots"] == 0 and d["free"] is False, d
assert [h["who"] for h in d["holders"]] == ["q-h1", "q-h2"] and [h["slot"] for h in d["holders"]] == [1, 2], d
assert d["holder"]["who"] == "q-h1" and all(h["since"].startswith("20") for h in d["holders"]), d
' 2>"$T/e19b" && [ $rc -eq 0 ] && ok "queue --json, 2 slots both held: both holders in slot order, free_slots 0" || bad "19b json: rc $rc $j $(cat "$T/e19b")"
out=$(HEAVY_RUN_SLOTS=2 bash "$S" --queue 2>&1); rc=$?
[ $rc -eq 0 ] && [[ "$out" == "heavy-run: 0 of 2 slots free; held by q-h1 since 20"*", q-h2 since 20"*"; nothing queued" ]] \
  && ok "queue, 2 slots both held: the line names both holders" || bad "19b text: rc $rc $out"
touch "$T/rel19b1"; wait $B1 2>/dev/null
waitfor "[ ! -s '$L.holder' ]" || bad "19b: slot 1 holder never left"
out=$(HEAVY_RUN_SLOTS=2 bash "$S" --queue 2>&1); rc=$?
[ $rc -eq 0 ] && [[ "$out" == "heavy-run: 1 of 2 slots free; held by q-h2 since 20"*"; nothing queued" ]] \
  && ok "queue, 2 slots, slot 2 held: the slot-2 holder is still named" || bad "19b one held: rc $rc $out"
j=$(HEAVY_RUN_SLOTS=2 bash "$S" --queue --json 2>&1)
printf '%s' "$j" | python3 -c 'import json,sys; d=json.load(sys.stdin); assert d["free"] is True and d["free_slots"] == 1 and d["holder"]["who"] == "q-h2" and len(d["holders"]) == 1, d' 2>/dev/null \
  && ok "queue --json, slot 2 held: free, free_slots 1, the holder is slot 2's" || bad "19b json one held: $j"
touch "$T/rel19b2"; wait $B2 2>/dev/null
j=$(bash "$S" --queue --json 2>&1)
printf '%s' "$j" | python3 -c 'import json,sys; d=json.load(sys.stdin); assert d["slots"] == 1 and d["free_slots"] == 1 and d["holders"] == [], d' 2>/dev/null \
  && ok "queue --json, one slot, free: slots 1, free_slots 1, holders []" || bad "19b json one slot: $j"

# 20b (dc09d9ff, Sen 12-22 18:0x: the Gate hosts card reads free disk and the last run's exit). --queue --json says the
# free space of its working directory's filesystem (df through HEAVY_RUN_DF) and the floor; it asks df even when the
# floor is 0, and low disk or a df with no number never stops the read (exit 0, free_gb null). "last" is the class's
# last finished run (who, class, exit, end), from LOCK.last written whole as a run ends; null before any run.
cat > "$T/df20" <<EOF
#!/bin/sh
v=\$(cat "$T/avail20" 2>/dev/null)
[ "\$v" = fail ] && exit 1
echo "Filesystem 1024-blocks Used Available Capacity Mounted on"
echo "/dev/sdx1 100000000 90000000 \$v 90% /"
EOF
chmod +x "$T/df20"
q20() { HEAVY_RUN_LOCK="$T/lock20" HEAVY_RUN_SMALL_LOCK="$T/small20b" HEAVY_RUN_DF="$T/df20" HEAVY_RUN_HOSTS="gate-a" HEAVY_RUN_LANE_HOSTS="" bash "$S" --queue --json "$@" 2>&1; }
echo $((52 * 1048576)) > "$T/avail20"
j=$(HEAVY_RUN_MIN_FREE_GB=0 q20); rc=$?
printf '%s' "$j" | python3 -c 'import json,sys; d=json.load(sys.stdin); assert d["disk"]["free_gb"] == 52.0 and d["disk"]["floor_gb"] == 0 and d["disk"]["mount"] == "/" and "cwd" not in json.dumps(d) and d["last"] is None, d' 2>/dev/null \
  && [ $rc -eq 0 ] && ok "queue --json: free disk and the floor (df asked at floor 0); last null before any run" || bad "20b disk: rc $rc $j"
echo $((1 * 1048576)) > "$T/avail20"
j=$(HEAVY_RUN_MIN_FREE_GB=10 q20); rc=$?
printf '%s' "$j" | python3 -c 'import json,sys; d=json.load(sys.stdin); assert d["disk"]["free_gb"] == 1.0 and d["disk"]["floor_gb"] == 10, d' 2>/dev/null \
  && [ $rc -eq 0 ] && ok "queue --json under the disk floor: still a read (0), 1.0 GB of 10" || bad "20b low: rc $rc $j"
HEAVY_RUN_LOCK="$T/lock20" HEAVY_RUN_DF="$T/df20" HEAVY_RUN_MIN_FREE_GB=10 bash "$S" --wait 5 -- touch "$T/ran20b" 2>/dev/null; rc=$?
[ $rc -eq 75 ] && [ ! -e "$T/ran20b" ] && ok "control: a run under the same floor is 75, CMD not run" || bad "20b control: rc $rc"
echo fail > "$T/avail20"
j=$(HEAVY_RUN_MIN_FREE_GB=10 q20); rc=$?
printf '%s' "$j" | python3 -c 'import json,sys; d=json.load(sys.stdin); assert d["disk"]["free_gb"] is None, d' 2>/dev/null \
  && [ $rc -eq 0 ] && ok "queue --json: df with no number is free_gb null, still 0" || bad "20b df fail: rc $rc $j"
echo $((52 * 1048576)) > "$T/avail20"
HEAVY_RUN_LOCK="$T/lock20" HEAVY_RUN_MIN_FREE_GB=0 bash "$S" --wait 20 --who last-a -- bash -c 'exit 6' 2>/dev/null; rc=$?
j=$(HEAVY_RUN_MIN_FREE_GB=0 q20)
printf '%s' "$j" | python3 -c '
import json, sys
d = json.load(sys.stdin)["last"]
assert d["who"] == "last-a" and d["class"] == "heavy" and d["exit"] == 6 and d["end"].startswith("20"), d' 2>/dev/null \
  && [ $rc -eq 6 ] && ok "queue --json: last names who, class, exit 6 and when it ended" || bad "20b last: rc $rc $j"
HEAVY_RUN_LOCK="$T/lock20" HEAVY_RUN_MIN_FREE_GB=0 bash "$S" --wait 20 --who last-b -- true 2>/dev/null
HEAVY_RUN_SMALL_LOCK="$T/small20b" HEAVY_RUN_HOSTS="gate-a" HEAVY_RUN_LANE_HOSTS="" HEAVY_RUN_MEM_FLOOR_MB=0 HEAVY_RUN_SMALL_WARN=0 HEAVY_RUN_MIN_FREE_GB=0 \
  bash "$S" --small --wait 20 --who last-s -- bash -c 'exit 3' 2>/dev/null
jh=$(HEAVY_RUN_MIN_FREE_GB=0 q20); js=$(HEAVY_RUN_MIN_FREE_GB=0 q20 --small)
python3 -c '
import json, sys
h, s = json.loads(sys.argv[1])["last"], json.loads(sys.argv[2])["last"]
assert (h["who"], h["exit"], s["who"], s["class"], s["exit"]) == ("last-b", 0, "last-s", "small", 3), (h, s)' "$jh" "$js" 2>/dev/null \
  && ok "last is per class: the heavy lock's last-b (0), the small lock's last-s (3)" || bad "20b per class: $jh / $js"
ls "$T"/lock20.last.* >/dev/null 2>&1 && bad "20b: a temp last file was left" || ok "the last file is written whole (no temp left)"
# 20c. a memory waiter keeps who queued it: under the floor its ticket reads "mem who=W ..." and --queue lists W with
# memory true; when memory returns its ticket names W again (main's mark 0 used to empty it: who unknown)
export HEAVY_RUN_SMALL_LOCK="$T/small20c"
printf 'MemTotal: 16000000 kB\nMemAvailable: 1024000 kB\n' > "$T/mi20c"
qs20() { HEAVY_RUN_HOSTS="gate-a" HEAVY_RUN_LANE_HOSTS="" HEAVY_RUN_MIN_FREE_GB=0 bash "$S" --queue --json --small 2>/dev/null; }
memq() { qs20 | python3 -c 'import json,sys; q=json.load(sys.stdin)["queue"]; sys.exit(0 if q and q[0]["who"] == "memw" and q[0]["memory"] is '"$1"' else 1)' 2>/dev/null; }
until20() { local i; for i in $(seq 1 150); do eval "$1" && return 0; sleep 0.1; done; return 1; }
HEAVY_RUN_HOSTS="gate-a" HEAVY_RUN_LANE_HOSTS="" HEAVY_RUN_MEM_FLOOR_MB=0 HEAVY_RUN_SMALL_WARN=0 HEAVY_RUN_MIN_FREE_GB=0 \
  bash "$S" --small --wait 30 --who memhold -- bash -c 'while [ ! -e "$0" ]; do sleep 0.1; done' "$T/rel20c" 2>/dev/null & BG=$!
waitfor "[ -s '$T/small20c.holder' ]" || bad "20c: holder never appeared"
HEAVY_RUN_HOSTS="gate-a" HEAVY_RUN_LANE_HOSTS="" HEAVY_RUN_MEM_FLOOR_MB=6144 HEAVY_RUN_MEMINFO="$T/mi20c" HEAVY_RUN_SMALL_WARN=0 HEAVY_RUN_MIN_FREE_GB=0 HEAVY_RUN_QPOLL=1 \
  bash "$S" --small --wait 30 --who memw -- true 2>/dev/null & W1=$!
until20 "memq True" && ok "queue: a memory waiter is listed by who, memory true" || bad "20c mem: $(qs20)"
printf 'MemTotal: 16000000 kB\nMemAvailable: 12000000 kB\n' > "$T/mi20c"
until20 "memq False" && ok "queue: memory back, the waiter's ticket names who again (memory false)" || bad "20c back: $(qs20) [$(cat "$T/small20c.queue"/* 2>&1)]"
touch "$T/rel20c"; wait $BG $W1 2>/dev/null; BG=""; unset HEAVY_RUN_SMALL_LOCK

# 21. the job record (Flow 4c8b80bf): one line per job in HEAVY_RUN_JOBLOG (default ~/.local/state/heavy-run/jobs.log)
JL="$T/jr/jobs.log"; JLK="$T/jrlock"
jl() { grep -F " who=$1 " "$JL" 2>/dev/null; }
# 21a. a run that holds: host, who, class, queue 0, no holder, wait 0 or 1, its run seconds, its own exit, its cmd.
# wait= is whole seconds (SECONDS at entry and at the lock), so a run that never waited reads wait=1 when the two land
# in different seconds, as on a loaded gate host (gpu0 12-23: red in 2 of 4 runs; Flow d0d59b25): bound it, never =0.
HEAVY_RUN_LOCK="$JLK" HEAVY_RUN_JOBLOG="$JL" bash "$S" --wait 20 --who jr-a -- bash -c 'sleep 1; exit 3'; rc=$?
l=$(jl jr-a)
[ $rc -eq 3 ] && [ "$(jl jr-a | wc -l)" -eq 1 ] && ok "record: one line for a run, and its status still comes back (3)" || bad "record: rc $rc lines [$(jl jr-a)]"
[[ "$l" =~ ^end=20[0-9-]{8}T[0-9:]{8}[-+][0-9]{4}\ host=[^\ ]+\ who=jr-a\ class=heavy\ queue=0\ holder=-\ wait=[01]\ run=[1-9][0-9]*\ exit=3\ cmd=bash\ -c\ sleep\ 1\;\ exit\ 3$ ]] \
  && ok "record: end, host, who, class, queue 0, holder -, wait 0 or 1, run >=1 s, exit 3, cmd" || bad "record line: [$l]"
# 21b. a waiter behind a holder and a queued run: queue 1 at entry, the holder named, its wait counted; the give-up is a line too
HEAVY_RUN_LOCK="$JLK" HEAVY_RUN_JOBLOG="$JL" bash "$S" --wait 20 --who jr-hold -- sleep 3 & BG=$!
waitfor "[ -s '$JLK.holder' ] && [ -z \"\$(ls -A '$JLK.queue' 2>/dev/null)\" ]" || bad "record: the holder never took the lock"
HEAVY_RUN_LOCK="$JLK" HEAVY_RUN_JOBLOG="$JL" bash "$S" --wait 20 --who jr-q1 -- true 2>/dev/null & Q1=$!
waitfor "[ -n \"\$(ls -A '$JLK.queue' 2>/dev/null)\" ]" || bad "record: the first waiter never queued"
HEAVY_RUN_LOCK="$JLK" HEAVY_RUN_JOBLOG="$JL" bash "$S" --wait 0 --who jr-busy -- true 2>/dev/null; rc=$?
HEAVY_RUN_LOCK="$JLK" HEAVY_RUN_JOBLOG="$JL" bash "$S" --wait 20 --who jr-q2 -- true 2>/dev/null; rc2=$?
wait $BG $Q1 2>/dev/null; BG=""
[ $rc -eq 75 ] && [[ "$(jl jr-busy)" =~ \ queue=1\ holder=jr-hold\ wait=[01]\ run=0\ exit=75\ cmd=true$ ]] \
  && ok "record: a --wait 0 give-up is a line: queue 1, the holder named, run 0, exit 75" || bad "record give-up: rc $rc [$(jl jr-busy)]"
# run= is whole seconds too (SECONDS before and after CMD), so `true` reads run=1 when the two land in different seconds,
# as on a loaded gate host (two of them 12-24, the line: ... wait=4 run=1 exit=0 cmd=true): bound it like wait= in 21a.
[ $rc2 -eq 0 ] && [[ "$(jl jr-q2)" =~ \ queue=1\ holder=jr-hold\ wait=[1-9][0-9]*\ run=[01]\ exit=0\ cmd=true$ ]] \
  && ok "record: a waiter behind a queued run: queue 1 at entry, the holder named, its wait counted" || bad "record waiter: rc $rc2 [$(jl jr-q2)]"
[ "$(wc -l < "$JL")" -eq 5 ] && ok "record: five runs, five lines (the holder and the first waiter too)" || bad "record: $(wc -l < "$JL") lines"
# 21b2. a --wait N timeout (not acquired in N s) is a line too: its wait counted, run 0, exit 75
HEAVY_RUN_LOCK="$JLK" HEAVY_RUN_JOBLOG="$JL" bash "$S" --wait 20 --who jr-hold2 -- sleep 4 & BG=$!
waitfor "[ -s '$JLK.holder' ] && [ -z \"\$(ls -A '$JLK.queue' 2>/dev/null)\" ]" || bad "record: the second holder never took the lock"
HEAVY_RUN_LOCK="$JLK" HEAVY_RUN_JOBLOG="$JL" bash "$S" --wait 1 --who jr-tmo -- true 2>/dev/null; rc=$?
wait $BG 2>/dev/null; BG=""
[ $rc -eq 75 ] && [[ "$(jl jr-tmo)" =~ \ queue=0\ holder=jr-hold2\ wait=[1-9][0-9]*\ run=0\ exit=75\ cmd=true$ ]] \
  && ok "record: a --wait N timeout is a line: the holder named, its wait counted, run 0, exit 75" || bad "record timeout: rc $rc [$(jl jr-tmo)]"
# 21c. capped (CLAUDECODE): the outer and the inner run are ONE job, one line
CLAUDECODE=1 HEAVY_RUN_ATTACHED_MAX=30 HEAVY_RUN_LOCK="$JLK" HEAVY_RUN_JOBLOG="$JL" bash "$S" --wait 20 --who jr-cap -- true 2>/dev/null
[ "$(jl jr-cap | wc -l)" -eq 1 ] && ok "record: a capped run is recorded once" || bad "record capped: [$(jl jr-cap)]"
# 21d. --small: class small, cmd as given (not the ionice and nice it runs under); --probe records nothing
PATH="$T/prio:$PATH" STUB_PRIO_LOG="$T/priojr" HEAVY_RUN_SMALL_LOCK="$T/small-jr" HEAVY_RUN_HOSTS="gate-a" HEAVY_RUN_JOBLOG="$JL" \
  bash "$S" --small --wait 20 --who jr-small -- true 2>/dev/null
[[ "$(jl jr-small)" =~ \ class=small\ .*\ exit=0\ cmd=true$ ]] && ok "record: a --small job says class small and its own cmd" || bad "record small: [$(jl jr-small)]"
n0=$(wc -l < "$JL"); HEAVY_RUN_LOCK="$JLK" HEAVY_RUN_JOBLOG="$JL" bash "$S" --probe > /dev/null
[ "$(wc -l < "$JL")" -eq "$n0" ] && ok "record: --probe records nothing" || bad "record: --probe wrote a line"
# 21e. control characters in who and cmd never reach the log raw; one line per job whatever CMD holds
HEAVY_RUN_LOCK="$JLK" HEAVY_RUN_JOBLOG="$JL" bash "$S" --wait 20 --who "$(printf 'jr\033x')" -- printf '%s' "$(printf 'a\nb\rc')" > /dev/null
! LC_ALL=C grep -q $'\033\|\r' "$JL" && [ "$(wc -l < "$JL")" -eq $((n0 + 1)) ] && ok "record: control characters cleaned, still one line" || bad "record: raw control chars or extra lines"
# 21f. a symlinked log is refused and said; its target untouched; the run's status unchanged
: > "$T/jr-target"; ln -s "$T/jr-target" "$T/jr-link"
HEAVY_RUN_LOCK="$JLK" HEAVY_RUN_JOBLOG="$T/jr-link" bash "$S" --wait 20 --who jr-link -- bash -c 'exit 4' 2> "$T/ejr"; rc=$?
[ $rc -eq 4 ] && [ ! -s "$T/jr-target" ] && grep -q 'is not a regular file; job not recorded' "$T/ejr" \
  && ok "record: a symlinked log is refused and said, target untouched, status kept (4)" || bad "record symlink: rc $rc $(cat "$T/ejr")"
# 21g. a log that cannot be written is said and never changes the status
mkdir -p "$T/jr-ro"; chmod 500 "$T/jr-ro"
HEAVY_RUN_LOCK="$JLK" HEAVY_RUN_JOBLOG="$T/jr-ro/sub/jobs.log" bash "$S" --wait 20 --who jr-ro -- true 2> "$T/ejr2"; rc=$?
chmod 700 "$T/jr-ro"
[ $rc -eq 0 ] && grep -q 'cannot write .*; job not recorded' "$T/ejr2" && ok "record: an unwritable log is said, status kept" || bad "record unwritable: rc $rc $(cat "$T/ejr2")"
# 21h. the default log is ~/.local/state/heavy-run/jobs.log
HEAVY_RUN_LOCK="$JLK" bash "$S" --wait 20 --who jr-default -- true
grep -q ' who=jr-default ' "$HOME/.local/state/heavy-run/jobs.log" 2>/dev/null && ok "record: the default log is ~/.local/state/heavy-run/jobs.log" || bad "record: no default log line"
# 21i. a memory-floor give-up (75, CMD not run) is a line too, class small
printf 'MemTotal: 16000000 kB\nMemAvailable: 1000000 kB\n' > "$T/mi21"
HEAVY_RUN_SMALL_LOCK="$T/small21" HEAVY_RUN_HOSTS="gate-a" HEAVY_RUN_LANE_HOSTS="" HEAVY_RUN_MEM_FLOOR_MB=6144 HEAVY_RUN_MEMINFO="$T/mi21" \
  HEAVY_RUN_SMALL_WARN=0 HEAVY_RUN_MIN_FREE_GB=0 HEAVY_RUN_QPOLL=1 HEAVY_RUN_JOBLOG="$JL" bash "$S" --small --wait 1 --who jr-mem -- true 2>/dev/null; rc=$?
[ $rc -eq 75 ] && [[ "$(jl jr-mem)" =~ \ class=small\ .*\ run=0\ exit=75\ cmd=true$ ]] \
  && ok "record: a memory-floor give-up is a line: class small, run 0, exit 75" || bad "record mem give-up: rc $rc [$(jl jr-mem)]"
# 21j. on a 2-slot host the holder at entry is found in slot 2 as well
HEAVY_RUN_SLOTS=2 HEAVY_RUN_LOCK="$T/jr2" HEAVY_RUN_JOBLOG="$JL" bash "$S" --wait 20 --who jr-s1 -- bash -c 'while [ ! -e "$0" ]; do sleep 0.1; done' "$T/rel21j" 2>/dev/null & BG=$!
waitfor "[ -s '$T/jr2.holder' ]" || bad "21j: slot 1 never held"
HEAVY_RUN_SLOTS=2 HEAVY_RUN_LOCK="$T/jr2" HEAVY_RUN_JOBLOG="$JL" bash "$S" --wait 20 --who jr-s2 -- bash -c 'while [ ! -e "$0" ]; do sleep 0.1; done' "$T/rel21j" 2>/dev/null & B2=$!
waitfor "[ -s '$T/jr2.2.holder' ]" || bad "21j: slot 2 never held"
kill -0 "$BG" 2>/dev/null; mv -f "$T/jr2.holder" "$T/jr2.holder.away"   # slot 1's holder file gone: only slot 2 can name a holder
HEAVY_RUN_SLOTS=2 HEAVY_RUN_LOCK="$T/jr2" HEAVY_RUN_JOBLOG="$JL" bash "$S" --wait 0 --who jr-s3 -- true 2>/dev/null; rc=$?
touch "$T/rel21j"; wait $BG $B2 2>/dev/null; BG=""
[ $rc -eq 75 ] && [[ "$(jl jr-s3)" =~ \ holder=jr-s2\ .*\ exit=75\ cmd=true$ ]] \
  && ok "record: on a 2-slot host a holder in slot 2 is named" || bad "record 2-slot holder: rc $rc [$(jl jr-s3)]"

# 22. the perturb bar's look at a job script (Flow 6c4676a8, 80c91003).
# 22a-b (6c4676a8): the script is read whole. A long script whose FIRST line runs a perturb was let through: under
# pipefail the reader's early exit on a match (grep -q) left the comment filter to die of SIGPIPE (141), and the
# pipeline's status read as "no match". A long benign script still runs (control).
rm -f t18h/ran-p t18h/ran-m t18h/ran-d
{ echo 'bash t18h/perturb-y.sh'; for _ in $(seq 1 4000); do echo ': benign line padding the script well past one pipe buffer of text, 64 KiB and more'; done; } > t18h/big-m.sh
{ echo 'touch t18h/ran-d'; for _ in $(seq 1 4000); do echo ': benign line padding the script well past one pipe buffer of text, 64 KiB and more'; done; } > t18h/big-ok.sh
dflt serialhub bash "$S" --wait 5 -- bash t18h/big-m.sh 2> "$T/e22a"; rc=$?
[ $rc -eq 22 ] && nojob && grep -q 'never runs on a gate host' "$T/e22a" \
  && ok "22a: a long job script whose first line runs a perturb is barred (22)" || bad "22a long perturb script: rc $rc $(head -c 300 "$T/e22a")"
rm -f t18h/ran-d
dflt serialhub bash "$S" --wait 5 -- bash t18h/big-ok.sh 2>/dev/null; rc=$?
[ $rc -eq 0 ] && [ -e t18h/ran-d ] && ok "22b: a long benign job script runs (control)" || bad "22b long benign script: rc $rc"
# 22c-h (80c91003): only the script in execution position is read (CMD's program, or the first operand of an
# interpreter, after wrappers such as env, timeout, nice); an operand the script reads as data is not. A data file that
# names mutant records, handed to a benign job, runs (c). Still barred: a wrapped job script (d: timeout; e: env with
# -u and VAR=val), a job script run as the program itself (f), a python job (g), a script after interpreter options (h).
printf 'touch t18h/ran-d\n' > t18h/job-d.sh
printf 'mutant records read by the job: none of them run here\n' > t18h/notes.txt
rm -f t18h/ran-d
dflt serialhub bash "$S" --wait 5 -- bash t18h/job-d.sh t18h/notes.txt 2> "$T/e22c"; rc=$?
[ $rc -eq 0 ] && [ -e t18h/ran-d ] && ok "22c: a benign job given a data file that names mutants runs" || bad "22c data file: rc $rc $(head -c 300 "$T/e22c")"
dflt serialhub bash "$S" --wait 5 -- timeout -k 5 30 bash t18h/job-m.sh 2>/dev/null; rc=$?
[ $rc -eq 22 ] && nojob && ok "22d: a job script under timeout that runs a perturb is barred (22)" || bad "22d timeout wrapper: rc $rc"
dflt serialhub bash "$S" --wait 5 -- env -u XX FOO=1 bash t18h/job-m.sh 2>/dev/null; rc=$?
[ $rc -eq 22 ] && nojob && ok "22e: a job script under env -u X VAR=val that runs a perturb is barred (22)" || bad "22e env wrapper: rc $rc"
cp t18h/job-m.sh t18h/job-mx.sh; chmod +x t18h/job-mx.sh
dflt serialhub bash "$S" --wait 5 -- t18h/job-mx.sh 2>/dev/null; rc=$?
[ $rc -eq 22 ] && nojob && ok "22f: a job script run as the program that runs a perturb is barred (22)" || bad "22f program script: rc $rc"
printf 'import subprocess\nsubprocess.run(["bash", "t18h/mutant-z.sh"])\n' > t18h/job-p.py
dflt serialhub bash "$S" --wait 5 -- python3 -u t18h/job-p.py 2>/dev/null; rc=$?
[ $rc -eq 22 ] && nojob && ok "22g: a python job (after -u) that runs a mutant is barred (22)" || bad "22g python job: rc $rc"
dflt serialhub bash "$S" --wait 5 -- bash -e t18h/job-m.sh t18h/notes.txt 2>/dev/null; rc=$?
[ $rc -eq 22 ] && nojob && ok "22h: bash -e JOB DATA: the job script is still read and barred (22)" || bad "22h bash -e: rc $rc"
rm -f t18h/ran-p t18h/ran-m t18h/ran-d

# 23. the lead's next mark (Flow 3ae7fdd0): --next TICKET --reason WHY [--small]. Only the lead (lead.session, read by
# lead-stamp --am-i-lead: its pane= is this process's tmux pane) marks ONE queued ticket per lock to go next; the reason is
# required; a second mark is refused (75) while the first ticket still waits; every mark is one line in LOCK.next.log;
# --queue and the waiters' still-waiting lines show it; nothing else changes order; the running job is never touched.
mkdir -p "$T/lead23/bin"
printf 'session=74fa5f62-0000-4000-8000-000000000001\npane=spire:0.0\ncwd=%s\n' "$HOME" > "$T/lead23/lead.session"
printf '#!/bin/sh\n[ "$1" = display-message ] && { echo "$FAKE_PANE"; exit 0; }\nexit 1\n' > "$T/lead23/bin/tmux"; chmod +x "$T/lead23/bin/tmux"
lead23() { env -u TMUX -u LEAD_TMUX_SOCKET LEAD_WATCHDOG_STATE="${LS23:-$T/lead23}" TMUX_PANE=%9 FAKE_PANE="${FP23:-spire:0.0}" PATH="$T/lead23/bin:$PATH" "$@"; }
L23="$T/lock23"; Q23="$L23.queue"; O23="$T/order23"; rm -f "$O23"
q23() { grep -qs "^who=$1 " "$Q23"/*; }
export HEAVY_RUN_QPOLL=1
HEAVY_RUN_LOCK="$L23" bash "$S" --wait 60 --who h23 -- bash -c 'while [ ! -e "$0" ]; do sleep 0.1; done' "$T/rel23" 2>/dev/null & BG=$!
waitfor "[ -s '$L23.holder' ]" || bad "23: holder never appeared"
P23=()
for w in q-a q-b q-c; do
  HEAVY_RUN_LOCK="$L23" bash "$S" --wait 60 --who "$w" -- sh -c 'echo "$0" >> "$1"' "$w" "$O23" 2> "$T/e23-$w" & P23+=($!)
  waitfor "q23 $w" || bad "23: $w never queued"
done
FP23=lanes:0.0 lead23 env HEAVY_RUN_LOCK="$L23" bash "$S" --next q-c --reason "deploy gate" 2> "$T/e23n1"; rc=$?
[ $rc -eq 77 ] && [ ! -e "$L23.next" ] && [ ! -e "$L23.next.log" ] && grep -q 'only the lead' "$T/e23n1" \
  && ok "23 --next from a pane that is not the lead's: 77, nothing marked or logged" || bad "23 not lead: rc $rc $(cat "$T/e23n1")"
mkdir -p "$T/lead23none"
LS23="$T/lead23none" lead23 env HEAVY_RUN_LOCK="$L23" bash "$S" --next q-c --reason "deploy gate" 2>/dev/null; rc=$?
[ $rc -eq 77 ] && [ ! -e "$L23.next" ] && ok "23 --next with no lead.session: 77, nothing marked" || bad "23 no record: rc $rc"
lead23 env HEAVY_RUN_LOCK="$L23" bash "$S" --next q-c 2>/dev/null; rc=$?
[ $rc -eq 22 ] && [ ! -e "$L23.next" ] && ok "23 --next without --reason: 22, nothing marked" || bad "23 no reason: rc $rc"
lead23 env HEAVY_RUN_LOCK="$L23" bash "$S" --next q-c --reason "  " 2>/dev/null; rc=$?
[ $rc -eq 22 ] && [ ! -e "$L23.next" ] && [ ! -e "$L23.next.log" ] && ok "23 --next with a blank reason: 22, nothing marked" || bad "23 blank reason: rc $rc"
lead23 env HEAVY_RUN_LOCK="$L23" bash "$S" --next nobody23 --reason "x" 2>/dev/null; rc=$?
[ $rc -eq 22 ] && [ ! -e "$L23.next" ] && ok "23 --next for no queued ticket: 22, nothing marked" || bad "23 no ticket: rc $rc"
lead23 env HEAVY_RUN_LOCK="$L23" bash "$S" --next q-c --reason "deploy gate" > "$T/o23n" 2> "$T/e23n"; rc=$?
[ $rc -eq 0 ] && grep -q 'who=q-c ' "$L23.next" 2>/dev/null && ok "23 the lead marks q-c: 0, the mark names it" || bad "23 mark: rc $rc $(cat "$T/e23n" "$T/o23n")"
kill -0 $BG 2>/dev/null && [ -s "$L23.holder" ] && [ ! -e "$O23" ] && ok "23 the running job is untouched by a mark" || bad "23: the holder was disturbed"
j=$(HEAVY_RUN_LOCK="$L23" bash "$S" --queue --json 2>&1)
printf '%s' "$j" | python3 -c 'import json,sys; q=json.load(sys.stdin)["queue"]; assert [x["who"] for x in q] == ["q-c", "q-a", "q-b"], q; assert q[0]["next"] == "deploy gate" and q[1]["next"] is None and q[2]["next"] is None, q' 2>/dev/null \
  && ok "23 --queue --json: the marked ticket first, the rest in arrival order; next names the reason" || bad "23 queue json: $j"
out=$(HEAVY_RUN_LOCK="$L23" bash "$S" --queue 2>&1)
[[ "$out" == *"3 queued: 1 q-c since "*" (next: deploy gate), 2 q-a since "*", 3 q-b since "* ]] && ok "23 --queue line: the mark shown first" || bad "23 queue text: $out"
lead23 env HEAVY_RUN_LOCK="$L23" bash "$S" --next q-a --reason "another" 2> "$T/e23n2"; rc=$?
[ $rc -eq 75 ] && grep -q 'who=q-c ' "$L23.next" && grep -q 'q-c' "$T/e23n2" \
  && ok "23 a second mark while the first waits: 75, names the first, the mark unchanged" || bad "23 second mark: rc $rc $(cat "$T/e23n2")"
# 23cc. the lead marks from inside a Claude Code session: a mark is never capped (the capped re-run carries no --next, so
# it printed the usage text and marked nothing, as --queue did: friction 214a367)
lead23 env CLAUDECODE=1 HEAVY_RUN_ATTACHED_MAX=1 HEAVY_RUN_LOCK="$L23" bash "$S" --next q-a --reason "another" 2> "$T/e23cc"; rc=$?
[ $rc -eq 75 ] && grep -q 'q-c' "$T/e23cc" && ! grep -q 'limited to' "$T/e23cc" && ! grep -q '^usage:' "$T/e23cc" \
  && ok "23cc --next inside a session: never capped, reaches the mark (75, names the first)" || bad "23cc --next in a session: rc $rc $(head -c 300 "$T/e23cc")"
[ "$(wc -l < "$L23.next.log" 2>/dev/null)" = 1 ] && grep -qE '^at=20[^ ]+ by=[^ ]+ host=[^ ]+ class=heavy ticket=[0-9]{20}\.[0-9]+\.[0-9]+ who=q-c reason=deploy gate$' "$L23.next.log" \
  && ok "23 the mark is one log line: at, by, host, class, ticket, who, reason" || bad "23 log: $(cat "$L23.next.log" 2>&1)"
waitfor "grep -q 'next: q-c (deploy gate)' '$T/e23-q-a'" && ok "23 a waiter's still-waiting line shows the mark" || bad "23 waiter line: $(cat "$T/e23-q-a")"
touch "$T/rel23"; wait $BG; BG=""
for p in "${P23[@]}"; do wait "$p"; done
[ "$(tr '\n' ' ' < "$O23" 2>/dev/null)" = "q-c q-a q-b " ] && ok "23 the marked ticket ran next, then the rest in arrival order" || bad "23 order: $(tr '\n' ' ' < "$O23" 2>/dev/null)"
[ ! -e "$L23.next" ] && ok "23 the mark is gone once its ticket started" || bad "23 mark left: $(cat "$L23.next")"
# the small class (the plan lane's shots in a small slot): its own lock, its own mark and log
S23="$T/small23"; Q23="$S23.queue"; rm -f "$O23"
sm23() { HEAVY_RUN_SMALL_LOCK="$S23" HEAVY_RUN_HOSTS="gate-a" HEAVY_RUN_LANE_HOSTS="" "$@"; }
sm23 bash "$S" --small --wait 60 --who sh23 -- bash -c 'while [ ! -e "$0" ]; do sleep 0.1; done' "$T/rel23s" 2>/dev/null & BG=$!
waitfor "[ -s '$S23.holder' ]" || bad "23s: holder never appeared"
P23=()
for w in s-a s-b; do
  sm23 bash "$S" --small --wait 60 --who "$w" -- sh -c 'echo "$0" >> "$1"' "$w" "$O23" 2>/dev/null & P23+=($!)
  waitfor "q23 $w" || bad "23s: $w never queued"
done
lead23 env HEAVY_RUN_SMALL_LOCK="$S23" HEAVY_RUN_HOSTS="gate-a" HEAVY_RUN_LANE_HOSTS="" bash "$S" --next s-b --small --reason "plan shots" 2> "$T/e23s"; rc=$?
[ $rc -eq 0 ] && grep -q 'who=s-b ' "$S23.next" 2>/dev/null && [ ! -e "$L23.next" ] && ok "23s the lead marks a small ticket: its own lock's mark" || bad "23s mark: rc $rc $(cat "$T/e23s")"
grep -q ' class=small ticket=[0-9.]* who=s-b reason=plan shots$' "$S23.next.log" 2>/dev/null && ok "23s the small mark is logged, class small" || bad "23s log: $(cat "$S23.next.log" 2>&1)"
touch "$T/rel23s"; wait $BG; BG=""
for p in "${P23[@]}"; do wait "$p"; done
[ "$(tr '\n' ' ' < "$O23" 2>/dev/null)" = "s-b s-a " ] && ok "23s the marked small ticket ran next" || bad "23s order: $(tr '\n' ' ' < "$O23" 2>/dev/null)"
# 23h. --host: the lead is asked HERE (gate hosts hold no lead.session); the far copy writes the mark, taking the internal
# --lead-checked only from an ssh login
printf '#!/bin/sh\nprintf "%%s\\n" "$*" >> "%s"\n' "$T/ssh23.log" > "$T/lead23/ssh"; chmod +x "$T/lead23/ssh"; rm -f "$T/ssh23.log"
FP23=lanes:0.0 lead23 env HEAVY_RUN_SSH="$T/lead23/ssh" bash "$S" --next f-a --reason "far gate" --host gate-x 2>/dev/null; rc=$?
[ $rc -eq 77 ] && [ ! -e "$T/ssh23.log" ] && ok "23h --next --host from a pane that is not the lead's: 77, no ssh" || bad "23h not lead: rc $rc $(cat "$T/ssh23.log" 2>/dev/null)"
lead23 env HEAVY_RUN_SSH="$T/lead23/ssh" bash "$S" --next f-a --reason "far gate" --host gate-x --small 2>/dev/null; rc=$?
[ $rc -eq 0 ] && grep -q -- ' gate-x bash .* --next f-a --reason far\\ gate --lead-checked [^ ]* --small$' "$T/ssh23.log" 2>/dev/null \
  && ok "23h the lead's --next --host: one ssh to the host, its copy told --next, the reason, --lead-checked and the class" || bad "23h forward: rc $rc $(cat "$T/ssh23.log" 2>/dev/null)"
# 23h2. the same forward from a host that is itself a gate host (gpu1, 12-28: rc 22): a mark runs nothing here, so the
# rule that --small never runs on a gate host does not refuse it
rm -f "$T/ssh23.log"
lead23 env HEAVY_RUN_SSH="$T/lead23/ssh" HEAVY_RUN_HOSTS="$(hostname -s) gate-x" HEAVY_RUN_LANE_HOSTS="" bash "$S" --next f-a --reason "far gate" --host gate-x --small 2> "$T/e23h2"; rc=$?
[ $rc -eq 0 ] && grep -q -- ' gate-x bash .* --next f-a --reason far\\ gate --lead-checked [^ ]* --small$' "$T/ssh23.log" 2>/dev/null \
  && ok "23h2 --next --host --small from a gate host: forwarded, not refused" || bad "23h2 forward from a gate host: rc $rc $(cat "$T/e23h2" "$T/ssh23.log" 2>/dev/null)"
L23f="$T/lock23f"; Q23="$L23f.queue"
HEAVY_RUN_LOCK="$L23f" bash "$S" --wait 60 --who h23f -- bash -c 'while [ ! -e "$0" ]; do sleep 0.1; done' "$T/rel23f" 2>/dev/null & BG=$!
waitfor "[ -s '$L23f.holder' ]" || bad "23h: holder never appeared"
HEAVY_RUN_LOCK="$L23f" bash "$S" --wait 60 --who f-a -- true 2>/dev/null & P23=($!)
waitfor "q23 f-a" || bad "23h: f-a never queued"
env -u SSH_CONNECTION -u TMUX_PANE HEAVY_RUN_LOCK="$L23f" bash "$S" --next f-a --reason "far gate" --lead-checked lh 2>/dev/null; rc=$?
[ $rc -eq 77 ] && [ ! -e "$L23f.next" ] && ok "23h --lead-checked not from an ssh login: 77, nothing marked" || bad "23h lead-checked local: rc $rc"
env -u TMUX_PANE SSH_CONNECTION="192.0.2.1 50000 192.0.2.2 22" HEAVY_RUN_LOCK="$L23f" bash "$S" --next f-a --reason "far gate" --lead-checked lh >/dev/null 2>&1; rc=$?
[ $rc -eq 0 ] && grep -q ' by=lead@lh ' "$L23f.next" 2>/dev/null && grep -q ' by=lead@lh host=.* who=f-a reason=far gate$' "$L23f.next.log" 2>/dev/null \
  && ok "23h the far copy over ssh writes the mark, by the lead's host" || bad "23h far mark: rc $rc $(cat "$L23f.next" "$L23f.next.log" 2>&1)"
touch "$T/rel23f"; wait $BG; BG=""; wait "${P23[@]}" 2>/dev/null
# 23p. the mark promotes its ticket past an older waiter that does not take the slot (a live ticket that never looks: here
# a planted one on a sleeping pid). The marked waiter's own ticket is gone once it holds the slot, so the check after the
# take must not read "no live mark, one waiter ahead" and give the slot back (gpu1 12-28: "23 order: q-a q-b q-c").
L23p="$T/lock23p"; Q23="$L23p.queue"; O23p="$T/order23p"; rm -f "$O23p"
HEAVY_RUN_LOCK="$L23p" bash "$S" --wait 60 --who h23p -- bash -c 'while [ ! -e "$0" ]; do sleep 0.1; done' "$T/rel23p" 2>/dev/null & BG=$!
waitfor "[ -s '$L23p.holder' ]" || bad "23p: holder never appeared"
sleep 120 & SP23=$!
waitfor "[ -r /proc/$SP23/stat ]"
mkdir -p "$Q23"; printf 'who=stuck class=heavy since=2026-12-28T00:00:00-0800\n' > "$Q23/00000000000000000001.$SP23.$(pst $SP23)"
HEAVY_RUN_LOCK="$L23p" bash "$S" --wait 25 --who p-c -- sh -c 'echo p-c >> "$0"' "$O23p" 2> "$T/e23p" & P23=($!)
waitfor "q23 p-c" || bad "23p: p-c never queued"
lead23 env HEAVY_RUN_LOCK="$L23p" bash "$S" --next p-c --reason "past a stuck one" >/dev/null 2>&1 || bad "23p: the mark was not made"
touch "$T/rel23p"; wait $BG; BG=""
wait "${P23[@]}"; rc=$?
[ $rc -eq 0 ] && [ "$(cat "$O23p" 2>/dev/null)" = "p-c" ] && ok "23p the marked ticket runs past an older waiter that never takes the slot" \
  || bad "23p marked ticket held: rc $rc $(tr '\n' ' ' < "$T/e23p")"
kill $SP23 2>/dev/null; wait $SP23 2>/dev/null; rm -f "$Q23"/00000000000000000001.*
# 23r. the one-mark check, the log line and the mark are one step under LOCK.next.lock (Oracle R2): while another holds
# that lock, --next writes nothing; once it is let go, the mark lands. A reason holding " by=x at=y reason=z" shifts
# neither the who nor the reason that --queue shows (N1).
L23r="$T/lock23r"; Q23="$L23r.queue"
HEAVY_RUN_LOCK="$L23r" bash "$S" --wait 60 --who h23r -- bash -c 'while [ ! -e "$0" ]; do sleep 0.1; done' "$T/rel23r" 2>/dev/null & BG=$!
waitfor "[ -s '$L23r.holder' ]" || bad "23r: holder never appeared"
HEAVY_RUN_LOCK="$L23r" bash "$S" --wait 60 --who r-a -- true 2>/dev/null & P23=($!)
waitfor "q23 r-a" || bad "23r: r-a never queued"
: > "$L23r.next.lock"; flock "$L23r.next.lock" bash -c 'while [ ! -e "$0" ]; do sleep 0.1; done' "$T/rel23rl" & LK=$!
sleep 0.5
lead23 env HEAVY_RUN_LOCK="$L23r" bash "$S" --next r-a --reason "hold by=x at=y reason=z" > /dev/null 2> "$T/e23r" & NX=$!
for i in $(seq 1 40); do { [ -e "$L23r.next" ] || [ -s "$L23r.next.log" ] || ! kill -0 $NX 2>/dev/null; } && break; sleep 0.2; done   # 8 s, or sooner once written
kill -0 $NX 2>/dev/null && [ ! -e "$L23r.next" ] && [ ! -s "$L23r.next.log" ] && ok "23r --next while the mark lock is held: still waiting on it after 8 s, no log line, no mark" \
  || bad "23r: past the mark lock: $(cat "$L23r.next" "$L23r.next.log" "$T/e23r" 2>&1)"
touch "$T/rel23rl"; wait $LK; wait $NX; rc=$?
[ $rc -eq 0 ] && grep -q '^ticket=[0-9.]* who=r-a ' "$L23r.next" 2>/dev/null && ok "23r the mark lands once the lock is let go" || bad "23r after: rc $rc $(cat "$T/e23r")"
j=$(HEAVY_RUN_LOCK="$L23r" bash "$S" --queue --json 2>&1)
printf '%s' "$j" | python3 -c 'import json,sys; q=json.load(sys.stdin)["queue"]; assert [x["who"] for x in q] == ["r-a"] and q[0]["next"] == "hold by=x at=y reason=z", q' 2>/dev/null \
  && ok "23r a reason holding by= and reason= shifts neither the who nor the reason" || bad "23r fields: $j"
lead23 env HEAVY_RUN_LOCK="$L23r" bash "$S" --next r-a --reason "again" 2> "$T/e23r2"; rc=$?
[ $rc -eq 75 ] && grep -q -- '--next: r-a is already marked to go next in this heavy queue (hold by=x at=y reason=z); ' "$T/e23r2" \
  && ok "23r the refusal of a second mark names the who and the whole reason" || bad "23r second: rc $rc $(cat "$T/e23r2")"
touch "$T/rel23r"; wait $BG; BG=""; wait "${P23[@]}" 2>/dev/null
# 23w. the winner clears the mark under the same lock, and only while it still names it (Oracle R3): a marked waiter that
# wins its slot while the lock is held does not clear the mark (nor run) until the lock is let go; a newer mark written
# in that window (as a --next would: the winner's ticket is already gone, so the one-mark check passes) stays.
L23w="$T/lock23w"; Q23="$L23w.queue"; rm -f "$O23"
HEAVY_RUN_LOCK="$L23w" bash "$S" --wait 60 --who h23w -- bash -c 'while [ ! -e "$0" ]; do sleep 0.1; done' "$T/rel23w" 2>/dev/null & BG=$!
waitfor "[ -s '$L23w.holder' ]" || bad "23w: holder never appeared"
HEAVY_RUN_LOCK="$L23w" bash "$S" --wait 60 --who w-a -- sh -c 'echo "$0" >> "$1"' w-a "$O23" 2>/dev/null & P23=($!)
waitfor "q23 w-a" || bad "23w: w-a never queued"
lead23 env HEAVY_RUN_LOCK="$L23w" bash "$S" --next w-a --reason "first" >/dev/null 2>&1 || bad "23w: mark w-a failed"
: > "$L23w.next.lock"; flock "$L23w.next.lock" bash -c 'while [ ! -e "$0" ]; do sleep 0.1; done' "$T/rel23wl" & LK=$!
sleep 0.5; touch "$T/rel23w"; wait $BG; BG=""
waitfor "grep -qs '^who=w-a ' '$L23w.holder'" || bad "23w: w-a never took the slot"
sleep 1
grep -qs '^ticket=[0-9.]* who=w-a ' "$L23w.next" && [ ! -e "$O23" ] && ok "23w the winner waits for the mark lock: its mark is not cleared, its job not started" \
  || bad "23w: cleared without the lock: $(cat "$L23w.next" 2>&1) ran=$(cat "$O23" 2>/dev/null)"
sleep 30 & SP=$!; waitfor "[ -r /proc/$SP/stat ]"
printf 'ticket=%s.%s.%s who=w-new by=lead@t at=x reason=newer\n' "09999999999999999999" "$SP" "$(pst $SP)" > "$L23w.next"
touch "$T/rel23wl"; wait $LK; wait "${P23[@]}"; rc=$?
[ $rc -eq 0 ] && [ "$(cat "$O23" 2>/dev/null)" = w-a ] && grep -qs ' who=w-new ' "$L23w.next" \
  && ok "23w then the winner runs, and a newer mark naming another ticket stays" || bad "23w after: rc $rc ran=$(cat "$O23" 2>/dev/null) mark=$(cat "$L23w.next" 2>&1)"
kill $SP 2>/dev/null; wait $SP 2>/dev/null
# 23g. the give-back: a waiter that wins the slot just as a mark lands lets it go to the marked ticket. g-a, first in
# line, blocks on the lock (a long poll); g-b queues behind it and waits on a long queued look; the lead marks g-b and the
# holder ends at once: g-a takes the slot, finds the mark ahead of it, says so, and lets it go; g-b runs first.
L23g="$T/lock23g"; Q23="$L23g.queue"; rm -f "$O23"
HEAVY_RUN_LOCK="$L23g" bash "$S" --wait 60 --who h23g -- bash -c 'while [ ! -e "$0" ]; do sleep 0.1; done' "$T/rel23g" 2>/dev/null & BG=$!
waitfor "[ -s '$L23g.holder' ]" || bad "23g: holder never appeared"
HEAVY_RUN_POLL=20 HEAVY_RUN_LOCK="$L23g" bash "$S" --wait 60 --who g-a -- sh -c 'echo "$0" >> "$1"' g-a "$O23" 2> "$T/e23g-a" & P23=($!)
waitfor "grep -q 'waiting up to' '$T/e23g-a'" || bad "23g: g-a never waited"
HEAVY_RUN_QPOLL=20 HEAVY_RUN_LOCK="$L23g" bash "$S" --wait 60 --who g-b -- sh -c 'echo "$0" >> "$1"' g-b "$O23" 2>/dev/null & P23+=($!)
waitfor "q23 g-b" || bad "23g: g-b never queued"
sleep 0.5
lead23 env HEAVY_RUN_LOCK="$L23g" bash "$S" --next g-b --reason "give back" >/dev/null 2>&1 || bad "23g: mark g-b failed"
touch "$T/rel23g"; wait $BG; BG=""
for p in "${P23[@]}"; do wait "$p"; done
[ "$(tr '\n' ' ' < "$O23" 2>/dev/null)" = "g-b g-a " ] && ok "23g the marked ticket ran first" || bad "23g order: $(tr '\n' ' ' < "$O23" 2>/dev/null)"
grep -q "the lead's next mark came while this job took the slot: the slot is let go to it" "$T/e23g-a" \
  && ok "23g the waiter that won the slot as the mark landed let it go, and said so" || bad "23g give-back: $(cat "$T/e23g-a")"
unset HEAVY_RUN_QPOLL

echo "heavy-run: $pass passed, $fail failed"
[ $fail -eq 0 ]
