#!/usr/bin/env bash
# dreamteam — tests/test-sen-watch-plan-chat.sh: sen-watch.sh restarts its plan-chat child (friction row 361).
#
# 2026-12-04 18:01: the watch was re-armed at once; the new plan-chat child found watch.lock still held by the dying old
# watcher, printed "another watch is already running" and exited, and JP's plan-chat lines went unwatched for 7 minutes.
# What sen-watch must hold:
#   • the child is restarted whenever it ends while the watch (its parent) lives, and the restart takes over the lock
#     once the old holder is gone;
#   • the restarts back off: the delay doubles from PLAN_CHAT_BACKOFF_MIN up to PLAN_CHAT_BACKOFF_MAX; a run that lasted
#     PLAN_CHAT_HEALTHY or more starts a new streak with the delay back at the minimum;
#   • a streak of exits is said once ("[plan-chat] watch ended (exit N ...)"), and within it the lock-held line is not
#     repeated;
#   • nothing outlives the watch (xreview r1 on #473): when the parent goes while a child runs, the child gets TERM, then
#     KILL, and the loop ends; a TERM to the loop ends its child; the backoff ends with the parent; with the parent
#     already gone no child starts;
#   • the timings are whole seconds in range, else their defaults (MIN 0 does not spin).
# ISOLATION: lineout and the plan-chat functions are cut out of the script and run unmodified against a stub plan-chat
# (PLAN_CHAT; every start counted, its pid written) and a stand-in parent (PC_PARENT, a sleep). No plan, no network.
#
# Run standalone:  bash tests/test-sen-watch-plan-chat.sh
set -uo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
W="$ROOT/scripts/sen-watch.sh"
TMP="$(mktemp -d)"
PIDS=()
cleanup() { local p; exec 2>/dev/null; for p in "${PIDS[@]}"; do kill -KILL "$p" 2>/dev/null; done
  for p in $(cat "$TMP"/stub.pid.* 2>/dev/null); do kill -KILL "$p" 2>/dev/null; done; rm -rf "$TMP"; }
trap cleanup EXIT
PASS=0; FAIL=0
pass() { echo "PASS: $1"; PASS=$((PASS + 1)); }
fail() { echo "FAIL: $1"; FAIL=$((FAIL + 1)); }
finish() { echo "---"; echo "$PASS passed, $FAIL failed"; [ "$FAIL" -eq 0 ]; exit; }

bash -n "$W" && pass "sen-watch.sh parses" || fail "sen-watch.sh has a syntax error"
grep -q '^( plan_chat_loop ) &$' "$W" && pass "the watch runs plan-chat through the restart loop" || fail "plan_chat_loop is not started by the watch"
! grep -q '^( ~/.local/bin/plan-chat watch' "$W" && pass "the one-shot plan-chat child is gone" || fail "the one-shot plan-chat child is still there"
FUNCS="lineout pc_int pc_alive pc_group_alive pc_run_alive pc_done plan_chat_loop pc_job_running pc_stop"
source <(sed -n '/^lineout() {/,/^}/p; /^pc_int() {/,/^}/p; /^pc_alive() {/,/^}/p; /^pc_group_alive() {/,/^}/p; /^pc_run_alive() {/,/^}/p; /^pc_done() {/,/^}/p; /^plan_chat_loop() {/,/^}/p; /^pc_job_running() {/,/^}/p; /^pc_stop() {/,/^}/p' "$W")
for f in $FUNCS; do declare -F "$f" >/dev/null || { fail "$f is missing from sen-watch.sh"; finish; }; done
pass "lineout and the plan-chat functions are defined in sen-watch.sh"

LOCKED='plan-chat watch: another watch is already running; this one exits'
# stub BODY: a plan-chat whose `watch` runs BODY; every start appends to $TMP/n and writes its pid to $TMP/stub.pid.<n>.
stub() { printf '#!/usr/bin/env bash\necho x >> "%s/n"; echo $$ > "%s/stub.pid.$(wc -l < "%s/n")"\n%s\n' "$TMP" "$TMP" "$TMP" "$1" > "$TMP/pc"
  chmod +x "$TMP/pc"; : > "$TMP/n"; rm -f "$TMP"/stub.pid.*; }
starts() { wc -l < "$TMP/n" | tr -d ' '; }
lastpid() { cat "$TMP/stub.pid.$(starts)" 2>/dev/null; }
alive() { local s; s=$(ps -o stat= -p "$1" 2>/dev/null) || return 1; case "$s" in ""|Z*) return 1;; esac; }
parent() { sleep 300 & PARENT=$!; PIDS+=("$PARENT"); }
endparent() { { kill -KILL "$PARENT"; wait "$PARENT"; } 2>/dev/null; }
loop() {  # env assignments for the loop; output in $TMP/out
  ( env "$@" PC_PARENT="$PARENT" PLAN_CHAT="$TMP/pc" bash -c "$(declare -f $FUNCS); plan_chat_loop" ) > "$TMP/out" 2>&1 &
  LOOP=$!; PIDS+=("$LOOP")
}
loop_ended_within() {  # secs
  local i; for i in $(seq 1 $(( $1 * 10 ))); do kill -0 "$LOOP" 2>/dev/null || return 0; sleep 0.1; done; return 1
}
await() {  # secs, fixed string: wait for it in the output
  local i; for i in $(seq 1 $(( $1 * 10 ))); do grep -qF -- "$2" "$TMP/out" && return 0; sleep 0.1; done; return 1
}
count() { grep -cF -- "$1" "$TMP/out"; }
show() { tr '\n' '|' < "$TMP/out" | cut -c1-300; }

# 1. Takeover: the first two starts find the lock held; the third gets it and hears JP. Then ONLY the parent goes, with
#    that child still running: the child must be ended and the loop must end.
stub "if [ \"\$(wc -l < \"$TMP/n\")\" -le 2 ]; then echo '$LOCKED'; exit 0; fi
echo 'plan-chat watch: listening for JP (after #4)'; echo '[#5] JP: hi'; exec sleep 300"
parent; loop PLAN_CHAT_BACKOFF_MIN=1 PLAN_CHAT_BACKOFF_MAX=4 PLAN_CHAT_HEALTHY=30
await 8 'JP: hi'
grep -qx '\[plan-chat\] \[#5\] JP: hi' "$TMP/out" && pass "the restart takes over the lock and JP's line reaches the watch ($(starts) starts)" || fail "JP's line never arrived: $(show)"
[ "$(count "$LOCKED")" -eq 1 ] && pass "the lock-held line is said once in a streak" || fail "lock-held line count $(count "$LOCKED")"
[ "$(count '[plan-chat] watch ended')" -eq 1 ] && pass "the streak of exits is said once" || fail "'watch ended' count $(count '[plan-chat] watch ended')"
[ "$(count 'listening for JP')" -eq 0 ] && pass "the listening line is still dropped" || fail "the listening line reached the watch"
child=$(lastpid); endparent
loop_ended_within 4 && pass "the parent gone while a child runs: the loop ends" || fail "the loop outlived its parent while a child ran"
! alive "$child" && pass "... and the running child is ended with it" || fail "the child outlived the watch (pid $child)"

# 2. A TERM to the loop while a child runs ends the child too.
stub "echo '[#6] JP: there'; exec sleep 300"
parent; loop PLAN_CHAT_BACKOFF_MIN=1
await 4 'JP: there'; child=$(lastpid)
kill -TERM "$LOOP"; loop_ended_within 4; sleep 0.5
! alive "$child" && pass "a TERM to the loop ends its child" || fail "the child outlived a TERM to the loop (pid $child)"
endparent

# 3. A child that ignores TERM is killed (KILL after 5 s) once the parent is gone.
stub "trap '' TERM; echo '[#7] JP: stubborn'; while :; do sleep 0.2; done"
parent; loop PLAN_CHAT_BACKOFF_MIN=1
await 4 'JP: stubborn'; child=$(lastpid); endparent
loop_ended_within 9 && ! alive "$child" && pass "a child that ignores TERM is killed and the loop ends" || fail "a TERM-ignoring child survived (pid $child)"

# 2b. A HUP to the loop (the watch's group hung up: the run, in its own session, never sees it) ends the run too, and
#     the loop (xreview r4 on #473).
stub "echo '[#6b] JP: hup'; exec sleep 300"
parent; loop PLAN_CHAT_BACKOFF_MIN=1
await 4 'JP: hup'; child=$(lastpid)
kill -HUP "$LOOP"; loop_ended_within 8; ended=$?; sleep 0.5
[ "$ended" -eq 0 ] && ! alive "$child" && pass "a HUP to the loop ends its run and the loop" || fail "after a HUP: loop ended=$((1 - ended)), run alive=$(alive "$child" && echo yes || echo no) (pid $child)"
endparent

# 2c. A HUP to the loop's whole GROUP while a probe runs (xreview r5 on #473): the run's leader has exited and only a
#     descendant (output sent elsewhere) keeps its group alive. A `ps` shim on the loop's PATH marks each probe and
#     pauses 3 s; the HUP lands during that pause, kills the probe, and the probe reads as "the run is gone". The loop
#     must still stop the run (the descendant dies) and end.
mkdir -p "$TMP/pbin"
printf '#!/usr/bin/env bash\n: > "%s/inprobe"\nsleep 3\nexec %s "$@"\n' "$TMP" "$(command -v ps)" > "$TMP/pbin/ps"; chmod +x "$TMP/pbin/ps"
stub "sleep 300 >/dev/null 2>&1 </dev/null & echo \$! > \"$TMP/heir2\"; echo '[#6c] JP: grouphup'; exit 0"
parent
setsid env PATH="$TMP/pbin:$PATH" PC_PARENT="$PARENT" PLAN_CHAT="$TMP/pc" PLAN_CHAT_BACKOFF_MIN=1 \
  bash -c "$(declare -f $FUNCS); plan_chat_loop" > "$TMP/out" 2>&1 &
LOOP=$!; PIDS+=("$LOOP")
await 15 'JP: grouphup'; heir=$(cat "$TMP/heir2" 2>/dev/null); PIDS+=("${heir:-0}")
rm -f "$TMP/inprobe"; for i in $(seq 1 100); do [ -e "$TMP/inprobe" ] && break; sleep 0.1; done
[ -e "$TMP/inprobe" ] && kill -HUP -- "-$LOOP" 2>/dev/null
loop_ended_within 30; ended=$?
[ -e "$TMP/inprobe" ] && [ "$ended" -eq 0 ] && [ -n "$heir" ] && ! alive "$heir" \
  && pass "a HUP to the loop's group during a probe: the surviving descendant is stopped and the loop ends" \
  || fail "group HUP during a probe: loop ended=$((1 - ended)), descendant ${heir:-none} alive=$(alive "${heir:-0}" && echo yes || echo no)"
endparent

# 3b. A descendant that inherited the output pipe (the run's own child ends at once) goes with the run's group when the
#     parent is gone: nothing hangs on the drain and nothing outlives the watch.
stub "sleep 300 & echo \$! > \"$TMP/heir\"; echo '[#8] JP: inherit'; exit 0"
parent; loop PLAN_CHAT_BACKOFF_MIN=1
await 4 'JP: inherit'; heir=$(cat "$TMP/heir"); PIDS+=("$heir"); endparent
loop_ended_within 8 && ! alive "$heir" && pass "a descendant holding the output pipe is ended with the run, and the loop ends" || fail "the inherited writer outlived the watch (pid $heir) or the loop hung"

# 3c. A parent that is killed but never reaped (a zombie) counts as gone.
python3 -I -c 'import os, time
pid = os.fork()
if pid == 0:
    time.sleep(300); os._exit(0)
print(pid, flush=True); time.sleep(300)' > "$TMP/zp" & PIDS+=("$!")
for i in $(seq 1 50); do [ -s "$TMP/zp" ] && break; sleep 0.1; done
PARENT=$(cat "$TMP/zp"); PIDS+=("$PARENT")
stub "echo '[#9] JP: zombie'; exec sleep 300"
loop PLAN_CHAT_BACKOFF_MIN=1
await 4 'JP: zombie'; child=$(lastpid); kill -KILL "$PARENT"; sleep 0.3
z=$(ps -o stat= -p "$PARENT" 2>/dev/null)
case "$z" in Z*) pass "control: the killed parent is a zombie (stat $z)";; *) fail "control: the parent is not a zombie (stat '$z')";; esac
loop_ended_within 4 && ! alive "$child" && pass "a zombie parent counts as gone: child ended, loop ended" || fail "a zombie parent kept the loop or its child alive"

# 3d. TERM at any moment of a start (before or after the run is recorded) leaves no child behind.
left=""
for d in 0.02 0.05 0.1 0.15 0.2 0.3 0.5; do
  stub "exec sleep 300"
  parent; loop PLAN_CHAT_BACKOFF_MIN=1
  # 8 s: a TERM that lands right after a fork can be lost in the child, and the stop then needs its KILL after 5 s
  sleep "$d"; kill -TERM "$LOOP" 2>/dev/null; loop_ended_within 8 || left="$left loop@$d"
  sleep 0.3
  for p in $(cat "$TMP"/stub.pid.* 2>/dev/null); do alive "$p" && left="$left child@$d"; done
  endparent
done
[ -z "$left" ] && pass "a TERM during start-up (7 moments, 0.02 to 0.5 s) leaves no child and no loop" || fail "left behind after an early TERM:$left"

# 3e. Before setsid has run, the run has no group yet (xreview r3 on #473). A setsid shim on PATH waits first (a
#     builtin read, so no child of its own; 10 s, past the stop's KILL at about 7 s) with TERM ignored, as a TERM lost
#     right after a fork would leave it. With the parent gone, or a TERM to the loop, in that window: the run is still
#     supervised (by its pid), KILLed after 5 s, the loop ends, and plan-chat never starts.
REAL_SETSID=$(command -v setsid)
mkdir -p "$TMP/bin"; mkfifo "$TMP/hold"
printf '#!/usr/bin/env bash\ntrap "" TERM\necho $$ > "%s/shim.pid"\nread -t 10 <> "%s/hold"\nexec %s "$@"\n' "$TMP" "$TMP" "$REAL_SETSID" > "$TMP/bin/setsid"
chmod +x "$TMP/bin/setsid"
for how in "parent gone" "TERM to the loop"; do
  stub "exec sleep 300"; rm -f "$TMP/shim.pid"
  parent; loop PATH="$TMP/bin:$PATH" PLAN_CHAT_BACKOFF_MIN=1
  for i in $(seq 1 30); do [ -s "$TMP/shim.pid" ] && break; sleep 0.1; done
  shim=$(cat "$TMP/shim.pid" 2>/dev/null); PIDS+=("${shim:-0}")
  if [ "$how" = "parent gone" ]; then endparent; else kill -TERM "$LOOP"; fi
  if loop_ended_within 9 && [ -n "$shim" ] && ! alive "$shim" && sleep 1 && [ "$(starts)" -eq 0 ]; then
    pass "before setsid, $how: the run is stopped by its pid, the loop ends and plan-chat never starts"
  else fail "before setsid ($how): loop or run left behind (shim ${shim:-none}, $(starts) starts)"; fi
  endparent
done

# 3f. The "watch ended" line cannot hold the loop on a full output pipe that nobody reads (xreview r3 on #473): the
#     loop's output is a FIFO held open by the test, never read and filled up front; the run ends at once, so the line
#     is written into the full pipe. The parent gone a moment later: the loop still ends (the line is given up after 5 s).
mkfifo "$TMP/full"; exec 7<>"$TMP/full"
python3 -I -c 'import os, sys
fd = os.open(sys.argv[1], os.O_WRONLY | os.O_NONBLOCK)
for n in (4096, 1):        # whole pages, then single bytes: not even a short line fits
    try:
        while True:
            os.write(fd, b"x" * n)
    except BlockingIOError:
        pass' "$TMP/full"
stub "exit 0"
parent
( env PC_PARENT="$PARENT" PLAN_CHAT="$TMP/pc" PLAN_CHAT_BACKOFF_MIN=1 bash -c "$(declare -f $FUNCS); plan_chat_loop" ) >&7 2>&7 &
LOOP=$!; PIDS+=("$LOOP")
sleep 1.5; endparent
loop_ended_within 9 && pass "a full, unread output pipe does not hold the loop past the watch" || fail "the loop hung writing 'watch ended' into a full pipe"
exec 7>&-

# 4. Backoff: the lock stays held. Each run is seen ending within a second (the poll), so with MIN 1 and MAX 8 the
#    starts are at about 0, 2, 5 and 10 s; a constant 1 s delay would start one every 2 s (7 in 12.5 s).
stub "echo '$LOCKED'; exit 0"
parent; loop PLAN_CHAT_BACKOFF_MIN=1 PLAN_CHAT_BACKOFF_MAX=8 PLAN_CHAT_HEALTHY=30
sleep 12.5; n=$(starts); endparent
[ "$n" -ge 3 ] && [ "$n" -le 5 ] && pass "the restarts back off ($n starts in 12.5 s)" || fail "no backoff: $n starts in 12.5 s"
[ "$(count '[plan-chat] watch ended')" -eq 1 ] && pass "a long streak is still said once (hourly at most)" || fail "'watch ended' count $(count '[plan-chat] watch ended') in one streak"
loop_ended_within 6 || fail "the loop outlived its parent (backoff case)"
# 4b. The parent gone in the middle of a long backoff (30 s): the loop ends within a second or two, not at its end.
stub "echo '$LOCKED'; exit 0"
parent; loop PLAN_CHAT_BACKOFF_MIN=30 PLAN_CHAT_BACKOFF_MAX=30
sleep 1.5; endparent
loop_ended_within 2 && pass "the parent gone during a 30 s backoff: the loop ends within 2 s" || fail "the loop slept out its backoff after the parent was gone"

# 5. The exit status is the child's own, and a healthy run after a grown delay resets it: two quick exits (3), then a
#    run of 2 s (HEALTHY 2) that exits 0: said again, with the delay back at 1 s.
stub "if [ \"\$(wc -l < \"$TMP/n\")\" -le 2 ]; then exit 3; fi; sleep 2; exit 0"
parent; loop PLAN_CHAT_BACKOFF_MIN=1 PLAN_CHAT_BACKOFF_MAX=4 PLAN_CHAT_HEALTHY=2
await 9 'exit 0 after'
endparent
# the duration is not what this pins (a loaded host read "after 2s" twice on 2026-12-16): any whole number of seconds
grep -qE '^\[plan-chat\] watch ended \(exit 3 after [0-9]+s\); restarting it in 1s' "$TMP/out" && pass "a non-zero exit is reported with its status" || fail "exit 3 not reported: $(show)"
grep -qE '^\[plan-chat\] watch ended \(exit 0 after ([2-9]|[1-9][0-9]+)s\); restarting it in 1s' "$TMP/out" && pass "a healthy run after a grown delay resets it to the minimum and is said" || fail "no reset after a healthy run: $(show)"
loop_ended_within 3 || fail "the loop outlived its parent (reset case)"

# 6. Timings out of range or not numbers take their defaults: MIN 0 (would spin) and MAX abc give 5 s and 300 s.
stub "echo '$LOCKED'; exit 0"
parent; loop PLAN_CHAT_BACKOFF_MIN=0 PLAN_CHAT_BACKOFF_MAX=abc PLAN_CHAT_HEALTHY=-1
sleep 3; n=$(starts); endparent
[ "$n" -eq 1 ] && grep -qF 'restarting it in 5s, then backing off to 300s' "$TMP/out" && pass "bad timings take their defaults (MIN 0 does not spin)" || fail "bad timings used: $n starts in 3 s: $(show)"
loop_ended_within 3 || fail "the loop outlived its parent (bad timings)"
# 6b. A leading zero is refused (bash arithmetic reads 010 as octal 8 and 08 as an error): MIN 010 and MAX 08 give the
#     defaults.
stub "echo '$LOCKED'; exit 0"
parent; loop PLAN_CHAT_BACKOFF_MIN=010 PLAN_CHAT_BACKOFF_MAX=08
sleep 2; endparent
grep -qF 'restarting it in 5s, then backing off to 300s' "$TMP/out" && ! grep -q 'value too great\|syntax error' "$TMP/out" && pass "a leading zero takes the default (010, 08)" || fail "a leading zero was used: $(show)"
loop_ended_within 3 || fail "the loop outlived its parent (leading zeros)"

# 7. The parent already gone: no child is ever started.
stub "echo started; exit 0"
( exit 0 ) & PARENT=$!; wait "$PARENT"   # a parent that has already exited (a TERM sent right after a fork can be lost)
loop PLAN_CHAT_BACKOFF_MIN=1
loop_ended_within 2 && [ "$(starts)" -eq 0 ] && pass "with the parent gone, no child is started" || fail "a child started with no parent ($(starts) starts)"

# 8. xreview r6 on #473: the stop signals a PID only while the loop shell's own job table holds it running. A pid that
#    is not its running job (here: a process of the test, as a reaped run's number handed to someone else would be)
#    gets neither TERM nor KILL; its group signal finds no such group. Then the order: the pid before the group, for
#    TERM and for KILL (a run killed before setsid cannot fork into a new group). Then a table that cannot be read
#    still stops a run that has no group yet (no setsid): only the pid signal can reach it.
sleep 30 & OTHER=$!; PIDS+=("$OTHER")
bash -c "$(declare -f $FUNCS); pcj=\$(mktemp '$TMP/pcj.XXXXXX'); cpid=$OTHER; pc_stop" 2>/dev/null
alive "$OTHER" && pass "a pid that is not the loop's running job gets no signal (a reaped run's number may be someone else's)" || fail "pc_stop signalled pid $OTHER, which was not its job"
kill -KILL "$OTHER" 2>/dev/null; wait "$OTHER" 2>/dev/null
: > "$TMP/kills"
bash -c "$(declare -f $FUNCS); kill() { echo \"\$*\" >> '$TMP/kills'; builtin kill \"\$@\"; }; pcj=\$(mktemp '$TMP/pcj.XXXXXX')
  setsid bash -c 'trap \"\" TERM; while :; do sleep 1; done' & cpid=\$!; echo \$cpid > '$TMP/ord.pid'; sleep 0.3; pc_stop" 2>/dev/null
OP=$(cat "$TMP/ord.pid" 2>/dev/null)
want=$(printf -- '-TERM %s\n-TERM -- -%s\n-KILL %s\n-KILL -- -%s' "$OP" "$OP" "$OP" "$OP")
[ -n "$OP" ] && [ "$(cat "$TMP/kills")" = "$want" ] && pass "the stop signals the pid before the group, TERM then KILL" || fail "signal order: $(tr '\n' '|' < "$TMP/kills") (want $(printf '%s' "$want" | tr '\n' '|'))"
[ -n "$OP" ] && ! alive "$OP" && pass "the TERM-ignoring run is gone after the stop" || fail "the run $OP outlived the stop"
bash -c "$(declare -f $FUNCS); pcj=''
  bash -c 'trap \"\" TERM; while :; do sleep 1; done' & cpid=\$!; echo \$cpid > '$TMP/nt.pid'; sleep 0.3; pc_stop" 2>/dev/null
NP=$(cat "$TMP/nt.pid" 2>/dev/null)
[ -n "$NP" ] && ! alive "$NP" && pass "no readable job table: a run with no group yet is still stopped (by its pid)" || { fail "unreadable table: run $NP left alive"; kill -KILL "$NP" 2>/dev/null; }

finish
