#!/usr/bin/env bash
# dreamteam tests — watch-once.sh: a subagent pane's context reading is information, not an event (Sen 2026-12-25 20:40).
# The sweep (sen-sweep.sh) says "pane <lane>/agents %N: ctx N% (not the lane's own pane %M: no /compact here)" for a
# lane's /agents pane; it came to the lead as THE event, the same pane and value eight times in 40 minutes, each a no-op
# plus a relaunch. Now such a line is logged once per pane+value to $SEN_WATCH_STATE/watch-once-agents.log and never
# ends the watch; the lane's own pane line still does.
# Hermetic, the harness of test-watch-once-dedupe.sh: scripts/watch-once.sh runs WHOLE from a copy of the tree under
# test with sen-watch.sh replaced by a stub printing $STUB_LINES; a private SEN_WATCH_STATE per case.
# WO_ROOT: the tree under test (default this repo). The red run points it at the old tree.
set -uo pipefail
HERE="$(cd "$(dirname "$0")/.." && pwd)"
ROOT="${WO_ROOT:-$HERE}"
T="$(mktemp -d)"
trap 'chmod -R u+w "$T" 2>/dev/null; rm -rf "$T"' EXIT
PASS=0; FAIL=0
ok()  { PASS=$((PASS+1)); echo "PASS: $1"; }
bad() { FAIL=$((FAIL+1)); echo "FAIL: $1"; [ -n "${2:-}" ] && echo "      got: $2"; }

R="$T/root"; mkdir -p "$R/scripts/lib"
cp "$ROOT/scripts/watch-once.sh" "$R/scripts/watch-once.sh"
cp "$ROOT/scripts/lib/die-with-parent.py" "$R/scripts/lib/die-with-parent.py"
cat > "$R/scripts/sen-watch.sh" <<'EOF'
#!/usr/bin/env bash
cat "$STUB_LINES"
sleep 1
EOF

run() {   # run <state dir> <lines...>: one watch-once run; stdout $T/out, stderr $T/err, rc $T/rc
  local st=$1; shift
  printf '%s\n' "$@" > "$T/lines"
  # WATCH_ONCE_DEDUPE_SECS=0: the general dedupe is off, so the same mail line can be the event of each run and the
  # agents log must dedupe by itself
  STUB_LINES="$T/lines" SEN_WATCH_STATE="$st" SEN_WATCH_MUTED_FILE=/dev/null WATCH_ONCE_DEDUPE_SECS=0 timeout 20 bash "$R/scripts/watch-once.sh" sen > "$T/out" 2> "$T/err"
  echo $? > "$T/rc"
}
out() { cat "$T/out"; }
rc()  { cat "$T/rc"; }
logn() { grep -c . "$1/watch-once-agents.log" 2>/dev/null || echo 0; }

A1="[sweep] pane ha/agents %44: ctx 62% (not the lane's own pane %0: no /compact here)"
A1b="[sweep] pane ha/agents %44: ctx 63% (not the lane's own pane %0: no /compact here)"
A2="[sweep] pane plan-62/agents %37: ctx 71% (not the lane's own pane %3: no /compact here)"
OWN="[sweep] pane ha: ctx 85% → /compact sent (item 2)"
MARK='[agent-mail] a mail line'

# 1. an agents-pane reading is not the event: the next line is; it is logged once with its pane and value
S="$T/s1"; mkdir -p "$S"
run "$S" "$A1" "$MARK"
[ "$(out)" = "$MARK" ] && [ "$(rc)" = 0 ] && ok "1: an agents-pane reading does not end the watch; the next line is the event" || bad "1: agents line ended the watch" "$(out) rc=$(rc)"
[ "$(logn "$S")" = 1 ] && grep -qF "ha/agents %44 62%" "$S/watch-once-agents.log" && grep -qF "$A1" "$S/watch-once-agents.log" \
  && ok "1b: logged once, with its pane+value and the line itself" || bad "1b: agents log" "$(cat "$S/watch-once-agents.log" 2>&1)"

# 2. the same pane+value again (three times in one run, then in a later run): still one log line
run "$S" "$A1" "$A1" "$A1" "$MARK"
run "$S" "$A1" "$MARK"
[ "$(logn "$S")" = 1 ] && [ "$(out)" = "$MARK" ] && ok "2: the same pane+value repeated, across runs: logged once" || bad "2: repeated reading" "log=$(logn "$S") out=$(out)"

# 3. another value of that pane, and another pane: each logged once more
run "$S" "$A1b" "$A2" "$A2" "$MARK"
[ "$(logn "$S")" = 3 ] && [ "$(out)" = "$MARK" ] && ok "3: a new value or a new pane is a new log line (3 in all)" || bad "3: new value/pane" "log=$(logn "$S") $(cat "$S/watch-once-agents.log" 2>&1)"

# 3b. the same lane's OTHER agents pane at the same value is its own key (ha/agents %44 and %64 both fired on 12-25)
A3="[sweep] pane ha/agents %64: ctx 62% (not the lane's own pane %0: no /compact here)"
run "$S" "$A3" "$MARK"
[ "$(logn "$S")" = 4 ] && grep -qF "ha/agents %64 62%" "$S/watch-once-agents.log" && ok "3b: another pane id of the same lane at the same value: a new log line" || bad "3b: pane id in the key" "log=$(logn "$S")"

# 4. nothing but agents-pane readings: the watch ends with no event (exit 1); the exit summary names them
S4="$T/s4"; mkdir -p "$S4"
run "$S4" "$A1" "$A2"
[ "$(rc)" = 1 ] && [ -z "$(out)" ] && grep -q 'agents-pane reading' "$T/err" \
  && ok "4: only agents-pane readings: no event, exit 1, said in the summary" || bad "4: only agents lines" "rc=$(rc) out=$(out) err=$(cat "$T/err")"

# 5. CONTROL: the lane's own pane crossing the rule still ends the watch
S5="$T/s5"; mkdir -p "$S5"
run "$S5" "$OWN" "$MARK"
[ "$(out)" = "$OWN" ] && [ "$(rc)" = 0 ] && [ "$(logn "$S5")" = 0 ] && ok "5: control: the lane's own pane line is still the event" || bad "5: own pane" "$(out) rc=$(rc)"

# 6. a line that only QUOTES an agents reading (text before it) is an event, as any other line
Q="[agent-mail] fwd: $A1"
S6="$T/s6"; mkdir -p "$S6"
run "$S6" "$Q" "$MARK"
[ "$(out)" = "$Q" ] && [ "$(logn "$S6")" = 0 ] && ok "6: a line quoting an agents reading is an event" || bad "6: quote" "$(out)"

# 7. an agents line of another shape (an outcome, not the "not the lane's own pane" note) is still an event
O="[sweep] pane ha/agents %44: ctx 90% → /compact sent (item 3)"
S7="$T/s7"; mkdir -p "$S7"
run "$S7" "$O" "$MARK"
[ "$(out)" = "$O" ] && ok "7: an agents-pane line of another shape is an event" || bad "7: other shape" "$(out)"

# 7b. the note's shape without "/agents" (a lane's own pane said that way) is not this skip's: an event
N="[sweep] pane ha: ctx 62% (not the lane's own pane %0: no /compact here)"
S7b="$T/s7b"; mkdir -p "$S7b"
run "$S7b" "$N" "$MARK"
[ "$(out)" = "$N" ] && [ "$(logn "$S7b")" = 0 ] && ok "7b: the same note without /agents is an event" || bad "7b: no /agents" "$(out)"

# 8. the log cannot be written: the reading still does not end the watch; one stderr note says so
S8="$T/s8"; mkdir -p "$S8"; chmod 500 "$S8"
run "$S8" "$A1" "$MARK"
chmod 700 "$S8"
[ "$(out)" = "$MARK" ] && grep -q 'cannot write' "$T/err" && ok "8: an unwritable log: still not an event, said on stderr" || bad "8: unwritable" "$(out) err=$(cat "$T/err")"

echo "watch-once-agents-pane: $PASS passed, $FAIL failed"
[ "$FAIL" = 0 ]
