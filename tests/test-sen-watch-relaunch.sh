#!/usr/bin/env bash
# dreamteam — tests/test-sen-watch-relaunch.sh: a plan-chat watch that ends is run again within a minute.
#
# Friction row 361 (Flow 2f2ca743): the plan-chat child of sen-watch.sh found its lock held, ended, and nothing ran it
# again until the next event restarted the whole script. Pinned here (plan_chat_loop):
#   • a child that ends, by any exit or a SIGKILL, is run again; the wait doubles and stops at its cap, 60 s by default;
#   • a held lock is asked for again until it is free, and the take is a line of its own;
#   • each kind of line is said once per PC_TELL_EVERY s across restarts of the script (a stamp file, not a variable);
#   • with nobody reading its output the loop ends: a child run again would claim that someone is listening;
#   • the child's own output passes unchanged, the "listening" and "another watch" lines never do;
#   • sen-watch.sh runs the loop, and not plan-chat once, under die-with-parent.py; killing that wrapper's parent ends it.
# CONTROL: the one-shot command line from before this change, on the same stub, runs once and leaves nobody watching.
# ISOLATION: plan_chat_loop and lineout are cut out of the script and run on a stub that takes a real flock on a temp
# file. No plan, no network. TW_ROOT names another tree to test (red first).
#
# Run standalone:  bash tests/test-sen-watch-relaunch.sh
set -uo pipefail
ROOT="${TW_ROOT:-$(cd "$(dirname "$0")/.." && pwd)}"
W="$ROOT/scripts/sen-watch.sh"
TMP="$(mktemp -d)" || exit 1
PASS=0; FAIL=0; GROUPS_UP=()
cleanup() { local g; for g in "${GROUPS_UP[@]}"; do kill -KILL -- "-$g" 2>/dev/null; done; rm -rf -- "${TMP:?}"; }
trap cleanup EXIT
ok() { if eval "$2"; then echo "PASS: $1"; PASS=$((PASS + 1)); else echo "FAIL: $1"; FAIL=$((FAIL + 1)); [ -z "${3:-}" ] || sed 's/^/      /' "$3"; fi; }
finish() { echo "---"; echo "$PASS passed, $FAIL failed"; [ "$FAIL" -eq 0 ]; exit; }
wait_for() { local i; for i in $(seq 1 $(($3 * 10))); do [ "$(grep -cF -- "$2" "$1" 2>/dev/null)" -ge "${4:-1}" ] && return 0; sleep 0.1; done; return 1; }

ok "sen-watch.sh parses" 'bash -n "$W"'
ok "it runs plan_chat_loop under die-with-parent.py" 'grep -qF "python3 -I \"\$DWP\" -- bash -c '"'"'plan_chat_loop \"\$0\" \"\$1\"'"'"' \"\${PLAN_CHAT:-\$HOME/.local/bin/plan-chat}\" \"\$STATE\" &" "$W"'
ok "the wait before a new run is at most 60 s by default" 'grep -qF "delay=\${PC_RESTART_MAX:-60}" "$W"'
source <(sed -n '/^lineout() {/,/^}/p; /^plan_chat_loop() {/,/^}/p' "$W")
declare -F plan_chat_loop >/dev/null && declare -F lineout >/dev/null || { ok "plan_chat_loop and lineout are in sen-watch.sh" false; finish; }
export -f lineout plan_chat_loop

LOCK="$TMP/watch.lock"
cat > "$TMP/watcher" <<EOF
#!/usr/bin/env bash
[ "\$1" = watch ] || exit 2
echo \$\$ >> "$TMP/runs"
exec 9> "$LOCK"
flock -n 9 || { echo "plan-chat watch: another watch is already running; this one exits"; exit 0; }
echo "plan-chat watch: listening for messages (after #1)"
echo "message 7"
exec sleep 600
EOF
cat > "$TMP/dies" <<EOF
#!/usr/bin/env bash
echo \$\$ >> "$TMP/runs"
echo "went \$(wc -l < "$TMP/runs")"
exit 7
EOF
chmod +x "$TMP/watcher" "$TMP/dies"
runs() { [ -f "$TMP/runs" ] && wc -l < "$TMP/runs" | tr -d ' ' || echo 0; }
start() {   # start <stub> <out> [state dir]: the loop in its own process group; LOOP is its pid
  rm -f "$TMP/runs"; local st="${3:-$TMP/st-$(basename "$2")}"; mkdir -p "$st"
  setsid bash -c 'plan_chat_loop "$0" "$1"' "$TMP/$1" "$st" > "$2" 2>&1 & LOOP=$!; GROUPS_UP+=("$LOOP"); }
stop() { kill -KILL -- "-$LOOP" 2>/dev/null; wait "$LOOP" 2>/dev/null; }

# 1. a watch killed outright is back, and the reader is told once
PC_RESTART_MIN=1 start watcher "$TMP/o1"
ok "1 a message arrives while its watch still runs (mawk held it until the end)" 'wait_for "$TMP/o1" "[plan-chat] message 7" 8 && kill -0 "$(tail -1 "$TMP/runs")"' "$TMP/o1"
kill -KILL "$(tail -1 "$TMP/runs")"
ok "1a a watch that was SIGKILLed is run again and watches" 'wait_for "$TMP/o1" "[plan-chat] message 7" 8 2' "$TMP/o1"
ok "1b its end is one line with the exit code" '[ "$(grep -cF "[plan-chat] watch ended (rc 137); running it again in 1 s" "$TMP/o1")" = 1 ]' "$TMP/o1"
ok "1c the listening line stays dropped" '! grep -q listening "$TMP/o1"' "$TMP/o1"
stop

# 2. one that dies at every start: the wait doubles to its cap; one line, also after the script itself was restarted
PC_RESTART_MIN=1 PC_RESTART_MAX=2 PC_TELL_EVERY=0 start dies "$TMP/o2"
wait_for "$TMP/o2" "went 4" 12
ok "2a the wait doubles and stops at its cap (1 2 2)" '[ "$(grep -o "again in [0-9]* s" "$TMP/o2" | head -3 | tr -dc "0-9\n" | tr "\n" " ")" = "1 2 2 " ]' "$TMP/o2"
stop
PC_RESTART_MIN=1 PC_RESTART_MAX=1 start dies "$TMP/o3" "$TMP/st"; wait_for "$TMP/o3" "went 3" 8; stop
ok "2b three ends are said once" '[ "$(grep -c "watch ended" "$TMP/o3")" = 1 ]' "$TMP/o3"
PC_RESTART_MIN=1 PC_RESTART_MAX=1 start dies "$TMP/o4" "$TMP/st"; wait_for "$TMP/o4" "went 2" 8; stop
ok "2c and not again by the next run of the script" 'grep -q "went 2" "$TMP/o4" && ! grep -q "watch ended" "$TMP/o4"' "$TMP/o4"

# 3. a held lock is asked for until it is free
flock "$LOCK" sleep 3 & sleep 0.3
PC_LOCK_RETRY=0.3 start watcher "$TMP/o5"
ok "3a a lock held by another watch is taken once it is free" 'wait_for "$TMP/o5" "[plan-chat] message 7" 10' "$TMP/o5"
ok "3b several tries, one held line, then the take" '[ "$(runs)" -ge 3 ] && [ "$(grep -c "still held by another watch" "$TMP/o5")" = 1 ] && grep -qF "[plan-chat] watch.lock taken; listening again" "$TMP/o5"' "$TMP/o5"
ok "3c the child's own lock line is never passed on" '! grep -q "already running" "$TMP/o5"' "$TMP/o5"
stop; wait
flock "$LOCK" sleep 2 & sleep 0.3
PC_LOCK_RETRY=0.3 start watcher "$TMP/o8" "$TMP/st-o5"
ok "3d a second wait within the hour is silent, its end too: only the message" 'wait_for "$TMP/o8" "message 7" 10 && [ "$(cat "$TMP/o8")" = "[plan-chat] message 7" ] && [ "$(runs)" -ge 2 ]' "$TMP/o8"
stop; wait

# 4. CONTROL: the old one-shot command line on the same held lock
flock "$LOCK" sleep 2 & sleep 0.3; rm -f "$TMP/runs"
bash -c "\"\$0\" watch 2>&1 | grep --line-buffered -v '^plan-chat watch: listening' | lineout '[plan-chat] '" "$TMP/watcher" > "$TMP/o6" 2>&1
ok "4 CONTROL: the old command line gives up after one run" '[ "$(runs)" = 1 ] && grep -q "this one exits" "$TMP/o6"' "$TMP/o6"
wait

# 5. the loop ends with the watch that started it
mkdir -p "$TMP/st7"; rm -f "$TMP/runs"
setsid bash -c 'DIE_WITH_PARENT_PPID=$$ python3 -I "$0" -- bash -c '"'"'plan_chat_loop "$0" "$1"'"'"' "$1" "$2" & echo up; wait' "$ROOT/scripts/lib/die-with-parent.py" "$TMP/watcher" "$TMP/st7" > "$TMP/o7" 2>&1 & PARENT=$!; GROUPS_UP+=("$PARENT")
wait_for "$TMP/o7" "message 7" 8; child=$(tail -1 "$TMP/runs"); kill -KILL "$PARENT"
for _ in $(seq 1 50); do kill -0 "$child" 2>/dev/null || break; sleep 0.1; done
ok "5 its parent SIGKILLed, the child is gone and is not run again" '! kill -0 "$child" 2>/dev/null && sleep 1 && [ "$(runs)" = 1 ]' "$TMP/o7"

# 6. the reader is gone: the loop ends with exit 1, whichever line finds out, and does not run the child again
gone() { mkdir -p "$TMP/$2"; rm -f "$TMP/runs"; ( PC_RESTART_MIN=1 PC_RESTART_MAX=1 timeout 12 bash -c 'plan_chat_loop "$0" "$1"' "$TMP/dies" "$TMP/$2" | head -n "$1" > /dev/null; echo "${PIPESTATUS[0]}" > "$TMP/rc" ); }
gone 1 st9
ok "6a its own line finds no reader: exit 1 after one run (rc $(cat "$TMP/rc"), $(runs) runs)" '[ "$(cat "$TMP/rc")" = 1 ] && [ "$(runs)" = 1 ]'
gone 2 st10
ok "6b the child's line finds no reader: exit 1 after that run (rc $(cat "$TMP/rc"), $(runs) runs)" '[ "$(cat "$TMP/rc")" = 1 ] && [ "$(runs)" = 2 ]'
finish
