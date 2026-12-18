#!/usr/bin/env bash
# dreamteam — tests/test-sen-watch-plan-chat.sh: sen-watch.sh restarts its plan-chat child (friction row 361).
#
# 2026-12-04 18:01: the watch was re-armed at once; the new plan-chat child found watch.lock still held by the dying old
# watcher, printed "another watch is already running" and exited, and JP's plan-chat lines went unwatched for 7 minutes.
# What sen-watch must hold:
#   • the child is restarted whenever it ends while the watch lives, and the restart takes over the lock once the old
#     holder is gone;
#   • the restarts back off: the delay doubles from PLAN_CHAT_BACKOFF_MIN up to PLAN_CHAT_BACKOFF_MAX; a run that lasted
#     PLAN_CHAT_HEALTHY or more starts a new streak with the delay back at the minimum;
#   • a streak of exits is said once ("[plan-chat] watch ended (exit N ...)"), and within it the lock-held line is not
#     repeated; the exit status said is the child's own;
#   • nothing outlives the watch. Lifetime is die-with-parent.py's (main #484), never the loop's own (Sen 12-18 13:5x:
#     #473's holder is dropped): the WHOLE loop runs under the wrapper, the loop signals nothing, and when the watch
#     dies, or the wrapper or the loop gets TERM, the run and every descendant are gone by the time the wrapper exits.
#     Two cases from xreview #473 r8 are kept as checks on the wrapper: a second TERM during the stop, and a descendant
#     that ignores TERM and left the run's group;
#   • the timings are whole seconds in range, else their defaults (MIN 0 does not spin; 010 and 08 are not octal).
# ISOLATION: lineout, pc_int and plan_chat_loop are cut out of the script, and the launch line is taken from it
# verbatim; they run under the real scripts/lib/die-with-parent.py with a stand-in watch (a bash that starts the line
# and then execs sleep) and a stub plan-chat (PLAN_CHAT; every start counted, its pid written). No plan, no network.
# Every process a case starts is in the stand-in watch's tree; cleanup KILLs the stand-ins, and the wrapper sweeps.
#
# Run standalone:  bash tests/test-sen-watch-plan-chat.sh
set -uo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
W="$ROOT/scripts/sen-watch.sh"
DWP="$ROOT/scripts/lib/die-with-parent.py"
TMP="$(mktemp -d)"
PIDS=()
cleanup() { local p; exec 2>/dev/null
  for p in "${PIDS[@]}"; do kill -KILL "$p" 2>/dev/null; done
  sleep 1.5   # the wrappers sweep on their parent's death (grace 1 s)
  for p in $(cat "$TMP"/stub.pid.* "$TMP"/heir* 2>/dev/null); do kill -KILL "$p" 2>/dev/null; done; rm -rf "$TMP"; }
trap cleanup EXIT
PASS=0; FAIL=0
pass() { echo "PASS: $1"; PASS=$((PASS + 1)); }
fail() { echo "FAIL: $1"; FAIL=$((FAIL + 1)); }
finish() { echo "---"; echo "$PASS passed, $FAIL failed"; [ "$FAIL" -eq 0 ]; exit; }

LAUNCH_LINE='DIE_WITH_PARENT_PPID=$$ python3 -I "$DWP" -- bash -c plan_chat_loop &'
bash -n "$W" && pass "sen-watch.sh parses" || fail "sen-watch.sh has a syntax error"
grep -qxF -- "$LAUNCH_LINE" "$W" && pass "the watch runs the restart loop whole under die-with-parent" \
  || { fail "the restart loop is not launched under die-with-parent"; finish; }
! grep -qF 'bash -c "\"\$0\" watch 2>&1' "$W" && pass "the one-shot plan-chat child is gone" || fail "the one-shot plan-chat child is still there"
FUNCS="lineout pc_int plan_chat_loop"
source <(sed -n '/^lineout() {/,/^}/p; /^pc_int() {/,/^}/p; /^plan_chat_loop() {/,/^}/p' "$W")
for f in $FUNCS; do declare -F "$f" >/dev/null || { fail "$f is missing from sen-watch.sh"; finish; }; done
pass "lineout and the plan-chat functions are defined in sen-watch.sh"
! declare -f plan_chat_loop | grep -qE '(^|[^a-z_])(kill|trap|setsid)([^a-z_]|$)' \
  && pass "the loop signals nothing and takes no signal of its own (lifetime is the wrapper's)" || fail "the loop has a kill, trap or setsid"

# pc_int: whole seconds in range, else the default; never octal.
v=""; for x in 7 0 010 08 abc -1 3601 1234567 ""; do v="$v $(pc_int "$x" 1 3600 5)"; done
[ "$v" = " 7 5 5 5 5 5 5 5 5" ] && pass "pc_int keeps 7 and gives the default for 0 010 08 abc -1 3601 1234567 and empty" \
  || fail "pc_int gave:$v"

LOCKED='plan-chat watch: another watch is already running; this one exits'
# stub BODY: a plan-chat whose `watch` runs BODY; every start appends to $TMP/n and writes its pid to $TMP/stub.pid.<n>.
stub() { printf '#!/usr/bin/env bash\necho x >> "%s/n"; echo $$ > "%s/stub.pid.$(wc -l < "%s/n")"\n%s\n' "$TMP" "$TMP" "$TMP" "$1" > "$TMP/pc"
  chmod +x "$TMP/pc"; : > "$TMP/n"; rm -f "$TMP"/stub.pid.* "$TMP"/heir*; }
starts() { wc -l < "$TMP/n" | tr -d ' '; }
lastpid() { cat "$TMP/stub.pid.$(starts)" 2>/dev/null; }
alive() { local s; s=$(ps -o stat= -p "$1" 2>/dev/null) || return 1; case "$s" in ""|Z*) return 1;; esac; }
# watch ENV...: a stand-in watch that runs the launch line exactly as sen-watch does, then execs sleep (same pid, so it
# stays the wrapper's parent). PARENT is the stand-in, WRAP the wrapper; output in $TMP/out.
watch() {
  rm -f "$TMP/wrap.pid"
  env "$@" PLAN_CHAT="$TMP/pc" DWP="$DWP" bash -c "$(declare -f $FUNCS)
export -f $FUNCS
$LAUNCH_LINE
echo \$! > '$TMP/wrap.pid'
exec sleep 300" > "$TMP/out" 2>&1 &
  PARENT=$!; PIDS+=("$PARENT")
  local i; for i in $(seq 1 50); do [ -s "$TMP/wrap.pid" ] && break; sleep 0.1; done
  WRAP=$(cat "$TMP/wrap.pid" 2>/dev/null)
}
loop_pid() { ps -o pid=,comm= --ppid "$WRAP" 2>/dev/null | awk '$2 == "bash" { print $1; exit }'; }
gone_within() {  # secs pid...: every pid gone (or a zombie) within secs
  local s=$1 i p; shift
  for i in $(seq 1 $(( s * 10 ))); do for p in "$@"; do alive "$p" && continue 2; done; return 0; done; return 1
}
await() {  # secs, fixed string: wait for it in the output
  local i; for i in $(seq 1 $(( $1 * 10 ))); do grep -qF -- "$2" "$TMP/out" && return 0; sleep 0.1; done; return 1
}
count() { grep -cF -- "$1" "$TMP/out"; }
show() { tr '\n' '|' < "$TMP/out" | cut -c1-300; }
endparent() { { kill -KILL "$PARENT"; wait "$PARENT"; } 2>/dev/null; }

# 1. Takeover: the first two starts find the lock held; the third gets it and hears JP. Then the watch is KILLed with
#    that child running: the child, the loop and the wrapper are all gone.
stub "if [ \"\$(wc -l < \"$TMP/n\")\" -le 2 ]; then echo '$LOCKED'; exit 0; fi
echo 'plan-chat watch: listening for JP (after #4)'; echo '[#5] JP: hi'; exec sleep 300"
watch PLAN_CHAT_BACKOFF_MIN=1 PLAN_CHAT_BACKOFF_MAX=4 PLAN_CHAT_HEALTHY=30
await 8 'JP: hi'
grep -qx '\[plan-chat\] \[#5\] JP: hi' "$TMP/out" && pass "the restart takes over the lock and JP's line reaches the watch ($(starts) starts)" || fail "JP's line never arrived: $(show)"
[ "$(count "$LOCKED")" -eq 1 ] && pass "the lock-held line is said once in a streak" || fail "lock-held line count $(count "$LOCKED")"
[ "$(count '[plan-chat] watch ended')" -eq 1 ] && pass "the streak of exits is said once" || fail "'watch ended' count $(count '[plan-chat] watch ended')"
[ "$(count 'listening for JP')" -eq 0 ] && pass "the listening line is still dropped" || fail "the listening line reached the watch"
child=$(lastpid); lp=$(loop_pid)
[ -n "$lp" ] && alive "$child" && pass "the loop runs as the wrapper's child, with its run live" || fail "no loop under the wrapper (loop '$lp', child '$child')"
endparent
gone_within 4 "$child" "$lp" "$WRAP" && pass "the watch KILLed: its run, the loop and the wrapper are gone within 4 s" \
  || fail "something outlived the KILLed watch (child $child alive=$(alive "$child" && echo y), loop $lp, wrapper $WRAP)"

# 2. xreview #473 r8 finding 3, as a check on the wrapper: TERM to the wrapper, then a second TERM 0.2 s into the stop,
#    with a run that ignores TERM. The wrapper must not exit before the run is gone.
stub "trap '' TERM; echo '[#7] JP: stubborn'; while :; do sleep 0.2; done"
watch PLAN_CHAT_BACKOFF_MIN=1
await 6 'JP: stubborn'
child=$(lastpid)
kill -TERM "$WRAP"; sleep 0.2; kill -TERM "$WRAP" 2>/dev/null
for i in $(seq 1 100); do alive "$WRAP" || break; sleep 0.02; done
if alive "$WRAP"; then fail "the wrapper still runs 2 s after two TERMs"
elif alive "$child"; then fail "the wrapper exited while its TERM-ignoring run still lived (pid $child)"
else pass "two TERMs: the wrapper exits only after its TERM-ignoring run is gone"; fi
endparent

# 3. TERM to the loop itself (the wrapper's CMD): the loop ends, and the wrapper ends its run.
stub "echo '[#6] JP: there'; exec sleep 300"
watch PLAN_CHAT_BACKOFF_MIN=1
await 6 'JP: there'
child=$(lastpid); lp=$(loop_pid)
kill -TERM "$lp"
gone_within 4 "$child" "$lp" "$WRAP" && pass "a TERM to the loop: the loop, its run and the wrapper end" || fail "a TERM to the loop left its run (pid $child) or the wrapper"
endparent

# 4. xreview #473 r8 finding 4, as a check on the wrapper: the run's leader exits at once (start 1 only), leaving a
#    descendant that ignores TERM and made its own session (out of the run's group, its output on /dev/null), and one
#    that ignores TERM and keeps the output pipe. When the watch is KILLed, the wrapper exits only after both are gone.
stub "if [ \"\$(wc -l < \"$TMP/n\")\" -eq 1 ]; then
python3 -I -c 'import os, signal, sys, time
os.setsid(); signal.signal(signal.SIGTERM, signal.SIG_IGN)
open(sys.argv[1], \"w\").write(str(os.getpid())); time.sleep(300)' \"$TMP/heir-own\" </dev/null >/dev/null 2>&1 &
( trap '' TERM; echo \$BASHPID > \"$TMP/heir-pipe\"; exec sleep 300 ) &
echo '[#8] JP: heirs'; exit 0; fi; exec sleep 300"
watch PLAN_CHAT_BACKOFF_MIN=1
await 6 'JP: heirs'
for i in $(seq 1 30); do [ -s "$TMP/heir-own" ] && [ -s "$TMP/heir-pipe" ] && break; sleep 0.1; done
h1=$(cat "$TMP/heir-own" 2>/dev/null); h2=$(cat "$TMP/heir-pipe" 2>/dev/null)
[ -n "$h1" ] && [ -n "$h2" ] && alive "$h1" && alive "$h2" && pass "control: both heirs live after their leader exited" || fail "the heirs never started ('$h1' '$h2')"
[ "$(ps -o sid= -p "$h1" | tr -d ' ')" = "$h1" ] && pass "control: one heir is in a session of its own" || fail "heir $h1 is not a session leader"
endparent
for i in $(seq 1 250); do alive "$WRAP" || break; sleep 0.02; done
if alive "$WRAP"; then fail "the wrapper still runs 5 s after the watch was KILLed"
elif alive "$h1" || alive "$h2"; then fail "the wrapper exited with a heir alive (own session $h1: $(alive "$h1" && echo y), pipe $h2: $(alive "$h2" && echo y))"
else pass "the watch KILLed: the wrapper exits only after both TERM-ignoring heirs are gone"; fi

# 5. Backoff: the lock stays held. MIN 1, MAX 8: starts near 0, 1, 3 and 7 s, so 4 in 8.5 s (a constant delay gives 8).
stub "echo '$LOCKED'; exit 0"
watch PLAN_CHAT_BACKOFF_MIN=1 PLAN_CHAT_BACKOFF_MAX=8
sleep 8.5; n=$(starts)
[ "$n" -ge 3 ] && [ "$n" -le 5 ] && pass "the restarts back off ($n starts in 8.5 s)" || fail "$n starts in 8.5 s (want 3-5)"
[ "$(count '[plan-chat] watch ended')" -eq 1 ] && pass "the backing-off streak is said once" || fail "'watch ended' said $(count '[plan-chat] watch ended') times"
grep -qF 'restarting it in 1s, then backing off to 8s until it holds' "$TMP/out" && pass "the line names the delay and the ceiling" || fail "line: $(show)"
endparent

# 6. The exit status is the child's own, and a healthy run after a grown delay resets the streak and the delay: two
#    quick exits (3), then a 2 s run with HEALTHY 2 ends (0) and is said again with the delay back at 1 s.
stub "if [ \"\$(wc -l < \"$TMP/n\")\" -le 2 ]; then exit 3; fi; sleep 2; exit 0"
watch PLAN_CHAT_BACKOFF_MIN=1 PLAN_CHAT_BACKOFF_MAX=8 PLAN_CHAT_HEALTHY=2
await 10 'watch ended (exit 0'
grep -qF 'watch ended (exit 3 after' "$TMP/out" && pass "the exit status said is the child's own (3)" || fail "exit 3 not said: $(show)"
grep -qE 'watch ended \(exit 0 after [0-9]+s\); restarting it in 1s' "$TMP/out" && pass "a healthy run resets the streak and the delay" || fail "no reset: $(show)"
endparent

# 7. Timings out of range or not numbers take their defaults: MIN 0 (would spin) and MAX abc give 5 s and 300 s; 010
#    and 08 (octal in bash arithmetic) give the defaults too.
stub "echo '$LOCKED'; exit 0"
watch PLAN_CHAT_BACKOFF_MIN=0 PLAN_CHAT_BACKOFF_MAX=abc PLAN_CHAT_HEALTHY=-1
sleep 3
[ "$(starts)" -eq 1 ] && pass "MIN 0 does not spin (1 start in 3 s)" || fail "$(starts) starts in 3 s with MIN 0"
grep -qF 'restarting it in 5s, then backing off to 300s' "$TMP/out" && pass "bad MIN and MAX take 5 s and 300 s" || fail "line: $(show)"
endparent
stub "echo '$LOCKED'; exit 0"
watch PLAN_CHAT_BACKOFF_MIN=010 PLAN_CHAT_BACKOFF_MAX=08
await 4 'watch ended'
grep -qF 'restarting it in 5s, then backing off to 300s' "$TMP/out" && pass "010 and 08 take the defaults (never octal)" || fail "line: $(show)"
endparent

finish
