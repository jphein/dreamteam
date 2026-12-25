#!/usr/bin/env bash
# dreamteam tests — watch-once.sh dated per-host mute (friction row e92c82e, Sen 12-25 04:10): while a host sleeps, the
# squire watch prints "[squire] squire-watch: ssh <host> failed HH:MM" every ~90 s; the time makes each line new, so the
# dedupe never holds it and the lead's watch ends on a known state each time. A dated mute per host holds it; the host
# answering clears it.
# Hermetic: scripts/watch-once.sh runs WHOLE from a copy of the tree under test, with sen-watch.sh replaced by a stub that
# prints the lines of $STUB_LINES ("SLEEP n" sleeps n seconds instead) and then sleeps a little; a private SEN_WATCH_STATE
# per case. Host names are fixtures (hostA, hostB). No network; the live watch, its state and its lock are never touched.
# WO_ROOT: the tree under test (default this repo). The red run points it at the old tree.
set -uo pipefail
HERE="$(cd "$(dirname "$0")/.." && pwd)"
ROOT="${WO_ROOT:-$HERE}"
T="$(mktemp -d)"
trap 'rm -rf "$T"' EXIT
PASS=0; FAIL=0
ok()  { PASS=$((PASS+1)); echo "PASS: $1"; }
bad() { FAIL=$((FAIL+1)); echo "FAIL: $1"; [ -n "${2:-}" ] && echo "      got: $2"; }
chk() { if eval "$2"; then ok "$1"; else bad "$1" "out=$(cat "$T/out") rc=$(cat "$T/rc") err=$(tr '\n' '|' < "$T/err")"; fi; }

R="$T/root"; mkdir -p "$R/scripts/lib"
cp "$ROOT/scripts/watch-once.sh" "$R/scripts/watch-once.sh"
cp "$ROOT/scripts/lib/die-with-parent.py" "$R/scripts/lib/die-with-parent.py"
STUB='#!/usr/bin/env bash
while IFS= read -r l; do case "$l" in "SLEEP "*) sleep "${l#SLEEP }" ;; *) printf "%s\n" "$l" ;; esac; done < "$STUB_LINES"
sleep 2'
printf '%s\n' "$STUB" > "$R/scripts/sen-watch.sh"

# run <state dir> <lines...>: one sen watch over those lines; stdout to $T/out, stderr to $T/err, rc to $T/rc.
# Extra env for the run goes in the array E.
E=()
run() {
  local st=$1; shift
  printf '%s\n' "$@" > "$T/lines"
  env STUB_LINES="$T/lines" SEN_WATCH_STATE="$st" SEN_WATCH_MUTED_FILE=/nonexistent "${E[@]}" \
    timeout 30 bash "$R/scripts/watch-once.sh" sen > "$T/out" 2> "$T/err"
  echo $? > "$T/rc"
}
out() { cat "$T/out"; }
newstate() { mkdir -p "$T/$1"; printf '%s' "$T/$1"; }

TODAY=$(date +%F); YDAY=$(date -d yesterday +%F); TMRW=$(date -d tomorrow +%F)
DA='[squire] squire-watch: ssh hostA failed 04:07'
DA2='[squire] squire-watch: ssh hostA failed 04:09'
DB='[squire] squire-watch: ssh hostB failed 04:07'
MARK='[agent-mail] a mail line'
SQ='[squire] Squire: READY-FOR-JP one card'

# 1. red on the old code: a muted host's repeating down line does not end the watch; the next line is the event
S=$(newstate s1); printf 'hostA %s\n' "$TODAY" > "$S/watch-once-host-muted"
run "$S" "$DA" "$DA2" "$MARK"
chk "1: a muted host's down lines do not end the watch" '[ "$(out)" = "$MARK" ]'
# 2. they still show, on stderr with " (muted)", and the exit summary counts them per host
chk "2: the muted lines are on stderr with (muted), counted per host" 'grep -qxF "$DA (muted)" "$T/err" && grep -qxF "$DA2 (muted)" "$T/err" && grep -q "muted 2 host-down line(s) (hostA x2)" "$T/err"'
# 3. the mute file is untouched by a mute that holds
chk "3: a mute that holds leaves its file as it was" '[ "$(cat "$S/watch-once-host-muted")" = "hostA $TODAY" ]'

# 4. control: with no mute the same line ends the watch (the old behaviour)
S=$(newstate s4)
run "$S" "$DA" "$MARK"
chk "4: no mute: the down line ends the watch (control)" '[ "$(out)" = "$DA" ]'

# 5. an expired mute (yesterday's date) alerts; a mute dated tomorrow holds
S=$(newstate s5); printf 'hostA %s\n' "$YDAY" > "$S/watch-once-host-muted"
run "$S" "$DA" "$MARK"
chk "5: an expired mute alerts" '[ "$(out)" = "$DA" ]'
S=$(newstate s5b); printf 'hostA %s\n' "$TMRW" > "$S/watch-once-host-muted"
run "$S" "$DA" "$MARK"
chk "6: a mute dated tomorrow holds" '[ "$(out)" = "$MARK" ]'

# 7. a different host still alerts
S=$(newstate s7); printf 'hostA %s\n' "$TODAY" > "$S/watch-once-host-muted"
run "$S" "$DA" "$DB" "$MARK"
chk "7: another host's down line still alerts" '[ "$(out)" = "$DB" ]'

# 8. exact names: hostA mutes neither hostAB nor host
S=$(newstate s8); printf 'hostA %s\n' "$TODAY" > "$S/watch-once-host-muted"
run "$S" "${DA/hostA/hostAB}"
chk "8: a longer host name is not muted by a shorter one" '[ "$(out)" = "${DA/hostA/hostAB}" ]'
# 9. only the whole line shape: a line that QUOTES a down line is printed
Q="[agent-mail] fwd: $DA"
run "$S" "$Q"
chk "9: a line that quotes a down line is printed" '[ "$(out)" = "$Q" ]'

# 10-11. the host answering clears the mute: any other [squire] line (only a squire ssh that worked prints one) clears
#     every host mute; that line is itself the event, the file loses the host's line (comments kept), and the next run's
#     down line alerts
S=$(newstate s10); printf '# a sleeping host, ruled 04:10\nhostA %s\nhostB %s\n' "$TODAY" "$TODAY" > "$S/watch-once-host-muted"
run "$S" "$DA" "$SQ"
chk "10: a squire line that is not a down line ends the watch and clears every host mute" '[ "$(out)" = "$SQ" ] && [ "$(cat "$S/watch-once-host-muted")" = "# a sleeping host, ruled 04:10" ] && grep -q "hostA answered" "$T/err"'
run "$S" "$DA2" "$MARK"
chk "11: after the answer the host's next down line alerts" '[ "$(out)" = "$DA2" ]'

# 12-13. a quiet spell longer than the gap inside one run means the host answered: its next down line alerts and the
#     mute is cleared; within the gap it holds (control)
S=$(newstate s12); printf 'hostA %s\n' "$TODAY" > "$S/watch-once-host-muted"
E=(WATCH_ONCE_HOST_GAP_SECS=1); run "$S" "$DA" "SLEEP 3" "$DA2" "$MARK"; E=()
chk "12: a down line after a quiet spell past the gap alerts and clears the mute" '[ "$(out)" = "$DA2" ] && ! grep -q hostA "$S/watch-once-host-muted"'
S=$(newstate s13); printf 'hostA %s\n' "$TODAY" > "$S/watch-once-host-muted"
E=(WATCH_ONCE_HOST_GAP_SECS=60); run "$S" "$DA" "SLEEP 3" "$DA2" "$MARK"; E=()
chk "13: within the gap the mute holds (control)" '[ "$(out)" = "$MARK" ] && grep -qx "hostA $TODAY" "$S/watch-once-host-muted"'
# 14. the gap counts from the start of the run too: a first down line after a quiet start past the gap alerts
S=$(newstate s14); printf 'hostA %s\n' "$TODAY" > "$S/watch-once-host-muted"
E=(WATCH_ONCE_HOST_GAP_SECS=1); run "$S" "SLEEP 3" "$DA" "$MARK"; E=()
chk "14: a quiet start past the gap counts as an answer" '[ "$(out)" = "$DA" ]'
# 15-16. at the end of a run: no down line for a muted host for longer than the gap clears its mute; a short run keeps it
S=$(newstate s15); printf 'hostA %s\n' "$TODAY" > "$S/watch-once-host-muted"
E=(WATCH_ONCE_HOST_GAP_SECS=1); run "$S" "SLEEP 3" "$MARK"; E=()
chk "15: a run quiet past the gap clears the mute at its end" '[ "$(out)" = "$MARK" ] && ! grep -q hostA "$S/watch-once-host-muted"'
S=$(newstate s16); printf 'hostA %s\n' "$TODAY" > "$S/watch-once-host-muted"
run "$S" "$MARK"
chk "16: a short run keeps the mute (control)" '[ "$(out)" = "$MARK" ] && grep -qx "hostA $TODAY" "$S/watch-once-host-muted"'

# 17. the env form: host:date words or commas, added to the file's
S=$(newstate s17)
E=(SEN_WATCH_MUTED_HOSTS="hostA:$TODAY,hostB:$TODAY"); run "$S" "$DA" "$DB" "$MARK"; E=()
chk "17: env mutes (comma list) hold for each host" '[ "$(out)" = "$MARK" ]'
S=$(newstate s17b)
E=(SEN_WATCH_MUTED_HOSTS="hostA:$YDAY"); run "$S" "$DA" "$MARK"; E=()
chk "18: an expired env mute alerts" '[ "$(out)" = "$DA" ]'
# 19. a malformed entry mutes nothing (no date, a bad date, a glob)
S=$(newstate s19); printf 'hostA\nhostA tomorrow\n* %s\n' "$TODAY" > "$S/watch-once-host-muted"
run "$S" "$DA" "$MARK"
chk "19: a malformed entry mutes nothing" '[ "$(out)" = "$DA" ]'
# 20. SEN_WATCH_MUTED_HOSTS_FILE names another file
S=$(newstate s20); printf 'hostA %s\n' "$TODAY" > "$T/hosts.list"
E=(SEN_WATCH_MUTED_HOSTS_FILE="$T/hosts.list"); run "$S" "$DA" "$MARK"; E=()
chk "20: the file named by SEN_WATCH_MUTED_HOSTS_FILE is read" '[ "$(out)" = "$MARK" ]'
# 21. when in doubt, PRINT: a mute file that cannot be rewritten still loses the mute for this run (the answer stands)
S=$(newstate s21); printf 'hostA %s\n' "$TODAY" > "$S/watch-once-host-muted"; chmod 555 "$S"
run "$S" "$SQ"; chmod 755 "$S"
chk "21: an unwritable mute file: the answer is still reported" '[ "$(out)" = "$SQ" ] && grep -q "cannot rewrite" "$T/err"'

# 22. the script's other mode (its name read from the script's case list) has no squire loop: a long run there never
#     reads as an answer
M2=$(sed -nE 's/^  ([a-z0-9]+)\) +cmd=\(bash "\$HOME\/Projects\/dreamteam\/scratch\/lead\/[a-z0-9]+-watch\.sh"\) ;;$/\1/p' "$R/scripts/watch-once.sh")
mkdir -p "$T/home/Projects/dreamteam/scratch/lead"
printf '%s\n' "$STUB" > "$T/home/Projects/dreamteam/scratch/lead/${M2:-none}-watch.sh"
S=$(newstate s22); printf 'hostA %s\n' "$TODAY" > "$S/watch-once-host-muted"
printf '%s\n' "SLEEP 3" "$MARK" > "$T/lines"
HOME="$T/home" STUB_LINES="$T/lines" SEN_WATCH_STATE="$S" WATCH_ONCE_HOST_GAP_SECS=1 timeout 30 bash "$R/scripts/watch-once.sh" "${M2:-none}" > "$T/out" 2> "$T/err"; echo $? > "$T/rc"
chk "22: the other mode never clears a host mute" '[ -n "$M2" ] && [ "$(out)" = "$MARK" ] && grep -qx "hostA $TODAY" "$S/watch-once-host-muted"'

# 23. the gap is per host and counts from each host's own last down line: hostA silent past the gap is cleared (and its
#     line alerts), hostB, whose down lines kept coming, keeps its mute and its line in the file, at the end too
S=$(newstate s23); printf 'hostA %s\nhostB %s\n' "$TODAY" "$TODAY" > "$S/watch-once-host-muted"
E=(WATCH_ONCE_HOST_GAP_SECS=4); run "$S" "$DB" "SLEEP 2" "${DB/04:07/04:08}" "SLEEP 3" "$DA" "$MARK"; E=()
chk "23: per host: the silent host is cleared, the one still failing keeps its mute" '[ "$(out)" = "$DA" ] && [ "$(cat "$S/watch-once-host-muted")" = "hostB $TODAY" ]'
# 24. a squire line the watch skips (Steward bookkeeping) still clears, and a down line later in the same run alerts
S=$(newstate s24); printf 'hostA %s\n' "$TODAY" > "$S/watch-once-host-muted"
run "$S" "[squire] STOP-STANDS 01ABC stands" "$DA" "$MARK"
chk "24: a skipped squire line clears the mute for the rest of the run" '[ "$(out)" = "$DA" ]'

echo "watch-once host mute: $PASS passed, $FAIL failed"
[ "$FAIL" = 0 ]
