#!/usr/bin/env bash
# tests for scripts/weekday-date-guard.sh (+ its decision half, scripts/weekday-date-guard.py).
# Hermetic: a stub `date` on PATH fixes "today" (WDG_TODAY) and hands every other call to the real date, so the weekday
# answers are the real calendar's and the year a bare MM-DD lands in is the test's; WDG_DATE_FAIL makes it fail on
# purpose (slow, hang, killed, an odd exit). Config, log and every stub live in this suite's own checked temp dir.
set -uo pipefail
unset CLAUDE_PLUGIN_ROOT   # the guard prefers it to its own location: a session's value would test another tree
export PYTHONDONTWRITEBYTECODE=1
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ROOT="$(cd "$HERE/.." && pwd)"
GUARD="$ROOT/scripts/weekday-date-guard.sh"

# --- the temp tree, checked before anything is written: a failed mkdir or mktemp stops the suite (rc 2), so an empty
# TMP can never turn "$TMP/bin/date" into "/bin/date"
die() { echo "weekday-date-guard suite: $1; nothing was run" >&2; exit 2; }
if [ -n "${TMPDIR:-}" ]; then BASE="$TMPDIR"
else [ -n "${HOME:-}" ] || die "no TMPDIR and no HOME"; BASE="$HOME/.cache"; mkdir -p -- "$BASE" 2>/dev/null || die "cannot create $BASE"; fi
TMP="$(mktemp -d "$BASE/wdg-test.XXXXXX" 2>/dev/null)" || TMP=""
[ -n "$TMP" ] && [ -d "$TMP" ] || die "no temp dir under $BASE"
trap 'rm -rf -- "$TMP"' EXIT
if [ -n "${WDG_SELFTEST_CHILD:-}" ]; then echo "temp tree ready"; exit 0; fi   # the self-test below stops a child here
mkdir -- "$TMP/bin" "$TMP/nodate" "$TMP/hangpy" "$TMP/selfhome" || die "cannot populate $TMP"

REALDATE="$(command -v date)"
cat > "$TMP/bin/date" <<EOF
#!/usr/bin/env bash
# stub: "date +%F" (no -d) is today; anything else is the real date, unless WDG_DATE_FAIL asks for a failure
if [ "\$#" -eq 1 ] && [ "\$1" = "+%F" ]; then echo "\${WDG_TODAY:-2026-12-19}"; exit 0; fi
echo "\$*" >> "$TMP/date-calls"
case "\${WDG_DATE_FAIL:-}" in
  hang)  sleep 2 & echo "\$!" > "$TMP/sleep-pid"; wait "\$!" ;;   # outlives the guard's per-call limit
  slow)  sleep 0.1 ;;                                               # a slow but working date
  killed) kill -KILL "\$\$" ;;                                      # date that dies by a signal
  rc1)   echo "date: something else went wrong" >&2; exit 1 ;;      # rc 1 on a day that exists
  rc3)   exit 3 ;;
esac
exec "$REALDATE" "\$@"
EOF
chmod +x "$TMP/bin/date"
for t in python3 timeout cat dirname; do ln -s "$(command -v "$t")" "$TMP/nodate/$t" || die "no $t to link"; done
printf '#!/bin/sh\ntrap "" TERM\nexec sleep 30\n' > "$TMP/hangpy/python3"; chmod +x "$TMP/hangpy/python3"   # deaf to TERM
export PATH="$TMP/bin:$PATH"
export DREAMTEAM_WEEKDAYGUARD_LOG="$TMP/wdg.log"
echo '{}' > "$TMP/cfg-default.json"
echo '{"weekdayguard":{"mode":"warn"}}' > "$TMP/cfg-warn.json"
echo '{"weekdayguard":{"mode":"off"}}' > "$TMP/cfg-off.json"
export DREAMTEAM_CONFIG="$TMP/cfg-default.json"
PASS=0 FAIL=0
ok()  { PASS=$((PASS+1)); echo "  ok: $1"; }
bad() { FAIL=$((FAIL+1)); echo "  FAIL: $1"; }
now_us() { echo "${EPOCHREALTIME//[!0-9]/}"; }

payload() {   # $1 = command text, $2 = tool name (default Bash)
  python3 -c 'import json,sys; print(json.dumps({"tool_name": sys.argv[2], "tool_input": {"command": sys.argv[1]}, "session_id": "t", "cwd": "/"}))' "$1" "${2:-Bash}"
}
run() {   # $1 = command text [$2 tool]; sets RC and ERR. GUARD_PATH, when set, is the PATH the entry runs with
  ERR="$(payload "$1" "${2:-}" | PATH="${GUARD_PATH:-$PATH}" "$BASH" "$GUARD" 2>&1 >/dev/null)"; RC=$?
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
one_line() {   # $1 label, $2 text the one stderr line must hold; judges RC/ERR of the last run: rc 0 and exactly one line
  if [ "$RC" -eq 0 ] && [ -n "$ERR" ] && [[ "$ERR" != *$'\n'* ]] && [[ "$ERR" == *"$2"* ]]; then ok "$1"
  else bad "$1 (rc $RC, want 0 and one line holding '$2'; stderr: ${ERR:0:300})"; fi
}
fails_open() {   # $1 label, $2 command, $3 the reason the line must name
  run "$2"; one_line "$1" "could not run ($3"
  [[ "$ERR" == *"were not checked"* ]] || bad "$1: the line does not say the pairs were not checked"
}

echo "== the slip itself and its negative control (today 2026-12-19, a Saturday)"
blocks "raven send 'Mon 12-22' blocks, naming Tuesday" "raven send lead@host 'ready Mon 12-22'" "Tuesday"
passes "raven send 'Tue 12-22' passes" "raven send lead@host 'ready Tue 12-22'"
blocks "the message names the date it checked" "raven send lead@host 'ready Mon 12-22'" "2026-12-22"
blocks "the fix keeps the short form" "raven send s 'Mon 12-22'" "write 'Tue 12-22'"
blocks "the fix keeps the long form" "raven send s 'Monday 12-22'" "write 'Tuesday 12-22'"

echo "== every trigger verb"
blocks "agent-mail send" "AGENT_MAIL_FROM=x agent-mail send lead@host 'due Mon 12-22'" "Tuesday"
blocks "flow order" "ssh host '~/.local/bin/flow order abc \"due Mon 12-22\"'" "Tuesday"
blocks "flow checkpoint" "~/.local/bin/flow checkpoint abc 'rides Mon 12-22'" "Tuesday"
blocks "flow expect" "flow expect abc --by 'Mon 12-22'" "Tuesday"
blocks "ask add" "ask add --key k --why x 'call Mon 12-22'" "Tuesday"
passes "flow show is not a trigger" "flow show abc 'Mon 12-22'"
passes "no trigger verb: echo passes" "echo 'Mon 12-22'"
passes "a word that only contains a verb does not trigger" "myraven send x 'Mon 12-22'; overflow order 'Mon 12-22'"
passes "a verb followed by more letters does not trigger" "ask adds 'Mon 12-22'; flow orders 'Mon 12-22'"

echo "== the whole command text is read once a verb is present (a heredoc message; and the stated bound)"
blocks "heredoc body before agent-mail send" $'cat > m.txt <<EOF\nslot Mon 12-22\nEOF\nagent-mail send lead@host "$(cat m.txt)"' "Tuesday"
blocks "bound: a verb that is only printed still makes the whole text read" "printf '%s\n' 'raven send example' 'Mon 12-22'" "Tuesday"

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
passes "a day name inside a longer word is not a weekday" "raven send s 'AMon 12-22 and Mondays 12-22'"
passes "a day name run into a date is not a pair" "raven send s 'build-Mon12-22'"
blocks "no such day" "raven send s 'Mon 02-30'" "02-30"
blocks "no such day, explicit year" "raven send s 'Mon 2026-02-30'" "no such day"
passes "not a date shape (month 13)" "raven send s 'Mon 13-45'"

echo "== the weekday in any case: found case-blind, looked up normalised"
blocks "lower-case full name, wrong" "raven send s 'monday 12-22'" "Tuesday"
blocks "upper-case short name, wrong" "raven send s 'MON 12-22'" "Tuesday"
blocks "mixed case, wrong; the fix is written in the usual case" "raven send s 'mOn 12-22'" "write 'Tue 12-22'"
passes "lower-case short name, right" "raven send s 'tue 12-22'"
passes "upper-case full name, right" "raven send s 'TUESDAY 2026-12-22'"
blocks "bound: a lower-case word that is also a day name, before a date, is read as one" "raven send s 'they sat 12-22 minutes'" "Tuesday"

echo "== where the date ends: a token boundary"
blocks "a full stop that ends the sentence" "raven send s 'ready Mon 12-22.'" "Tuesday"
blocks "a colon that ends a label" "raven send s 'Mon 12-22: ship'" "Tuesday"
blocks "markdown emphasis around the pair" "raven send s '**Mon 12-22**'" "Tuesday"
blocks "a closing bracket" "raven send s '(Mon 12-22)'" "Tuesday"
passes "a file name is not a date (.patch)" "raven send s 'Mon 12-22.patch'"
passes "a version-like tail is not a date (.5)" "raven send s 'Mon 12-22.5'"
passes "a third number is not this date (12-22-2025)" "raven send s 'Mon 12-22-2025'"
passes "a range or fraction is not a date (12-22/23)" "raven send s 'Mon 12-22/23'"
passes "a time run on is not a date (12-22:30)" "raven send s 'Mon 12-22:30'"
passes "letters run on are not a date (12-22x, 12-22_a)" "raven send s 'Mon 12-22x and Mon 12-22_a'"
passes "a filename beside a right pair" "raven send s 'artifact Mon 12-22.patch; delivery Tue 2026-12-22'"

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

echo "== a date that could not answer fails open; only a date that ran and refused a day that does not exist blocks"
GUARD_PATH="$TMP/nodate" fails_open "no date on PATH: a right pair passes with one line" "raven send s 'Tue 2026-12-22'" "date cannot start"
GUARD_PATH="$TMP/nodate" fails_open "no date on PATH: a wrong pair is not judged either" "raven send s 'Mon 2026-12-22'" "date cannot start"
rm -f "$TMP/sleep-pid"
WDG_DATE_FAIL=hang fails_open "date hangs past its limit: a right pair passes with one line" "raven send s 'Tue 2026-12-22'" "date timed out"
SPID="$(cat "$TMP/sleep-pid" 2>/dev/null)"
if [ -n "$SPID" ] && ! kill -0 "$SPID" 2>/dev/null; then ok "the hung date's own child was killed with it (no orphan)"
else bad "the hung date's child (pid '${SPID:-none}') outlived the guard"; [ -n "$SPID" ] && kill "$SPID" 2>/dev/null; fi
WDG_DATE_FAIL=killed fails_open "date killed by a signal: a right pair passes with one line" "raven send s 'Tue 2026-12-22'" "date -d 2026-12-22 gave rc -9"
WDG_DATE_FAIL=rc1 fails_open "date rc 1 on a day that exists: passes with one line" "raven send s 'Tue 2026-12-22'" "date -d 2026-12-22 gave rc 1"
WDG_DATE_FAIL=rc3 fails_open "date rc 3: passes with one line" "raven send s 'Mon 2026-12-22'" "date -d 2026-12-22 gave rc 3"
WDG_TODAY=garbage fails_open "today unreadable: a bare MM-DD passes with one line" "raven send s 'Mon 12-22'" "date +%F"
R40="$(python3 -c 'import datetime as D; d=D.date(2026,1,1); N="Mon Tue Wed Thu Fri Sat Sun".split(); print(" ".join(f"{N[(d+D.timedelta(i)).weekday()]} {(d+D.timedelta(i)).isoformat()}" for i in range(40)))')"
WDG_DATE_FAIL=slow fails_open "a slow date: the decision stops at its own date budget, before the entry's limit" "raven send s '$R40'" "date budget"

echo "== the cap: 40 distinct dates asked of date -d per call; a repeated date is asked once and judged every time"
R39="${R40% * *}"   # the first 39 pairs
[ "$(wc -w <<<"$R39")" -eq 78 ] && [ "$(wc -w <<<"$R40")" -eq 80 ] || bad "cap fixtures: want 39 and 40 pairs"
blocks "the 40th distinct date is checked" "raven send s '$R39 Mon 2026-12-22'" "Tuesday"
rm -f "$TMP/date-calls"; run "raven send s '$R40 Mon 2026-12-22'"
one_line "a wrong 41st distinct date is past the cap: rc 0 and one note (stated escape)" "only the first 40 distinct dates"
N="$(grep -c -- '^-d ' "$TMP/date-calls" 2>/dev/null)"
if [ "$N" = 40 ]; then ok "41 distinct dates: date -d asked exactly 40 times"; else bad "41 distinct dates: date -d asked ${N:-0} times, want 40"; fi
REP="$(printf 'Tue 2026-12-22 %.0s' $(seq 40))"
rm -f "$TMP/date-calls"; blocks "40 repeats of one date, then a wrong pair on it: blocks" "raven send s '${REP}Mon 2026-12-22'" "Tuesday"
N="$(grep -c -- '^-d ' "$TMP/date-calls" 2>/dev/null)"
if [ "$N" = 1 ]; then ok "a repeated date is asked of date -d once"; else bad "41 pairs on one date: date -d asked ${N:-0} times, want 1"; fi
blocks "a wrong pair before the cap still blocks when more follow" "raven send s 'Mon 2026-12-22 $R40'" "Tuesday"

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
if [ "$RC" -eq 0 ] && [ -z "$ERR" ]; then ok "a Read payload is not checked (rc 0, silent)"; else bad "Read payload (rc $RC; $ERR)"; fi

echo "== fails open, with one line"
ERR="$(printf 'not json' | bash "$GUARD" 2>&1 >/dev/null)"; RC=$?
one_line "a malformed payload: rc 0 and one 'could not run' line" "could not run (unreadable payload"
ERR="$(printf '["raven send s Mon 12-22"]' | bash "$GUARD" 2>&1 >/dev/null)"; RC=$?
one_line "a payload that is not an object: rc 0 and one line" "could not run (unreadable payload"
mkdir -p "$TMP/broken/scripts"; cp "$GUARD" "$TMP/broken/scripts/"
ERR="$(payload "raven send s 'Mon 12-22'" | CLAUDE_PLUGIN_ROOT="$TMP/broken" bash "$TMP/broken/scripts/weekday-date-guard.sh" 2>&1 >/dev/null)"; RC=$?
one_line "no decision half: rc 0 and one 'could not run' line" "could not run (rc"

echo "== the entry's worst case stays clear of the hook's timeout (stdin never closes; a decision deaf to TERM)"
TO="$(jq -r '[.hooks.PreToolUse[] | .hooks[] | select((.command // "") | test("weekday-date-guard")) | .timeout] | if length == 1 then .[0] else "x" end' "$ROOT/hooks/hooks.json" 2>/dev/null)"
if [[ "$TO" =~ ^[0-9]+$ ]]; then
  mkfifo "$TMP/never" && exec 9<>"$TMP/never"   # read-write: this shell holds a writer, so a reader never sees EOF
  T0="$(now_us)"; ERR="$(PATH="$TMP/hangpy:$PATH" "$BASH" "$GUARD" <&9 2>&1 >/dev/null)"; RC=$?; T1="$(now_us)"
  exec 9>&-
  MS=$(( (T1 - T0) / 1000 )); LIMIT=$(( (TO - 1) * 1000 ))
  if [ "$MS" -lt "$LIMIT" ]; then ok "worst case ${MS} ms, under the ${TO} s hook timeout less 1 s (${LIMIT} ms)"
  else bad "worst case ${MS} ms, want under ${LIMIT} ms (the ${TO} s hook timeout less 1 s of margin)"; fi
  one_line "worst case: rc 0 and one 'could not run' line (137: timeout had to KILL)" "could not run (rc 137"
else bad "no single timeout for the guard in hooks.json ('$TO'): the worst case cannot be judged"; fi

echo "== hooks.json wiring"
H="$ROOT/hooks/hooks.json"
WIRED='[.hooks | to_entries[] | .key as $ev | .value | to_entries[] | .key as $gi | .value as $g | $g.hooks[]? | select((.command // "") | test("weekday-date-guard")) | {ev: $ev, gi: $gi, matcher: $g.matcher, type, command, timeout}]'
STAMP='[.hooks.PreToolUse | to_entries[] | select(any(.value.hooks[]?; (.command // "") | test("scripts/stamp-guard[.]sh"))) | .key]'
CMD='bash "${CLAUDE_PLUGIN_ROOT}/scripts/weekday-date-guard.sh"'
if jq -e "$WIRED | length == 1" "$H" >/dev/null 2>&1; then ok "registered exactly once in the whole file"
else bad "weekday-date-guard is registered $(jq "$WIRED | length" "$H" 2>/dev/null) times, want 1"; fi
if jq -e "$WIRED | .[0] | .ev == \"PreToolUse\" and .matcher == \"Bash\"" "$H" >/dev/null 2>&1; then ok "on PreToolUse with matcher exactly Bash"
else bad "not on PreToolUse with matcher Bash: $(jq -c "$WIRED" "$H" 2>/dev/null)"; fi
if jq -e "$WIRED | .[0].type == \"command\"" "$H" >/dev/null 2>&1; then ok "its type is command"; else bad "its type is not command"; fi
if jq -e --arg c "$CMD" "$WIRED | .[0].command == \$c" "$H" >/dev/null 2>&1; then ok "its command is exactly: $CMD"
else bad "its command is not exactly $CMD: $(jq -c "$WIRED | .[0].command" "$H" 2>/dev/null)"; fi
if jq -e "$WIRED | .[0].timeout | type == \"number\" and . >= 4 and . <= 10" "$H" >/dev/null 2>&1; then ok "its timeout is in seconds (4-10)"
else bad "its timeout is not 4-10 seconds"; fi
if jq -e "($STAMP | length == 1) and ($WIRED | .[0].gi) > ($STAMP | .[0])" "$H" >/dev/null 2>&1; then ok "it sits after stamp-guard in PreToolUse"
else bad "it is not after stamp-guard (guard group $(jq "$WIRED | .[0].gi" "$H" 2>/dev/null), stamp-guard $(jq -c "$STAMP" "$H" 2>/dev/null))"; fi

echo "== the suites' own temp trees: a failed mktemp stops them before they write anything"
if [ -z "${WDG_SELFTEST_CHILD:-}" ]; then
  OUT="$(WDG_SELFTEST_CHILD=1 TMPDIR="$TMP/absent" HOME="$TMP/selfhome" bash "$HERE/test-weekday-date-guard.sh" 2>&1)"; SRC=$?
  if [ "$SRC" -eq 2 ] && [[ "$OUT" == *"no temp dir under $TMP/absent"* ]] && [ ! -e "$TMP/absent" ] && [ -z "$(ls -A "$TMP/selfhome")" ]; then
    ok "suite: TMPDIR that does not exist stops it (rc 2) and nothing is written"
  else bad "suite with a missing TMPDIR: rc $SRC, output: ${OUT:0:200}"; fi
  : > "$TMP/afile"
  OUT="$(env -u TMPDIR WDG_SELFTEST_CHILD=1 HOME="$TMP/afile" bash "$HERE/test-weekday-date-guard.sh" 2>&1)"; SRC=$?
  if [ "$SRC" -eq 2 ] && [[ "$OUT" == *"cannot create $TMP/afile/.cache"* ]]; then ok "suite: a HOME/.cache that cannot be made stops it (rc 2)"
  else bad "suite with an unusable HOME/.cache: rc $SRC, output: ${OUT:0:200}"; fi
  P="$HERE/perturb-weekday-date-guard.sh"
  if grep -qx '# end of temp setup' "$P" 2>/dev/null; then
    awk '{ print } /^# end of temp setup$/ { exit }' "$P" > "$TMP/perturb-prologue.sh"
    OUT="$(TMPDIR="$TMP/absent" HOME="$TMP/selfhome" bash "$TMP/perturb-prologue.sh" 2>&1)"; SRC=$?
    if [ "$SRC" -eq 2 ] && [[ "$OUT" == *"no temp dir under $TMP/absent"* ]] && [ ! -e "$TMP/absent" ] && [ -z "$(ls -A "$TMP/selfhome")" ]; then
      ok "perturb runner: its setup, alone, stops (rc 2) on a TMPDIR that does not exist"
    else bad "perturb runner setup with a missing TMPDIR: rc $SRC, output: ${OUT:0:200}"; fi
  else bad "perturb runner has no '# end of temp setup' line, so its temp check cannot be run alone"; fi
fi

echo
echo "weekday-date-guard: $PASS passed, $FAIL failed"
[ "$FAIL" -eq 0 ]