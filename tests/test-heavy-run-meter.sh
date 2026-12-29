#!/usr/bin/env bash
# scripts/heavy-run-meter.sh (Flow ad0149a0, 2026-12-25): the payload meter heavy-run's admission cap reads.
# Covers: no units reads payload=0 with the load and nproc; a unit whose cgroup holds a process past 10 s that is none of
# heavy-run's own is WORKING; heavy-run.sh itself (as a shell's script operand or as the program), the --detach wrapper
# line, sleep and flock are not, even when old; a fresh (under 10 s) helper is not; a payload in a cgroup BELOW the unit's
# counts; a --host run's ssh (its command names heavy-run.sh) is not, any other ssh is; a job script NAMED like
# test-heavy-run.sh is payload (the exact basename decides); a unit with no ControlGroup or a gone cgroup is not payload
# and the read still succeeds; a non-heavy-run unit line is ignored; --json gives payload, load, nproc and every unit;
# a failing systemctl, an unreadable load, a bad nproc and an unreadable clock are 3 with nothing on stdout; a bad
# argument is 22. Every input is a seam: a stub systemctl, a cgroup tree, a /proc tree, a loadavg file, nproc, CLK_TCK.
set -uo pipefail
R="$(cd "$(dirname "$0")/.." && pwd)"; M="$R/scripts/heavy-run-meter.sh"
pass=0; fail=0
ok()  { echo "PASS: $*"; pass=$((pass + 1)); }
bad() { echo "FAIL: $*"; fail=$((fail + 1)); }
unset STUB_SC_FAIL STUB_SHOW_FAIL STUB_SLEEP_REAL HEAVY_RUN_CAPPED   # never the caller's (xreview r1 of #681, item 7)
T=$(mktemp -d "${XDG_RUNTIME_DIR:-$HOME/.cache}/test-hr-meter.XXXXXX") || { echo "FAIL: mktemp"; exit 1; }
trap '[ "$BASHPID" != "$$" ] || rm -rf -- "$T"' EXIT
[ -f "$M" ] || { echo "FAIL: no $M"; echo "test-heavy-run-meter: 0 passed, 1 failed"; exit 1; }

# the fixture: a stub systemctl reading $T/units (list-units) and $T/cg.<unit> (show -p ControlGroup), a cgroup root,
# a /proc root whose clock (uptime) reads 1000.00 s at CLK_TCK 100, so a process started at tick 98000 is 20 s old
mkdir -p "$T/sb" "$T/cg" "$T/proc"
cat > "$T/sb/systemctl" <<'EOF'
#!/usr/bin/env bash
[ -z "${STUB_SC_FAIL:-}" ] || exit 1
case " $* " in
  *" list-units "*) cat "$STUB_DIR/units" 2>/dev/null; exit 0 ;;
  *" show "*" ${STUB_SHOW_FAIL:-none} ") exit 1 ;;
  *" show "*) u=${*: -1}; cat "$STUB_DIR/cg.$u" 2>/dev/null; exit 0 ;;
esac
exit 1
EOF
chmod +x "$T/sb/systemctl"
export STUB_DIR="$T" HEAVY_RUN_SYSTEMCTL="$T/sb/systemctl" HEAVY_RUN_CGROOT="$T/cg" HEAVY_RUN_PROC="$T/proc"
export HEAVY_RUN_LOADAVG="$T/loadavg" HEAVY_RUN_NPROC=8 HEAVY_RUN_CLK_TCK=100
echo "1000.00 4000.00" > "$T/proc/uptime"
echo "3.25 2.00 1.00 1/100 999" > "$T/loadavg"
: > "$T/units"
NEXTPID=1000
reset() { rm -rf -- "$T/cg" "$T/proc"/[0-9]* "$T"/cg.*; mkdir -p "$T/cg"; : > "$T/units"; }
unit() {   # unit NAME: an active heavy-run unit with its own cgroup
  printf '%s loaded active running desc with spaces\n' "$1" >> "$T/units"
  echo "/app.slice/$1" > "$T/cg.$1"; mkdir -p "$T/cg/app.slice/$1"; : > "$T/cg/app.slice/$1/cgroup.procs"
}
proc() {   # proc UNIT[/SUBCG] AGE_S ARGV...: a process in that cgroup, AGE_S seconds old
  local where=$1 age=$2 pid; shift 2
  NEXTPID=$((NEXTPID + 1)); pid=$NEXTPID
  mkdir -p "$T/cg/app.slice/$where" "$T/proc/$pid"
  echo "$pid" >> "$T/cg/app.slice/$where/cgroup.procs"
  printf '%s\0' "$@" > "$T/proc/$pid/cmdline"
  printf '%s (%s) S 1 1 1 0 -1 0 0 0 0 0 0 0 0 0 20 0 1 0 %s 0 0\n' "$pid" "${1##*/}" "$(( (1000 - age) * 100 ))" > "$T/proc/$pid/stat"
}
run() { out=$(bash "$M" "$@" 2> "$T/err"); rc=$?; }
U1=heavy-run-a-1-1.service U2=heavy-run-b-2-2.service U3=heavy-run-c-3-3.service

# 1. no units: payload 0, the load's first field, nproc
reset; run
[ $rc -eq 0 ] && [ "$out" = "payload=0 load=3.25 nproc=8" ] && ok "no units: payload=0 load=3.25 nproc=8" || bad "no units: rc $rc '$out' $(cat "$T/err")"

# 2. a payload process past 10 s makes its unit WORKING; --json names it
reset; unit $U1; proc $U1 100 bash /x/scripts/heavy-run.sh --wait 60 -- bash tests/run.sh; proc $U1 20 bash tests/run.sh
run
[ $rc -eq 0 ] && [ "$out" = "payload=1 load=3.25 nproc=8" ] && ok "a 20 s payload process: payload=1" || bad "payload: rc $rc '$out'"
run --json
[ "$out" = "{\"payload\":1,\"load\":3.25,\"nproc\":8,\"units\":[{\"unit\":\"$U1\",\"payload\":true}]}" ] && ok "--json: payload, load, nproc, units" || bad "--json: '$out'"
printf '%s' "$out" | python3 -c 'import json, sys; json.load(sys.stdin)' 2>/dev/null && ok "--json parses" || bad "--json does not parse"

# 3. a waiter-only unit (heavy-run.sh, the wrapper, sleep, flock; all old) is not payload
reset; unit $U1
proc $U1 500 /usr/bin/bash -c 'echo "heavy-run: unit $1, class $2, started $(date)"; shift 2; bash "$@"' heavy-run $U1 heavy /x/scripts/heavy-run.sh --wait 60 -- bash x.sh
proc $U1 500 bash /x/scripts/heavy-run.sh --wait 60 --who w --attached -- bash x.sh
proc $U1 500 bash /x/scripts/heavy-run.sh --wait 60 --who w --attached -- bash x.sh
proc $U1 30 sleep 30
proc $U1 50 flock -w 60 9
proc $U1 50 /x/scripts/heavy-run.sh --wait 60 -- bash x.sh
run
[ "$out" = "payload=0 load=3.25 nproc=8" ] && ok "waiter-only unit (heavy-run.sh, wrapper, sleep, flock): not payload" || bad "waiter-only: '$out'"
# negative control: the same unit plus one real job process is payload
proc $U1 15 python3 -I job.py
run; [ "$out" = "payload=1 load=3.25 nproc=8" ] && ok "the same unit plus a 15 s job process: payload" || bad "waiter + job: '$out'"

# 4. a fresh helper (under 10 s) is not payload; at 10 s it is
reset; unit $U1; proc $U1 500 bash /x/scripts/heavy-run.sh --wait 60 -- x; proc $U1 3 python3 -I -c 'import os'
proc $U1 9 grep -c x
run; [ "$out" = "payload=0 load=3.25 nproc=8" ] && ok "helpers 3 s and 9 s old: not payload" || bad "fresh helper: '$out'"
reset; unit $U1; proc $U1 10 make all
run; [ "$out" = "payload=1 load=3.25 nproc=8" ] && ok "a process exactly 10 s old: payload" || bad "10 s: '$out'"

# 5. a payload in a cgroup below the unit's counts
reset; unit $U1; proc $U1 500 bash /x/scripts/heavy-run.sh -- x; proc "$U1/sub.scope" 60 cargo test
run; [ "$out" = "payload=1 load=3.25 nproc=8" ] && ok "a payload in a child cgroup: payload" || bad "child cgroup: '$out'"

# 6. a --host run's ssh (names heavy-run.sh) is not payload; another ssh is; a job script named test-heavy-run.sh is
reset; unit $U1; unit $U2; unit $U3
proc $U1 900 ssh -o BatchMode=yes -o ConnectTimeout=8 hostb 'cd -- /w && exec bash /x/scripts/heavy-run.sh --wait 60 -- bash j.sh'
proc $U2 900 ssh hostb make
proc $U3 900 bash tests/test-heavy-run.sh
run --json
case $out in *"\"unit\":\"$U1\",\"payload\":false"*) ok "a --host run's ssh: not payload" ;; *) bad "--host ssh: $out" ;; esac
case $out in *"\"unit\":\"$U2\",\"payload\":true"*) ok "another ssh: payload" ;; *) bad "other ssh: $out" ;; esac
case $out in *"\"unit\":\"$U3\",\"payload\":true"*) ok "a job script named test-heavy-run.sh: payload (the exact basename decides)" ;; *) bad "test-heavy-run.sh: $out" ;; esac
case $out in '{"payload":2,'*) ok "payload=2 of 3" ;; *) bad "count: $out" ;; esac

# 7. a unit with no ControlGroup, or whose cgroup is gone, is not payload and the read succeeds; other units are ignored
reset; unit $U1; unit $U2; : > "$T/cg.$U1"; rm -rf -- "$T/cg/app.slice/$U2"
printf 'other.service loaded active running x\nheavy-run-bad$name.service loaded active running x\n' >> "$T/units"
run --json
[ $rc -eq 0 ] && [ "$out" = "{\"payload\":0,\"load\":3.25,\"nproc\":8,\"units\":[{\"unit\":\"$U1\",\"payload\":false},{\"unit\":\"$U2\",\"payload\":false}]}" ] \
  && ok "no ControlGroup / gone cgroup: not payload, rc 0; other units ignored" || bad "gone units: rc $rc '$out' $(cat "$T/err")"

# 8. cannot read: 3, nothing on stdout, one line saying what
reset; unit $U1; proc $U1 60 make
STUB_SC_FAIL=1 run; [ $rc -eq 3 ] && [ -z "$out" ] && grep -q 'cannot read: systemctl' "$T/err" && ok "systemctl fails: 3, said" || bad "systemctl fail: rc $rc '$out'"
HEAVY_RUN_LOADAVG="$T/none" run; [ $rc -eq 3 ] && [ -z "$out" ] && ok "load unreadable: 3" || bad "load unreadable: rc $rc '$out'"
echo "x y z" > "$T/la2"; HEAVY_RUN_LOADAVG="$T/la2" run; [ $rc -eq 3 ] && ok "load not a number: 3" || bad "load junk: rc $rc"
HEAVY_RUN_NPROC=0 run; [ $rc -eq 3 ] && [ -z "$out" ] && ok "nproc 0: 3" || bad "nproc 0: rc $rc"
HEAVY_RUN_NPROC=x run; [ $rc -eq 3 ] && ok "nproc junk: 3" || bad "nproc junk: rc $rc"
mv "$T/proc/uptime" "$T/up.bak"; run; [ $rc -eq 3 ] && ok "clock unreadable: 3" || bad "clock: rc $rc"; mv "$T/up.bak" "$T/proc/uptime"
chmod 000 "$T/cg/app.slice/$U1/cgroup.procs"
if ! cat "$T/cg/app.slice/$U1/cgroup.procs" >/dev/null 2>&1; then
  run; [ $rc -eq 3 ] && ok "a cgroup that exists but cannot be read: 3" || bad "unreadable cgroup: rc $rc '$out'"
else ok "unreadable cgroup: skipped (root reads anything)"; fi
chmod 644 "$T/cg/app.slice/$U1/cgroup.procs"

# 10. unknown is not idle (xreview r1 of #681, item 3): a unit's own show failing, a cgroup.procs whose read fails after
#     the open, an unreadable cmdline or stat of a process that is still there: 3. A process gone since the list: idle.
reset; unit $U1; unit $U2; proc $U2 60 make
STUB_SHOW_FAIL=$U1 run; [ $rc -eq 3 ] && [ -z "$out" ] && grep -q "cannot read: systemctl --user show $U1" "$T/err" && ok "meter: show fails for one unit: 3, not idle" || bad "show fail: rc $rc '$out' $(cat "$T/err")"
reset; unit $U1; rm -f "$T/cg/app.slice/$U1/cgroup.procs"; mkdir "$T/cg/app.slice/$U1/cgroup.procs"
run; [ $rc -eq 3 ] && [ -z "$out" ] && ok "meter: cgroup.procs passes -r but its read fails: 3" || bad "read after check: rc $rc '$out' $(cat "$T/err")"
reset; unit $U1; echo 4242 >> "$T/cg/app.slice/$U1/cgroup.procs"
run; [ $rc -eq 0 ] && [ "$out" = "payload=0 load=3.25 nproc=8" ] && ok "meter: a pid gone since the list (no /proc entry): idle, rc 0" || bad "vanished pid: rc $rc '$out' $(cat "$T/err")"
reset; unit $U1; proc $U1 60 make; chmod 000 "$T/proc/$NEXTPID/cmdline"
if ! cat "$T/proc/$NEXTPID/cmdline" >/dev/null 2>&1; then
  run; [ $rc -eq 3 ] && grep -q 'cannot read: .*cmdline' "$T/err" && ok "meter: a live process's cmdline unreadable: 3" || bad "cmdline unreadable: rc $rc '$out' $(cat "$T/err")"
else ok "meter: cmdline unreadable: skipped (root reads anything)"; fi
chmod 644 "$T/proc/$NEXTPID/cmdline"
reset; unit $U1; proc $U1 60 make; chmod 000 "$T/proc/$NEXTPID/stat"
if ! cat "$T/proc/$NEXTPID/stat" >/dev/null 2>&1; then
  run; [ $rc -eq 3 ] && grep -q 'cannot read: .*stat' "$T/err" && ok "meter: a live process's stat unreadable: 3" || bad "stat unreadable: rc $rc '$out' $(cat "$T/err")"
else ok "meter: stat unreadable: skipped (root reads anything)"; fi
chmod 644 "$T/proc/$NEXTPID/stat"

# 11. the ssh exclusion is an ssh whose REMOTE COMMAND runs heavy-run.sh (xreview r1 of #681, item 5); a mention
#     elsewhere (an option's value, an argument) counts as payload
reset; unit $U1; unit $U2; unit $U3
proc $U1 900 ssh -o 'ProxyCommand=bash /x/heavy-run.sh' hostb make -j8
proc $U2 900 ssh hostb cat /x/scripts/heavy-run.sh
proc $U3 900 ssh -p 22 hostb 'cd -- /w && bash /x/scripts/heavy-run.sh --probe'
run --json
case $out in *"\"unit\":\"$U1\",\"payload\":true"*) ok "meter: ssh naming heavy-run.sh only in an option: payload" ;; *) bad "ssh option mention: $out" ;; esac
case $out in *"\"unit\":\"$U2\",\"payload\":true"*) ok "meter: ssh whose command only reads heavy-run.sh: payload" ;; *) bad "ssh cat mention: $out" ;; esac
case $out in *"\"unit\":\"$U3\",\"payload\":false"*) ok "meter: ssh -p 22 whose command runs bash .../heavy-run.sh: not payload" ;; *) bad "ssh bash heavy-run: $out" ;; esac
# an option's value is skipped, not read as the destination: ssh -i KEY HOST CMD to a host named bash runs
# /x/heavy-run.sh with no bash before it: payload
reset; unit $U1; proc $U1 900 ssh -i key bash /x/scripts/heavy-run.sh --wait 60
run; [ "$out" = "payload=1 load=3.25 nproc=8" ] && ok "meter: ssh -i key bash /x/heavy-run.sh (host bash): payload (the option's value skipped)" || bad "ssh -i value: '$out'"

# 9. usage
run --bogus; [ $rc -eq 22 ] && ok "a bad argument: 22" || bad "usage: rc $rc"
run --json extra; [ $rc -eq 22 ] && ok "--json with more: 22" || bad "usage 2: rc $rc"

echo "test-heavy-run-meter: $pass passed, $fail failed"
[ "$fail" -eq 0 ]
