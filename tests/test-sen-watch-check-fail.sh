#!/usr/bin/env bash
# dreamteam - tests/test-sen-watch-check-fail.sh: sen-watch prints each NEW CHECK fail state once.
# Friction a30cd43/3e8416e: a lane-liveness fail ran 17 h and nobody saw it. The logic is scripts/lib/check-fail-dedupe.py
# (journal text on stdin, `journalctl --user -o short-iso-precise` shape, + a state file), run by
# scripts/lib/check-fail-follow.sh, started by sen-watch.sh. Hermetic: lines come from files/printf, state in a temp
# dir; no journal, no other sen-watch child. The follower's seams need CHECK_FAIL_TEST_MODE=1.
# Run standalone:  bash tests/test-sen-watch-check-fail.sh
set -uo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
D="$ROOT/scripts/lib/check-fail-dedupe.py"; F="$ROOT/scripts/lib/check-fail-follow.sh"; W="$ROOT/scripts/sen-watch.sh"
TMP="$(mktemp -d)" || exit 1
# own_pids / own_groups: this run's processes are the ones whose SEN_WATCH_STATE is under $TMP (fix/watch-orphans, 12-17:
# a sweep keyed on "check-fail-follow" in a command line alone TERMed the LIVE watch's follower group and any shell whose
# command text named the file). Never a group of this test itself.
own_pids() { python3 -I - "$1" <<'PY'
import os, sys
pre = ("SEN_WATCH_STATE=" + sys.argv[1]).encode()
for d in os.listdir("/proc"):
    if not d.isdigit() or int(d) == os.getppid(): continue
    try:
        env = open("/proc/%s/environ" % d, "rb").read().split(b"\0")
    except OSError: continue
    if any(e == pre or e.startswith(pre + b"/") for e in env): print(d)
PY
}
own_groups() { local me p g; me=$(ps -o pgid= -p $$ | tr -d ' '); for p in $(own_pids "$1"); do g=$(ps -o pgid= -p "$p" 2>/dev/null | tr -d ' '); [ -n "$g" ] && [ "$g" != "$me" ] && echo "$g"; done | sort -u; }
trap 'for p in $(own_pids "$TMP"); do kill -KILL "$p" 2>/dev/null; done; rm -rf "${TMP:?}"' EXIT
PASS=0; FAIL=0
pass() { echo "PASS: $1"; PASS=$((PASS + 1)); }
fail() { echo "FAIL: $1"; FAIL=$((FAIL + 1)); }
export SEN_WATCH_CHECK_HOSTS_FILE=/dev/null      # never this user's own list of other hosts (test-sen-watch-remote-hosts.sh)
S="$TMP/state.json"
feed() { python3 -I "$D" "$S" 2>"$TMP/err"; }   # stdin -> stdout
eq() { [ "$2" = "$3" ] && pass "$1" || fail "$1 (got: $(printf '%s' "$2" | head -c 200 | tr '\n' '|'))"; }
reset() { rm -f "$S" "$S".tmp.*; }
# L <minute> <name> <status> <detail>  -> one journal line at 2026-12-14T08:<minute>:00 ; P <name> <status> <detail> -> the printed form
tsn() { printf '2026-12-14T%02d:%02d:00.000000-08:00' $(( $1 / 60 + 8 )) $(( $1 % 60 )); }
L() { printf '%s serialhub bash[42]: CHECK %s %s · %s · every 10 min, owner Sen\n' "$(tsn "$1")" "$2" "$3" "$4"; }
P() { printf '[check-fail] CHECK %s %s · %s · every 10 min, owner Sen\n' "$1" "$2" "$3"; }
N=lane-liveness-serialhub
cat_() { cat; }

[ -f "$D" ] && [ -f "$F" ] || { fail "scripts missing"; echo "$PASS passed, $FAIL failed"; exit 1; }
reset; eq "(a) a fail prints once" "$(L 1 $N fail down | feed)" "$(P $N fail down)"
reset; eq "(b) the identical fail again prints nothing" "$( { L 1 $N fail down; L 2 $N fail down; L 3 $N fail down; } | feed)" "$(P $N fail down)"
reset; eq "(c) a changed detail prints again" "$( { L 1 $N fail down; L 2 $N fail worse; } | feed)" "$(P $N fail down)"$'\n'"$(P $N fail worse)"
reset; eq "(d) fail, ok, fail prints twice" "$( { L 1 $N fail down; L 2 $N ok fine; L 3 $N fail down; } | feed)" "$(P $N fail down)"$'\n'"$(P $N fail down)"
reset; eq "(e1) warn then fail prints the fail" "$( { L 1 $N warn slow; L 2 $N fail down; } | feed)" "$(P $N fail down)"
reset; eq "(e2) fail, warn, fail: warn silent, the next fail prints" "$( { L 1 $N fail down; L 2 $N warn slow; L 3 $N fail down; } | feed)" "$(P $N fail down)"$'\n'"$(P $N fail down)"
reset; eq "(f) two names do not interfere" "$( { L 1 $N fail down; L 2 plugin-cache fail down; L 3 $N fail down; } | feed)" "$(P $N fail down)"$'\n'"$(P plugin-cache fail down)"
reset; eq "(j) the host suffix is part of the name" "$( { L 1 lane-liveness fail down; L 2 $N fail down; } | feed)" "$(P lane-liveness fail down)"$'\n'"$(P $N fail down)"
reset; eq "(ok first) an ok with no record prints nothing" "$(L 1 $N ok fine | feed)" ""
# replay (xreview r2 #1/#2): timestamps order the lines; a replay can never overwrite a newer state
STREAM="$( { L 1 $N ok fine; L 2 $N fail down; } )"
reset; eq "(replay) the whole stream twice prints once" "$( { printf '%s\n' "$STREAM"; printf '%s\n' "$STREAM"; } | feed)" "$(P $N fail down)"
reset; printf '%s\n' "$STREAM" | feed > /dev/null
eq "(replay) a restart replaying ok then fail prints nothing" "$(printf '%s\n' "$STREAM" | feed)" ""
reset; eq "(replay) an older ok never overwrites a newer fail" "$( { L 5 $N fail down; L 3 $N ok fine; L 6 $N fail down; } | feed)" "$(P $N fail down)"
reset; eq "(replay) an identical same-timestamp line is ignored" "$( { L 5 $N fail down; L 5 $N fail down; L 6 $N fail down; } | feed)" "$(P $N fail down)"
reset; eq "(r3 #1) an equal timestamp with a different state is applied (ok then fail)" "$( { L 5 $N fail down; L 5 $N ok fine; L 6 $N fail down; } | feed)" "$(P $N fail down)"$'\n'"$(P $N fail down)"
reset; eq "(r3 #1) a line dated years ahead is ignored and does not freeze the name" "$( { printf '2099-01-01T00:00:00.000000+00:00 h b[1]: CHECK %s fail · future · n\n' $N; L 1 $N fail down; } | feed)" "$(P $N fail down)"
grep -q 'more than a day ahead' "$TMP/err" && pass "(r3 #1) the future line leaves one stderr line" || fail "(r3 #1) no stderr line for a future timestamp"
# r3 #5: identity is a digest of the FULL detail, not the 300-char display
X="$(head -c 350 /dev/zero | tr '\0' 'x')"
reset; eq "(r3 #5) fails differing only after char 350 both print" "$( { L 1 $N fail "${X}A"; L 2 $N fail "${X}B"; L 3 $N fail "${X}B"; } | feed | wc -l)" "2"
python3 -I -c 'import json,sys;d=json.load(open(sys.argv[1]));v=d[sys.argv[2]];print(len(v[1]),len(v[2])<=300)' "$S" "$N" > "$TMP/o5"
eq "(r3 #5) the state holds a digest and a display text of at most 300 chars" "$(cat "$TMP/o5")" "32 True"
# r3 #7: an unwritable state dir announces once per process, with one stderr line, not on every check
mkdir "$TMP/ro"; chmod 500 "$TMP/ro"
o7=$( { L 1 $N fail down; L 2 $N fail down; L 3 $N fail down; } | python3 -I "$D" "$TMP/ro/state.json" 2>"$TMP/err7")
eq "(r3 #7) an unwritable state dir: the fail is printed once per process" "$o7" "$(P $N fail down)"
eq "(r3 #7) and says so once on stderr" "$(grep -c 'cannot write state\|cannot' "$TMP/err7")" "1"
eq "(r3 #7) an ok then a fail prints again in the same process" "$( { L 1 $N fail down; L 2 $N ok fine; L 3 $N fail down; } | python3 -I "$D" "$TMP/ro/state.json" 2>/dev/null | wc -l)" "2"
chmod 700 "$TMP/ro"
# r4 #1: both offset spellings (systemd 255 prints -08:00, older -0800) and Z; the same instant whatever the spelling
reset; eq "(r4 #1) a -0800 timestamp is accepted" "$(printf '2026-12-14T08:05:00.000000-0800 h b[1]: CHECK %s fail · down · n\n' $N | feed)" "[check-fail] CHECK $N fail · down · n"
reset; eq "(r4 #1) a Z timestamp is accepted" "$(printf '2026-12-14T16:05:00.000000Z h b[1]: CHECK %s fail · down · n\n' $N | feed)" "[check-fail] CHECK $N fail · down · n"
reset; eq "(r4 #1) -0800, -08:00 and Z name the same instant (an older ok is ignored, a duplicate is ignored)" "$( { printf '2026-12-14T08:05:00.000000-0800 h b[1]: CHECK %s fail · down · n\n' $N; printf '2026-12-14T08:05:00.000000-08:00 h b[1]: CHECK %s fail · down · n\n' $N; printf '2026-12-14T16:04:00.000000Z h b[1]: CHECK %s ok · fine · n\n' $N; printf '2026-12-14T08:06:00.000000-0800 h b[1]: CHECK %s fail · down · n\n' $N; } | feed | wc -l)" "1"
# r4 #4: unwritable state: a SET of announced digests per name (A,B,A,B prints each once)
chmod 500 "$TMP/ro"
o4=$( { L 1 $N fail A; L 2 $N fail B; L 3 $N fail A; L 4 $N fail B; } | python3 -I "$D" "$TMP/ro/state.json" 2>/dev/null | wc -l)
chmod 700 "$TMP/ro"
eq "(r4 #4) unwritable state, details A,B,A,B: each printed once" "$o4" "2"
# r5 #1: the state dir turns unwritable AFTER a saved fail: an observed ok must make the next identical fail new
mkdir "$TMP/ro5"; mkfifo "$TMP/f5"
python3 -I "$D" "$TMP/ro5/state.json" < "$TMP/f5" > "$TMP/o5" 2>/dev/null & pf5=$!
exec 7> "$TMP/f5"
L 1 $N fail down >&7; sleep 0.5
chmod 500 "$TMP/ro5"
L 2 $N ok fine >&7; L 3 $N fail down >&7; sleep 0.5
chmod 700 "$TMP/ro5"
L 4 $N fail down >&7; sleep 0.5
exec 7>&-; wait "$pf5"
eq "(r5 #1) fail saved, state unwritable, ok, the same fail again: it prints (2 prints, none doubled on recovery)" "$(wc -l < "$TMP/o5")" "2"
eq "(r5 #1) the persisted state converged after permissions returned (it holds the latest line's time)" "$(python3 -I -c 'import json,sys,datetime;t=datetime.datetime.fromisoformat(sys.argv[3]);print(json.load(open(sys.argv[1]))[sys.argv[2]][0] == (t-datetime.datetime(1970,1,1,tzinfo=datetime.timezone.utc))//datetime.timedelta(microseconds=1))' "$TMP/ro5/state.json" "$N" "$(tsn 4)")" "True"
eq "(r5 #1) and its record is the fail" "$(python3 -I -c 'import json,sys;print(json.load(open(sys.argv[1]))[sys.argv[2]][2][:4])' "$TMP/ro5/state.json" "$N")" "fail"
# INVARIANT: every state failure mode prints; the only silence is an identical repeat this process printed or the file records
FM="$(L 1 $N fail A; L 2 $N fail B; L 3 $N fail A; L 4 $N fail B)"
fm_count() { printf '%s\n' "$FM" | python3 -I "$D" "$1" 2>/dev/null | wc -l; }
mkdir "$TMP/fm1"; chmod 500 "$TMP/fm1"
eq "(inv) unwritable dir, no file: A,B,A,B prints A and B once each" "$(fm_count "$TMP/fm1/state.json")" "2"
chmod 700 "$TMP/fm1"
mkdir "$TMP/fm2"; echo '{"x": ["bad"]}' > "$TMP/fm2/state.json"; chmod 000 "$TMP/fm2/state.json"
eq "(inv) unreadable state file (dir writable): every changed state prints (A,B,A,B = 4), the file then converges" "$(fm_count "$TMP/fm2/state.json")" "4"
chmod 600 "$TMP/fm2/state.json"
mkdir "$TMP/fm3"; echo '{corrupt' > "$TMP/fm3/state.json"
eq "(inv) corrupt state file: every changed state prints (A,B,A,B = 4), the file then converges" "$(fm_count "$TMP/fm3/state.json")" "4"
mkdir "$TMP/fm4"; echo '{corrupt' > "$TMP/fm4/state.json"; chmod 000 "$TMP/fm4/state.json"; chmod 500 "$TMP/fm4"
eq "(inv) unreadable file AND unwritable dir: A,B,A,B prints A and B once each" "$(fm_count "$TMP/fm4/state.json")" "2"
chmod 700 "$TMP/fm4"; chmod 600 "$TMP/fm4/state.json"
mkdir "$TMP/fm5"; printf '%s\n' "$(L 1 $N fail A)" | python3 -I "$D" "$TMP/fm5/state.json" > /dev/null 2>&1; chmod 500 "$TMP/fm5"
eq "(inv) lock file cannot be opened, readable state: a NEW state prints (B), an identical recorded repeat (A) does not" "$( { L 2 $N fail A; L 3 $N fail B; L 4 $N fail B; } | python3 -I "$D" "$TMP/fm5/state.json" 2>/dev/null | wc -l)" "1"
chmod 700 "$TMP/fm5"
# r4 #5: with a working state the decision comes from the loaded record, never from this process's history
mkfifo "$TMP/fa"; reset
python3 -I "$D" "$S" < "$TMP/fa" > "$TMP/oa5" 2>/dev/null & pa5=$!
exec 7> "$TMP/fa"
L 1 $N fail down >&7; sleep 0.5
L 2 $N ok fine | python3 -I "$D" "$S" > /dev/null 2>&1
L 3 $N fail down >&7; sleep 0.5
exec 7>&-; wait "$pa5"
eq "(r4 #5) A prints, B saves ok, A gets the same fail again: A prints it" "$(wc -l < "$TMP/oa5")" "2"

reset; eq "(replay) a newer different fail still prints after a replay" "$( { printf '%s\n' "$STREAM"; L 3 $N fail worse; } | feed)" "$(P $N fail down)"$'\n'"$(P $N fail worse)"
reset; eq "(ts) a line with no timestamp is ignored" "$(printf 'CHECK %s fail · down · n\nserialhub bash[1]: CHECK %s fail · down · n\n' $N $N | feed)" ""
reset; eq "(ts) a bad timestamp is ignored" "$(printf '2026-13-99T99:99:99.000000-08:00 h bash[1]: CHECK %s fail · down · n\n' $N | feed)" ""
reset; eq "(ts) a timestamp without zone is ignored" "$(printf '2026-12-14T08:00:00.000000 h bash[1]: CHECK %s fail · down · n\n' $N | feed)" ""
# (g) junk
reset; junk="$TMP/junk"; BIG="$(head -c 10240 /dev/zero | tr '\0' 'a')"
{
  echo 'some other journal text'; L 1 x unknown y | sed 's/ · n$//'; echo "$(tsn 1) h b[1]: CHECK lane fail"; L 1 Bad_Name fail a; echo
  echo "$(tsn 1) h b[1]: CHECK lane fail ·no-space"
  printf '%s h b[1]: CHECK lane fail · %s · n\n' "$(tsn 1)" "$BIG"
  printf '%s h b[1]: CHECK lane fail · ctl\033[31m\r\001 · n\n' "$(tsn 1)"; printf '%s h b[1]: CHECK lane fail · nul\000x · n\n' "$(tsn 1)"
} > "$junk"
out=$(feed < "$junk"); rc=$?
eq "(g) junk prints nothing" "$out" ""
[ "$rc" = 0 ] && pass "(g) junk: no crash" || fail "(g) junk: exit $rc"
reset; eq "(g) the line after a 10 KB line is still read" "$( { printf '%s h b[1]: CHECK lane fail · %s · n\n' "$(tsn 1)" "$BIG"; L 2 $N fail down; } | feed)" "$(P $N fail down)"
reset; eq "a final line without a newline still counts" "$(L 1 $N fail tail | tr -d '\n' | feed)" "$(P $N fail tail)"
long=$(printf '%s h b[1]: CHECK lane fail · %s · n' "$(tsn 1)" "$(head -c 300 /dev/zero | tr '\0' 'b')")
reset; eq "a long-ish line is trimmed: 200 chars of the CHECK text plus the prefix" "$(printf '%s\n' "$long" | feed | wc -m)" "214"
# (h) restart
reset; L 1 $N fail down | feed >/dev/null
eq "(h) after a restart the announced fail is silent" "$(L 2 $N fail down | feed)" ""
eq "(h) after a restart a new fail prints" "$(L 3 $N fail worse | feed)" "$(P $N fail worse)"
# (i) corrupt
echo '{not json' > "$S"; eq "(i) corrupt state treated as empty (prints)" "$(L 1 $N fail down | feed)" "$(P $N fail down)"
grep -q 'corrupt' "$TMP/err" && pass "(i) one stderr line says so" || fail "(i) no stderr line for corrupt state"
echo '[1,2]' > "$S"; eq "(i) wrong-shape state treated as empty" "$(L 1 $N fail down | feed)" "$(P $N fail down)"
echo '{"a":"fail x"}' > "$S"; eq "(i) the old state shape is treated as empty" "$(L 1 $N fail down | feed)" "$(P $N fail down)"
eq "no temp file left behind" "$(ls -a "$TMP" | grep -c 'state.json.tmp')" "0"
# (4) delivery before commit
reset
o4=$(L 1 $N fail down | CHECK_FAIL_TEST_MODE=1 CHECK_FAIL_FAULT_AFTER_PRINT=1 python3 -I "$D" "$S" 2>/dev/null)
eq "(4) the line was printed before the crash" "$o4" "$(P $N fail down)"
[ ! -s "$S" ] && pass "(4) nothing was saved by the crashed run" || fail "(4) state exists after the crash"
eq "(4) the restart reprints the unsaved fail" "$(L 1 $N fail down | feed)" "$(P $N fail down)"
reset; L 1 $N fail down | python3 -I "$D" "$S" >&- 2>/dev/null; rc=$?
[ "$rc" != 0 ] && pass "(4) a closed stdout makes the deduper exit non-zero ($rc)" || fail "(4) closed stdout: exit 0"
[ ! -s "$S" ] && pass "(4) and nothing was saved" || fail "(4) state saved although the line could not be written"
eq "(4) so the next run prints it" "$(L 1 $N fail down | feed)" "$(P $N fail down)"
# a real broken pipe (the reader has gone), not a closed fd: EPIPE on write must not save either
reset; { sleep 0.5; L 1 $N fail down; } | python3 -I "$D" "$S" 2>"$TMP/err" | true
[ ! -s "$S" ] && pass "(4) a broken pipe: nothing saved" || fail "(4) a broken pipe still saved the state"
grep -q 'cannot write stdout' "$TMP/err" && pass "(4) a broken pipe: the deduper said so on stderr" || fail "(4) no stderr line for the broken pipe"
# (7) the fault seam is off without test mode
reset; L 1 $N fail down | CHECK_FAIL_FAULT_AFTER_PRINT=1 python3 -I "$D" "$S" >/dev/null 2>&1
[ -s "$S" ] && pass "(7) CHECK_FAIL_FAULT_AFTER_PRINT without test mode does nothing" || fail "(7) the fault seam fired without CHECK_FAIL_TEST_MODE"
# (5) the name cap never drops a new fail
reset; for i in $(seq 1 2000); do L $(( i % 50 )) "n$i" ok fine; done > "$TMP/many"
printf '%s\n' "$(L 59 critical fail down)" >> "$TMP/many"
eq "(5) 2000 ok names, then a new fail: it prints" "$(feed < "$TMP/many")" "$(P critical fail down)"
eq "(5) the state stays at the cap" "$(python3 -I -c 'import json,sys;print(len(json.load(open(sys.argv[1]))))' "$S")" "2000"
eq "(5) the new fail is recorded" "$(python3 -I -c 'import json,sys;print("critical" in json.load(open(sys.argv[1])))' "$S")" "True"
eq "(5) and not printed again" "$(L 59 critical fail down | feed)" ""
# (6) the worst case stays within the reader's bound
reset; det="$(head -c 3900 /dev/zero | tr '\0' 'd')"
for i in $(seq 1 2100); do printf '%s h b[1]: CHECK w%s fail · %s · n\n' "$(tsn $(( i % 50 )))" "$i" "$det"; done > "$TMP/worst"
feed < "$TMP/worst" > /dev/null
sz=$(stat -c %s "$S"); [ "$sz" -lt 1500000 ] && pass "(6) worst-case state is $sz bytes (under 1.5 MB, far below the 4 MiB bound)" || fail "(6) worst-case state is $sz bytes"
eq "(6) the writer's own worst case loads: a new fail prints, no corrupt message" "$(L 59 fresh fail down | feed)" "$(P fresh fail down)"
grep -q corrupt "$TMP/err" && fail "(6) the writer's file was read as corrupt" || pass "(6) no corrupt message"
# concurrent dedupers
reset
for i in $(seq 1 40); do L $(( i )) "a$i" fail down; done > "$TMP/sa"
for i in $(seq 1 40); do L $(( i )) "b$i" fail down; done > "$TMP/sb"
python3 -I "$D" "$S" < "$TMP/sa" > "$TMP/oa" 2>/dev/null & pa=$!
python3 -I "$D" "$S" < "$TMP/sb" > "$TMP/ob" 2>/dev/null & pb=$!
wait "$pa" "$pb"
eq "(3) two concurrent dedupers lose no entry" "$(python3 -I -c 'import json,sys;print(len(json.load(open(sys.argv[1]))))' "$S")" "80"
eq "(3) and each printed its own 40 fails" "$(cat "$TMP/oa" "$TMP/ob" | wc -l)" "80"
# follower: seam source, state dir
export CHECK_FAIL_TEST_MODE=1
mkdir "$TMP/st"; srcf="$TMP/src.txt"; { L 1 $N fail down; L 2 $N fail down; echo noise; } > "$srcf"
o1=$(SEN_WATCH_STATE="$TMP/st" SEN_WATCH_CHECK_SRC="cat $srcf" CHECK_FAIL_ONCE=1 bash "$F")
eq "follow: the deduper's prefix, printed once" "$o1" "$(P $N fail down)"
o2=$(SEN_WATCH_STATE="$TMP/st" SEN_WATCH_CHECK_SRC="cat $srcf" CHECK_FAIL_ONCE=1 bash "$F")
eq "follow: a second run on the same state dir (a restart replay) is silent" "$o2" ""
cmd=$(SEN_WATCH_STATE="$TMP/st0" CHECK_FAIL_PRINT_CMD=1 bash "$F")
case "$cmd" in *short-iso-precise*'-n 200'*|*'-n 200'*short-iso-precise*) pass "(1) default source is journalctl -f -n 200 -o short-iso-precise";; *) fail "(1) default command: $cmd";; esac
case "$cmd" in *cursor*) fail "(1) the command still uses a cursor";; *) pass "(1) no cursor file";; esac
cnt="$TMP/cnt"; : > "$cnt"
SEN_WATCH_STATE="$TMP/st2" SEN_WATCH_CHECK_SRC="echo x >> $cnt" CHECK_FAIL_BACKOFF=1 timeout 3.5 bash "$F" >/dev/null 2>&1
n=$(wc -l < "$cnt"); [ "$n" -ge 2 ] && [ "$n" -le 5 ] && pass "follow: restarts with a backoff ($n runs in 3.5 s)" || fail "follow: restart count $n not in 2..5"
# (7) without test mode the seams do nothing: a stub journalctl runs, the seam source does not, PRINT_CMD does not end the run
unset CHECK_FAIL_TEST_MODE
mkdir "$TMP/bin"; printf '#!/usr/bin/env bash\ntouch "%s/stub-ran"\nexit 0\n' "$TMP" > "$TMP/bin/journalctl"; chmod +x "$TMP/bin/journalctl"
PATH="$TMP/bin:$PATH" SEN_WATCH_STATE="$TMP/st7" SEN_WATCH_CHECK_SRC="touch $TMP/src-ran" CHECK_FAIL_PRINT_CMD=1 CHECK_FAIL_ONCE=1 timeout 2 bash "$F" >/dev/null 2>&1; rc=$?
[ -e "$TMP/stub-ran" ] && pass "(7) without test mode the real source command runs" || fail "(7) the journal source did not run"
[ ! -e "$TMP/src-ran" ] && pass "(7) the SEN_WATCH_CHECK_SRC seam is ignored without test mode" || fail "(7) seam source ran without test mode"
[ "$rc" = 124 ] && pass "(7) PRINT_CMD and ONCE are ignored (the follower kept looping)" || fail "(7) follower exited early (rc $rc)"
export CHECK_FAIL_TEST_MODE=1
# (3) lock: a second follower exits; kill -9 of the follower shell frees the lock even though the source lives on
mkdir "$TMP/st6"
SEN_WATCH_STATE="$TMP/st6" SEN_WATCH_CHECK_SRC="echo \$\$ > $TMP/lsrc; exec sleep 40" bash "$F" > /dev/null 2>&1 &
f1=$!
for _ in $(seq 1 50); do [ -s "$TMP/lsrc" ] && break; sleep 0.1; done
e2=$(SEN_WATCH_STATE="$TMP/st6" SEN_WATCH_CHECK_SRC="sleep 4" timeout 3 bash "$F" 2>&1 >/dev/null); rc2=$?
kill -0 "$f1" 2>/dev/null && pass "(one-lock-dir) the first follower is still running after the second one exited" || fail "(one-lock-dir) the first follower died"
eq "(3) the second follower says so" "$e2" "check-fail: another follower holds the lock"
[ "$rc2" = 1 ] && pass "(3) and exits 1 at once" || fail "(3) second follower exit $rc2"
kill -9 "$f1"; wait "$f1" 2>/dev/null
lsp=$(cat "$TMP/lsrc"); kill -0 "$lsp" 2>/dev/null && pass "(3) the source outlived the killed follower shell" || fail "(3) the source died with the shell (the test proves nothing)"
e3=$(SEN_WATCH_STATE="$TMP/st6" SEN_WATCH_CHECK_SRC="true" CHECK_FAIL_ONCE=1 timeout 5 bash "$F" 2>&1 >/dev/null); rc3=$?
[ "$rc3" = 0 ] && [ -z "$e3" ] && pass "(3) after kill -9 of the shell a new follower starts at once" || fail "(3) new follower: rc $rc3 $e3"
kill -KILL "$lsp" 2>/dev/null
# r3 #3: when the deduper exits (here: its stdout reader is gone) the source is ended and the backoff and restart run
rm -f "$TMP/cnt3"; : > "$TMP/cnt3"; mkdir "$TMP/st9"
FL="$(L 1 $N fail down)"
{ CHECK_FAIL_BACKOFF=1 SEN_WATCH_STATE="$TMP/st9" SEN_WATCH_CHECK_SRC="echo \$\$ >> $TMP/pids3; echo run >> $TMP/cnt3; sleep 1; echo '$FL'; exec sleep 300" setsid bash "$F" 2>/dev/null; } | true &
f3=$!
for _ in $(seq 1 70); do [ "$(wc -l < "$TMP/cnt3")" -ge 2 ] && break; sleep 0.1; done
[ "$(wc -l < "$TMP/cnt3")" -ge 2 ] && pass "(r3 #3) the source restarted after the deduper exited ($(wc -l < "$TMP/cnt3") runs)" || fail "(r3 #3) the follower hung on a source that idles after a failed print"
p1=$(head -1 "$TMP/pids3" 2>/dev/null || echo 0)
kill -0 "$p1" 2>/dev/null && fail "(r3 #3) the first source is still alive after the restart" || pass "(r3 #3) the first source was ended"
# a decoy outside this run (its own session, "check-fail-follow" in its command line, like a live follower) must survive
setsid bash -c 'echo $$ > "$0"; exec -a check-fail-follow-decoy sleep 300' "$TMP/decoy.pid" < /dev/null > /dev/null 2>&1 &
for _ in $(seq 1 30); do [ -s "$TMP/decoy.pid" ] && break; sleep 0.1; done; decoy=$(cat "$TMP/decoy.pid" 2>/dev/null || echo 0)
for g in $(own_groups "$TMP/st9"); do kill -TERM -- "-$g" 2>/dev/null; done
sleep 0.3; kill -0 "$decoy" 2>/dev/null && pass "(watch-orphans) the r3 #3 sweep ends only this run's followers: a follower-named decoy outside it survives" || fail "(watch-orphans) the r3 #3 sweep killed a process outside this run (a live follower would die the same way)"
kill -KILL "$decoy" 2>/dev/null
kill "$f3" 2>/dev/null; wait "$f3" 2>/dev/null
# r3 #6: kill -9 of the shell during the backoff: the sleeping child does not hold the lock
mkdir "$TMP/st10"
CHECK_FAIL_BACKOFF=30 SEN_WATCH_STATE="$TMP/st10" SEN_WATCH_CHECK_SRC="true" bash "$F" > /dev/null 2>&1 &
f4=$!; sleep 1.2
kill -9 "$f4"; wait "$f4" 2>/dev/null
e4=$(SEN_WATCH_STATE="$TMP/st10" SEN_WATCH_CHECK_SRC="true" CHECK_FAIL_ONCE=1 timeout 5 bash "$F" 2>&1 >/dev/null); rc4=$?
[ "$rc4" = 0 ] && [ -z "$e4" ] && pass "(r3 #6) a replacement follower acquires the lock at once after kill -9 during the backoff" || fail "(r3 #6) replacement: rc $rc4 $e4"
# end the backoff sleep the kill -9 orphaned: only this run's (its SEN_WATCH_STATE), never a host-wide "sleep 30"
for p in $(own_pids "$TMP/st10"); do kill -KILL "$p" 2>/dev/null; done
# r4 #2: the source blocked on the fifo open (no reader yet) must not hold the lock: kill -9 the follower then
mkdir "$TMP/st11"
CHECK_FAIL_HOLD_READER=20 SEN_WATCH_STATE="$TMP/st11" SEN_WATCH_CHECK_SRC="echo \$\$ > $TMP/blk; sleep 1" bash "$F" > /dev/null 2>&1 &
f5=$!; sleep 1.5
[ ! -e "$TMP/blk" ] && pass "(r4 #2) the source is blocked on the fifo open (it has not run)" || fail "(r4 #2) the source was not blocked"
kill -9 "$f5"; wait "$f5" 2>/dev/null
e5=$(SEN_WATCH_STATE="$TMP/st11" SEN_WATCH_CHECK_SRC="true" CHECK_FAIL_ONCE=1 timeout 5 bash "$F" 2>&1 >/dev/null); rc5=$?
[ "$rc5" = 0 ] && [ -z "$e5" ] && pass "(r4 #2) a replacement follower acquires the lock at once while a source was blocked on the fifo open" || fail "(r4 #2) replacement: rc $rc5 $e5"
# r4 #3: TERM to the follower while it waits leaves no fifo; a stale fifo from an earlier run is removed at start
mkdir "$TMP/st12"; mkfifo "$TMP/st12/check-fail.fifo.99999"; rm -f "$TMP/srcpid12"
CHECK_FAIL_TEST_MODE=1 SEN_WATCH_STATE="$TMP/st12" SEN_WATCH_CHECK_SRC="echo \$\$ > $TMP/srcpid12; exec sleep 300" setsid bash "$F" > /dev/null 2>&1 &
f6=$!
for _ in $(seq 1 50); do [ -s "$TMP/srcpid12" ] && break; sleep 0.1; done
eq "(r4 #3) a stale fifo is removed at start" "$(ls "$TMP/st12" | grep -c 'fifo.99999')" "0"
eq "(r4 #3) the live fifo exists while the follower runs" "$(ls "$TMP/st12" | grep -c 'check-fail.fifo')" "1"
kill -TERM "$f6"; wait "$f6" 2>/dev/null; sleep 0.3
eq "(r4 #3) after TERM no fifo is left behind" "$(ls "$TMP/st12" | grep -c 'check-fail.fifo')" "0"

# end what the blocked source left behind (its follower and the hold sleep): only this run's, by SEN_WATCH_STATE;
# the old sweep matched any orphaned "sleep 20" on the host and every orphan of the follower script's path
for p in $(own_pids "$TMP/st11"); do kill -KILL "$p" 2>/dev/null; done
# (2) SIGTERM to a parent running the sen-watch.sh block: no follower of its group remains
sed -n '/^# CF-BEGIN/,/^# CF-END/p' "$W" > "$TMP/cfblock.sh"
{ echo '#!/usr/bin/env bash'; cat "$TMP/cfblock.sh"; echo 'wait'; } > "$TMP/parent.sh"
CF_DIR="$ROOT/scripts/lib" SEN_WATCH_STATE="$TMP/st5" SEN_WATCH_CHECK_SRC="echo \$\$ > $TMP/srcpid; exec sleep 300" bash "$TMP/parent.sh" > /dev/null 2>&1 &
ppid=$!
for _ in $(seq 1 50); do [ -s "$TMP/srcpid" ] && break; sleep 0.1; done
spid=$(cat "$TMP/srcpid" 2>/dev/null || echo 0)
kill -0 "$spid" 2>/dev/null && pass "(2) follower source is running before TERM" || fail "(2) follower source did not start"
kill -TERM "$ppid"; wait "$ppid"; prc=$?
for _ in $(seq 1 30); do kill -0 "$spid" 2>/dev/null || break; sleep 0.1; done
kill -0 "$spid" 2>/dev/null && { fail "(2) the source survived SIGTERM of the parent"; kill -KILL "$spid" 2>/dev/null; } || pass "(2) no follower process remains after SIGTERM"
eq "(2) the parent exits 143" "$prc" "143"
# TERM to the follower shell alone (it leads its group under setsid): the group goes
rm -f "$TMP/srcpid"
CHECK_FAIL_TEST_MODE=1 SEN_WATCH_STATE="$TMP/st8" SEN_WATCH_CHECK_SRC="echo \$\$ > $TMP/srcpid; exec sleep 300" setsid bash "$F" > /dev/null 2>&1 &
fpid=$!
for _ in $(seq 1 50); do [ -s "$TMP/srcpid" ] && break; sleep 0.1; done
spid=$(cat "$TMP/srcpid" 2>/dev/null || echo 0)
kill -TERM "$fpid"; wait "$fpid" 2>/dev/null
for _ in $(seq 1 30); do kill -0 "$spid" 2>/dev/null || break; sleep 0.1; done
kill -0 "$spid" 2>/dev/null && { fail "(2) TERM to the follower alone left its source"; kill -KILL "$spid" 2>/dev/null; } || pass "(2) TERM to the follower alone ends its pipeline"
# r5 #2: TERM to sen-watch's block before the child has made its session (setsid delayed by a test-mode seam)
mkdir "$TMP/st13"; rm -f "$TMP/src13"
{ echo '#!/usr/bin/env bash'; cat "$TMP/cfblock.sh"; echo 'wait'; } > "$TMP/parent13.sh"
CHECK_FAIL_SETSID_DELAY=2 CF_DIR="$ROOT/scripts/lib" SEN_WATCH_STATE="$TMP/st13" SEN_WATCH_CHECK_SRC="echo \$\$ > $TMP/src13; exec sleep 300" bash "$TMP/parent13.sh" > /dev/null 2>&1 &
p13=$!; sleep 0.4
kill -TERM "$p13"; wait "$p13" 2>/dev/null
sleep 3
[ ! -e "$TMP/src13" ] && pass "(r5 #2) no follower started after TERM in the setsid window" || { fail "(r5 #2) the follower outlived sen-watch"; kill -KILL "$(cat "$TMP/src13")" 2>/dev/null; }
e13=$(SEN_WATCH_STATE="$TMP/st13" SEN_WATCH_CHECK_SRC="true" CHECK_FAIL_ONCE=1 timeout 5 bash "$F" 2>&1 >/dev/null); rc13=$?
[ "$rc13" = 0 ] && [ -z "$e13" ] && pass "(r5 #2) and no lock remains" || fail "(r5 #2) lock held: rc $rc13 $e13"
# r6: setup fails OPEN. An unwritable or missing state dir, or no lock/fifo location at all, never silences the follower
mkdir "$TMP/tmpd"; E2E="$TMP/e2e.txt"; { L 1 $N fail A; L 2 $N fail A; L 3 $N fail B; } > "$E2E"
e2e() {   # e2e <state dir> [extra env...]  -> stdout of one pass; stderr in $TMP/e2e.err
  local sd=$1; shift
  env -u XDG_RUNTIME_DIR "$@" TMPDIR="${E2E_TMPDIR:-$TMP/tmpd}" SEN_WATCH_STATE="$sd" SEN_WATCH_CHECK_SRC="cat $E2E" CHECK_FAIL_ONCE=1 timeout 20 bash "$F" 2>"$TMP/e2e.err"
}
two="$(P $N fail A)"$'\n'"$(P $N fail B)"
mkdir "$TMP/e1"; chmod 500 "$TMP/e1"
eq "(r6) unwritable state dir: the fail prints, its repeat does not, a changed state does" "$(e2e "$TMP/e1")" "$two"
eq "(one-lock-dir) unusable state dir: exactly one stderr line, saying it runs without the lock" "$(grep -c 'cannot hold the follower lock; running without it' "$TMP/e2e.err")" "1"
mkdir "$TMP/xdg" "$TMP/e5"; chmod 500 "$TMP/e5"
eq "(one-lock-dir) XDG_RUNTIME_DIR is NOT a fallback: still prints, and no lock file appears there" "$(e2e "$TMP/e5" XDG_RUNTIME_DIR="$TMP/xdg")" "$two"
eq "(one-lock-dir) nothing was created in XDG_RUNTIME_DIR or TMPDIR" "$(ls -A "$TMP/xdg" "$TMP/tmpd" | grep -v -e ':$' -e '^$' | wc -l)" "0"
chmod 700 "$TMP/e5"
chmod 700 "$TMP/e1"
eq "(r6) permissions restored: the follower works and records the state" "$(e2e "$TMP/e1")" "$two"
eq "(r6) and a repeat pass is then silent" "$(e2e "$TMP/e1")" ""
mkdir "$TMP/e2"; chmod 500 "$TMP/e2"
eq "(r6) missing state dir (parent unwritable): prints" "$(e2e "$TMP/e2/sub/state")" "$two"
chmod 700 "$TMP/e2"
mkdir "$TMP/e3"; chmod 500 "$TMP/e3"
o3=$(e2e "$TMP/e3"); rc3x=$?
eq "(one-lock-dir) state dir unusable: A once, B once, the repeat of A silent" "$o3" "$two"
[ "$rc3x" = 0 ] && pass "(one-lock-dir) and the follower does not exit with an error (rc 0)" || fail "(one-lock-dir) rc $rc3x"
chmod 700 "$TMP/e3"
mkdir "$TMP/e4" "$TMP/bin2"; printf '#!/usr/bin/env bash\nexit 1\n' > "$TMP/bin2/mkfifo"; chmod +x "$TMP/bin2/mkfifo"
eq "(r6) no fifo can be created: a plain pipe is used and the fail prints" "$(PATH="$TMP/bin2:$PATH" e2e "$TMP/e4")" "$two"
grep -q 'plain pipe' "$TMP/e2e.err" && pass "(r6) with one stderr line" || fail "(r6) no stderr line for the pipe fallback"
eq "(r6) a plain-pipe run leaves nothing in TMPDIR" "$(ls "$TMP/tmpd" | wc -l)" "0"
# r7 #1: the plain-pipe fallback is supervised too: when the deduper dies while the source idles, the follower restarts
mkdir "$TMP/st14"; : > "$TMP/cnt14"; : > "$TMP/pids14"
PATH="$TMP/bin2:$PATH" CHECK_FAIL_BACKOFF=1 SEN_WATCH_STATE="$TMP/st14" SEN_WATCH_CHECK_SRC="echo \$\$ >> $TMP/pids14; echo run >> $TMP/cnt14; exec sleep 300" setsid bash "$F" > /dev/null 2>&1 &
f14=$!
for _ in $(seq 1 50); do [ -s "$TMP/pids14" ] && break; sleep 0.1; done
dp14=$(ps -eo pid=,args= | awk -v s="check-fail-dedupe.py $TMP/st14" 'index($0, s) && !/awk/ {print $1}' | head -1)
[ -n "$dp14" ] && pass "(r7 #1) the fallback runs the deduper as its own process" || fail "(r7 #1) no deduper process found"
kill -KILL "$dp14" 2>/dev/null
for _ in $(seq 1 60); do [ "$(wc -l < "$TMP/cnt14")" -ge 2 ] && break; sleep 0.1; done
[ "$(wc -l < "$TMP/cnt14")" -ge 2 ] && pass "(r7 #1) the follower restarted its source after the deduper died (plain-pipe fallback)" || fail "(r7 #1) the follower hung after the deduper died"
p14=$(head -1 "$TMP/pids14"); kill -0 "$p14" 2>/dev/null && fail "(r7 #1) the first source is still alive" || pass "(r7 #1) the first source was ended"
kill -TERM "$f14" 2>/dev/null; wait "$f14" 2>/dev/null; sleep 0.3
# r7 #2: flock status: 99 is a real holder (exit 1); any other failure is an error and the follower runs without the lock
mkdir "$TMP/bin3"; printf '#!/usr/bin/env bash\ncase " $* " in *" -E "*) exit "${STUB_FLOCK_RC:-0}";; *) exit 1;; esac\n' > "$TMP/bin3/flock"; chmod +x "$TMP/bin3/flock"
mkdir "$TMP/st15"
eq "(r7 #2) flock status 1 (an error, not contention): the follower runs and prints" "$(PATH="$TMP/bin3:$PATH" STUB_FLOCK_RC=1 e2e "$TMP/st15")" "$two"
grep -q 'flock failed' "$TMP/e2e.err" && pass "(r7 #2) with one stderr line" || fail "(r7 #2) no stderr line for the flock error"
o15=$(PATH="$TMP/bin3:$PATH" STUB_FLOCK_RC=99 e2e "$TMP/st15"); rc15=$?
[ "$rc15" = 1 ] && [ -z "$o15" ] && grep -q 'another follower holds the lock' "$TMP/e2e.err" && pass "(r7 #2) flock status 99 (contention): the follower exits 1" || fail "(r7 #2) contention: rc $rc15 out '$o15'"
# r8 #1: a state lock that cannot be taken never kills the deduper
reset; o81=$( { L 1 $N fail A; L 2 $N fail A; L 3 $N fail B; } | CHECK_FAIL_TEST_MODE=1 CHECK_FAIL_FAULT_LOCK=1 python3 -I "$D" "$S" 2>"$TMP/err81"); rc81=$?
eq "(r8 #1) the lock call fails (ENOLCK): A prints once, its repeat does not, B prints" "$o81" "$(P $N fail A)"$'\n'"$(P $N fail B)"
[ "$rc81" = 0 ] && grep -q 'cannot lock the state' "$TMP/err81" && pass "(r8 #1) exit 0 and one stderr line" || fail "(r8 #1) rc $rc81 / no stderr line"
reset; { L 1 $N fail A; L 2 $N fail A; } | env -u CHECK_FAIL_TEST_MODE CHECK_FAIL_FAULT_LOCK=1 python3 -I "$D" "$S" > /dev/null 2>"$TMP/err81b"
grep -q 'cannot lock' "$TMP/err81b" && fail "(r8 #1) the lock fault seam fired without CHECK_FAIL_TEST_MODE" || pass "(r8 #1) the lock fault seam is off without test mode"
eq "(r8 #1) the stderr line is printed once" "$(grep -c 'cannot lock' "$TMP/err81")" "1"
# r8 #2: a state file that is saved fine but cannot be read back (umask 0444 -> mode 0222) must not flood
mkdir "$TMP/um"
o82=$( { L 1 $N fail A; L 2 $N fail A; L 3 $N fail A; L 4 $N fail B; L 5 $N fail B; } | ( umask 0444; python3 -I "$D" "$TMP/um/state.json" 2>/dev/null ))
eq "(r8 #2) an unreadable-but-saved state: identical repeats stay silent (A once, B once)" "$o82" "$(P $N fail A)"$'\n'"$(P $N fail B)"
chmod 600 "$TMP/um/state.json" 2>/dev/null
# r8 #3: the source dies before it opens the fifo: the follower must not block forever on the reader
mkdir "$TMP/st16"
CHECK_FAIL_KILL_SOURCE=1 CHECK_FAIL_HOLD_READER=0.5 SEN_WATCH_STATE="$TMP/st16" SEN_WATCH_CHECK_SRC="echo x" CHECK_FAIL_ONCE=1 timeout 10 bash "$F" > /dev/null 2>&1; rc83=$?
[ "$rc83" = 0 ] && pass "(r8 #3) the source killed before it opened the fifo: the follower finished its pass (no permanent block)" || fail "(r8 #3) the follower blocked (rc $rc83)"
eq "(r8 #3) and left no fifo behind" "$(ls "$TMP/st16" | grep -c 'check-fail.fifo')" "0"
# sen-watch wiring
grep -q 'check-fail-follow.sh' "$W" && pass "sen-watch.sh starts check-fail-follow.sh" || fail "sen-watch.sh does not reference check-fail-follow.sh"
grep -q 'kill -TERM -- "-\$CF_PID"' "$W" && grep -q 'kill -TERM "\$CF_PID"' "$W" && grep -q "^trap .*EXIT" "$W" && pass "sen-watch.sh has an EXIT trap killing the follower's group" || fail "no EXIT trap for the follower"
grep -q 'unset SEN_WATCH_CHECK_SRC CHECK_FAIL_PRINT_CMD CHECK_FAIL_FAULT_AFTER_PRINT' "$W" && pass "(7) sen-watch.sh unsets the follower's seams unless in test mode" || fail "(7) sen-watch.sh does not unset the seams"
# (8) a TERM between the print and the save (friction row 2026-12-18 21:16: watch-once TERMs the follower right after
# its first line; the save was lost, so the next watch re-announced the fail, and each kill left a state tmp file).
# The window is held open by a file, not a delay: CHECK_FAIL_HOLD_AFTER_PRINT=<file> waits (30 s at most) until the
# file exists. The TERM is sent while the deduper is held there, then the file is made: deterministic on any load.
hold_wait() { for _ in $(seq 1 200); do [ -s "$1" ] && return 0; sleep 0.05; done; return 1; }
# each hold seam writes <file>.entered when it starts waiting: a test waits for that ack, and FAILS on a timeout
entered() { for _ in $(seq 1 200); do [ -e "$1.entered" ] && return 0; sleep 0.05; done; fail "$2: the hold was never entered ($1.entered)"; return 1; }
# a section whose hold was never entered stops there: the held process is killed and reaped, its later asserts skipped
abandon() { local pid="$1"; shift; kill -KILL "$pid" 2>/dev/null; for f in "$@"; do : > "$f"; done; wait "$pid" 2>/dev/null; }
reset; rm -f "$TMP/go8"; L 1 $N fail down > "$TMP/in8"
CHECK_FAIL_TEST_MODE=1 CHECK_FAIL_HOLD_AFTER_PRINT="$TMP/go8" python3 -I "$D" "$S" < "$TMP/in8" > "$TMP/o8" 2>"$TMP/e8" & bp=$!
hold_wait "$TMP/o8"; kill -TERM "$bp" 2>/dev/null; sleep 0.2; : > "$TMP/go8"; wait "$bp"; rc8=$?
eq "(8) the line was printed before the TERM" "$(cat "$TMP/o8")" "$(P $N fail down)"
[ -s "$S" ] && grep -q "$N" "$S" && pass "(8) a TERM between print and save: the state is saved first" || fail "(8) the TERM lost the save (state: $(head -c 100 "$S" 2>/dev/null))"
eq "(8) no temp file left behind after the TERM" "$(ls -a "$TMP" | grep -c 'state.json.tmp')" "0"
eq "(8) the deduper still ends by the TERM (143)" "$rc8" "143"
eq "(8) so the next run does not re-announce it" "$(L 1 $N fail down | feed)" ""
# (8b) TERM, then HUP, both inside the window: the FIRST signal decides how it ends (143, not 129)
reset; rm -f "$TMP/go8"
CHECK_FAIL_TEST_MODE=1 CHECK_FAIL_HOLD_AFTER_PRINT="$TMP/go8" python3 -I "$D" "$S" < "$TMP/in8" > "$TMP/o8" 2>"$TMP/e8" & bp=$!
hold_wait "$TMP/o8"; kill -TERM "$bp" 2>/dev/null; sleep 0.2; kill -HUP "$bp" 2>/dev/null; sleep 0.2; : > "$TMP/go8"; wait "$bp"; rc8=$?
eq "(8b) TERM then HUP: ends by the first, TERM (143)" "$rc8" "143"
[ -s "$S" ] && grep -q "$N" "$S" && pass "(8b) and the state is saved" || fail "(8b) TERM then HUP lost the save"
# (8c) a TERM while held INSIDE the save (temp written, not yet renamed): the save completes, then 143
reset; rm -f "$TMP/go8" "$TMP/go8.entered"
CHECK_FAIL_TEST_MODE=1 CHECK_FAIL_HOLD_IN_SAVE="$TMP/go8" python3 -I "$D" "$S" < "$TMP/in8" > "$TMP/o8" 2>"$TMP/e8" & bp=$!
if entered "$TMP/go8" "(8c)"; then
  kill -TERM "$bp" 2>/dev/null; sleep 0.2; : > "$TMP/go8"; wait "$bp"; rc8=$?
  eq "(8c) a TERM inside the save: still ends by it (143)" "$rc8" "143"
  [ -s "$S" ] && grep -q "$N" "$S" && [ -z "$(ls "$S".tmp.* 2>/dev/null)" ] && pass "(8c) and the save completed (renamed, no temp left)" || fail "(8c) a TERM inside the save lost it"
else abandon "$bp" "$TMP/go8"; fi
# (8d) the shutdown window: the save is done and a TERM is pending; a HUP that lands before the process ends must not
# replace it (CHECK_FAIL_HOLD_BEFORE_DIE=<file> holds right there)
# The HUP is sent only after the seam's ack (<file>.entered): saved state alone proves the rename, not that _busy is over.
reset; rm -f "$TMP/go8" "$TMP/go8d" "$TMP/go8.entered" "$TMP/go8d.entered"
CHECK_FAIL_TEST_MODE=1 CHECK_FAIL_HOLD_AFTER_PRINT="$TMP/go8" CHECK_FAIL_HOLD_BEFORE_DIE="$TMP/go8d" python3 -I "$D" "$S" < "$TMP/in8" > "$TMP/o8" 2>"$TMP/e8" & bp=$!
if entered "$TMP/go8" "(8d) after print" && { kill -TERM "$bp" 2>/dev/null; sleep 0.2; : > "$TMP/go8"; entered "$TMP/go8d" "(8d) shutdown window"; }; then
  kill -HUP "$bp" 2>/dev/null; sleep 0.3; : > "$TMP/go8d"; wait "$bp"; rc8=$?
  eq "(8d) a HUP in the shutdown window does not replace the pending TERM (143, not 129)" "$rc8" "143"
else abandon "$bp" "$TMP/go8" "$TMP/go8d"; fi
# (9) the sweep at start removes THIS host's temp files whose writer is gone and that are older than the age floor
# (10 min; CHECK_FAIL_SWEEP_MIN_AGE in test mode), under the state lock. Kept: old-format <state>.tmp.<pid> files, another
# host's file (its pid means nothing here: a shared or NFS state dir), a file younger than the floor, a live pid's file,
# a name that is not a temp file of ours.
H=$(python3 -I "$D" --host-id </dev/null 2>/dev/null)
reset; sh -c 'exit 0' & dp=$!; wait "$dp"
for f in "$S.tmp.$H.$dp" "$S.tmp.$dp" "$S.tmp.other-host.$dp" "$S.tmp.$H.$$" "$S.tmp.abc"; do : > "$f"; touch -d '-20 minutes' "$f"; done
: > "$S.tmp.$H.1$dp"; sh -c 'exit 0' & dq=$!; wait "$dq"; mv "$S.tmp.$H.1$dp" "$S.tmp.$H.$dq"   # young (now), writer gone
L 1 $N ok fine | feed >/dev/null
[ -n "$H" ] && [ ! -e "$S.tmp.$H.$dp" ] && pass "(9) this host's old temp file of a gone writer is swept" || fail "(9) this host's old dead-writer temp file stayed (host id [$H])"
[ -e "$S.tmp.$dp" ] && pass "(9) an old-format temp file (no host in its name) is never swept: a live writer elsewhere cannot be ruled out" || fail "(9) the old-format temp file was removed"
grep -q '1 old-format temp file' "$TMP/err" && pass "(9) and one stderr line counts the old-format files" || fail "(9) no line counting the old-format files (err: $(head -c 200 "$TMP/err"))"
[ -e "$S.tmp.other-host.$dp" ] && pass "(9) another host's temp file is kept (a pid probed here says nothing about it)" || fail "(9) another host's temp file was removed"
[ -e "$S.tmp.$H.$dq" ] && pass "(9) a temp file younger than the age floor is kept" || fail "(9) a young temp file was removed"
[ -e "$S.tmp.$H.$$" ] && [ -e "$S.tmp.abc" ] && pass "(9) a live pid's temp file and a non-pid name are kept" || fail "(9) a live pid's or a non-pid temp file was removed"
# (9c) the host id in a temp file's name: an app-specific 64-bit hash of /etc/machine-id, else of the FULL host name;
# these distinct values differ (a 64-bit id can collide, so this is not a uniqueness proof). Seams, test mode:
# CHECK_FAIL_MACHINE_ID_FILE, CHECK_FAIL_HOSTNAME
hid() { env CHECK_FAIL_TEST_MODE=1 "$@" timeout 10 python3 -I "$D" --host-id </dev/null 2>/dev/null; }
printf 'aaaa1111\n' > "$TMP/mid1"; printf 'aaaa2222\n' > "$TMP/mid2"
i1=$(hid CHECK_FAIL_MACHINE_ID_FILE="$TMP/mid1"); i2=$(hid CHECK_FAIL_MACHINE_ID_FILE="$TMP/mid2")
[[ "$i1" =~ ^[0-9a-f]{16}$ ]] && [ "$i1" != "$i2" ] && pass "(9c) two machine ids give two host ids (16 hex)" || fail "(9c) machine ids: [$i1] [$i2]"
g1=$(printf 'machine-id:aaaa1111' | sha256sum | cut -c1-16); g2=$(printf 'aaaa1111' | sha256sum | cut -c1-16)
[ -n "$i1" ] && [ "$i1" != "$g1" ] && [ "$i1" != "$g2" ] && pass "(9c) the id is app-specific: not a plain SHA-256 of the machine id" || fail "(9c) the id is a generic hash of the machine id ([$i1])"
j1=$(hid CHECK_FAIL_MACHINE_ID_FILE="$TMP/none" CHECK_FAIL_HOSTNAME=worker.example-a); j2=$(hid CHECK_FAIL_MACHINE_ID_FILE="$TMP/none" CHECK_FAIL_HOSTNAME=worker.example-b)
[[ "$j1" =~ ^[0-9a-f]{16}$ ]] && [ "$j1" != "$j2" ] && pass "(9c) no machine id: the full host name decides (worker.example-a and -b differ)" || fail "(9c) host names: [$j1] [$j2]"
k1=$(hid CHECK_FAIL_MACHINE_ID_FILE="$TMP/none" CHECK_FAIL_HOSTNAME=a_b); k2=$(hid CHECK_FAIL_MACHINE_ID_FILE="$TMP/none" CHECK_FAIL_HOSTNAME=a-b)
[ -n "$k1" ] && [ "$k1" != "$k2" ] && pass "(9c) names that one sanitizer would fold together (a_b, a-b) give two ids" || fail "(9c) a_b/a-b: [$k1] [$k2]"
# (9b) a REAL concurrent writer: A holds inside its save (its temp file written, not yet renamed; CHECK_FAIL_HOLD_IN_SAVE),
# B starts with the age floor at 0 and sweeps; A's file must survive and A must finish its save
reset; rm -f "$TMP/go9" "$TMP/go9.entered"
CHECK_FAIL_TEST_MODE=1 CHECK_FAIL_HOLD_IN_SAVE="$TMP/go9" python3 -I "$D" "$S" < "$TMP/in8" > "$TMP/o9" 2>"$TMP/e9" & pa=$!
if entered "$TMP/go9" "(9b)"; then
  held=$(ls "$S".tmp.* 2>/dev/null | head -n 1)
  : | CHECK_FAIL_TEST_MODE=1 CHECK_FAIL_SWEEP_MIN_AGE=0 python3 -I "$D" "$S" 2>/dev/null
  [ -n "$held" ] && [ -e "$held" ] && pass "(9b) a live writer's temp file, mid-save, survives another deduper's sweep" || fail "(9b) the live writer's temp file was swept (held=[$held])"
  : > "$TMP/go9"; wait "$pa"; rca=$?
  [ "$rca" = 0 ] && grep -q "$N" "$S" && [ -z "$(ls "$S".tmp.* 2>/dev/null)" ] && pass "(9b) and that writer then finishes its save" || fail "(9b) the held writer did not finish (rc=$rca)"
else abandon "$pa" "$TMP/go9"; fi
# (9d) the sweep runs only under the state lock (the one every LOCKED save holds): while another process holds it, a dead
# writer's old temp file is left alone (a pid reused by a new writer could be mid-save with that very name); once the
# lock is free, the next start sweeps it
reset; sh -c 'exit 0' & dp=$!; wait "$dp"; : > "$S.tmp.$H.$dp"; touch -d '-20 minutes' "$S.tmp.$H.$dp"; : >> "$S.lock"
flock "$S.lock" sh -c ': | CHECK_FAIL_TEST_MODE=1 python3 -I "$1" "$2" 2>/dev/null' _ "$D" "$S"
[ -e "$S.tmp.$H.$dp" ] && pass "(9d) while the state lock is held elsewhere, the sweep does not run" || fail "(9d) the sweep ran without the state lock"
: | CHECK_FAIL_TEST_MODE=1 python3 -I "$D" "$S" 2>/dev/null
[ ! -e "$S.tmp.$H.$dp" ] && pass "(9d) with the lock free, the next start sweeps it" || fail "(9d) the dead writer's file stayed with the lock free"
# (9e) an UNLOCKED writer (its lock call fails: CHECK_FAIL_FAULT_LOCK=1) does not hold the lock the sweep relies on, so
# its temp file is named outside every sweep pattern (<state>.nolock.<host id>.<pid>.<random>): held mid-save, it is
# not sweep-eligible even if its pid were reused, survives a locked sweeper (age floor 0), and then finishes its save
reset; rm -f "$TMP/go9" "$TMP/go9.entered"
CHECK_FAIL_TEST_MODE=1 CHECK_FAIL_FAULT_LOCK=1 CHECK_FAIL_HOLD_IN_SAVE="$TMP/go9" python3 -I "$D" "$S" < "$TMP/in8" > "$TMP/o9" 2>"$TMP/e9" & pa=$!
if entered "$TMP/go9" "(9e)"; then
  held=$(ls "$S".tmp.* "$S".nolock.* 2>/dev/null | head -n 1)
  case "$held" in
    "$S.nolock.$H.$pa."?*) pass "(9e) an unlocked writer's temp file is <state>.nolock.<host id>.<pid>.<random>: outside the sweep's patterns" ;;
    *) fail "(9e) an unlocked writer's temp file is sweep-eligible or misnamed ([$held])" ;;
  esac
  : | CHECK_FAIL_TEST_MODE=1 CHECK_FAIL_SWEEP_MIN_AGE=0 python3 -I "$D" "$S" 2>/dev/null
  [ -n "$held" ] && [ -e "$held" ] && pass "(9e) it survives a locked sweeper" || fail "(9e) the unlocked writer's temp file was swept (held=[$held])"
  : > "$TMP/go9"; wait "$pa"; rca=$?
  [ "$rca" = 0 ] && grep -q "$N" "$S" && [ -z "$(ls "$S".tmp.* "$S".nolock.* 2>/dev/null)" ] && pass "(9e) and finishes its save, no temp file left" || fail "(9e) the unlocked writer did not finish (rc=$rca)"
else abandon "$pa" "$TMP/go9"; fi
# (9f) an unlocked save creates its temp file exclusively and never through a symlink: a regular file, or a symlink,
# already at the very name it would pick is left untouched, and the save still succeeds under another name. The name
# is pinned (os.urandom and tempfile's candidate names patched) so the collision is deterministic; tries=2 proves the
# colliding name was really tried first and refused (a Python whose mkstemp ignored the patch would not test this).
mkdir -p "$TMP/x9f"
out9f=$(python3 -I - "$D" "$TMP/x9f" <<'PY9F'
import importlib.util, json, os, sys, tempfile
D, T = sys.argv[1], sys.argv[2]
import sys as _nobc; _nobc.dont_write_bytecode = True; spec = importlib.util.spec_from_file_location('cfd', D); m = importlib.util.module_from_spec(spec); spec.loader.exec_module(m)
os.urandom = lambda n: b'\0' * n
tries = []
def names():
    for n in ('00000000', 'fresh123', 'fresh456'):
        tries.append(n)
        yield n
tempfile._get_candidate_names = names     # private: tries=2 below proves mkstemp used it (else the collision is not tested)
def read(f):
    try:
        return open(f).read()
    except OSError:
        return None
for kind in ('file', 'link'):
    st = os.path.join(T, 'st-%s.json' % kind)
    name = '%s.nolock.%s.%d.00000000' % (st, m.HOST, os.getpid())
    victim = os.path.join(T, 'victim-%s' % kind)
    open(victim, 'w').write('victim')
    if kind == 'file':
        open(name, 'w').write('orphan')
    else:
        os.symlink(victim, name)
    del tries[:]
    ok = m.save(st, {'a': [1, 'd', 'x']}, locked=False)
    if kind == 'file':
        intact = read(name) == 'orphan'
    else:
        intact = os.path.islink(name) and os.readlink(name) == victim and read(victim) == 'victim'
    saved = ok and read(st) is not None and json.loads(read(st)) == {'a': [1, 'd', 'x']}
    left = [n for n in os.listdir(T) if n.startswith(os.path.basename(st) + '.nolock.') and n != os.path.basename(name)]
    print(kind, 'intact' if intact else 'CLOBBERED', 'saved' if saved else 'NOTSAVED', 'left=%d' % len(left), 'tries=%d' % len(tries))
PY9F
)
eq "(9f) a regular file already at the unlocked save's name: untouched, and the save succeeds elsewhere" "$(echo "$out9f" | grep '^file')" "file intact saved left=0 tries=2"
eq "(9f) a symlink already at that name: not followed (its target untouched), the save succeeds elsewhere" "$(echo "$out9f" | grep '^link')" "link intact saved left=0 tries=2"
rm -rf "$TMP/x9f"
# (9g) leftover .nolock. files (a hard kill mid-save in unlocked mode) are counted in the same stderr line as the
# old-format files, and never removed
reset; sh -c 'exit 0' & dp=$!; wait "$dp"
: > "$S.nolock.$H.$dp.abc123"; : > "$S.tmp.$dp"; touch -d '-20 minutes' "$S.nolock.$H.$dp.abc123" "$S.tmp.$dp"
L 1 $N ok fine | feed >/dev/null
grep '1 old-format temp file' "$TMP/err" | grep -q '1 unlocked-save temp file' && pass "(9g) one stderr line counts the old-format and the .nolock. files" || fail "(9g) no line counting the .nolock. files (err: $(head -c 300 "$TMP/err"))"
[ -e "$S.nolock.$H.$dp.abc123" ] && [ -e "$S.tmp.$dp" ] && pass "(9g) and neither is removed" || fail "(9g) a counted leftover was removed"
reset
grep -q 'check-fail-dedupe.py' "$F" && pass "the follower calls the dedupe script" || fail "follower does not call the dedupe script"
grep -q '9>&-' "$F" && pass "(3) the follower's children are started with fd 9 closed" || fail "(3) children keep the lock fd"
grep -qE '\bsed\b' "$F" && fail "(4) a sed stage follows the deduper" || pass "(4) no stage after the deduper"
bash -n "$W" && bash -n "$F" && pass "bash -n" || fail "bash -n"
echo "---"; echo "$PASS passed, $FAIL failed"; [ "$FAIL" -eq 0 ]
