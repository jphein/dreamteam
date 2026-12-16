#!/usr/bin/env bash
# dreamteam — tests/test-sen-watch-plan-chat.sh: sen-watch.sh restarts its plan-chat child (friction row 361).
#
# 2026-12-04 18:01: the watch was re-armed at once; the new plan-chat child found watch.lock still held by the dying old
# watcher, printed "another watch is already running" and exited, and JP's plan-chat lines went unwatched for 7 minutes.
# What sen-watch must hold:
#   • the child is restarted whenever it ends while the watch (its parent) lives, and the restart takes over the lock
#     once the old holder is gone;
#   • the restarts back off: the delay doubles from PLAN_CHAT_BACKOFF_MIN up to PLAN_CHAT_BACKOFF_MAX;
#   • a streak of exits is said once ("[plan-chat] watch ended ..."), and within it the lock-held line is not repeated;
#   • a run that lasted PLAN_CHAT_HEALTHY or more starts a new streak (said again, delay back to the minimum);
#   • the loop ends when the parent is gone, and never starts a child then.
# ISOLATION: lineout and plan_chat_loop are cut out of the script and run unmodified against a stub plan-chat
# (PLAN_CHAT) and a stand-in parent (PC_PARENT, a sleep). No plan, no network.
#
# Run standalone:  bash tests/test-sen-watch-plan-chat.sh
set -uo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
W="$ROOT/scripts/sen-watch.sh"
TMP="$(mktemp -d)"
PIDS=()
cleanup() { local p; for p in "${PIDS[@]}"; do kill -KILL "$p" 2>/dev/null; done; [ -f "$TMP/stub.pid" ] && kill "$(cat "$TMP/stub.pid")" 2>/dev/null; rm -rf "$TMP"; }
trap cleanup EXIT
PASS=0; FAIL=0
pass() { echo "PASS: $1"; PASS=$((PASS + 1)); }
fail() { echo "FAIL: $1"; FAIL=$((FAIL + 1)); }
finish() { echo "---"; echo "$PASS passed, $FAIL failed"; [ "$FAIL" -eq 0 ]; exit; }

bash -n "$W" && pass "sen-watch.sh parses" || fail "sen-watch.sh has a syntax error"
grep -q '^( plan_chat_loop ) &$' "$W" && pass "the watch runs plan-chat through the restart loop" || fail "plan_chat_loop is not started by the watch"
! grep -q '^( ~/.local/bin/plan-chat watch' "$W" && pass "the one-shot plan-chat child is gone" || fail "the one-shot plan-chat child is still there"
source <(sed -n '/^lineout() {/,/^}/p; /^plan_chat_loop() {/,/^}/p' "$W")
declare -F plan_chat_loop >/dev/null && declare -F lineout >/dev/null && pass "plan_chat_loop and lineout are defined in sen-watch.sh" || { fail "plan_chat_loop or lineout is missing"; finish; }

LOCKED='plan-chat watch: another watch is already running; this one exits'
# stub BODY: a plan-chat whose `watch` runs BODY; every start is counted in $TMP/n.
stub() { printf '#!/usr/bin/env bash\necho x >> "%s/n"\n%s\n' "$TMP" "$1" > "$TMP/pc"; chmod +x "$TMP/pc"; : > "$TMP/n"; rm -f "$TMP/stub.pid"; }
starts() { wc -l < "$TMP/n" | tr -d ' '; }
parent() { sleep 120 & PARENT=$!; PIDS+=("$PARENT"); }
loop() {  # env assignments for the loop; output in $TMP/out
  ( env "$@" PC_PARENT="$PARENT" PLAN_CHAT="$TMP/pc" bash -c "$(declare -f lineout plan_chat_loop); plan_chat_loop" ) > "$TMP/out" 2>&1 &
  LOOP=$!; PIDS+=("$LOOP")
}
ended_within() {  # secs: the loop process is gone within that many seconds
  local i; for i in $(seq 1 $(( $1 * 10 ))); do kill -0 "$LOOP" 2>/dev/null || return 0; sleep 0.1; done; return 1
}
count() { grep -cF -- "$1" "$TMP/out"; }

# 1. Takeover: the first two starts find the lock held (the dying old watcher); the third gets it and hears JP.
stub "c=\$(wc -l < \"$TMP/n\")
if [ \"\$c\" -le 2 ]; then echo '$LOCKED'; exit 0; fi
echo 'plan-chat watch: listening for JP (after #4)'; echo '[#5] JP: hi'; echo \$\$ > \"$TMP/stub.pid\"; exec sleep 60"
parent; loop PLAN_CHAT_BACKOFF_MIN=1 PLAN_CHAT_BACKOFF_MAX=4 PLAN_CHAT_HEALTHY=30
for i in $(seq 1 80); do grep -q 'JP: hi' "$TMP/out" && break; sleep 0.1; done
grep -qx '\[plan-chat\] \[#5\] JP: hi' "$TMP/out" && pass "the restart takes over the lock and JP's line reaches the watch ($(starts) starts)" || fail "JP's line never arrived: $(tr '\n' '|' < "$TMP/out")"
[ "$(count "$LOCKED")" -eq 1 ] && pass "the lock-held line is said once in a streak" || fail "lock-held line count $(count "$LOCKED")"
[ "$(count '[plan-chat] watch ended')" -eq 1 ] && pass "the streak of exits is said once" || fail "'watch ended' count $(count '[plan-chat] watch ended')"
[ "$(count 'listening for JP')" -eq 0 ] && pass "the listening line is still dropped" || fail "the listening line reached the watch"
{ kill -KILL "$PARENT"; wait "$PARENT"; } 2>/dev/null; kill "$(cat "$TMP/stub.pid")" 2>/dev/null
ended_within 3 && pass "the loop ends once the parent is gone" || fail "the loop outlived its parent"

# 2. Backoff: the lock stays held; starts at 0, 1, 3, 7 s with MIN 1 and MAX 4 (a constant 1 s would be about 8).
stub "echo '$LOCKED'; exit 0"
parent; loop PLAN_CHAT_BACKOFF_MIN=1 PLAN_CHAT_BACKOFF_MAX=4 PLAN_CHAT_HEALTHY=30
sleep 8.5; n=$(starts); { kill -KILL "$PARENT"; wait "$PARENT"; } 2>/dev/null
[ "$n" -ge 3 ] && [ "$n" -le 5 ] && pass "the restarts back off ($n starts in 8.5 s)" || fail "no backoff: $n starts in 8.5 s"
[ "$(count '[plan-chat] watch ended')" -eq 1 ] && pass "a long streak is still said once (hourly at most)" || fail "'watch ended' count $(count '[plan-chat] watch ended') in one streak"
ended_within 6 && pass "the loop ends after its current delay once the parent is gone" || fail "the loop outlived its parent (backoff)"

# 3. A run that lasted PLAN_CHAT_HEALTHY or more starts a new streak: each such exit is said.
stub "sleep 2; exit 0"
parent; loop PLAN_CHAT_BACKOFF_MIN=1 PLAN_CHAT_BACKOFF_MAX=4 PLAN_CHAT_HEALTHY=1
sleep 5.5; { kill -KILL "$PARENT"; wait "$PARENT"; } 2>/dev/null
[ "$(count '[plan-chat] watch ended (exit 0 after 2s); restarting it in 1s')" -ge 2 ] && pass "each healthy run's exit is said, delay back to the minimum" || fail "healthy runs not reset: $(tr '\n' '|' < "$TMP/out")"
ended_within 4 || fail "the loop outlived its parent (healthy)"

# 4. The parent already gone: no child is ever started.
stub "echo started; exit 0"
( exit 0 ) & PARENT=$!; wait "$PARENT"   # a parent that has already exited (a TERM sent right after a fork can be lost)
loop PLAN_CHAT_BACKOFF_MIN=1
ended_within 2 && [ "$(starts)" -eq 0 ] && pass "with the parent gone, no child is started" || fail "a child started with no parent ($(starts) starts)"

finish
