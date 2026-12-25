#!/usr/bin/env bash
# dreamteam tests — watch-once.sh dated per-host mute (friction row e92c82e, Sen 12-25 04:10): while a host sleeps, the
# squire watch prints "[squire] squire-watch: ssh <host> failed HH:MM" every ~90 s; the time makes each line new, so the
# dedupe never holds it and the lead's watch ends on a known state each time. A dated mute per host holds it; another
# squire line, or silence past the gap, invalidates it (conservatively: neither proves the host answered).
# Hermetic: scripts/watch-once.sh runs WHOLE from a copy of the tree under test, with sen-watch.sh replaced by a stub that
# prints the lines of $STUB_LINES ("SLEEP n" sleeps n seconds instead; "CLOCK e" sets the fake clock, an epoch in
# $CLOCK_FILE, which WATCH_ONCE_DATE=$FAKE reads) and then sleeps a little; a private SEN_WATCH_STATE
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
while IFS= read -r l; do case "$l" in "SLEEP "*) sleep "${l#SLEEP }" ;; "CLOCK "*) printf "%s\n" "${l#CLOCK }" > "$CLOCK_FILE" ;; *) printf "%s\n" "$l" ;; esac; done < "$STUB_LINES"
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

# 10-11. another [squire] line (a squire ssh that worked printed it) invalidates every host mute, conservatively; that
#     line is itself the event, the file loses the hosts' records (comments kept), and the next run's down line alerts
S=$(newstate s10); printf '# a sleeping host, ruled 04:10\nhostA %s\nhostB %s\n' "$TODAY" "$TODAY" > "$S/watch-once-host-muted"
run "$S" "$DA" "$SQ"
chk "10: a squire line that is not a down line ends the watch and clears every host mute" '[ "$(out)" = "$SQ" ] && [ "$(cat "$S/watch-once-host-muted")" = "# a sleeping host, ruled 04:10" ] && grep -q "host mute for hostA dropped" "$T/err"'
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
# 21 is retired (xreview #678 r1): chmod does not bind root; the deterministic failure to rewrite is 40 (a held lock)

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

# --- xreview #678 r1 ---------------------------------------------------------------------------------------------
FAKE="$T/bin/fakedate"; mkdir -p "$T/bin"
printf '#!/bin/sh\nexec date -d "@$(cat "$CLOCK_FILE")" "$@"\n' > "$FAKE"; chmod +x "$FAKE"
D0=2030-06-15; E2359=$(date -d "$D0 23:59:00" +%s); NOON=$(date -d "$D0 12:00" +%s)
CLK=(WATCH_ONCE_DATE="$FAKE" CLOCK_FILE="$T/clock")
MF=watch-once-host-muted
# 25-26. expiry is checked at every down line, by the clock: a watch started before midnight with that day's mute alerts
#     on the first down line after midnight (well inside the gap); the same run staying before midnight holds (control).
#     The stub pauses before moving the clock, so the first line is read at the old time
S=$(newstate s25); printf 'hostA %s\n' "$D0" > "$S/$MF"; echo "$E2359" > "$T/clock"
E=("${CLK[@]}"); run "$S" "$DA" "SLEEP 2" "CLOCK $((E2359 + 120))" "$DA2" "$MARK"; E=()
chk "25: a mute dated today expires at midnight inside a running watch" '[ "$(out)" = "$DA2" ] && grep -q "host mute for hostA expired" "$T/err"'
S=$(newstate s26); printf 'hostA %s\n' "$D0" > "$S/$MF"; echo "$E2359" > "$T/clock"
E=("${CLK[@]}"); run "$S" "$DA" "SLEEP 2" "CLOCK $((E2359 + 30))" "$DA2" "$MARK"; E=()
chk "26: before midnight the same mute holds (control)" '[ "$(out)" = "$MARK" ]'

# 27-34. calendar dates with an exact round trip, file and env forms: month 13, day 32 and 2026-02-29 mute nothing,
#     2028-02-29 mutes (the clock is 2026-01-01, so a shape-only check would take all four as future dates)
CL=$(date -d '2026-01-01 12:00' +%s)
DD=${DA/hostA/hostD}
S=$(newstate s27); printf 'hostA 2026-13-01\nhostB 2026-12-32\nhostC 2026-02-29\nhostD 2028-02-29\n' > "$S/$MF"
n=27; for h in A B C; do
  echo "$CL" > "$T/clock"; E=("${CLK[@]}"); run "$S" "$DD" "${DA/hostA/host$h}" "$MARK"; E=()
  W="${DA/hostA/host$h}"; chk "$n: file form: host$h's impossible date mutes nothing" '[ "$(out)" = "$W" ]'; n=$((n+1))
done
chk "30: file form: 2028-02-29 is a date and mutes" 'grep -qxF "$DD (muted)" "$T/err"'
S=$(newstate s31)
n=31; for h in A B C; do
  echo "$CL" > "$T/clock"; E=("${CLK[@]}" SEN_WATCH_MUTED_HOSTS="hostA:2026-13-01,hostB:2026-12-32,hostC:2026-02-29,hostD:2028-02-29")
  run "$S" "$DD" "${DA/hostA/host$h}" "$MARK"; E=()
  W="${DA/hostA/host$h}"; chk "$n: env form: host$h's impossible date mutes nothing" '[ "$(out)" = "$W" ]'; n=$((n+1))
done
chk "34: env form: 2028-02-29 is a date and mutes" 'grep -qxF "$DD (muted)" "$T/err"'

# 35. per host the latest valid date wins: a file record for today (read after the env) does not shorten the env mute
#     to tomorrow, so the down line after midnight is still held
S=$(newstate s35); printf 'hostA %s\n' "$D0" > "$S/$MF"; echo "$E2359" > "$T/clock"
E=("${CLK[@]}" SEN_WATCH_MUTED_HOSTS="hostA:2030-06-16"); run "$S" "$DA" "SLEEP 2" "CLOCK $((E2359 + 120))" "$DA2" "$MARK"; E=()
chk "35: the latest date given for a host wins" '[ "$(out)" = "$MARK" ]'

# 36. clearing removes only the cleared host's UNDERSTOOD records: comments, other hosts and malformed lines stay byte
#     for byte (an unknown record, an impossible date and a valid date followed by words, all of the same host, too)
S=$(newstate s36); echo "$NOON" > "$T/clock"
printf '# header\nhostA 2030-06-20\nhostA preserve this unknown record\nhostB 2030-01-01\nhostA 2030-02-30\n  # indented\nhostA 2030-06-21 # trailing\nhostA 2030-06-22 extra words\nhostAB 2030-01-02\n' > "$S/$MF"
printf '# header\nhostA preserve this unknown record\nhostB 2030-01-01\nhostA 2030-02-30\n  # indented\nhostA 2030-06-22 extra words\nhostAB 2030-01-02\n' > "$T/want36"
E=("${CLK[@]}"); run "$S" "$SQ"; E=()
chk "36: only the cleared host's understood records go; the rest is kept byte for byte" '[ "$(out)" = "$SQ" ] && cmp -s "$S/$MF" "$T/want36"'

# 37-38. symlinks: a mute file or a state dir that is a symlink is read but never rewritten; the log line says so
S=$(newstate s37); printf 'hostA 2030-06-20\n' > "$T/real37"; ln -s "$T/real37" "$S/$MF"
run "$S" "$DA" "$SQ"
chk "37: a symlinked mute file is read, never rewritten" '[ "$(out)" = "$SQ" ] && grep -qxF "$DA (muted)" "$T/err" && [ -L "$S/$MF" ] && [ "$(cat "$T/real37")" = "hostA 2030-06-20" ] && grep -q "symlink" "$T/err"'
mkdir -p "$T/real38"; printf 'hostA 2030-06-20\n' > "$T/real38/$MF"; ln -s "$T/real38" "$T/s38"
run "$T/s38" "$SQ"
chk "38: a symlinked state dir: the mute file in it is never rewritten" '[ "$(out)" = "$SQ" ] && [ "$(cat "$T/real38/$MF")" = "hostA 2030-06-20" ] && grep -q "symlink" "$T/err"'

# 39. the temp file is created exclusively: a symlink pre-placed at the old fixed temp name (<file>.tmp.<pid>; exec
#     keeps the pid) is untouched, its target too, and the rewrite still happens
S=$(newstate s39); printf 'hostA 2030-06-20\n' > "$S/$MF"; printf 'victim\n' > "$T/victim"
printf '%s\n' "$SQ" > "$T/lines"
STUB_LINES="$T/lines" SEN_WATCH_STATE="$S" SEN_WATCH_MUTED_FILE=/nonexistent timeout 30 \
  bash -c 'ln -s "$1" "$2.tmp.$$"; exec bash "$3" sen' _ "$T/victim" "$S/$MF" "$R/scripts/watch-once.sh" > "$T/out" 2> "$T/err"; echo $? > "$T/rc"
chk "39: a pre-placed symlink at the old temp name and its target are untouched" '[ "$(out)" = "$SQ" ] && [ "$(cat "$T/victim")" = victim ] && [ ! -L "$S/$MF" ] && [ ! -s "$S/$MF" ] && ls "$S" | grep -q "\.tmp\."'

# 40. a held lock (the deterministic failure, root or not): the rewrite waits WATCH_ONCE_HOST_LOCK_SECS, gives up, says
#     so, and leaves the file as it was; the line is still printed
S=$(newstate s40); printf 'hostA 2030-06-20\n' > "$S/$MF"
flock "$S" sleep 4 & HP=$!; sleep 0.5
E=(WATCH_ONCE_HOST_LOCK_SECS=1); run "$S" "$SQ"; E=(); wait "$HP"
chk "40: a held lock: no rewrite, and the log line says so" '[ "$(out)" = "$SQ" ] && grep -q "cannot lock" "$T/err" && [ "$(cat "$S/$MF")" = "hostA 2030-06-20" ]'
# 41. a concurrent addition survives: a record appended while the rewrite waits on the lock is kept (re-read under it)
S=$(newstate s41); printf 'hostA 2030-06-20\n' > "$S/$MF"
flock "$S" sleep 2 & HP=$!; sleep 0.5
( run "$S" "$SQ" ) & RP=$!; sleep 1; printf 'hostC 2030-06-22\n' >> "$S/$MF"; wait "$RP"; wait "$HP"
chk "41: a record added while the rewrite waits for the lock survives" '[ "$(out)" = "$SQ" ] && [ "$(cat "$S/$MF")" = "hostC 2030-06-22" ]'
# 42. a rewrite that fails (root or not: a mute file named with 250 characters leaves no room for mktemp's 7 more, over
#     NAME_MAX) is named on stderr, the file is left as it was and the line is still printed
S=$(newstate s42); LONG="$S/$(printf 'm%.0s' $(seq 1 250))"; printf 'hostA 2030-06-20\n' > "$LONG"
E=(SEN_WATCH_MUTED_HOSTS_FILE="$LONG"); run "$S" "$DA" "$SQ"; E=()
chk "42: a failed rewrite is named and leaves the file as it was" '[ "$(out)" = "$SQ" ] && grep -qxF "$DA (muted)" "$T/err" && grep -q "cannot rewrite" "$T/err" && [ "$(cat "$LONG")" = "hostA 2030-06-20" ] && [ "$(ls "$S" | wc -l)" = 2 ]'

echo "watch-once host mute: $PASS passed, $FAIL failed"
[ "$FAIL" = 0 ]
