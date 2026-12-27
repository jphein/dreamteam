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
chk "5: an expired record is not loaded: the line alerts, with no expiry note" '[ "$(out)" = "$DA" ] && ! grep -q "expired" "$T/err"'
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
chk "18: an expired env mute is not loaded: the line alerts, with no expiry note" '[ "$(out)" = "$DA" ] && ! grep -q "expired" "$T/err"'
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

# Handshakes for the lock cases (xreview #678 r2, r3: no fixed sleeps, and a handshake that fails is a failed check).
# holder DIR TAG takes the directory lock, touches $T/TAG.ready, waits for $T/TAG.go, runs $T/TAG.do if there is one
# (still holding the lock) and exits; HS is "ok" once the ready marker is there, else "holder". waiter_of PID N is 0 when a
# DESCENDANT of PID (this run's own process tree, never another watch) is `flock -w N <fd>`: the rewrite waiting for the
# lock. lockcase TAG DIR runs the watch over $SQ behind holder TAG, checks the waiter, then releases the holder and reaps
# both whatever happened; HS ends "ok" or names the handshake that failed. All waits bounded (10 s; the run's own 30 s).
waitfor() { local i; for i in $(seq 1 200); do [ -e "$1" ] && return 0; sleep 0.05; done; return 1; }
holder() {
  flock "$1" sh -c 'touch "$1.ready"; until [ -e "$1.go" ]; do sleep 0.05; done; [ -f "$1.do" ] && sh "$1.do"; exit 0' _ "$T/$2" &
  HP=$!; if waitfor "$T/$2.ready"; then HS=ok; else HS=holder; fi
}
descendants() { local c; for c in $(cat /proc/"$1"/task/*/children 2>/dev/null); do echo "$c"; descendants "$c"; done; }
waiter_of() {
  local i p c
  for i in $(seq 1 200); do
    for p in $(descendants "$1"); do
      c=$(tr '\0' ' ' < /proc/"$p"/cmdline 2>/dev/null)
      [[ $c =~ ^flock\ -w\ $2\ [0-9]+\ $ ]] && return 0
    done
    sleep 0.05
  done
  return 1
}
release() {   # release TAG RUNPID: let the holder go (killed if it never took the lock), then reap it and the run
  touch "$T/$1.go"; [ "$HS" = holder ] && kill "$HP" 2>/dev/null
  [ -n "$2" ] && wait "$2"; wait "$HP" 2>/dev/null
}
lockcase() {
  local rp
  holder "$2" "$1"
  ( E=(WATCH_ONCE_HOST_LOCK_SECS=17); run "$2" "$SQ" ) & rp=$!
  if [ "$HS" = ok ] && ! waiter_of "$rp" 17; then HS=waiter; fi
  release "$1" "$rp"
}
# 40. a held lock (the deterministic failure, root or not): the rewrite waits WATCH_ONCE_HOST_LOCK_SECS, gives up, says
#     so, and leaves the file as it was; the line is still printed. The holder is released after the run
S=$(newstate s40); printf 'hostA 2030-06-20\n' > "$S/$MF"
holder "$S" h40
E=(WATCH_ONCE_HOST_LOCK_SECS=1); run "$S" "$SQ"; E=(); release h40 ""
chk "40: a held lock: no rewrite, and the log line says so" '[ "$HS" = ok ] && [ "$(out)" = "$SQ" ] && grep -q "cannot lock" "$T/err" && grep -q "not rewritten" "$T/err" && [ "$(cat "$S/$MF")" = "hostA 2030-06-20" ]'
# 41. the supported procedure: a writer that takes the directory lock adds a record while the rewrite waits for it; the
#     rewrite re-reads under the lock, so the record survives
S=$(newstate s41); printf 'hostA 2030-06-20\n' > "$S/$MF"
printf 'printf "hostC 2030-06-22\\n" >> %q\n' "$S/$MF" > "$T/h41.do"
lockcase h41 "$S"
chk "41: a record added under the lock while the rewrite waits survives" '[ "$HS" = ok ] && [ "$(out)" = "$SQ" ] && [ "$(cat "$S/$MF")" = "hostC 2030-06-22" ]'
# 42. a temp file that cannot be made (root or not: a mute file named with 250 characters leaves no room for mktemp's 7
#     more, over NAME_MAX) is named on stderr, the file is left as it was and the line is still printed
S=$(newstate s42); LONG="$S/$(printf 'm%.0s' $(seq 1 250))"; printf 'hostA 2030-06-20\n' > "$LONG"
E=(SEN_WATCH_MUTED_HOSTS_FILE="$LONG"); run "$S" "$DA" "$SQ"; E=()
chk "42: a temp file that cannot be made is named and leaves the file as it was" '[ "$(out)" = "$SQ" ] && grep -qxF "$DA (muted)" "$T/err" && grep -q "cannot create a temp file" "$T/err" && [ "$(cat "$LONG")" = "hostA 2030-06-20" ] && [ "$(ls "$S" | wc -l)" = 2 ]'

# --- xreview #678 r2 ---------------------------------------------------------------------------------------------
# 43-44. the symlink check again UNDER the lock: a writer swaps in a symlink for the file (43) or the state dir (44)
#     while the rewrite waits; once it holds the lock the rewrite refuses, and the link and its target are untouched.
#     For the file, the re-read's own refusal of a link (hm_keep_lines) also stops the rewrite, so 43's bytes hold
#     without the second check and only its "symlink" diagnostic shows it; 44 is the case only that check protects
S=$(newstate s43); printf 'hostA 2030-06-20\n' > "$S/$MF"; printf 'hostA 2030-06-20\n' > "$T/real43"
printf 'rm -f %q; ln -s %q %q\n' "$S/$MF" "$T/real43" "$S/$MF" > "$T/h43.do"
lockcase h43 "$S"
chk "43: a file swapped for a symlink while the rewrite waits is not rewritten" '[ "$HS" = ok ] && [ "$(out)" = "$SQ" ] && [ -L "$S/$MF" ] && [ "$(cat "$T/real43")" = "hostA 2030-06-20" ] && grep -q "symlink" "$T/err"'
S=$(newstate s44); printf 'hostA 2030-06-20\n' > "$S/$MF"
printf 'mv %q %q; ln -s %q %q\n' "$S" "$S.real" "$S.real" "$S" > "$T/h44.do"
lockcase h44 "$S"
chk "44: a state dir swapped for a symlink while the rewrite waits is not rewritten" '[ "$HS" = ok ] && [ "$(out)" = "$SQ" ] && [ -L "$S" ] && [ "$(cat "$S.real/$MF")" = "hostA 2030-06-20" ] && grep -q "symlink" "$T/err"'

# 45-48. each step of the rewrite failing (WATCH_ONCE_HOST_FAULT: after the read, the mode copy, the write, the rename):
#     the original bytes are kept, stderr names THAT step, and no temp file is left
declare -A STEP=([read]="cannot read it whole" [chmod]="cannot give the temp file its mode" [write]="cannot write the temp file" [mv]="cannot rename the temp file over it")
n=45; for f in read chmod write mv; do
  S=$(newstate "s$n"); printf 'hostA 2030-06-20\n# keep\n' > "$S/$MF"; cp "$S/$MF" "$T/orig$n"; W=${STEP[$f]}
  E=(WATCH_ONCE_HOST_FAULT=$f); run "$S" "$SQ"; E=()
  chk "$n: a failure at the $f step keeps the original, names that step and leaves no temp file" '[ "$(out)" = "$SQ" ] && cmp -s "$S/$MF" "$T/orig'$n'" && grep -qF "watch-once: $W" "$T/err" && [ "$(grep -c "not rewritten" "$T/err")" = 1 ] && [ "$(ls "$S" | grep -c "^$MF\.")" = 0 ]'
  n=$((n+1))
done

# 49. byte preservation: an unterminated last line stays unterminated, and an empty line in the middle stays
S=$(newstate s49); printf 'hostA 2030-06-20\n\n# keep me' > "$S/$MF"; printf '\n# keep me' > "$T/want49"
run "$S" "$SQ"
chk "49: an unterminated last line stays unterminated" '[ "$(out)" = "$SQ" ] && cmp -s "$S/$MF" "$T/want49"'
# 50-51. a NUL byte is out of contract: such a file is not read (an env mute still holds the line), and when a drop comes
#     it is never rewritten (its bytes kept, stderr says why); with no env mute its records mute nothing
S=$(newstate s50); printf 'hostA 2030-06-20\n# a\000b\n' > "$S/$MF"; cp "$S/$MF" "$T/orig50"
E=(SEN_WATCH_MUTED_HOSTS="hostA:2030-06-20"); run "$S" "$DA" "$SQ"; E=()
chk "50: a file holding a NUL byte is never rewritten" '[ "$(out)" = "$SQ" ] && grep -qxF "$DA (muted)" "$T/err" && cmp -s "$S/$MF" "$T/orig50" && grep -q "NUL" "$T/err" && grep -q "not rewritten" "$T/err"'
S=$(newstate s51); printf 'hostA 2030-06-20\n# a\000b\n' > "$S/$MF"
run "$S" "$DA" "$MARK"
chk "51: a file holding a NUL byte is not read: its records mute nothing" '[ "$(out)" = "$DA" ] && grep -q "NUL byte (out of contract): not read" "$T/err"'

# 52-53. the shape check (four-digit year): an expanded year mutes nothing, with this host's date (which writes it with
#     a sign, so the round trip refuses it too) and with a date that writes it unsigned (a PATH stub standing in for
#     another implementation, so that only the shape check refuses it)
S=$(newstate s52); printf 'hostA 99999-01-01\n' > "$S/$MF"
run "$S" "$DA" "$MARK"
chk "52: an expanded year mutes nothing" '[ "$(out)" = "$DA" ]'
mkdir -p "$T/datebin"; RD=$(command -v date)
printf '#!/bin/sh\ncase "$*" in "-d 99999-01-01 +%%F") echo 99999-01-01 ;; *) exec %q "$@" ;; esac\n' "$RD" > "$T/datebin/date"; chmod +x "$T/datebin/date"
S=$(newstate s53); printf 'hostA 99999-01-01\n' > "$S/$MF"
E=(PATH="$T/datebin:$PATH"); run "$S" "$DA" "$MARK"; E=()
chk "53: an expanded year that round-trips through date still mutes nothing (the shape check)" '[ "$(out)" = "$DA" ] && [ "$(PATH="$T/datebin:$PATH" date -d 99999-01-01 +%F)" = 99999-01-01 ]'

# --- xreview #678 r3 ---------------------------------------------------------------------------------------------
# 54-56. the unterminated last line is the REMOVED record: every kept line keeps its newline (54); the boundaries: a file
#     holding only that record (55) and an empty file (56, an env mute dropped) both end empty
S=$(newstate s54); printf '# keep\nhostA 2030-06-20' > "$S/$MF"; printf '# keep\n' > "$T/want54"
run "$S" "$SQ"
chk "54: the removed unterminated last record leaves the kept lines terminated" '[ "$(out)" = "$SQ" ] && cmp -s "$S/$MF" "$T/want54"'
S=$(newstate s55); printf 'hostA 2030-06-20' > "$S/$MF"
run "$S" "$SQ"
chk "55: a file holding only the removed unterminated record ends empty" '[ "$(out)" = "$SQ" ] && [ -f "$S/$MF" ] && [ ! -s "$S/$MF" ]'
S=$(newstate s56); : > "$S/$MF"
E=(SEN_WATCH_MUTED_HOSTS="hostA:2030-06-20"); run "$S" "$DA" "$SQ"; E=()
chk "56: an empty file stays empty when an env mute is dropped" '[ "$(out)" = "$SQ" ] && grep -qxF "$DA (muted)" "$T/err" && [ -f "$S/$MF" ] && [ ! -s "$S/$MF" ]'

echo "watch-once host mute: $PASS passed, $FAIL failed"
[ "$FAIL" = 0 ]
