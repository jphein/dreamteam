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

# df -P shape: header, then "<fs> <1K-blocks> <used> <avail> <cap%> <mount>"
dfx() { printf 'Filesystem 1024-blocks Used Available Capacity Mounted on\ntmpfs %s %s %s %s%% /tmp\n' \
  "$1" "$2" $(($1 - $2)) "$3" > "$T/df"; }
run() { env -u DREAMTEAM_TMP_FAIL_PCT -u DREAMTEAM_TMP_WARN_PCT DREAMTEAM_CHECKS_DIR="$T/checks" \
  DREAMTEAM_CHECK_HOST=h DREAMTEAM_TMP_PATH="$T/tmp" DREAMTEAM_TMP_DF_FILE="$T/df" "$@" bash "$S"; }
line() { cat "$T/checks/tmp-usage-h.line" 2>/dev/null; }

# 1. below the warn line: ok, with the numbers
dfx 524288 104858 20
out=$(run); rc=$?
[ $rc = 0 ] && ok "ok run exits 0" || bad "ok run rc=$rc"
case "$(line)" in "CHECK tmp-usage-h ok · "*"20%"*) ok "20% is ok and the fact says 20%" ;; *) bad "20%: $(line)" ;; esac
[ "$out" = "$(line)" ] && ok "stdout is the published line" || bad "stdout '$out' vs line '$(line)'"

# 2. the fail line is ABOVE 50 (the lead, 12-20): 50 is warn, 51 is fail
dfx 524288 262144 50
run >/dev/null
case "$(line)" in "CHECK tmp-usage-h warn · "*) ok "50% is warn (fail is above 50)" ;; *) bad "50%: $(line)" ;; esac
dfx 524288 267387 51
run >/dev/null; rc=$?
case "$(line)" in "CHECK tmp-usage-h fail · "*"51%"*) ok "51% is fail" ;; *) bad "51%: $(line)" ;; esac
[ $rc = 0 ] && ok "a published fail line still exits 0" || bad "fail rc=$rc"

# 3. warn starts above 40: 40 ok, 41 warn
dfx 524288 209716 40; run >/dev/null
case "$(line)" in "CHECK tmp-usage-h ok · "*) ok "40% is ok" ;; *) bad "40%: $(line)" ;; esac
dfx 524288 214958 41; run >/dev/null
case "$(line)" in "CHECK tmp-usage-h warn · "*) ok "41% is warn" ;; *) bad "41%: $(line)" ;; esac

# 4. thresholds from the environment
dfx 524288 104858 20; run DREAMTEAM_TMP_FAIL_PCT=15 DREAMTEAM_TMP_WARN_PCT=10 >/dev/null
case "$(line)" in "CHECK tmp-usage-h fail · "*) ok "fail threshold from env" ;; *) bad "env fail: $(line)" ;; esac
run DREAMTEAM_TMP_FAIL_PCT=abc >/dev/null
case "$(line)" in "CHECK tmp-usage-h fail · "*"threshold"*) ok "a non-number threshold is a fail line" ;; *) bad "bad threshold: $(line)" ;; esac

# 5. the shapes: entry count and the biggest name shapes, so the next writer is named by the line itself
rm -rf "$T/tmp"; mkdir -p "$T/tmp"
for i in 1 2 3 4 5; do mkdir "$T/tmp/tmp.ab${i}cdEFgh"; done
for i in 1 2 3; do mkdir "$T/tmp/tc-ledger-x${i}Y9zQ"; done
touch "$T/tmp/events-bundle-1234.json" "$T/tmp/events-bundle-99887.json"
dfx 524288 314573 60; run >/dev/null
l=$(line)
case "$l" in *"10 entries"*) ok "entry count" ;; *) bad "count: $l" ;; esac
case "$l" in *"tmp.* 5"*"tc-ledger-* 3"*"events-bundle-* 2"*) ok "shapes biggest first" ;; *) bad "shapes: $l" ;; esac
case "$l" in *" · "*" · "*" · "*) bad "a 4th segment: $l" ;; *) ok "exactly three segments" ;; esac

# 6. fail closed: no df answer, a garbled answer, a missing path
rm -f "$T/df"; run >/dev/null
case "$(line)" in "CHECK tmp-usage-h fail · "*) ok "no df answer is fail" ;; *) bad "no df: $(line)" ;; esac
printf 'garbage\n' > "$T/df"; run >/dev/null
case "$(line)" in "CHECK tmp-usage-h fail · "*) ok "garbled df is fail" ;; *) bad "garbled: $(line)" ;; esac
printf 'Filesystem 1024-blocks Used Available Capacity Mounted on\ntmpfs 524288 104858 419430 - /tmp\n' > "$T/df"; run >/dev/null
case "$(line)" in "CHECK tmp-usage-h fail · "*) ok "a capacity that is not a number is fail" ;; *) bad "capacity '-': $(line)" ;; esac
dfx 524288 104858 20; DREAMTEAM_CHECKS_DIR="$T/checks" DREAMTEAM_CHECK_HOST=h DREAMTEAM_TMP_PATH="$T/nope" \
  DREAMTEAM_TMP_DF_FILE="$T/df" bash "$S" >/dev/null
case "$(line)" in "CHECK tmp-usage-h fail · "*) ok "a missing path is fail" ;; *) bad "missing path: $(line)" ;; esac

# 7. name per host: tmp-usage-<host> (check_name; the lead host alone drops the suffix)
dfx 524288 104858 20
DREAMTEAM_CHECKS_DIR="$T/checks" DREAMTEAM_CHECK_HOST=otherhost DREAMTEAM_TMP_PATH="$T/tmp" DREAMTEAM_TMP_DF_FILE="$T/df" bash "$S" >/dev/null
[ -f "$T/checks/tmp-usage-otherhost.line" ] && ok "named tmp-usage-otherhost on otherhost" || bad "no tmp-usage-otherhost.line"

# 8. the run leaves nothing in TMPDIR
before=$(ls -A "$T/tmp" | wc -l); TMPDIR="$T/tmp" run >/dev/null; after=$(ls -A "$T/tmp" | wc -l)
[ "$before" = "$after" ] && ok "the check leaves no temp entry" || bad "temp entries $before -> $after"

# 9. bad argument
DREAMTEAM_CHECKS_DIR="$T/checks" DREAMTEAM_TMP_PATH="$T/tmp" DREAMTEAM_TMP_DF_FILE="$T/df" bash "$S" --nope >/dev/null 2>&1; rc=$?
[ $rc = 22 ] && ok "a bad argument exits 22" || bad "bad arg rc=$rc"

echo "tmp-usage: $pass passed, $fail failed"
[ "$fail" = 0 ]
