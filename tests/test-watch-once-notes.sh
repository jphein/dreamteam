#!/usr/bin/env bash
# dreamteam tests — watch-once.sh: a helper's own diagnostic is not an event (friction row 75cbdaa, 12-25 10:28-11:05:
# a watch started right after an event exited 0 within seconds, its "event" the check-fail follower's stderr note
# "check-fail-dedupe: 55 old-format temp files ... left in place". sen-watch's stderr is part of the stream watch-once
# reads, and the note, printed at every follower start, came back past the 600 s dedupe window and ended the watch).
# Such a note goes to stderr with " (note)", never ends the watch, is never recorded as seen, and the exit summary counts
# it. Controls: a mail line already recorded as seen, replayed, does not end the watch; a new line still does; a line that
# merely QUOTES the note still does.
# Hermetic, as test-watch-once-dedupe.sh: watch-once.sh runs whole from a copy of the tree under test, sen-watch.sh is a
# stub that prints $STUB_LINES and then sleeps $STUB_SLEEP; a private SEN_WATCH_STATE per case. The live watch, its state,
# its lock and the mail files are never touched.
# WO_ROOT: the tree under test (default this repo).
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
sleep "${STUB_SLEEP:-2}"
EOF

# run <state dir> <limit s> <stub sleep s> <lines...>: one watch over those lines; stdout $T/out, stderr $T/err, rc $T/rc.
# rc 124 = still running at the limit (no event ended it).
run() {
  local st=$1 lim=$2 sl=$3; shift 3
  printf '%s\n' "$@" > "$T/lines"
  STUB_LINES="$T/lines" STUB_SLEEP="$sl" SEN_WATCH_STATE="$st" SEN_WATCH_MUTED_FILE=/nonexistent \
    timeout "$lim" bash "$R/scripts/watch-once.sh" sen > "$T/out" 2> "$T/err"
  echo $? > "$T/rc"
}
out() { cat "$T/out"; }
rc()  { cat "$T/rc"; }

NOTE='check-fail-dedupe: 55 old-format temp files (check-fail-state.json.tmp.<pid>, no host in the name) and 0 unlocked-save temp files (check-fail-state.json.nolock.*) left in place, never removed here: remove by hand once no deduper runs on any host sharing /state (see sweep_tmp)'
MAIL='[agent-mail] 2026-12-25T10:29:57-0800 from=lane-a@host: [raven 01AAAAAAAAAAAAAAAAAAAAAAAA] a mail line'
NEW='[agent-mail] 2026-12-25T10:30:10-0800 from=lane-b@host: [raven 01AAAAAAAAAAAAAAAAAAAAAAAB] a new mail line'

# 1. the note alone does not end the watch: still running at 6 s, nothing on stdout
S1="$T/s1"; mkdir -p "$S1"
run "$S1" 6 30 "$NOTE"
[ "$(rc)" = 124 ] && [ -z "$(out)" ] && ok "1: the follower's note alone does not end the watch (still up at 6 s)" \
  || bad "1: the follower's note alone does not end the watch" "rc=$(rc) out=[$(out)]"

# 2. the note, then a real line: the real line is the event; the note is on stderr with (note)
S2="$T/s2"; mkdir -p "$S2"
run "$S2" 20 2 "$NOTE" "$NEW"
[ "$(rc)" = 0 ] && [ "$(out)" = "$NEW" ] && ok "2: after the note, the next real line is the event" || bad "2: after the note, the next real line is the event" "rc=$(rc) out=[$(out)]"
grep -qxF "$NOTE (note)" "$T/err" && ok "3: the note is printed on stderr with (note)" || bad "3: the note is printed on stderr with (note)" "$(cat "$T/err")"

# 4. the note is never recorded as seen (it is not an event, so it cannot dedupe a later real line or be deduped itself)
h=$(printf '%s' "$NOTE" | sha256sum | cut -c1-32)
! grep -q "$h" "$S2/watch-once-seen" 2>/dev/null && ok "4: the note is not recorded in watch-once-seen" || bad "4: the note is not recorded in watch-once-seen"

# 5. past the dedupe window (the 12-25 case: two runs 10.5 min apart) the note still does not end the watch
S5="$T/s5"; mkdir -p "$S5"
echo "$(( $(date +%s) - 700 )) $h" > "$S5/watch-once-seen"
run "$S5" 6 30 "$NOTE"
[ "$(rc)" = 124 ] && [ -z "$(out)" ] && ok "5: the note past the dedupe window still does not end the watch" || bad "5: the note past the window" "rc=$(rc) out=[$(out)]"

# 6. a watch that ends with only notes exits 1 and its summary counts them
S6="$T/s6"; mkdir -p "$S6"
run "$S6" 20 1 "$NOTE" "$NOTE"
[ "$(rc)" = 1 ] && [ -z "$(out)" ] && grep -q 'watch-once: 2 helper note line(s)' "$T/err" \
  && ok "6: only notes: exit 1, nothing on stdout, the summary counts 2 notes" || bad "6: only notes" "rc=$(rc) out=[$(out)] err=$(cat "$T/err")"

# 7. control (the row's case): a mail line already recorded as seen, replayed at the start, does not end the watch
S7="$T/s7"; mkdir -p "$S7"
echo "$(date +%s) $(printf '%s' "$MAIL" | sha256sum | cut -c1-32)" > "$S7/watch-once-seen"
run "$S7" 6 30 "$MAIL"
[ "$(rc)" = 124 ] && [ -z "$(out)" ] && ok "7: a replayed mail line already seen does not end the watch (control)" || bad "7: a replayed seen mail line" "rc=$(rc) out=[$(out)]"

# 8. control: the replayed seen line, then a genuinely new one: the new one is the event
run "$S7" 20 2 "$MAIL" "$NEW"
[ "$(rc)" = 0 ] && [ "$(out)" = "$NEW" ] && ok "8: after a replayed seen line, a new line still ends the watch (control)" || bad "8: a new line after a replay" "rc=$(rc) out=[$(out)]"

# 9. control: a line that merely QUOTES the note (another source) is an event
S9="$T/s9"; mkdir -p "$S9"
Q="[agent-mail] 2026-12-25T10:31:00-0800 from=lane-c@host: [raven 01AAAAAAAAAAAAAAAAAAAAAAAC] it printed: $NOTE"
run "$S9" 20 2 "$Q"
[ "$(rc)" = 0 ] && [ "$(out)" = "$Q" ] && ok "9: a line quoting the note is still an event (control)" || bad "9: a line quoting the note" "rc=$(rc) out=[$(out)]"

# 10. control: a line that only starts like the note's name but is not it (no ": ") is an event
S10="$T/s10"; mkdir -p "$S10"
X='check-fail-dedupe-report ready'
run "$S10" 20 2 "$X"
[ "$(rc)" = 0 ] && [ "$(out)" = "$X" ] && ok "10: a look-alike without the note's prefix is an event (control)" || bad "10: a look-alike" "rc=$(rc) out=[$(out)]"

# 11. one case per entry of HELPER_NOTE_PREFIXES: each helper's real message text (fixtures, from the helpers' own sources)
#     goes to stderr with (note) and the next real line is the event
declare -A FIX=(
  ['check-fail-dedupe: ']="$NOTE"
  ['check-fail: state dir cannot hold the follower lock; ']='check-fail: state dir cannot hold the follower lock; running without it (two followers could double-print)'
  ['check-fail: flock failed (status ']='check-fail: flock failed (status 1); running without the single-follower lock'
  ['check-fail: no fifo can be created; ']='check-fail: no fifo can be created; following through a plain pipe'
)
i=0
for p in "${!FIX[@]}"; do
  i=$((i + 1)); S="$T/s11-$i"; mkdir -p "$S"
  run "$S" 20 2 "${FIX[$p]}" "$NEW"
  [ "$(rc)" = 0 ] && [ "$(out)" = "$NEW" ] && grep -qxF "${FIX[$p]} (note)" "$T/err" \
    && ok "11: entry '$p': a note, and the next real line is the event" || bad "11: entry '$p'" "rc=$(rc) out=[$(out)] err=$(cat "$T/err")"
done
# 12. the list in the script and the fixtures above are the same set: a new entry needs its own case here
listed=$(sed -n '/^HELPER_NOTE_PREFIXES=(/,/^)/p' "$R/scripts/watch-once.sh" | sed -n "s/^  '\\([^']*\\)'.*/\\1/p" | sort)
fixed=$(printf '%s\n' "${!FIX[@]}" | sort)
[ -n "$listed" ] && [ "$listed" = "$fixed" ] && ok "12: every HELPER_NOTE_PREFIXES entry has its case, and no case lacks an entry" \
  || bad "12: the list and the cases differ" "listed=[$listed] cases=[$fixed]"

# 13. the summary names each helper's count
S13="$T/s13"; mkdir -p "$S13"
run "$S13" 20 1 "$NOTE" "${FIX['check-fail: no fifo can be created; ']}" "$NOTE"
grep -q 'watch-once: 3 helper note line(s)' "$T/err" && grep -q 'check-fail-dedupe x2' "$T/err" && grep -q 'check-fail x1' "$T/err" \
  && ok "13: the summary counts notes by helper (check-fail-dedupe x2, check-fail x1)" || bad "13: the summary by helper" "$(cat "$T/err")"

# 14-16. controls: a helper that STOPS is not a note and still ends the watch (checked against the helpers' sources:
#     the follower losing its lock exits; die-with-parent failing to run a command; agent-mail refusing a mailbox)
for X in 'check-fail: another follower holds the lock' \
         'die-with-parent: cannot run agent-mail: [Errno 2] No such file or directory' \
         'usage: agent-mail watch [--json] <name>'; do
  i=$((i + 1)); S="$T/s14-$i"; mkdir -p "$S"
  run "$S" 20 2 "$X"
  [ "$(rc)" = 0 ] && [ "$(out)" = "$X" ] && ok "14: a stopping helper's line is an event: ${X%%:*}" || bad "14: a stopping helper's line is an event: $X" "rc=$(rc) out=[$(out)]"
done

echo "watch-once notes: $PASS passed, $FAIL failed"
[ "$FAIL" = 0 ]
