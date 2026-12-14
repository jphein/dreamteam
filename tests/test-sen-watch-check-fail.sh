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
# (1) replay: a stub journalctl with cursor semantics; a follower restart must not replay old lines
mkdir "$TMP/bin" "$TMP/st3"
cat > "$TMP/bin/journalctl" <<'STUB'
#!/usr/bin/env bash
# stand-in: prints lines of $STUB_JOURNAL; honours --cursor-file=F (resume after the saved line count, save at exit) and -n K
cf=""; n=""; prev=""
for a in "$@"; do case "$a" in --cursor-file=*) cf=${a#--cursor-file=};; esac; [ "$prev" = -n ] && n=$a; prev=$a; done
total=$(wc -l < "$STUB_JOURNAL")
if [ -n "$cf" ] && [ -s "$cf" ]; then skip=$(cat "$cf"); tail -n +$((skip + 1)) "$STUB_JOURNAL"
elif [ -n "$n" ]; then tail -n "$n" "$STUB_JOURNAL"; else cat "$STUB_JOURNAL"; fi
[ -n "$cf" ] && echo "$total" > "$cf"
exit 0
STUB
chmod +x "$TMP/bin/journalctl"
printf '%s\n%s\n' "$OK" "$FA" > "$TMP/journal"
run1() { STUB_JOURNAL="$TMP/journal" PATH="$TMP/bin:$PATH" SEN_WATCH_STATE="$TMP/st3" CHECK_FAIL_ONCE=1 bash "$F" 2>/dev/null; }
r1=$(run1); r2=$(run1)
eq "(1) first run prints the fail" "$r1" "[check-fail] $FA"
eq "(1) a follower restart (journal cursor) prints nothing: one print in total" "$r2" ""
cmd0=$(SEN_WATCH_STATE="$TMP/st4" CHECK_FAIL_PRINT_CMD=1 bash "$F"); cmd1=$(SEN_WATCH_STATE="$TMP/st3" CHECK_FAIL_PRINT_CMD=1 bash "$F")
case "$cmd0" in *'-n 50'*'--cursor-file='*) pass "(1) first run, no cursor: -n 50 and --cursor-file";; *) fail "(1) first-run command: $cmd0";; esac
case "$cmd1" in *'-n 50'*) fail "(1) resume command still has -n 50: $cmd1";; *'--cursor-file='*) pass "(1) resume command has the cursor and no -n";; *) fail "(1) resume command: $cmd1";; esac
# (2) SIGTERM to a parent running the sen-watch.sh block: no follower of its group remains
sed -n '/^# CF-BEGIN/,/^# CF-END/p' "$W" > "$TMP/cfblock.sh"
{ echo '#!/usr/bin/env bash'; echo 'BASH_SOURCE=(x)'; cat "$TMP/cfblock.sh"; echo 'wait'; } > "$TMP/parent.sh"
CF_DIR="$ROOT/scripts/lib" SEN_WATCH_STATE="$TMP/st5" SEN_WATCH_CHECK_SRC="echo \$\$ > $TMP/srcpid; exec sleep 300" bash "$TMP/parent.sh" > /dev/null 2>&1 &
ppid=$!
for _ in $(seq 1 50); do [ -s "$TMP/srcpid" ] && break; sleep 0.1; done
spid=$(cat "$TMP/srcpid" 2>/dev/null || echo 0)
kill -0 "$spid" 2>/dev/null && pass "(2) follower source is running before TERM" || fail "(2) follower source did not start"
kill -TERM "$ppid"; wait "$ppid"; prc=$?
for _ in $(seq 1 30); do kill -0 "$spid" 2>/dev/null || break; sleep 0.1; done
kill -0 "$spid" 2>/dev/null && { fail "(2) the source survived SIGTERM of the parent"; kill -KILL "$spid" 2>/dev/null; } || pass "(2) no follower process remains after SIGTERM"
eq "(2) the parent exits 143" "$prc" "143"
# (3) two followers on one state dir: the second exits at once; two dedupers lose no entry
mkdir "$TMP/st6"
SEN_WATCH_STATE="$TMP/st6" SEN_WATCH_CHECK_SRC="sleep 4" bash "$F" > /dev/null 2>&1 &
f1=$!; sleep 0.7
e2=$(SEN_WATCH_STATE="$TMP/st6" SEN_WATCH_CHECK_SRC="sleep 4" timeout 3 bash "$F" 2>&1 >/dev/null); rc2=$?
eq "(3) the second follower says so" "$e2" "check-fail: another follower holds the lock"
[ "$rc2" = 1 ] && pass "(3) and exits 1 at once" || fail "(3) second follower exit $rc2"
kill "$f1" 2>/dev/null; wait "$f1" 2>/dev/null
reset
for i in $(seq 1 40); do printf 'CHECK a%s fail · down · n\n' "$i"; done > "$TMP/sa"
for i in $(seq 1 40); do printf 'CHECK b%s fail · down · n\n' "$i"; done > "$TMP/sb"
python3 -I "$D" "$S" < "$TMP/sa" > "$TMP/oa" 2>/dev/null & pa=$!
python3 -I "$D" "$S" < "$TMP/sb" > "$TMP/ob" 2>/dev/null & pb=$!
wait "$pa" "$pb"
eq "(3) two concurrent dedupers lose no entry" "$(python3 -I -c 'import json,sys;print(len(json.load(open(sys.argv[1]))))' "$S")" "80"
eq "(3) and each printed its own 40 fails" "$(cat "$TMP/oa" "$TMP/ob" | wc -l)" "80"
# (4) crash between print and save: the restart reprints
reset
o4=$(printf '%s\n' "$FA" | CHECK_FAIL_FAULT_AFTER_PRINT=1 python3 -I "$D" "$S" 2>/dev/null)
eq "(4) the line was printed before the crash" "$o4" "$FA"
[ ! -s "$S" ] && pass "(4) nothing was saved by the crashed run" || fail "(4) state exists after the crash"
eq "(4) the restart reprints the unsaved fail" "$(printf '%s\n' "$FA" | feed)" "$FA"
# sen-watch wiring
grep -q 'check-fail-follow.sh' "$W" && pass "sen-watch.sh starts check-fail-follow.sh" || fail "sen-watch.sh does not reference check-fail-follow.sh"
grep -q 'kill -- "-\$CF_PID"' "$W" && grep -q "^trap .*EXIT" "$W" && pass "sen-watch.sh has an EXIT trap killing the follower's group" || fail "no EXIT trap for the follower"
grep -q 'check-fail-dedupe.py' "$F" && pass "the follower calls the dedupe script" || fail "follower does not call the dedupe script"
bash -n "$W" && bash -n "$F" && pass "bash -n" || fail "bash -n"
echo "---"; echo "$PASS passed, $FAIL failed"; [ "$FAIL" -eq 0 ]
