#!/usr/bin/env bash
# tests for scripts/weekday-date-guard.sh (+ its decision half, scripts/weekday-date-guard.py).
# Hermetic: a stub `date` on PATH fixes "today" (WDG_TODAY) and hands every other call to the real date, so the weekday
# answers are the real calendar's and the year a bare MM-DD lands in is the test's; config and log are temp files.
set -uo pipefail
unset CLAUDE_PLUGIN_ROOT   # the guard prefers it to its own location: a session's value would test another tree
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ROOT="$(cd "$HERE/.." && pwd)"
GUARD="$ROOT/scripts/weekday-date-guard.sh"
TMP="$(mktemp -d "${TMPDIR:-$HOME/.cache}/wdg-test.XXXXXX")"
trap 'rm -rf "$TMP"' EXIT
REALDATE="$(command -v date)"
mkdir -p "$TMP/bin"
cat > "$TMP/bin/date" <<EOF
#!/usr/bin/env bash
# stub: "date +%F" (no -d) is today; anything else is the real date
if [ "\$#" -eq 1 ] && [ "\$1" = "+%F" ]; then echo "\${WDG_TODAY:-2026-12-19}"; exit 0; fi
echo "\$*" >> "$TMP/date-calls"
exec "$REALDATE" "\$@"
EOF
chmod +x "$TMP/bin/date"
export PATH="$TMP/bin:$PATH"
export DREAMTEAM_WEEKDAYGUARD_LOG="$TMP/wdg.log"
echo '{}' > "$TMP/cfg-default.json"
echo '{"weekdayguard":{"mode":"warn"}}' > "$TMP/cfg-warn.json"
echo '{"weekdayguard":{"mode":"off"}}' > "$TMP/cfg-off.json"
export DREAMTEAM_CONFIG="$TMP/cfg-default.json"
PASS=0 FAIL=0
ok()  { PASS=$((PASS+1)); echo "  ok: $1"; }
bad() { FAIL=$((FAIL+1)); echo "  FAIL: $1"; }

payload() {   # $1 = command text, $2 = tool name (default Bash)
  python3 -c 'import json,sys; print(json.dumps({"tool_name": sys.argv[2], "tool_input": {"command": sys.argv[1]}, "session_id": "t", "cwd": "/"}))' "$1" "${2:-Bash}"
}
run() {   # $1 = command text [$2 tool]; sets RC and ERR
  ERR="$(payload "$1" "${2:-}" | bash "$GUARD" 2>&1 >/dev/null)"; RC=$?
}
blocks() {   # $1 label, $2 command, [$3 text the message must hold]
  run "$2"
  if [ "$RC" -eq 2 ] && { [ -z "${3:-}" ] || [[ "$ERR" == *"$3"* ]]; }; then ok "$1"
  else bad "$1 (rc $RC, want 2${3:+ and '$3'}; stderr: ${ERR:0:300})"; fi
}
passes() {   # $1 label, $2 command
  run "$2"
  if [ "$RC" -eq 0 ] && [ -z "$ERR" ]; then ok "$1"; else bad "$1 (rc $RC, want 0 and silence; stderr: ${ERR:0:300})"; fi
}

echo "== the slip itself and its negative control (today 2026-12-19, a Saturday)"
blocks "raven send 'Mon 12-22' blocks, naming Tuesday" "raven send lead@host 'ready Mon 12-22'" "Tuesday"
passes "raven send 'Tue 12-22' passes" "raven send lead@host 'ready Tue 12-22'"
blocks "the message names the date it checked" "raven send lead@host 'ready Mon 12-22'" "2026-12-22"
blocks "the fix keeps the short form" "raven send s 'Mon 12-22'" "write 'Tue 12-22'"
blocks "the fix keeps the long form" "raven send s 'Monday 12-22'" "write 'Tuesday 12-22'"

echo "== every trigger verb"
blocks "agent-mail send" "AGENT_MAIL_FROM=x agent-mail send lead@host 'due Mon 12-22'" "Tuesday"
blocks "flow order" "ssh familiar '~/.local/bin/flow order abc \"due Mon 12-22\"'" "Tuesday"
blocks "flow checkpoint" "~/.local/bin/flow checkpoint abc 'rides Mon 12-22'" "Tuesday"
blocks "flow expect" "flow expect abc --by 'Mon 12-22'" "Tuesday"
blocks "ask add" "ask add --key k --why-jp x 'call Mon 12-22'" "Tuesday"
passes "flow show is not a trigger" "flow show abc 'Mon 12-22'"
passes "no trigger verb: echo passes" "echo 'Mon 12-22'"
passes "a word that only contains a verb does not trigger" "myraven send x 'Mon 12-22'; overflow order 'Mon 12-22'"
passes "a verb followed by more letters does not trigger" "ask adds 'Mon 12-22'; flow orders 'Mon 12-22'"

echo "== the whole command text is read once a verb is present (a heredoc message)"
blocks "heredoc body before agent-mail send" $'cat > m.txt <<EOF\nslot Mon 12-22\nEOF\nagent-mail send lead@host "$(cat m.txt)"' "Tuesday"

echo "== forms of the pair"
blocks "full name" "raven send s 'Monday 12-22'" "Tuesday"
blocks "a comma between" "raven send s 'Mon, 12-22'" "Tuesday"
blocks "a full ISO date, short name" "raven send s 'Mon 2026-12-22'" "Tuesday"
blocks "a full ISO date, full name" "raven send s 'Monday 2026-12-22'" "Tuesday"
passes "a full ISO date that is right" "raven send s 'Tuesday 2026-12-22'"
passes "Sun 12-20 and Sunday 12-20 are right" "raven send s 'Sun 12-20 then Sunday 12-20'"
passes "an explicit past year is judged in that year (2025-12-22 was a Monday)" "raven send s 'Mon 2025-12-22'"
blocks "one wrong pair among right ones" "raven send s 'Sat 12-19, Sun 12-20, Mon 12-22'" "Mon 12-22"
passes "weekday with a time, no date" "raven send s 'Sun 00:05 queue'"
passes "a lower-case word is not a weekday" "raven send s 'they sat 12-22 minutes'"
passes "a day name inside a longer word is not a weekday" "raven send s 'AMon 12-22 and Mondays 12-22'"
passes "a day name run into a date is not a pair" "raven send s 'build-Mon12-22'"
blocks "no such day" "raven send s 'Mon 02-30'" "02-30"
passes "not a date shape (month 13)" "raven send s 'Mon 13-45'"

echo "== year of a bare MM-DD: from 60 days back to 305 ahead (stub clock)"
WDG_TODAY=2026-12-30 blocks "Dec 30: 'Thu 01-01' blocks (2027-01-01 is a Friday)" "raven send s 'Thu 01-01'" "Friday"
WDG_TODAY=2026-12-30 passes "Dec 30: 'Fri 01-01' passes" "raven send s 'Fri 01-01'"
WDG_TODAY=2027-01-02 passes "Jan 2: 'Thu 12-31' is last year's (2026-12-31, a Thursday)" "raven send s 'Thu 12-31'"
WDG_TODAY=2026-06-01 blocks "mid-year: 'Mon 12-22' is this year's" "raven send s 'Mon 12-22'" "Tuesday"
WDG_TODAY=2026-06-01 passes "mid-year: 'Tue 12-22' (this December) passes" "raven send s 'Tue 12-22'"
WDG_TODAY=2026-06-01 passes "60 days back is still this year (2026-04-02, a Thursday)" "raven send s 'Thu 04-02'"
WDG_TODAY=2026-06-01 blocks "61 days back is next year's (2026-04-01 was a Wednesday; 2027-04-01 is a Thursday)" "raven send s 'Wed 04-01'" "2027-04-01"

echo "== the weekday comes from date -d"
rm -f "$TMP/date-calls"; run "raven send s 'Tue 12-22'"
if grep -q -- '-d 2026-12-22' "$TMP/date-calls" 2>/dev/null; then ok "date -d was asked about 2026-12-22"; else bad "no date -d call for 2026-12-22 ($(cat "$TMP/date-calls" 2>/dev/null))"; fi

echo "== bypass, modes, other tools"
rm -f "$DREAMTEAM_WEEKDAYGUARD_LOG"
passes "WEEKDAY_DATE_OK=1 leading the command passes" "WEEKDAY_DATE_OK=1 raven send s 'Mon 12-22'"
if grep -q 'BYPASS' "$DREAMTEAM_WEEKDAYGUARD_LOG" 2>/dev/null; then ok "the bypass is logged"; else bad "no BYPASS line in the log"; fi
blocks "WEEKDAY_DATE_OK=1 later in the text is not a bypass" "raven send s 'Mon 12-22'; WEEKDAY_DATE_OK=1 true" "Tuesday"
DREAMTEAM_CONFIG="$TMP/cfg-warn.json" run "raven send s 'Mon 12-22'"
if [ "$RC" -eq 0 ] && [[ "$ERR" == *WOULD-BLOCK* ]]; then ok "warn mode: rc 0 with WOULD-BLOCK"; else bad "warn mode (rc $RC; $ERR)"; fi
DREAMTEAM_CONFIG="$TMP/cfg-off.json" passes "off mode passes" "raven send s 'Mon 12-22'"
DREAMTEAM_CONFIG="$TMP/nonexistent.json" blocks "a missing config enforces" "raven send s 'Mon 12-22'" "Tuesday"
run "raven send s 'Mon 12-22'" "Read"
if [ "$RC" -eq 0 ]; then ok "a Read payload is not checked"; else bad "Read payload rc $RC"; fi

echo "== fails open, with one line"
ERR="$(printf 'not json' | bash "$GUARD" 2>&1 >/dev/null)"; RC=$?
if [ "$RC" -eq 0 ]; then ok "a malformed payload passes (rc 0)"; else bad "malformed payload rc $RC"; fi
mkdir -p "$TMP/broken/scripts"; cp "$GUARD" "$TMP/broken/scripts/"
ERR="$(payload "raven send s 'Mon 12-22'" | CLAUDE_PLUGIN_ROOT="$TMP/broken" bash "$TMP/broken/scripts/weekday-date-guard.sh" 2>&1 >/dev/null)"; RC=$?
if [ "$RC" -eq 0 ] && [[ "$ERR" == *"could not run"* ]]; then ok "no decision half: rc 0 and a 'could not run' line"; else bad "missing decision half (rc $RC; $ERR)"; fi

echo "== hooks.json wiring"
if jq -e '.hooks.PreToolUse[] | select(.matcher == "Bash") | .hooks[] | select(.command | test("scripts/weekday-date-guard[.]sh")) | select(.timeout >= 4 and .timeout <= 10)' \
     "$ROOT/hooks/hooks.json" >/dev/null 2>&1; then ok "hooks.json wires the guard on PreToolUse Bash with a timeout in seconds (4-10)"
else bad "hooks.json does not wire weekday-date-guard.sh on PreToolUse Bash (or its timeout is not 4-10 seconds)"; fi
if jq -e '[.hooks | to_entries[] | select(.key != "PreToolUse") | .value[] | .hooks[] | select(.command | test("weekday-date-guard"))] | length == 0' \
     "$ROOT/hooks/hooks.json" >/dev/null 2>&1; then ok "the guard is wired on no other event"
else bad "weekday-date-guard appears under an event other than PreToolUse"; fi

echo
echo "weekday-date-guard: $PASS passed, $FAIL failed"
[ "$FAIL" -eq 0 ]
