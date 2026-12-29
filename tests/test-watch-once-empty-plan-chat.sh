#!/usr/bin/env bash
# dreamteam tests — watch-once.sh: a plan-chat line with no text ("[plan-chat]", or that with trailing blanks) is
# information, not an event. During a plan-chat system batch the watch printed exactly "[plan-chat] " (one trailing
# space, nothing else) and ended on it, twice in a few minutes; there is nothing on such a line for the lead to act on.
# Now it is counted, said in the exit summary on stderr, and the watch goes on; any plan-chat line WITH text is still
# the event, as before.
# Hermetic, the harness of test-watch-once-agents-pane.sh: scripts/watch-once.sh runs WHOLE from a copy of the tree
# under test with sen-watch.sh replaced by a stub printing $STUB_LINES; a private SEN_WATCH_STATE per case.
# WO_ROOT: the tree under test (default this repo). The red run points it at the old tree.
set -uo pipefail
HERE="$(cd "$(dirname "$0")/.." && pwd)"
ROOT="${WO_ROOT:-$HERE}"
T="$(mktemp -d)"
trap 'rm -rf "$T"' EXIT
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

run() {   # run <lines...>: one watch-once run in a fresh state dir; stdout $T/out, stderr $T/err, rc $T/rc
  local st; st=$(mktemp -d "$T/s.XXXX")
  printf '%s\n' "$@" > "$T/lines"
  STUB_LINES="$T/lines" SEN_WATCH_STATE="$st" SEN_WATCH_MUTED_FILE=/dev/null WATCH_ONCE_DEDUPE_SECS=0 timeout 20 bash "$R/scripts/watch-once.sh" sen > "$T/out" 2> "$T/err"
  echo $? > "$T/rc"
}
out() { cat "$T/out"; }
rc()  { cat "$T/rc"; }

E1='[plan-chat] '      # the shape seen: one trailing space
E0='[plan-chat]'       # the same with nothing after the tag
E2=$'[plan-chat] \t '  # blanks of more than one kind
WAKE='[plan-chat] is the gate green?'
MARK='[agent-mail] a mail line'

# 1. the trailing-space form does not end the watch; the next line is the event
run "$E1" "$MARK"
[ "$(out)" = "$MARK" ] && [ "$(rc)" = 0 ] && ok "1: '[plan-chat] ' (trailing space) does not end the watch; the next line is the event" || bad "1: trailing-space form ended the watch" "out=[$(out)] rc=$(rc)"

# 2. the bare tag does not end the watch either
run "$E0" "$MARK"
[ "$(out)" = "$MARK" ] && [ "$(rc)" = 0 ] && ok "2: '[plan-chat]' (no text at all) does not end the watch" || bad "2: bare tag ended the watch" "out=[$(out)] rc=$(rc)"

# 3. several, mixed, then a real plan-chat line: THAT line is the event (the channel still wakes)
run "$E1" "$E0" "$E2" "$E1" "$WAKE" "$MARK"
[ "$(out)" = "$WAKE" ] && [ "$(rc)" = 0 ] && ok "3: after empty plan-chat lines a real plan-chat line still ends the watch" || bad "3: real line after empties" "out=[$(out)] rc=$(rc)"

# 4. nothing but empty plan-chat lines: no event (exit 1); the exit summary counts them
run "$E1" "$E0" "$E1"
[ "$(rc)" = 1 ] && [ -z "$(out)" ] && grep -q '3 empty plan-chat line' "$T/err" \
  && ok "4: only empty plan-chat lines: no event, exit 1, counted in the summary" || bad "4: only empties" "rc=$(rc) out=[$(out)] err=$(cat "$T/err")"

# 5. CONTROL: a plan-chat line with text, alone, is the event
run "$WAKE" "$MARK"
[ "$(out)" = "$WAKE" ] && [ "$(rc)" = 0 ] && ok "5: control: a plan-chat line with text is the event" || bad "5: control" "out=[$(out)] rc=$(rc)"

# 6. CONTROL: a one-character plan-chat line is text, so an event (only blanks after the tag are empty)
run '[plan-chat] .' "$MARK"
[ "$(out)" = '[plan-chat] .' ] && ok "6: control: '[plan-chat] .' is an event" || bad "6: one-char line" "out=[$(out)]"

# 7. CONTROL: the tag in the middle of a line is not this skip's ("x [plan-chat] " is an event like any other line)
run 'x [plan-chat] ' "$MARK"
[ "$(out)" = 'x [plan-chat] ' ] && ok "7: control: a line with text before the tag is an event" || bad "7: mid-line tag" "out=[$(out)]"

echo "watch-once-empty-plan-chat: $PASS passed, $FAIL failed"
[ "$FAIL" = 0 ]
