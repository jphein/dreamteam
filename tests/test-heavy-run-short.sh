#!/usr/bin/env bash
# heavy-run.sh: the short-job lane (Flow e984b90d). A job that declares --expect-secs N with N <= 60 is admitted ahead of
# the jobs that did not (same slots, same lane cap and load hold); an undeclared job, or one that declares more than 60,
# keeps arrival order, and so do two short jobs between themselves. A short job that runs past what it declared is logged,
# and its lane's next short job waits in arrival order.
set -u
R="$(cd "$(dirname "$0")/.." && pwd)"; S="$R/scripts/heavy-run.sh"
pass=0; fail=0
ok()  { echo "PASS: $*"; pass=$((pass + 1)); }
bad() { echo "FAIL: $*"; fail=$((fail + 1)); }
T=$(mktemp -d "${XDG_RUNTIME_DIR:-$HOME/.cache}/test-heavy-short.XXXXXX") || { echo "FAIL: mktemp"; exit 1; }
trap '[ "$BASHPID" != "$$" ] || rm -rf -- "$T"' EXIT
mkdir -p "$T/cwd" "$T/home/.cache" "$T/shim" && cd -- "$T/cwd" || { echo "FAIL: cd"; exit 1; }
export HOME="$T/home" HEAVY_RUN_LOCK="$T/lock" HEAVY_RUN_SMALL_LOCK="$T/small" HEAVY_RUN_POLL=1 HEAVY_RUN_QPOLL=1
unset LANE LANE_TMP_BASE LANE_TMP_ALLOW_TMPFS AGENT_MAIL_FROM ASK_WHO CLAUDECODE HEAVY_RUN_SLOTS HEAVY_RUN_HOST_SLOTS HEAVY_RUN_MAX_HOLD HEAVY_RUN_LANE_CAP HEAVY_RUN_MEMINFO HEAVY_RUN_ADMIT_SETTLE HEAVY_RUN_ADMIT_POLL
export HEAVY_RUN_MEM_FLOOR_MB=0 HEAVY_RUN_MIN_FREE_GB=0 HEAVY_RUN_CONFIG=/nonexistent/config.json HEAVY_RUN_HOSTS="gate-a"
export HEAVY_RUN_QPOLL_MIN=1 HEAVY_RUN_MAX_LOAD=0 HEAVY_RUN_MAX_PAYLOAD=0 HEAVY_RUN_LANE_CAP=0
printf '#!/bin/sh\nprintf "Type\\next4\\n"\n' > "$T/shim/df"; chmod +x "$T/shim/df"; export PATH="$T/shim:$PATH"

# hold the small slot until $T/release exists, so the jobs queued behind it go in the order the queue gives
hold() { rm -f "$T/held" "$T/release"
  bash "$S" --small --who holder --wait 60 -- bash -c 'touch "$1/held"; until [ -e "$1/release" ]; do sleep 0.1; done' _ "$T" > /dev/null 2>&1 &
  HP=$!; for _ in $(seq 1 100); do [ -e "$T/held" ] && return 0; sleep 0.1; done; return 1; }
# q NAME [heavy-run options]: queue a job that appends NAME to $T/order; waits until its ticket is in the queue dir
q() { local n=$1 c; shift; c=$(ls "$T/small.queue" 2>/dev/null | wc -l)
  bash "$S" --small --wait 60 "$@" -- bash -c 'echo "$1" >> "$2/order"' _ "$n" "$T" > "$T/out.$n" 2>&1 &
  BG+=($!); for _ in $(seq 1 100); do [ "$(ls "$T/small.queue" 2>/dev/null | wc -l)" -gt "$c" ] && break; sleep 0.05; done
  sleep 0.05; }
# run the queued jobs: release the holder, wait for all, give the order as one line
go() { touch "$T/release"; wait "$HP" "${BG[@]}" 2>/dev/null; tr '\n' ' ' < "$T/order" 2>/dev/null | sed 's/ $//'; }
case_() { rm -f "$T/order"; BG=(); hold || bad "$1: the holder never started"; }

case_ "short ahead"
q long1 --who lane-a; q long2 --who lane-b; q short --who lane-c --expect-secs 5
got=$(go)
[ "$got" = "short long1 long2" ] && ok "a job declaring --expect-secs 5 queued behind two long jobs runs first" \
  || bad "short ahead: order [$got], want [short long1 long2]; $(cut -c1-200 "$T/out.short")"

case_ "over 60"
q long1 --who lane-a; q s61 --who lane-c --expect-secs 61
got=$(go)
[ "$got" = "long1 s61" ] && ok "a job declaring 61 s keeps arrival order" || bad "over 60: order [$got], want [long1 s61]"

case_ "undeclared"
q long1 --who lane-a; q long2 --who lane-b
got=$(go)
[ "$got" = "long1 long2" ] && ok "undeclared jobs keep arrival order" || bad "undeclared: order [$got]"

case_ "two shorts"
q long1 --who lane-a; q shortA --who lane-c --expect-secs 10; q shortB --who lane-d --expect-secs 60
got=$(go)
[ "$got" = "shortA shortB long1" ] && ok "two short jobs keep arrival order between them, both ahead of the long one" \
  || bad "two shorts: order [$got], want [shortA shortB long1]"

# a bad value is refused before anything is queued
for v in 0 -1 abc 1.5 ''; do
  bash "$S" --small --wait 5 --expect-secs "$v" -- true > /dev/null 2> "$T/err"; rc=$?
  [ "$rc" = 22 ] && ok "--expect-secs '$v' is refused (22)" || bad "--expect-secs '$v': rc $rc $(cut -c1-160 "$T/err")"
done

# an overrun: a short job that declared 1 s and ran 3 s is logged, and its lane's next short job waits in arrival order
bash "$S" --small --who lane-o --wait 30 --expect-secs 1 -- sleep 3 > /dev/null 2> "$T/err.o"; rc=$?
[ "$rc" = 0 ] && grep -q 'ran [0-9]*s, past the 1s it declared' "$T/err.o" && ok "a short job that overran says so and keeps its status" \
  || bad "overrun: rc $rc, $(cut -c1-200 "$T/err.o")"
case_ "after an overrun"
q long1 --who lane-a; q again --who lane-o --expect-secs 5
got=$(go)
[ "$got" = "long1 again" ] && ok "the overrunning lane's next short job waits in arrival order" || bad "after an overrun: order [$got], want [long1 again]"
grep -q "last short job ran past" "$T/out.again" && ok "and the run says why" || bad "no line on the overrun: $(cut -c1-200 "$T/out.again")"
case_ "the one after that"
q long1 --who lane-a; q third --who lane-o --expect-secs 5
got=$(go)
[ "$got" = "third long1" ] && ok "the overrun counts once: the lane's following short job goes first again" || bad "the one after: order [$got]"

echo "heavy-run short: $pass passed, $fail failed"; [ "$fail" = 0 ]
