#!/usr/bin/env bash
# dreamteam - tests/test-sen-watch-check-fail.sh: sen-watch prints each NEW CHECK fail state once.
# Friction a30cd43/3e8416e: a lane-liveness fail ran 17 h and nobody saw it. The logic is scripts/lib/check-fail-dedupe.py
# (stdin lines + a state file), run by scripts/lib/check-fail-follow.sh, started by sen-watch.sh. Hermetic: lines come
# from files/printf, state in a temp dir; no journal, no other sen-watch child.
# Run standalone:  bash tests/test-sen-watch-check-fail.sh
set -uo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
D="$ROOT/scripts/lib/check-fail-dedupe.py"; F="$ROOT/scripts/lib/check-fail-follow.sh"; W="$ROOT/scripts/sen-watch.sh"
TMP="$(mktemp -d)" || exit 1; trap 'rm -rf "${TMP:?}"' EXIT
PASS=0; FAIL=0
pass() { echo "PASS: $1"; PASS=$((PASS + 1)); }
fail() { echo "FAIL: $1"; FAIL=$((FAIL + 1)); }
S="$TMP/state.json"
feed() { python3 -I "$D" "$S" 2>"$TMP/err"; }   # stdin -> stdout
eq() { [ "$2" = "$3" ] && pass "$1" || fail "$1 (got: $(printf '%s' "$2" | head -c 200 | tr '\n' '|'))"; }
reset() { rm -f "$S" "$S".tmp.*; }
FA='CHECK lane-liveness-serialhub fail · 1 of 2 lanes down · every 10 min, owner Sen'
FB='CHECK lane-liveness-serialhub fail · 2 of 2 lanes down · every 10 min, owner Sen'
OK='CHECK lane-liveness-serialhub ok · 2 of 2 lanes running · every 10 min, owner Sen'
WA='CHECK lane-liveness-serialhub warn · slow · every 10 min, owner Sen'
FP="${FA/lane-liveness-serialhub/plugin-cache}"
BIG="$(head -c 10240 /dev/zero | tr '\0' 'a')"

[ -f "$D" ] && [ -f "$F" ] || { fail "scripts missing"; echo "$PASS passed, $FAIL failed"; exit 1; }
reset; eq "(a) a fail prints once" "$(printf '%s\n' "$FA" | feed)" "$FA"
reset; eq "(b) the identical fail again prints nothing" "$(printf '%s\n%s\n%s\n' "$FA" "$FA" "$FA" | feed)" "$FA"
reset; eq "(c) a changed detail prints again" "$(printf '%s\n%s\n' "$FA" "$FB" | feed)" "$FA"$'\n'"$FB"
reset; eq "(d) fail, ok, fail prints twice" "$(printf '%s\n%s\n%s\n' "$FA" "$OK" "$FA" | feed)" "$FA"$'\n'"$FA"
reset; eq "(e1) warn then fail prints the fail" "$(printf '%s\n%s\n' "$WA" "$FA" | feed)" "$FA"
reset; eq "(e2) fail, warn, fail: warn silent, the next fail prints" "$(printf '%s\n%s\n%s\n' "$FA" "$WA" "$FA" | feed)" "$FA"$'\n'"$FA"
reset; eq "(f) two names do not interfere" "$(printf '%s\n%s\n%s\n' "$FA" "$FP" "$FA" | feed)" "$FA"$'\n'"$FP"
reset; eq "(j) the host suffix is part of the name" "$(printf '%s\n%s\n' "${FA/-serialhub/}" "$FA" | feed)" "${FA/-serialhub/}"$'\n'"$FA"
reset; eq "(ok first) an ok with no record prints nothing" "$(printf '%s\n' "$OK" | feed)" ""
# (g) junk
reset; junk="$TMP/junk"
{
  echo 'some other journal text'; echo 'CHECK x unknown · y · z'; echo 'CHECK lane fail'; echo 'CHECK Bad_Name fail · a · b'; echo
  echo 'CHECK lane fail ·no-space'
  printf 'CHECK lane fail · %s · n\n' "$BIG"
  printf 'CHECK lane fail · ctl\033[31m\r\001 · n\n'; printf 'CHECK lane fail · nul\000x · n\n'
} > "$junk"
out=$(feed < "$junk"); rc=$?
eq "(g) junk prints nothing" "$out" ""
[ "$rc" = 0 ] && pass "(g) junk: no crash" || fail "(g) junk: exit $rc"
reset; eq "a final line without a newline still counts" "$(printf 'CHECK lane fail · tail' | feed)" "CHECK lane fail · tail"
reset; eq "(g) the line after a 10 KB line is still read" "$( { printf 'CHECK lane fail · %s · n\n' "$BIG"; echo "$FA"; } | feed)" "$FA"
long="CHECK lane fail · $(head -c 300 /dev/zero | tr '\0' 'b') · n"
reset; eq "a long-ish line is trimmed to 200 chars" "$(printf '%s\n' "$long" | feed | wc -m)" "201"
# (h) restart
reset; printf '%s\n' "$FA" | feed >/dev/null
eq "(h) after a restart the announced fail is silent" "$(printf '%s\n' "$FA" | feed)" ""
eq "(h) after a restart a new fail prints" "$(printf '%s\n' "$FB" | feed)" "$FB"
eq "(h) state is on disk as json" "$(python3 -I -c 'import json,sys;print(len(json.load(open(sys.argv[1]))))' "$S")" "1"
# (i) corrupt
echo '{not json' > "$S"; eq "(i) corrupt state treated as empty (prints)" "$(printf '%s\n' "$FA" | feed)" "$FA"
grep -q 'corrupt' "$TMP/err" && pass "(i) one stderr line says so" || fail "(i) no stderr line for corrupt state"
echo '[1,2]' > "$S"; eq "(i) wrong-shape state treated as empty" "$(printf '%s\n' "$FA" | feed)" "$FA"
eq "no temp file left behind" "$(ls -a "$TMP" | grep -c 'state.json.tmp')" "0"
# follow script: seam source, state dir, prefix, restart
mkdir "$TMP/st"
srcf="$TMP/src.txt"; printf '%s\n%s\nnoise\n' "$FA" "$FA" > "$srcf"
o1=$(SEN_WATCH_STATE="$TMP/st" SEN_WATCH_CHECK_SRC="cat $srcf" CHECK_FAIL_ONCE=1 bash "$F")
eq "follow: prefix and once" "$o1" "[check-fail] $FA"
o2=$(SEN_WATCH_STATE="$TMP/st" SEN_WATCH_CHECK_SRC="cat $srcf" CHECK_FAIL_ONCE=1 bash "$F")
eq "follow: a second run on the same state dir is silent" "$o2" ""
# restart loop: the source exits, the follower runs it again after the backoff (not a busy loop)
cnt="$TMP/cnt"; : > "$cnt"
SEN_WATCH_STATE="$TMP/st2" SEN_WATCH_CHECK_SRC="echo x >> $cnt" CHECK_FAIL_BACKOFF=1 timeout 3.5 bash "$F" >/dev/null 2>&1
n=$(wc -l < "$cnt"); [ "$n" -ge 2 ] && [ "$n" -le 5 ] && pass "follow: restarts with a backoff ($n runs in 3.5 s)" || fail "follow: restart count $n not in 2..5"
# sen-watch wiring
grep -q 'check-fail-follow.sh' "$W" && pass "sen-watch.sh starts check-fail-follow.sh" || fail "sen-watch.sh does not reference check-fail-follow.sh"
grep -q 'kill -- "-\$CF_PID"' "$W" && grep -q "^trap .*EXIT" "$W" && pass "sen-watch.sh has an EXIT trap killing the follower's group" || fail "no EXIT trap for the follower"
grep -q 'check-fail-dedupe.py' "$F" && pass "the follower calls the dedupe script" || fail "follower does not call the dedupe script"
bash -n "$W" && bash -n "$F" && pass "bash -n" || fail "bash -n"
echo "---"; echo "$PASS passed, $FAIL failed"; [ "$FAIL" -eq 0 ]
