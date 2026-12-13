#!/usr/bin/env bash
# dreamteam — tests/test-sen-watch-lanes.sh: sen-watch.sh runs the plan's lane-request pull every minute.
#
# Since the plan moved to ubox0 (11-27) Hearth's Park, Resume and "Run the sweep now" queue requests there; sen-watch
# runs the plan's scripts/lane_requests.py every 60 s on familiar to take and apply them (plan FRICTION d6bdefa, Sen
# 12-12 20:24). What sen-watch must hold:
#   • the run is bounded by timeout -k 5 30 and its loop sleeps 60 s;
#   • every output line reaches the watch as ONE "[lanes] ..." line (no doubled prefix), controls made visible;
#   • a non-zero exit is a line of its own, never silence; stderr (a traceback) is kept, not dropped;
#   • the same failure output repeats at most hourly; a new output, or the same one after a quiet run, prints again.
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
grep -q 'timeout -k 5 "${LANES_TIMEOUT:-30}" "$LANE_PY" "$LANE_REQUESTS" 2>&1' "$W" && pass "bounded by timeout -k 5 30, stderr kept" || fail "the run is not bounded by timeout -k 5 30 with stderr kept"
grep -q 'srv/plan.realm.watch/scripts/lane_requests.py' "$W" && pass "it runs the plan's own script" || fail "not the plan's scripts/lane_requests.py"
bash -n "$W" && pass "sen-watch.sh parses" || fail "sen-watch.sh has a syntax error"
source <(sed -n '/^lane_requests_once() {/,/^}/p; /^lanes_emit() {/,/^}/p' "$W")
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

stub 'printf "[lanes] x\033[2Jy\r\n"'
out=$(lane_requests_once); [ "$out" = '[lanes] x^[[2Jy^M' ] && pass "controls are made visible" || fail "got: $(printf '%q' "$out")"

stub 'sleep 5'
SECONDS=0; out=$(LANES_TIMEOUT=1 lane_requests_once)
[ "$SECONDS" -lt 4 ] && [ "$out" = "[lanes] lane_requests.py exited 124" ] && pass "a hung run is cut at the bound and says so" || fail "after $SECONDS s: $out"

LANES_LAST=""; LANES_AT=0
a=$(lanes_emit "[lanes] no usable key"; echo "|$LANES_LAST")
LANES_LAST="[lanes] no usable key"; LANES_AT=$(date +%s)
b=$(lanes_emit "[lanes] no usable key")
[ "$a" = "[lanes] no usable key"$'\n'"|[lanes] no usable key" ] && [ -z "$b" ] && pass "the same failure is not repeated within the hour" || fail "a=$a b=$b"
LANES_AT=$(( $(date +%s) - 3601 ))
b=$(lanes_emit "[lanes] no usable key"); [ "$b" = "[lanes] no usable key" ] && pass "it repeats after an hour" || fail "not repeated after an hour: $b"
LANES_AT=$(date +%s)
b=$(lanes_emit "[lanes] took 1: 43 park parked"); [ "$b" = "[lanes] took 1: 43 park parked" ] && pass "a new line always prints" || fail "a new line was held: $b"
lanes_emit ""; [ -z "$LANES_LAST" ] && pass "a quiet run resets, so a returning failure prints again" || fail "LANES_LAST kept: $LANES_LAST"
finish
