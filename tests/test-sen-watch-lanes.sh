#!/usr/bin/env bash
# dreamteam — tests/test-sen-watch-lanes.sh: sen-watch.sh runs the plan's lane-request pull every minute.
#
# Since the plan moved to ubox0 (11-27) Hearth's Park, Resume and "Run the sweep now" queue requests there; sen-watch
# runs the plan's scripts/lane_requests.py every 60 s on familiar to take and apply them (plan FRICTION d6bdefa, Sen
# 12-12 20:24). What sen-watch must hold:
#   • the run is bounded by timeout -k 5 30 and its loop sleeps 60 s;
#   • every output line reaches the watch as ONE "[lanes] ..." line (no doubled prefix); every byte outside printable
#     ASCII is "?", a tab a space, a NUL nothing; at most LANES_CAP bytes are read back, and a cut says so;
#   • a non-zero exit is a line of its own even after a partial line, never silence; stderr (a traceback) is kept;
#   • the run writes to a file, so a stray child holding the descriptor never stalls the loop; TERM ignored: -k 5;
#   • the same FAILURE repeats at most hourly; a "took" line always prints; a quiet run resets (xreview r1 on #399);
#   • a setup failure (temp file, file limit) is one fixed [lanes] line, nothing on stderr; when the run ends, however
#     it ends, its process group is killed, so no worker or child outlives it (xreview r5 on #399).
# ISOLATION: lane_requests_once and lanes_emit are cut out of the script and run against stub runners (LANE_PY,
# LANE_REQUESTS, LANES_TIMEOUT); the REAL functions run unmodified. No plan, no network.
#
# Run standalone:  bash tests/test-sen-watch-lanes.sh
set -uo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
W="$ROOT/scripts/sen-watch.sh"
TMP="$(mktemp -d)"; trap 'rm -rf "$TMP"' EXIT
PASS=0; FAIL=0
pass() { echo "PASS: $1"; PASS=$((PASS + 1)); }
fail() { echo "FAIL: $1"; FAIL=$((FAIL + 1)); }
finish() { echo "---"; echo "$PASS passed, $FAIL failed"; [ "$FAIL" -eq 0 ]; exit; }

grep -q '^( sleep 30; while true; do lanes_emit "$(lane_requests_once)"; sleep 60; done ) &$' "$W" && pass "the loop runs every 60 s" || fail "no 60 s lane-requests loop"
grep -qF 'exec setsid timeout -k 5 "${LANES_TIMEOUT:-30}" "$LANE_PY" "$LANE_REQUESTS" ) > "$f" 2>&1 < /dev/null &' "$W" && pass "bounded by timeout -k 5 30 in its own session, stderr kept, output to a file" || fail "the run is not bounded by setsid timeout -k 5 30 with stdout and stderr to a file"
grep -q 'srv/plan.realm.watch/scripts/lane_requests.py' "$W" && pass "it runs the plan's own script" || fail "not the plan's scripts/lane_requests.py"
bash -n "$W" && pass "sen-watch.sh parses" || fail "sen-watch.sh has a syntax error"
source <(sed -n '/^lineout() {/,/^}/p; /^lane_requests_once() {/,/^}/p; /^lanes_emit() {/,/^}/p' "$W")
declare -F lane_requests_once >/dev/null && declare -F lanes_emit >/dev/null && pass "both functions are defined in sen-watch.sh" || { fail "lane_requests_once or lanes_emit is missing"; finish; }

stub() { printf '#!/usr/bin/env bash\n%s\n' "$1" > "$TMP/runner"; chmod +x "$TMP/runner"; }
export LANE_PY=bash LANE_REQUESTS="$TMP/runner"

stub 'exit 0'
out=$(lane_requests_once); [ -z "$out" ] && pass "a quiet run says nothing" || fail "a quiet run said: $out"

stub 'echo "[lanes] took 2: 41 park parked, 42 sweep swept"'
out=$(lane_requests_once); [ "$out" = "[lanes] took 2: 41 park parked, 42 sweep swept" ] && pass "one [lanes] line, prefix not doubled" || fail "got: $out"

stub 'echo "[lanes] the plan could not be reached; nothing taken"; exit 3'
out=$(lane_requests_once)
[ "$out" = "$(printf '[lanes] the plan could not be reached; nothing taken\n[lanes] lane_requests.py exited 3')" ] && pass "a failure and its exit are lines" || fail "got: $out"

stub 'echo "Traceback (most recent call last):" >&2; echo "ImportError: no plan_realm_watch" >&2; exit 1'
out=$(lane_requests_once)
case "$out" in *"[lanes] Traceback"*"[lanes] ImportError: no plan_realm_watch"*"[lanes] lane_requests.py exited 1"*) pass "stderr is kept as [lanes] lines";; *) fail "stderr lost: $out";; esac

stub 'printf "[lanes] x\033[2Jy\r\tz\000w\302\233q\177\n"'
out=$(lane_requests_once); [ "$out" = '[lanes] x?[2Jy? zw??q?' ] && pass "controls, NUL, tab, DEL and C1 bytes are neutralised" || fail "got: $(printf '%q' "$out")"

stub 'printf "partial"; exit 3'
out=$(lane_requests_once); [ "$out" = "$(printf '[lanes] partial\n[lanes] lane_requests.py exited 3')" ] && pass "a partial line, then the exit as its own line" || fail "got: $(printf '%q' "$out")"

stub 'printf "err-partial" >&2; sleep 5'
out=$(LANES_TIMEOUT=1 lane_requests_once); [ "$out" = "$(printf '[lanes] err-partial\n[lanes] lane_requests.py exited 124')" ] && pass "partial stderr, then the timeout as its own line" || fail "got: $(printf '%q' "$out")"

stub 'sleep 5'
SECONDS=0; out=$(LANES_TIMEOUT=1 lane_requests_once)
[ "$SECONDS" -lt 4 ] && [ "$out" = "[lanes] lane_requests.py exited 124" ] && pass "a hung run is cut at the bound and says so" || fail "after $SECONDS s: $out"

stub 'setsid sleep 8 & echo "[lanes] took 1: 50 sweep swept"; exit 0'
SECONDS=0; out=$(LANES_TIMEOUT=2 lane_requests_once)
[ "$SECONDS" -lt 4 ] && [ "$out" = "[lanes] took 1: 50 sweep swept" ] && pass "a detached child holding the descriptor does not stall the run" || fail "after $SECONDS s: $out"

stub 'trap "" TERM; sleep 30'
SECONDS=0; out=$(LANES_TIMEOUT=1 lane_requests_once)
[ "$SECONDS" -lt 9 ] && [ "$out" = "[lanes] lane_requests.py exited 137" ] && pass "a runner that ignores TERM is killed after -k 5" || fail "after $SECONDS s: $out"

stub 'head -c 100000 /dev/zero | tr "\\000" "x"; echo; exit 0'
out=$(LANES_CAP=500 lane_requests_once)
n=$(printf '%s' "$out" | wc -c)
[ "$n" -lt 700 ] && case "$out" in *"[lanes] output cut at 500 bytes (it wrote 65536)"$'\n'"[lanes] lane_requests.py exited 153") true;; *) false;; esac && pass "a flood stops at the file limit (exit 153), is cut at the cap, and says so" || fail "$n bytes: ${out: -120}"
# a child left behind writes after the run has returned: the file limit still stops it (its head dies of SIGXFSZ, 153);
# control: the same child with no limit in force finishes its write (0), so the probe can see both outcomes
# ROW b20d9cd: the runner must not return until the child has MADE ITS OWN SESSION (it writes $TMP/started as its first
# act, after setsid has run): lane_requests_once kills the run's whole process group the moment the run returns, and a
# child still in that group (its setsid not yet run, the runner having exited at once) died of that KILL before it ever
# wrote, so the side file stayed empty (measured: 3 of 3 empty by hand on serialhub, gpu0 and gpu1 alike; with the wait,
# 5 of 5 gave 153). A child that has left the group is the case this probe is about; the bounded wait (10 s) only ends
# the runner, never the assertion.
stub "(setsid bash -c 'echo started > $TMP/started; sleep 1; head -c 200000 /dev/zero; echo \$? > $TMP/side' 2>/dev/null &) ; n=0; while [ ! -e $TMP/started ] && [ \$n -lt 200 ]; do sleep 0.05; n=\$((n+1)); done; exit 0"   # its own notice off the capped file
rm -f "$TMP/side" "$TMP/started"; out=$(LANES_FILE_KB=16 LANES_TIMEOUT=3 lane_requests_once); sleep 3
[ "$(cat "$TMP/side" 2>/dev/null)" = 153 ] && pass "a child left behind is stopped at the file limit" || fail "stray child exit: $(cat "$TMP/side" 2>/dev/null)"
rm -f "$TMP/side" "$TMP/started"; ( bash "$TMP/runner" > "$TMP/ctl.out" 2>&1 ); sleep 3
[ "$(cat "$TMP/side" 2>/dev/null)" = 0 ] && pass "control: without the limit the same child writes it all" || fail "control exit: $(cat "$TMP/side" 2>/dev/null)"

# lanes_emit: consecutive calls in THIS shell, as the loop runs them; output to files, state read after each
E="$TMP/emit"; LANES_LAST=""; LANES_AT=0
F="$(printf '[lanes] no usable key\n[lanes] lane_requests.py exited 2')"
lanes_emit "$F" > "$E.1"; lanes_emit "$F" > "$E.2"
[ "$(cat "$E.1")" = "$F" ] && [ ! -s "$E.2" ] && [ "$LANES_LAST" = "$F" ] && pass "a repeated failure is held within the hour" || fail "first=$(cat "$E.1") second=$(cat "$E.2")"
LANES_AT=$(( $(date +%s) - 3601 )); lanes_emit "$F" > "$E.3"
[ "$(cat "$E.3")" = "$F" ] && pass "it repeats after an hour" || fail "not repeated after an hour"
T="[lanes] took 1: 43 park parked"
lanes_emit "$T" > "$E.4"; lanes_emit "$T" > "$E.5"
[ "$(cat "$E.4")" = "$T" ] && [ "$(cat "$E.5")" = "$T" ] && pass "a took line always prints, even twice" || fail "took held: $(cat "$E.5")"
lanes_emit "$F" > "$E.6"
[ "$(cat "$E.6")" = "$F" ] && pass "a failure after a different line prints again" || fail "held after a took line"
M="$(printf '[lanes] took 1: 44 park parked\n[lanes] lane_requests.py exited 5')"
lanes_emit "$M" > "$E.m1"; lanes_emit "$M" > "$E.m2"
[ "$(cat "$E.m1")" = "$M" ] && [ "$(cat "$E.m2")" = "[lanes] took 1: 44 park parked" ] && pass "a took line beside a repeated failure still prints; the failure is held" || fail "mixed: $(cat "$E.m2")"
lanes_emit "" > "$E.7"; lanes_emit "$F" > "$E.8"
[ -z "$(cat "$E.7")" ] && [ "$(cat "$E.8")" = "$F" ] && pass "a quiet run resets, so a returning failure prints again" || fail "not reset"
# xreview r3 on #399: nothing reaches the watch's stderr unprefixed when a run is forced down: TERM ignored (-k 5),
# the file limit (SIGXFSZ), and the supervisor itself killed (SIGKILL to timeout); measured clean 12-13 10:27
stub 'trap "" TERM; sleep 30'
out=$(LANES_TIMEOUT=1 lane_requests_once 2>"$TMP/e1")
stub 'head -c 100000 /dev/zero'
out=$(LANES_CAP=100 LANES_FILE_KB=4 lane_requests_once 2>"$TMP/e2")
stub 'echo "[lanes] about to go"; kill -9 $PPID; sleep 2'
out=$(LANES_TIMEOUT=5 lane_requests_once 2>"$TMP/e3")
[ "$out" = "$(printf '[lanes] about to go\n[lanes] lane_requests.py exited 137')" ] && pass "a killed supervisor is a [lanes] exit line" || fail "got: $out"
[ ! -s "$TMP/e1" ] && [ ! -s "$TMP/e2" ] && [ ! -s "$TMP/e3" ] && pass "no unprefixed stderr on a forced end" || fail "stderr leaked: $(cat "$TMP/e1" "$TMP/e2" "$TMP/e3")"
# xreview r5 on #399, item 1: a setup failure is one fixed [lanes] line and nothing reaches stderr
stub 'touch "$0.ran"'
rm -f "$TMP/runner.ran"
out=$(STATE="$TMP/no/such/dir" lane_requests_once 2>"$TMP/s1")
[ "$out" = "[lanes] cannot make a temp file" ] && [ ! -s "$TMP/s1" ] && [ ! -e "$TMP/runner.ran" ] && pass "no temp file: one fixed line, no stderr, not run" || fail "mktemp: out=$out err=$(cat "$TMP/s1")"
out=$( mktemp() { echo "$TMP/no/such/dir/lanes.x"; }; lane_requests_once 2>"$TMP/s2")
[ "$out" = "[lanes] cannot write its temp file" ] && [ ! -s "$TMP/s2" ] && [ ! -e "$TMP/runner.ran" ] && pass "an unwritable temp file: one fixed line, no stderr, not run" || fail "open: out=$out err=$(cat "$TMP/s2")"
out=$(LANES_FILE_KB=x lane_requests_once 2>"$TMP/s3")
[ "$out" = "[lanes] cannot set the file limit; nothing was run" ] && [ ! -s "$TMP/s3" ] && [ ! -e "$TMP/runner.ran" ] && pass "a file limit that cannot be set: one fixed line, no stderr, not run" || fail "ulimit: out=$out err=$(cat "$TMP/s3")"
[ -z "$(ls "$TMP"/lanes.* 2>/dev/null)" ] && pass "no temp file is left behind" || fail "left: $(ls "$TMP"/lanes.*)"
LANES_LAST=""; LANES_AT=0; C="[lanes] cannot make a temp file"
lanes_emit "$C" > "$E.c1"; lanes_emit "$C" > "$E.c2"
[ "$(cat "$E.c1")" = "$C" ] && [ ! -s "$E.c2" ] && pass "a repeated setup failure is held within the hour" || fail "setup failure: $(cat "$E.c1") / $(cat "$E.c2")"

# item 2: the supervisor killed mid-run: the worker and its child are gone once the call returns. Control: the same
# run under a bare timeout (no group kill) leaves the child alive, so the probe can see a survivor.
alive() { local st; st=$(ps -o stat= -p "$1" 2>/dev/null) || return 1; case "$st" in Z*|"") return 1;; esac; }
gone() { local i; for i in $(seq 20); do alive "$1" || return 0; sleep 0.1; done; return 1; }
stub "sleep 300 & echo \$! > $TMP/kid; echo \$\$ > $TMP/worker; echo '[lanes] about to go'; kill -9 \$PPID; sleep 300"
rm -f "$TMP/kid" "$TMP/worker"; SECONDS=0
out=$(LANES_TIMEOUT=20 STATE="$TMP" lane_requests_once 2>"$TMP/s4"); kid=$(cat "$TMP/kid"); wk=$(cat "$TMP/worker")
[ "$SECONDS" -lt 5 ] && [ -n "$kid" ] && [ -n "$wk" ] && gone "$wk" && gone "$kid" && [ ! -s "$TMP/s4" ] && pass "a killed supervisor leaves no worker or child behind" || { fail "survivors after $SECONDS s: worker $wk $(ps -o stat= -p "$wk"), child $kid $(ps -o stat= -p "$kid")"; kill -9 "$wk" "$kid" 2>/dev/null; }
rm -f "$TMP/kid" "$TMP/worker"
{ ( exec setsid timeout -k 5 20 bash "$TMP/runner" ) > "$TMP/ctl2.out" 2>&1; } 2>/dev/null; sleep 0.3; kid=$(cat "$TMP/kid"); wk=$(cat "$TMP/worker")
pg=$(ps -o pgid= -p "$kid" 2>/dev/null | tr -d ' ')
alive "$kid" && pass "control: under a bare timeout the same kill leaves the child alive" || fail "control saw no survivor (child $kid)"
[ -n "$pg" ] && [ "$pg" -gt 1 ] && kill -9 -- "-$pg" 2>/dev/null; kill -9 "$wk" "$kid" 2>/dev/null
finish
