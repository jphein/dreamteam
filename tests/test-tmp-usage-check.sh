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
case "$(line)" in *" 9K "*|*": 9K"*) bad "a junk size read as 9K: $(line)" ;; "CHECK tmp-usage-h "*"last 3: 195M 195M 282M"*) ok "junk lines in the samples are skipped" ;; *) bad "junk: $(line)" ;; esac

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
case "$(line)" in "CHECK tmp-usage-h fail · "*"threshold"*) ok "a non-number threshold is a fail line" ;; *) bad "bad threshold: $(line)" ;; esac
run DREAMTEAM_TMP_RISE_N=1 >/dev/null
case "$(line)" in "CHECK tmp-usage-h fail · "*"threshold"*) ok "RISE_N 1 is refused" ;; *) bad "rise n 1: $(line)" ;; esac
run DREAMTEAM_TMP_RISE_WINDOW=x >/dev/null
case "$(line)" in "CHECK tmp-usage-h fail · "*"threshold"*) ok "a non-number window is refused" ;; *) bad "window x: $(line)" ;; esac

# 5. samples it cannot save: at least warn, and the line says so (growth would go unseen)
fresh; dfx 524288 104858 20; run DREAMTEAM_TMP_STATE="$T/df/under-a-file" >/dev/null
case "$(line)" in "CHECK tmp-usage-h warn · "*"NOT SAVED"*) ok "unsaved samples make ok a warn, named" ;; *) bad "unsaved: $(line)" ;; esac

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

# 10. bad argument
DREAMTEAM_CHECKS_DIR="$T/checks" DREAMTEAM_TMP_PATH="$T/tmp" DREAMTEAM_TMP_DF_FILE="$T/df" bash "$S" --nope >/dev/null 2>&1; rc=$?
[ $rc = 22 ] && ok "a bad argument exits 22" || bad "bad arg rc=$rc"

echo "tmp-usage: $pass passed, $fail failed"
[ "$fail" = 0 ]
