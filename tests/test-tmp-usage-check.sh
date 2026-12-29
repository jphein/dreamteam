#!/usr/bin/env bash
# CHECK tmp-usage (scripts/tmp-usage-check.sh): how full a host's /tmp is, from a df answer given as a fixture file
# (DREAMTEAM_TMP_DF_FILE), over a directory of our own (DREAMTEAM_TMP_PATH) whose entries are the "shapes" the line
# names, with its own checks dir. No real /tmp is read or written.
# The check FAILS CLOSED: an answer it cannot read is a fail line, never ok.
set -uo pipefail
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
S="${TMP_USAGE_SCRIPT:-$ROOT/scripts/tmp-usage-check.sh}"
T=$(mktemp -d "${XDG_RUNTIME_DIR:-${TMPDIR:-/tmp}}/test-tmpuse.XXXXXX") || { echo "no temp dir"; exit 1; }
trap 'rm -rf -- "$T"' EXIT
pass=0; fail=0
ok() { echo "PASS: $*"; pass=$((pass + 1)); }
bad() { echo "FAIL: $*"; fail=$((fail + 1)); }
# fixtures made by the tests are 0755: a group-writable samples directory is refused (r2 #1), whatever umask the host has
umask 022
mkdir -p "$T/checks" "$T/tmp"
# the direct calls below (no run) must not write the real samples file either
export DREAMTEAM_TMP_STATE="$T/state/s" XDG_STATE_HOME="$T/xdg"

# df -P shape: header, then "<fs> <1K-blocks> <used> <avail> <cap%> <mount>"
dfx() { printf 'Filesystem 1024-blocks Used Available Capacity Mounted on\ntmpfs %s %s %s %s%% /tmp\n' \
  "$1" "$2" $(($1 - $2)) "$3" > "$T/df"; }
# every run is its own sample: NOW steps 900 s (the timer's 15 min) unless a test sets it; state lives in $T
NOW=1800000000
run() { NOW=$((NOW + 900)); env -u DREAMTEAM_TMP_FAIL_PCT -u DREAMTEAM_TMP_WARN_PCT -u DREAMTEAM_TMP_RISE_N \
  -u DREAMTEAM_TMP_RISE_WINDOW DREAMTEAM_CHECKS_DIR="$T/checks" DREAMTEAM_CHECK_HOST=h DREAMTEAM_TMP_PATH="$T/tmp" \
  DREAMTEAM_TMP_DF_FILE="$T/df" DREAMTEAM_TMP_STATE="$T/state/s" DREAMTEAM_TMP_NOW="$NOW" "$@" bash "$S"; }
fresh() { rm -rf "$T/state"; }   # forget the samples
line() { cat "$T/checks/tmp-usage-h.line" 2>/dev/null; }
# r2 #2 (Sen 10:5x): a run that cannot hold the lock publishes NOTHING and exits 75; stderr says why. pin() puts a
# sentinel where the line goes; unpub() proves the run left it as it was.
SENT="CHECK tmp-usage-h ok · sentinel"
pin() { printf '%s\n' "$SENT" > "$T/checks/tmp-usage-h.line"; }
unpub() { if [ "$1" = 75 ] && [ "$(line)" = "$SENT" ] && grep -qF -- "$2" "$T/err"; then ok "$3: exit 75, nothing published, said"
  else bad "$3: rc=$1 line=$(line) err=$(head -c 300 "$T/err")"; fi; }

# 1. below the warn line: ok, with the numbers
fresh; dfx 524288 104858 20
out=$(run); rc=$?
[ $rc = 0 ] && ok "ok run exits 0" || bad "ok run rc=$rc"
case "$(line)" in "CHECK tmp-usage-h ok · "*"20%"*) ok "20% is ok and the fact says 20%" ;; *) bad "20%: $(line)" ;; esac
[ "$out" = "$(line)" ] && ok "stdout is the published line" || bad "stdout '$out' vs line '$(line)'"

# 2. one sample over 50 is warn, never fail (Sen 12-23, Flow cf9bed6f: 276 -> 309 -> 290 MB was churn);
#    50 is ok, 51 warn, 80 warn, 81 fail (fail is above 80 whatever the trend)
fresh; dfx 524288 262144 50; run >/dev/null
case "$(line)" in "CHECK tmp-usage-h ok · "*) ok "50% is ok (warn is above 50)" ;; *) bad "50%: $(line)" ;; esac
fresh; dfx 524288 267387 51; run >/dev/null; rc=$?
case "$(line)" in "CHECK tmp-usage-h warn · "*"51%"*) ok "51% on one sample is warn" ;; *) bad "51%: $(line)" ;; esac
fresh; dfx 524288 419430 80; run >/dev/null
case "$(line)" in "CHECK tmp-usage-h warn · "*) ok "80% on one sample is warn" ;; *) bad "80%: $(line)" ;; esac
fresh; dfx 524288 424673 81; run >/dev/null; rc=$?
case "$(line)" in "CHECK tmp-usage-h fail · "*"81%"*) ok "81% is fail on one sample" ;; *) bad "81%: $(line)" ;; esac
[ $rc = 0 ] && ok "a published fail line still exits 0" || bad "fail rc=$rc"

# 3. the trend: over 50 and rising at each of 3 samples is fail; Sen's churn shape is warn; rising below 50 is ok
fresh; for u in 288358 314573 340787; do dfx 524288 $u $((u * 100 / 524288)); run >/dev/null; done
case "$(line)" in "CHECK tmp-usage-h fail · "*"last 3: 282M 307M 333M rising"*) ok "over 50 and rising 3 samples is fail, the line shows them" ;; *) bad "rising: $(line)" ;; esac
fresh; for u in 282624 316416 296960; do dfx 524288 $u $((u * 100 / 524288)); run >/dev/null; done
case "$(line)" in *"290M rising"*) bad "churn called rising: $(line)" ;; "CHECK tmp-usage-h warn · "*"last 3: 276M 309M 290M"*) ok "276 -> 309 -> 290 MB (Sen 12-23) is warn, not rising" ;; *) bad "churn: $(line)" ;; esac
fresh; for u in 104858 157286 209716; do dfx 524288 $u $((u * 100 / 524288)); run >/dev/null; done
case "$(line)" in "CHECK tmp-usage-h ok · "*"205M rising"*) ok "rising below 50 is ok (and still says rising)" ;; *) bad "rising low: $(line)" ;; esac
fresh; for u in 288358 314573; do dfx 524288 $u $((u * 100 / 524288)); run >/dev/null; done
case "$(line)" in "CHECK tmp-usage-h warn · "*"last 2:"*) ok "two rising samples are not three: warn" ;; *) bad "two: $(line)" ;; esac
fresh; for u in 314573 314573 314573; do dfx 524288 $u 60; run >/dev/null; done
case "$(line)" in "CHECK tmp-usage-h warn · "*) ok "flat is not rising" ;; *) bad "flat: $(line)" ;; esac
fresh; dfx 524288 288358 55; run >/dev/null; NOW=$((NOW + 3600)); dfx 524288 314573 60; run >/dev/null
dfx 524288 340787 65; run >/dev/null
case "$(line)" in "CHECK tmp-usage-h warn · "*"last 2:"*) ok "a sample older than the window does not count" ;; *) bad "window: $(line)" ;; esac
fresh; for u in 1 2 3 4 5 6; do dfx 524288 $((200000 + u)) 38; run >/dev/null; done
[ "$(wc -l < "$T/state/s")" = 3 ] && ok "the samples file keeps 3" || bad "samples kept: $(wc -l < "$T/state/s")"
printf 'junk\n1 2 3\n%s 9zz\n' "$NOW" >> "$T/state/s"; dfx 524288 288358 55; run >/dev/null
case "$(line)" in *" 9K "*|*": 9K"*) bad "a junk size read as 9K: $(line)" ;; "CHECK tmp-usage-h warn · "*"last 1: 282M (history reset: a damaged line; the trend starts over)"*) ok "junk in the samples resets the history, named, warn (r1 #3)" ;; *) bad "junk: $(line)" ;; esac

# 4. thresholds from the environment
fresh; dfx 524288 104858 20; run DREAMTEAM_TMP_FAIL_PCT=15 DREAMTEAM_TMP_WARN_PCT=10 >/dev/null
case "$(line)" in "CHECK tmp-usage-h fail · "*) ok "fail threshold from env" ;; *) bad "env fail: $(line)" ;; esac
fresh; run DREAMTEAM_TMP_WARN_PCT=10 >/dev/null
case "$(line)" in "CHECK tmp-usage-h warn · "*) ok "warn threshold from env" ;; *) bad "env warn: $(line)" ;; esac
fresh; for u in 104858 157286 209716; do dfx 524288 $u $((u * 100 / 524288)); run DREAMTEAM_TMP_WARN_PCT=10 >/dev/null; done
case "$(line)" in "CHECK tmp-usage-h fail · "*) ok "rising over an env warn line is fail" ;; *) bad "env rising: $(line)" ;; esac
fresh; for u in 288358 314573; do dfx 524288 $u $((u * 100 / 524288)); run DREAMTEAM_TMP_RISE_N=2 >/dev/null; done
case "$(line)" in "CHECK tmp-usage-h fail · "*) ok "RISE_N from env" ;; *) bad "env rise n: $(line)" ;; esac
run DREAMTEAM_TMP_FAIL_PCT=abc >/dev/null
case "$(line)" in "CHECK tmp-usage-h fail · "*"threshold is not a whole number"*) ok "a non-number threshold is a fail line" ;; *) bad "bad threshold: $(line)" ;; esac
run DREAMTEAM_TMP_WARN_PCT=-5 >/dev/null
case "$(line)" in "CHECK tmp-usage-h fail · "*"threshold is not a whole number"*) ok "a negative threshold is not a whole number" ;; *) bad "negative: $(line)" ;; esac
run DREAMTEAM_TMP_RISE_N=1 >/dev/null
case "$(line)" in "CHECK tmp-usage-h fail · "*"threshold"*) ok "RISE_N 1 is refused" ;; *) bad "rise n 1: $(line)" ;; esac
run DREAMTEAM_TMP_RISE_WINDOW=x >/dev/null
case "$(line)" in "CHECK tmp-usage-h fail · "*"threshold is not a whole number"*) ok "a non-number window is refused" ;; *) bad "window x: $(line)" ;; esac

# 5. no directory the samples can live in: no lock either, so nothing is measured or published: exit 75 (r2 #2)
fresh; dfx 524288 104858 20; pin; run DREAMTEAM_TMP_STATE="$T/df/under-a-file" >/dev/null 2>"$T/err"; rc=$?
unpub $rc "missing or not a directory" "no directory for the samples (so no lock)"

# 6. the shapes, by SIZE (its own du), each with its count: many tiny entries lose to one big one
rm -rf "$T/tmp"; mkdir -p "$T/tmp"
for i in 1 2 3 4 5; do mkdir "$T/tmp/tmp.ab${i}cdEFgh"; done
for i in 1 2 3; do mkdir "$T/tmp/tc-ledger-x${i}Y9zQ"; done
head -c 307200 /dev/zero > "$T/tmp/events-bundle-1234.json"; touch "$T/tmp/events-bundle-99887.json"
mkdir "$T/tmp/big-x7Kq2"; head -c 102400 /dev/zero > "$T/tmp/big-x7Kq2/inner"
fresh; dfx 524288 314573 60; run >/dev/null
l=$(line)
case "$l" in *"11 entries"*) ok "entry count" ;; *) bad "count: $l" ;; esac
case "$l" in *"biggest: events-bundle-* 30"?"K (2), big-* "*"K (1), tmp.* "*"K (5)"*) ok "shapes biggest by size first, counts beside" ;; *) bad "shapes: $l" ;; esac
case "$l" in *"du sees 4"[0-9][0-9]"K)"*) ok "the fact says what du sees" ;; *) bad "du sees: $l" ;; esac
case "$l" in *"tc-ledger"*) bad "a 4th shape: $l" ;; *) ok "three shapes only" ;; esac
case "$l" in *" · "*" · "*" · "*) bad "a 4th segment: $l" ;; *) ok "exactly three segments" ;; esac

# 7. fail closed: no df answer, a garbled answer, a missing path
rm -f "$T/df"; run >/dev/null
case "$(line)" in "CHECK tmp-usage-h fail · "*) ok "no df answer is fail" ;; *) bad "no df: $(line)" ;; esac
printf 'garbage\n' > "$T/df"; run >/dev/null
case "$(line)" in "CHECK tmp-usage-h fail · "*) ok "garbled df is fail" ;; *) bad "garbled: $(line)" ;; esac
printf 'Filesystem 1024-blocks Used Available Capacity Mounted on\ntmpfs 524288 104858 419430 - /tmp\n' > "$T/df"; run >/dev/null
case "$(line)" in "CHECK tmp-usage-h fail · "*) ok "a capacity that is not a number is fail" ;; *) bad "capacity '-': $(line)" ;; esac
dfx 524288 104858 20; DREAMTEAM_CHECKS_DIR="$T/checks" DREAMTEAM_CHECK_HOST=h DREAMTEAM_TMP_PATH="$T/nope" \
  DREAMTEAM_TMP_DF_FILE="$T/df" bash "$S" >/dev/null
case "$(line)" in "CHECK tmp-usage-h fail · "*) ok "a missing path is fail" ;; *) bad "missing path: $(line)" ;; esac

# 8. name per host: tmp-usage-<host> (check_name; the lead host alone drops the suffix)
dfx 524288 104858 20
DREAMTEAM_CHECKS_DIR="$T/checks" DREAMTEAM_CHECK_HOST=otherhost DREAMTEAM_TMP_PATH="$T/tmp" DREAMTEAM_TMP_DF_FILE="$T/df" bash "$S" >/dev/null
[ -f "$T/checks/tmp-usage-otherhost.line" ] && ok "named tmp-usage-otherhost on otherhost" || bad "no tmp-usage-otherhost.line"

# 9. the run leaves nothing in TMPDIR
before=$(ls -A "$T/tmp" | wc -l); TMPDIR="$T/tmp" run >/dev/null; after=$(ls -A "$T/tmp" | wc -l)
[ "$before" = "$after" ] && ok "the check leaves no temp entry" || bad "temp entries $before -> $after"

# 11. xreview #625 r1 #4: thresholds in range and in order, a window of at least a minute
for kv in "DREAMTEAM_TMP_FAIL_PCT=999 DREAMTEAM_TMP_WARN_PCT=998" "DREAMTEAM_TMP_FAIL_PCT=101" \
          "DREAMTEAM_TMP_WARN_PCT=90" "DREAMTEAM_TMP_WARN_PCT=80" "DREAMTEAM_TMP_FAIL_PCT=0 DREAMTEAM_TMP_WARN_PCT=0" \
          "DREAMTEAM_TMP_RISE_WINDOW=0" "DREAMTEAM_TMP_RISE_WINDOW=59"; do
  fresh; dfx 524288 524288 100
  # shellcheck disable=SC2086
  run $kv >/dev/null
  case "$(line)" in "CHECK tmp-usage-h fail · "*"out of range"*) ok "refused: $kv" ;; *) bad "range [$kv]: $(line)" ;; esac
done
fresh; dfx 524288 104858 20; run DREAMTEAM_TMP_FAIL_PCT=100 DREAMTEAM_TMP_WARN_PCT=0 DREAMTEAM_TMP_RISE_WINDOW=60 >/dev/null
case "$(line)" in "CHECK tmp-usage-h warn · "*) ok "the edges are accepted: FAIL 100, WARN 0, window 60" ;; *) bad "edges: $(line)" ;; esac
fresh; dfx 524288 104858 20; run DREAMTEAM_TMP_FAIL_PCT=080 DREAMTEAM_TMP_WARN_PCT=050 >/dev/null
case "$(line)" in "CHECK tmp-usage-h ok · "*) ok "a leading zero is decimal, not octal" ;; *) bad "octal: $(line)" ;; esac
# 010 and 011 are valid octal (8 and 9), so read as octal they pass quietly; at 9% that is warn, as decimal it is ok
fresh; dfx 524288 47186 9; run DREAMTEAM_TMP_FAIL_PCT=011 DREAMTEAM_TMP_WARN_PCT=010 >/dev/null
case "$(line)" in "CHECK tmp-usage-h ok · "*) ok "010/011 are ten and eleven, not eight and nine" ;; *) bad "octal 010: $(line)" ;; esac

# 12. r1 #3: history that cannot be trusted is reset and named, at least warn; a clock step either way is visible
fresh; dfx 524288 104858 20; run >/dev/null; NOW=$((NOW - 5000)); run >/dev/null
case "$(line)" in "CHECK tmp-usage-h warn · "*"history reset: a sample after now: the clock stepped back"*) ok "a backward clock step resets, named, warn" ;; *) bad "clock back: $(line)" ;; esac
run >/dev/null
case "$(line)" in "CHECK tmp-usage-h ok · "*"last 2:"*) ok "the next run starts a clean history again" ;; *) bad "after reset: $(line)" ;; esac
fresh; mkdir -p "$T/state"; printf '%s 1\n%s 2\n' $((NOW + 100)) $((NOW + 50)) > "$T/state/s"; NOW=$((NOW + 1000)); dfx 524288 104858 20
DREAMTEAM_TMP_NOW=$NOW env DREAMTEAM_CHECKS_DIR="$T/checks" DREAMTEAM_CHECK_HOST=h DREAMTEAM_TMP_PATH="$T/tmp" \
  DREAMTEAM_TMP_DF_FILE="$T/df" DREAMTEAM_TMP_STATE="$T/state/s" bash "$S" >/dev/null
case "$(line)" in "CHECK tmp-usage-h warn · "*"history reset: timestamps out of order"*) ok "timestamps out of order reset, named" ;; *) bad "order: $(line)" ;; esac
fresh; for u in 1 2; do dfx 524288 104858 20; run >/dev/null; done; NOW=$((NOW + 90000)); run >/dev/null
case "$(line)" in "CHECK tmp-usage-h ok · "*"last 1: "*"(2 older than the 3600 s window dropped)"*) ok "a forward step (or a gap) is named with the count dropped" ;; *) bad "forward: $(line)" ;; esac
fresh; mkdir -p "$T/state"; printf '%s 100\n' "$((NOW + 900))" > "$T/state/s"; dfx 524288 288358 55; run >/dev/null
case "$(line)" in *"history reset"*) bad "a sample at this very second is not damage: $(line)" ;; "CHECK tmp-usage-h warn · "*"last 1: 282M"*) ok "a sample at this very second is replaced by this run's" ;; *) bad "same second: $(line)" ;; esac
fresh; mkdir -p "$T/state"; printf '%s 1\n' "$NOW" > "$T/state/s"; chmod 000 "$T/state/s"; dfx 524288 104858 20
if [ -r "$T/state/s" ]; then ok "unreadable samples: skipped (running as root)"; else
  run >/dev/null
  case "$(line)" in "CHECK tmp-usage-h warn · "*"history reset: unreadable"*) ok "an unreadable samples file resets, named" ;; *) bad "unreadable: $(line)" ;; esac
fi
chmod 600 "$T/state/s" 2>/dev/null

# 13. r1 #1: the samples are written only into a directory of our own nobody else can write, never through a link
fresh; mkdir -p "$T/state"; printf 'keep\n' > "$T/victim"; ln -s "$T/victim" "$T/state/s"; dfx 524288 104858 20; run >/dev/null
[ "$(cat "$T/victim")" = keep ] && [ -L "$T/state/s" ] && ok "a link at the samples path: the target untouched" || bad "link followed: $(cat "$T/victim")"
case "$(line)" in "CHECK tmp-usage-h warn · "*"NOT SAVED"*"not a regular file"*) ok "a link at the samples path is named, warn" ;; *) bad "link: $(line)" ;; esac
fresh; mkdir -p "$T/state/s"; run >/dev/null
[ -d "$T/state/s" ] && [ -z "$(ls -A "$T/state/s")" ] && ok "a directory at the samples path: nothing written into it" || bad "dir: $(ls -A "$T/state/s")"
case "$(line)" in "CHECK tmp-usage-h warn · "*"NOT SAVED"*) ok "a directory at the samples path: warn, named" ;; *) bad "dir line: $(line)" ;; esac
fresh; mkdir -p "$T/state"; chmod 777 "$T/state"; pin; run >/dev/null 2>"$T/err"; rc=$?
[ ! -e "$T/state/s" ] && ok "a world-writable directory: no samples written" || bad "wrote into a 777 dir"
unpub $rc "others can write it" "a world-writable directory"
chmod 700 "$T/state"
fresh; mkdir -p "$T/real"; ln -s "$T/real" "$T/state"; run >/dev/null
[ -z "$(ls -A "$T/real")" ] && ok "a linked directory: nothing written through it" || bad "wrote through a dir link"
rm -f "$T/state"
fresh; mkdir -p "$T/state"; printf 'x\n' > "$T/victim2"; ln -s "$T/victim2" "$T/state/.s.AAAAAA"; mkfifo "$T/state/.s.BBBBBB"
dfx 524288 104858 20; timeout 20 bash -c "$(declare -f run); NOW=$NOW; T=$T; S=$S; run" >/dev/null; rc=$?
[ $rc -ne 124 ] && [ "$(cat "$T/victim2")" = x ] && [ -L "$T/state/.s.AAAAAA" ] && [ -s "$T/state/s" ] \
  && ok "planted temp names (a link, a FIFO) are neither followed nor waited on; the samples are saved" || bad "planted: rc=$rc"
fresh; mkdir -p "$T/state"; printf 'stale\n' > "$T/state/.s.Q1w2E3"; run >/dev/null
[ ! -e "$T/state/.s.Q1w2E3" ] && ok "a temp left by a killed run is removed" || bad "stale temp kept"
fresh; run >/dev/null; m=$(stat -c %a "$T/state")
[ "$m" = 700 ] && ok "the samples directory is made 0700" || bad "mode $m"

# 14. r1 #2: one run at a time; a run that cannot get the lock publishes nothing and exits 75
fresh; dfx 524288 104858 20; run >/dev/null; before=$(line); exec 7>> "$T/state/s.lock"; flock 7
NOW=$((NOW + 900)); timeout 60 env DREAMTEAM_TMP_LOCK_WAIT=2 DREAMTEAM_CHECKS_DIR="$T/checks" DREAMTEAM_CHECK_HOST=h DREAMTEAM_TMP_PATH="$T/tmp" \
  DREAMTEAM_TMP_DF_FILE="$T/df" DREAMTEAM_TMP_STATE="$T/state/s" DREAMTEAM_TMP_NOW="$NOW" bash "$S" >/dev/null 2>"$T/err"; rc=$?
exec 7>&-
[ $rc = 75 ] && [ "$(line)" = "$before" ] && grep -q "another run held the lock" "$T/err" \
  && ok "a held lock: exit 75, nothing published, said on stderr" || bad "lock: rc=$rc $(line)"
grep -c . "$T/state/s" | grep -qx 1 && ok "a held lock: the samples untouched" || bad "lock samples: $(cat "$T/state/s")"
# six runs at once on the real clock (read after the lock): every one publishes, none resets the history, and the
# samples stay whole and in order
fresh; dfx 524288 104858 20; mkdir -p "$T/par"
for i in 1 2 3 4 5 6; do env DREAMTEAM_CHECKS_DIR="$T/checks" DREAMTEAM_CHECK_HOST=h DREAMTEAM_TMP_PATH="$T/tmp" \
  DREAMTEAM_TMP_DF_FILE="$T/df" DREAMTEAM_TMP_STATE="$T/state/s" bash "$S" > "$T/par/$i" 2>&1 & done; wait
cat "$T/par"/* | grep -q "history reset" && bad "a concurrent run reset the history: $(cat "$T/par"/*)" || ok "six runs at once: no history reset"
[ "$(cat "$T/par"/* | grep -c '^CHECK tmp-usage-h ok ')" = 6 ] && ok "six runs at once: six ok lines" || bad "par lines: $(cat "$T/par"/*)"
awk 'NF != 2 || $1 !~ /^[0-9]+$/ || $2 !~ /^[0-9]+$/ || (NR > 1 && $1 <= p) { b = 1 } { p = $1 } END { exit b }' "$T/state/s" \
  && ok "six runs at once: the samples whole, strictly in order" || bad "concurrent samples: $(cat "$T/state/s")"

# 15. r1 #5: names from any local user: newlines, tabs, escapes and very long names never reach the line raw
rm -rf "$T/tmp"; mkdir -p "$T/tmp"
head -c 204800 /dev/zero > "$T/tmp/evil"$'\n'"forged ok"; head -c 102400 /dev/zero > "$T/tmp/tab"$'\t'"99999"$'\t'"x"
head -c 51200 /dev/zero > "$T/tmp/esc"$'\e'"[31mred"; touch "$T/tmp/$(printf 'L%.0s' $(seq 200))"
fresh; dfx 524288 104858 20; run >/dev/null; l=$(line)
[ "$(wc -l < "$T/checks/tmp-usage-h.line")" = 1 ] && ok "a newline in a name never splits the line" || bad "lines: $(wc -l < "$T/checks/tmp-usage-h.line")"
case "$l" in *$'\e'*|*$'\t'*) bad "a control byte reached the line" ;; *) ok "no control byte on the line" ;; esac
case "$l" in *"4 entries"*) ok "4 entries, a newline name counted once" ;; *) bad "count: $l" ;; esac
case "$l" in *"biggest: evil?forged ok 20"?"K (1), * 15"?"K (2), "*) ok "the newline name is one entry with its own size; the tab name's 99999 is not read as a size" ;; *) bad "evil/tab: $l" ;; esac
case "$l" in *"$(printf 'L%.0s' $(seq 40))"*) bad "a 200-character name not cut: $l" ;; *) ok "a long name is cut on the line" ;; esac

# 16. r1 #6: du's exit is read: a timeout or an unreadable entry marks the sizes partial
mkdir -p "$T/bin"; printf '#!/bin/sh\nexit 124\n' > "$T/bin/timeout"; chmod +x "$T/bin/timeout"
fresh; dfx 524288 104858 20; PATH="$T/bin:$PATH" run >/dev/null
case "$(line)" in *"du timed out after 60 s: sizes PARTIAL"*) ok "a du timeout is named" ;; *) bad "timeout: $(line)" ;; esac
rm -f "$T/bin/timeout"; mkdir -p "$T/tmp/locked"; touch "$T/tmp/locked/x"; chmod 000 "$T/tmp/locked"
fresh; run >/dev/null
if [ -r "$T/tmp/locked" ]; then ok "unreadable entry: skipped (running as root)"; else
  case "$(line)" in *"du rc 1: entries it could not read are not counted; biggest of what du read: "*) ok "an unreadable entry: du's rc named, biggest qualified" ;; *) bad "du rc: $(line)" ;; esac
fi
chmod 700 "$T/tmp/locked"; rm -rf "$T/tmp/locked"
fresh; run >/dev/null
case "$(line)" in *"du rc"*|*"PARTIAL"*|*"of what du read"*) bad "a clean du marked partial: $(line)" ;; *"biggest: "*) ok "a clean du is not marked" ;; *) bad "clean du: $(line)" ;; esac

# 17. r2 #1: the samples' directory and every directory above it are root's or ours and nobody else can write them
#     (a group of our own name is not proof the group is private; a sticky directory may be others'-writable, since
#     it keeps them from renaming what is ours), and no link on the way. r2 #2: without that directory there is no
#     lock, and without the lock nothing is measured or published (exit 75, stderr says why).
fresh; mkdir -p "$T/state"; chmod 770 "$T/state"; dfx 524288 104858 20; pin; run >/dev/null 2>"$T/err"; rc=$?
[ ! -e "$T/state/s" ] && ok "a group-writable directory (even our own group's name): no samples written" || bad "wrote into a 770 dir"
unpub $rc "others can write it" "a group-writable directory"
chmod 1777 "$T/state"; pin; run >/dev/null 2>"$T/err"; rc=$?
unpub $rc "others can write it" "a sticky world-writable samples directory itself"
chmod 700 "$T/state"
pin; run DREAMTEAM_TMP_STATE=/proc/tmp-usage-samples >/dev/null 2>"$T/err"; rc=$?
unpub $rc "/proc is not this user's own" "a directory that is root's"
mkdir -p "$T/open/st"; chmod 700 "$T/open/st"; chmod 777 "$T/open"; pin; run DREAMTEAM_TMP_STATE="$T/open/st/s" >/dev/null 2>"$T/err"; rc=$?
[ ! -e "$T/open/st/s" ] && ok "a directory of ours under a world-writable parent: no samples written" || bad "wrote under a 777 parent"
unpub $rc "$T/open : others can write it" "a world-writable parent, named"
chmod 755 "$T/open"
mkdir -p "$T/sticky"; chmod 1777 "$T/sticky"; run DREAMTEAM_TMP_STATE="$T/sticky/st/s" >/dev/null
[ -s "$T/sticky/st/s" ] && [ "$(stat -c %a "$T/sticky/st")" = 700 ] && ok "under a sticky world-writable parent (like /tmp): saved, 0700" || bad "sticky: $(ls -la "$T/sticky/st" 2>&1)"
case "$(line)" in "CHECK tmp-usage-h ok · "*) ok "a sticky parent is trusted" ;; *) bad "sticky line: $(line)" ;; esac
mkdir -p "$T/realp"; ln -s "$T/realp" "$T/lnk"; pin; run DREAMTEAM_TMP_STATE="$T/lnk/st/s" >/dev/null 2>"$T/err"; rc=$?
[ ! -e "$T/realp/st" ] && ok "a link above the directory: nothing written or made through it (not even st, r3 #2)" || bad "made or wrote through a parent link: $(ls -la "$T/realp" 2>&1 | tail -n +2)"
unpub $rc "goes through a link" "a link above the directory"
# r4 #1: a link planted at a MISSING component after it was found missing and before it is made (another user, in a
# sticky /tmp). A stub mkdir plays that user deterministically: on the first call it plants $T/race -> $T/victim4, then
# runs the real mkdir. Nothing may be made inside the victim, and the run refuses: 75, unpublished, the link named.
mkdir -p "$T/plant" "$T/victim4"; RM=$(command -v mkdir)
printf '#!/bin/sh\n[ -e "%s/planted" ] || { : > "%s/planted"; ln -s "%s" "%s"; }\nexec "%s" "$@"\n' \
  "$T/plant" "$T/plant" "$T/victim4" "$T/race" "$RM" > "$T/plant/mkdir"; chmod +x "$T/plant/mkdir"
pin; PATH="$T/plant:$PATH" run DREAMTEAM_TMP_STATE="$T/race/st/s" >/dev/null 2>"$T/err"; rc=$?
[ -e "$T/plant/planted" ] && [ -z "$(ls -A "$T/victim4")" ] && ok "a link planted at a missing component before it is made: nothing made through it (r4 #1)" \
  || bad "race: planted=$([ -e "$T/plant/planted" ] && echo y || echo n) victim [$(ls -A "$T/victim4")]"
unpub $rc "goes through a link ($T/race)" "a link planted at a missing component"
rm -f -- "$T/race"
# r3 #1: a path whose walk and whose use differ. "hop/../state3" walks as state3 but is opened through hop, which another
# user could swap for a link (sticky /tmp lets them replace their own hop). Only a plain absolute path is used: refused.
fresh; dfx 524288 104858 20; mkdir -p "$T/hop" "$T/state3"; chmod 700 "$T/state3"; pin
run DREAMTEAM_TMP_STATE="$T/hop/../state3/s" >/dev/null 2>"$T/err"; rc=$?
[ ! -e "$T/state3/s" ] && [ ! -e "$T/state3/s.lock" ] && ok "a path with ..: nothing opened or written (r3 #1)" || bad "used a .. path: $(ls -a "$T/state3")"
unpub $rc "not a plain absolute path" "a path with .. in it"
pin; run DREAMTEAM_TMP_STATE="$T/./state3/s" >/dev/null 2>"$T/err"; rc=$?
unpub $rc "not a plain absolute path" "a path with . in it"
pin; run DREAMTEAM_TMP_STATE="$T//state3/s" >/dev/null 2>"$T/err"; rc=$?
unpub $rc "not a plain absolute path" "a path with an empty component"
pin; ( cd "$T" && run DREAMTEAM_TMP_STATE="state3/s" ) >/dev/null 2>"$T/err"; rc=$?
unpub $rc "not a plain absolute path" "a relative path"
run DREAMTEAM_TMP_STATE="$T/state3/s" >/dev/null
[ -s "$T/state3/s" ] && ok "the same directory by its plain path: saved (the refusals were the path's shape)" || bad "plain state3 not saved"
# the directory cannot be made (its parent is ours, trusted, but not writable): the walk names the directory it could
# not make and stops there, before any lock is opened (r3 mutant 'a missing dir passes the walk'; since r4 the walk
# makes each directory itself, so the reason names that). Root can make it anyway, so the case needs a non-root run.
if [ "$(id -u)" != 0 ]; then
  mkdir -p "$T/ro"; chmod 500 "$T/ro"; pin; run DREAMTEAM_TMP_STATE="$T/ro/st/s" >/dev/null 2>"$T/err"; rc=$?
  chmod 700 "$T/ro"
  unpub $rc "its directory $T/ro/st is missing or not a directory ($T/ro/st cannot be made)" "a directory that cannot be made"
fi

# 18. r2 #2: a lock that is not a regular file is neither opened (a FIFO would block before flock's wait) nor followed
fresh; mkdir -p "$T/state"; chmod 700 "$T/state"; mkfifo "$T/state/s.lock"; pin
timeout 20 bash -c "$(declare -f run); NOW=$NOW; T=$T; S=$S; run" >/dev/null 2>"$T/err"; rc=$?
[ $rc -ne 124 ] && [ -p "$T/state/s.lock" ] && [ ! -e "$T/state/s" ] && ok "a FIFO lock: not waited on, nothing saved" || bad "fifo lock: rc=$rc"
unpub $rc "is not a regular file" "a FIFO lock"
fresh; mkdir -p "$T/state"; chmod 700 "$T/state"; printf 'keep\n' > "$T/victim3"; ln -s "$T/victim3" "$T/state/s.lock"; pin; run >/dev/null 2>"$T/err"; rc=$?
[ "$(cat "$T/victim3")" = keep ] && [ ! -e "$T/state/s" ] && ok "a linked lock: target untouched, nothing saved" || bad "linked lock: $(cat "$T/victim3")"
unpub $rc "is not a regular file" "a linked lock (no unlocked publish)"

# 19. r2 #3: sizes join on the raw names; only the shown shape is escaped, so two names that escape alike count once each
rm -rf "$T/tmp"; mkdir -p "$T/tmp"
head -c 102400 /dev/zero > "$T/tmp/writer"$'\n'"log"; head -c 102400 /dev/zero > "$T/tmp/writer?log"
fresh; dfx 524288 104858 20; run >/dev/null; l=$(line)
case "$l" in *"biggest: writer?log 20"?"K (2)"*) ok "two names that escape alike: 200K (2), not 400K" ;; *) bad "collision: $l" ;; esac
case "$l" in *"du sees 20"?"K)"*) ok "collision: du sees 200K" ;; *) bad "collision du sees: $l" ;; esac

# 11. what the biggest shape holds (Sen 2026-12-29 10:17): tmp* names no writer, the files inside its dirs do.
# Two leaking writers under one shape, one big and few, one small and many; a third signature with 3+ files gets +~;
# the biggest signature by SIZE is named first, each with its count; a shape that is not the top one is not opened.
rm -rf "$T/tmp"; mkdir -p "$T/tmp"
for i in 1 2; do d="$T/tmp/tmpbig0000$i"; mkdir "$d"; head -c 204800 /dev/zero > "$d/f.md"; echo '{}' > "$d/e.json"; done
for i in 1 2 3 4; do d="$T/tmp/tmpsml0000$i"; mkdir "$d"; echo x > "$d/next.sh"; done
d="$T/tmp/tmpmany0001"; mkdir "$d"; for f in a b c; do echo x > "$d/$f"; done
mkdir "$T/tmp/tmpempt0001"
mkdir "$T/tmp/other-x7Kq2"; head -c 20480 /dev/zero > "$T/tmp/other-x7Kq2/zz.secret-name"
fresh; dfx 524288 104858 20; run >/dev/null; l=$(line)
case "$l" in *"biggest: tmp* "*"(8), "*) ok "holds: the shape is tmp* with its 8 entries" ;; *) bad "holds shape: $l" ;; esac
case "$l" in *"; tmp* holds: e.json+f.md 40"?"K (2), next.sh "*"K (4) · "*) ok "holds: the two biggest signatures by size, counts beside" ;; *) bad "holds: $l" ;; esac
case "$l" in *"a+b+~"*|*"(empty)"*) bad "holds: a third signature named: $l" ;; *) ok "holds: two signatures only" ;; esac
case "$l" in *"zz.secret-name"*) bad "holds: a shape that is not the top one was opened: $l" ;; *) ok "holds: only the top shape is opened" ;; esac
rm -rf "$T/tmp/tmpbig00001" "$T/tmp/tmpbig00002" "$T/tmp/tmpsml0000"* "$T/tmp/other-x7Kq2"
fresh; run >/dev/null; l=$(line)
case "$l" in *"tmp* holds: a+b+~ "*"(1), (empty) "*"(1)"*) ok "holds: 3+ names end +~, an empty dir is (empty)" ;; *) bad "holds +~/empty: $l" ;; esac
rm -rf "$T/tmp"; mkdir -p "$T/tmp"; head -c 102400 /dev/zero > "$T/tmp/plain.log"
fresh; run >/dev/null; l=$(line)
case "$l" in *"plain.log holds: (file) "*"(1)"*) ok "holds: a file entry is (file)" ;; *) bad "holds file: $l" ;; esac

# 10. bad argument
DREAMTEAM_CHECKS_DIR="$T/checks" DREAMTEAM_TMP_PATH="$T/tmp" DREAMTEAM_TMP_DF_FILE="$T/df" bash "$S" --nope >/dev/null 2>&1; rc=$?
[ $rc = 22 ] && ok "a bad argument exits 22" || bad "bad arg rc=$rc"

echo "tmp-usage: $pass passed, $fail failed"
[ "$fail" = 0 ]
