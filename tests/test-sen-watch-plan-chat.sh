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
#   • the timings are whole seconds in range, else their defaults (MIN 0 does not spin; 010 and 08 are not octal);
#   • one output path for the loop's life (xreview #499 r2): heirs that keep the output add no process however many
#     restarts there are; a line a run wrote before it ended comes out before "watch ended", so a consumer that ends on
#     its first line gets it; a signal exit is said as 128 + the signal; an unterminated last line is a line of its own.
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
# The exports are the script's own (xreview #499 r1 #3): every `export -f` line above the launch line, verbatim. The
# harness adds none, so a script that stops exporting a function the loop needs fails the cases below.
EXPORTS=$(awk -v L="$LAUNCH_LINE" '$0 == L { exit } /^export -f / { print }' "$W")
[ -n "$EXPORTS" ] && pass "the export lines above the launch are taken from the script" || fail "no export line above the launch"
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
# watch [--home] ENV...: a stand-in watch that runs the launch line exactly as sen-watch does, then execs sleep (same
# pid, so it stays the wrapper's parent). PARENT is the stand-in, WRAP the wrapper; output in $TMP/out. The stub is
# PLAN_CHAT, or with --home the default path under HOME=$TMP/home with PLAN_CHAT unset (r1 #3).
# With --first the watch's output goes to a consumer that keeps its FIRST line only and then ends, as watch-once.sh
# ends the watch on its first line (r2 #2): a line that comes later is lost.
watch() {
  local pcenv=(PLAN_CHAT="$TMP/pc") first=""
  if [ "${1:-}" = --first ]; then shift; first=1; fi
  if [ "${1:-}" = --home ]; then shift; mkdir -p "$TMP/home/.local/bin"; ln -sfn "$TMP/pc" "$TMP/home/.local/bin/plan-chat"
    pcenv=(-u PLAN_CHAT HOME="$TMP/home"); fi
  rm -f "$TMP/wrap.pid"; : > "$TMP/out"
  local script="$(declare -f $FUNCS)
$EXPORTS
$LAUNCH_LINE
echo \$! > '$TMP/wrap.pid'
exec sleep 300"
  if [ -n "$first" ]; then env "${pcenv[@]}" "$@" DWP="$DWP" bash -c "$script" > >(head -n 1 > "$TMP/out") 2>&1 &
  else env "${pcenv[@]}" "$@" DWP="$DWP" bash -c "$script" > "$TMP/out" 2>&1 &
  fi
  PARENT=$!; PIDS+=("$PARENT")
  local i; for i in $(seq 1 50); do [ -s "$TMP/wrap.pid" ] && break; sleep 0.1; done
  WRAP=$(cat "$TMP/wrap.pid" 2>/dev/null)
}
loop_pid() { ps -o pid=,comm= --ppid "$WRAP" 2>/dev/null | awk '$2 == "bash" { print $1; exit }'; }
now_ms() { echo $(( $(date +%s%N) / 1000000 )); }
gone_within() {  # secs pid...: every pid gone (or a zombie) before secs have passed: a deadline, polled every 0.1 s (r1 #2)
  local end p live; end=$(( $(now_ms) + $1 * 1000 )); shift
  while :; do
    live=""; for p in "$@"; do alive "$p" && { live=$p; break; }; done
    [ -z "$live" ] && return 0
    [ "$(now_ms)" -lt "$end" ] || return 1
    sleep 0.1
  done
}
# gone_within itself (r1 #2): a live pid is waited for the whole second, and a pid that ends in 0.5 s is seen gone.
sleep 300 & hp=$!; PIDS+=("$hp"); t0=$(now_ms)
if gone_within 1 "$hp"; then fail "gone_within said a live pid was gone"
else el=$(( $(now_ms) - t0 )); [ "$el" -ge 1000 ] && pass "gone_within waits its whole deadline for a live pid (${el} ms)" \
  || fail "gone_within gave up on a live pid after ${el} ms, before its 1 s deadline"; fi
kill -KILL "$hp" 2>/dev/null
sleep 0.5 & hp=$!
gone_within 3 "$hp" && pass "control: gone_within sees a pid that ends in 0.5 s" || fail "gone_within missed a pid that ended in 0.5 s"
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

# 4b. xreview #499 r1 #1: the run's leader exits and leaves a descendant holding the output pipe while the watch LIVES.
#     The loop must restart at once (it waits for the leader only), the next run's line must arrive, and the run is
#     measured by its leader (0 or 1 s), not by the heir. Control: the heir is still alive and holding on.
stub "if [ \"\$(wc -l < \"$TMP/n\")\" -eq 1 ]; then
( echo \$BASHPID > \"$TMP/heir-hold\"; exec sleep 300 ) &
echo '[#9] JP: first'; exit 0; fi; echo '[#10] JP: second'; exec sleep 300"
watch PLAN_CHAT_BACKOFF_MIN=1 PLAN_CHAT_HEALTHY=30
await 8 'JP: second' && pass "a run whose leader exits is restarted while its heir holds the output ($(starts) starts)" \
  || fail "no restart while a heir held the output: $(show)"
grep -qE 'watch ended \(exit 0 after [01]s\)' "$TMP/out" && pass "the run is measured by its leader, not by the heir" \
  || fail "the run's length was not the leader's: $(show)"
grep -qx '\[plan-chat\] \[#9\] JP: first' "$TMP/out" && pass "the first run's line still reached the watch" || fail "the first run's line was lost: $(show)"
h=$(cat "$TMP/heir-hold" 2>/dev/null)
[ -n "$h" ] && alive "$h" && pass "control: the heir was alive, holding the output, through the restart" || fail "control: no live heir ('$h')"
endparent
gone_within 4 "$h" "$WRAP" && pass "the watch KILLed: the heir and the wrapper are gone within 4 s" || fail "the heir ($h) or the wrapper outlived the watch"

# 4d. xreview #499 r2 #1: EVERY run leaves a heir holding the output, at a 1 s backoff. The processes that carry the
#     output must not grow with the restarts. Counted: every process in the wrapper's subtree but the heirs and the
#     loop's own sleeps (comm sleep) and the runs (comm pc), the least of three samples 0.3 s apart, once after 3 starts
#     and again after 8. Control: the heirs are all alive, so each restart did leave one holding the output.
wait_starts() {  # n secs: wait until the stub has started n times
  local i; for i in $(seq 1 $(( $2 * 10 ))); do [ "$(starts)" -ge "$1" ] && return 0; sleep 0.1; done; return 1
}
subtree() {      # the count above, for the subtree of pid $1, one sample
  ps -eo pid=,ppid=,comm= | awk -v root="$1" '{ pp[$1] = $2; c[$1] = $3 }
    END { n = 0; for (p in pp) { if (c[p] == "sleep" || c[p] == "pc") continue
            q = pp[p]; while (q != "" && q > 1) { if (q == root) { n++; break }; q = pp[q] } }
          print n }'
}
least_subtree() { local i s m=""; for i in 1 2 3; do s=$(subtree "$1"); [ -z "$m" ] || [ "$s" -lt "$m" ] && m=$s; sleep 0.3; done; echo "$m"; }
stub "( echo \$BASHPID > \"$TMP/heir-rep.\$(wc -l < \"$TMP/n\")\"; exec sleep 300 ) &
echo \"[#12] JP: run \$(wc -l < \"$TMP/n\")\"; exit 0"
watch PLAN_CHAT_BACKOFF_MIN=1 PLAN_CHAT_BACKOFF_MAX=1 PLAN_CHAT_HEALTHY=30
wait_starts 3 10; a=$(least_subtree "$WRAP")
wait_starts 8 12; b=$(least_subtree "$WRAP")
nh=0; for f in "$TMP"/heir-rep.*; do [ -s "$f" ] && alive "$(cat "$f")" && nh=$((nh + 1)); done
[ "$(starts)" -ge 8 ] && [ "$nh" -ge 7 ] && pass "control: $(starts) runs, each left a live heir holding the output ($nh)" \
  || fail "control: $(starts) starts and $nh live heirs (want 8 and 7)"
[ -n "$a" ] && [ -n "$b" ] && [ "$b" -le "$a" ] && pass "the output's processes do not grow with the restarts ($a after 3 starts, $b after 8)" \
  || fail "the output's processes grew with the restarts: $a after 3 starts, $b after 8"
grep -qx '\[plan-chat\] \[#12\] JP: run 8' "$TMP/out" && pass "the eighth run's line reached the watch" || fail "the eighth run's line is missing: $(show)"
endparent
hs=(); for f in "$TMP"/heir-rep.*; do hs+=("$(cat "$f")"); done
gone_within 4 "${hs[@]}" "$WRAP" && pass "the watch KILLed: every heir and the wrapper are gone within 4 s" || fail "a heir or the wrapper outlived the watch"

# 4e. xreview #499 r2 #2: a line the run wrote before it ended comes out before "watch ended", even when the path the
#     run's lines take is slow, and a consumer that ends on its first line therefore gets the run's line. Shims on PATH
#     make the run's filter slow: grep waits 3 s, a lineout python waits 1 s (the wrapper's python does not wait).
mkdir -p "$TMP/shim"
# bash, not sh: dash drops the exported functions (BASH_FUNC_*) from the environment it passes on.
printf '#!%s\n: > "%s/shim/grep-delayed"; sleep 3\nexec %s "$@"\n' "$(command -v bash)" "$TMP" "$(command -v grep)" > "$TMP/shim/grep"
printf '#!%s\n[ -z "${LINEOUT_P+x}" ] || { : > "%s/shim/lineout-delayed"; sleep 1; }\nexec %s "$@"\n' "$(command -v bash)" "$TMP" "$(command -v python3)" > "$TMP/shim/python3"
chmod +x "$TMP/shim/grep" "$TMP/shim/python3"
stub "if [ \"\$(wc -l < \"$TMP/n\")\" -eq 1 ]; then echo '[#13] JP: before the end'; exit 0; fi; exec sleep 300"
watch --first PATH="$TMP/shim:$PATH" PLAN_CHAT_BACKOFF_MIN=1
for i in $(seq 1 80); do [ -s "$TMP/out" ] && break; sleep 0.1; done; sleep 0.5
{ [ -e "$TMP/shim/grep-delayed" ] || [ -e "$TMP/shim/lineout-delayed" ]; } && pass "control: the run's lines took the slow path" \
  || fail "control: no shim delayed the run's lines"
[ "$(head -n 1 "$TMP/out")" = '[plan-chat] [#13] JP: before the end' ] && pass "the run's line comes before 'watch ended' and a first-line consumer gets it" \
  || fail "a first-line consumer got '$(head -n 1 "$TMP/out")', not the run's line"
endparent

# 4c. The default plan-chat path (r1 #3): PLAN_CHAT unset, the stub at HOME/.local/bin/plan-chat. It starts.
stub "echo '[#11] JP: home'; exec sleep 300"
watch --home PLAN_CHAT_BACKOFF_MIN=1
await 6 'JP: home' && pass "with PLAN_CHAT unset the loop runs HOME/.local/bin/plan-chat" || fail "the default path did not start: $(show)"
endparent

# 5. Backoff: the lock stays held. MIN 1, MAX 8: starts near 0, 1, 3 and 7 s, so 4 in 8.5 s (a constant delay gives 8).
stub "echo '$LOCKED'; exit 0"
watch PLAN_CHAT_BACKOFF_MIN=1 PLAN_CHAT_BACKOFF_MAX=8
sleep 8.5; n=$(starts)
[ "$n" -ge 3 ] && [ "$n" -le 5 ] && pass "the restarts back off ($n starts in 8.5 s)" || fail "$n starts in 8.5 s (want 3-5)"
[ "$(count '[plan-chat] watch ended')" -eq 1 ] && pass "the backing-off streak is said once" || fail "'watch ended' said $(count '[plan-chat] watch ended') times"
grep -qF 'restarting it in 1s, then backing off to 8s until it holds' "$TMP/out" && pass "the line names the delay and the ceiling" || fail "line: $(show)"
endparent

# 5b. A streak that never ends is said again after PLAN_CHAT_REPEAT seconds (default 3600; Oracle #499 r2: the repeat
#     was not pinned). Exits at once, 1 s apart, repeat 2: said at about 0, 2 and 4 s, so 2 or more in 5.5 s, never every exit.
stub "exit 3"
watch PLAN_CHAT_BACKOFF_MIN=1 PLAN_CHAT_BACKOFF_MAX=1 PLAN_CHAT_REPEAT=2
sleep 5.5; n=$(starts); k=$(count '[plan-chat] watch ended')
[ "$k" -ge 2 ] && [ "$k" -lt "$n" ] && pass "a long streak is said again after the repeat time ($k lines over $n exits)" \
  || fail "repeat: 'watch ended' said $k times over $n exits (want 2 or more, fewer than every exit)"
endparent
# ...and a repeat of 0 is out of range: the default (3600) holds, so the same streak is said once (raw 0 says every exit).
stub "exit 3"
watch PLAN_CHAT_BACKOFF_MIN=1 PLAN_CHAT_BACKOFF_MAX=1 PLAN_CHAT_REPEAT=0
sleep 3.5; n=$(starts); k=$(count '[plan-chat] watch ended')
[ "$n" -ge 3 ] && [ "$k" -eq 1 ] && pass "PLAN_CHAT_REPEAT=0 takes the default: said once over $n exits" \
  || fail "repeat 0: 'watch ended' said $k times over $n exits (want 1, 3 or more exits)"
endparent

# 6. The exit status is the child's own, and a healthy run after a grown delay resets the streak and the delay: two
#    quick exits (3), then a 2 s run with HEALTHY 2 ends (0) and is said again with the delay back at 1 s.
stub "if [ \"\$(wc -l < \"$TMP/n\")\" -le 2 ]; then exit 3; fi; sleep 2; exit 0"
watch PLAN_CHAT_BACKOFF_MIN=1 PLAN_CHAT_BACKOFF_MAX=8 PLAN_CHAT_HEALTHY=2
await 10 'watch ended (exit 0'
grep -qF 'watch ended (exit 3 after' "$TMP/out" && pass "the exit status said is the child's own (3)" || fail "exit 3 not said: $(show)"
grep -qE 'watch ended \(exit 0 after [0-9]+s\); restarting it in 1s' "$TMP/out" && pass "a healthy run resets the streak and the delay" || fail "no reset: $(show)"
endparent

# 6b. A run ended by a signal is said with 128 + the signal (r2: not pinned before): TERM gives 143.
stub "if [ \"\$(wc -l < \"$TMP/n\")\" -eq 1 ]; then kill -TERM \$\$; fi; exec sleep 300"
watch PLAN_CHAT_BACKOFF_MIN=1
await 6 'watch ended'
grep -qF 'watch ended (exit 143 after' "$TMP/out" && pass "a run ended by TERM is said as exit 143" || fail "the signal exit was not 143: $(show)"
endparent

# 6c. A run whose last line has no newline: that line comes out on its own, and the loop's own lines stay whole and
#     carry nothing of the loop's bookkeeping.
stub "if [ \"\$(wc -l < \"$TMP/n\")\" -eq 1 ]; then printf 'JP: no newline'; exit 3; fi; exec sleep 300"
watch PLAN_CHAT_BACKOFF_MIN=1
await 6 'watch ended'; sleep 0.3
grep -qx '\[plan-chat\] JP: no newline' "$TMP/out" && pass "an unterminated last line comes out as a line of its own" || fail "the unterminated line: $(show)"
grep -qE '^\[plan-chat\] watch ended \(exit 3 after' "$TMP/out" && pass "the 'watch ended' line after it is whole" || fail "'watch ended' is not a line of its own: $(show)"
[ "$(wc -l < "$TMP/out" | tr -d ' ')" -eq 2 ] && pass "nothing else reached the watch" || fail "extra lines reached the watch: $(show)"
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
