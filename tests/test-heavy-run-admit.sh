#!/usr/bin/env bash
# scripts/heavy-run.sh ADMISSION CAP (Flow ad0149a0, 2026-12-25: three gate hosts at a 1-min load of 33-69) and --host
# carrying the hold cap (friction 2026-12-25 04:26).
# Covers: under both limits the job runs at once; over the load (default 1.5 x nproc) it waits, says the reading, sleeps
# 30 s and runs when the load falls; over the payload (default 6 working heavy-run units) the same; a waiter-only unit
# and a fresh helper are not payload; the wait expires with 75, CMD not run, recorded; --wait 0 over the cap is 75 at
# once; the holder line says `admitting` while it waits; HEAVY_RUN_ADMIT_POLL under 30 is still 30; an unreadable meter
# counts as over, said, and runs once it reads; --small and --long obey it too; 0 turns each limit off, both 0 skip the
# meter and the lock; an explicit HEAVY_RUN_MAX_LOAD replaces the default; --probe is never limited; every bad knob is 22
# with CMD not run (a --host run too, before any ssh); a symlinked admission lock is 22; the settle holds the admission
# lock past a start and the job never gets it; two runs released together start a settle apart; --host carries
# HEAVY_RUN_MAX_HOLD, HEAVY_RUN_MAX_LOAD and HEAVY_RUN_MAX_PAYLOAD to the far side when set, and nothing when not.
# Seams: the meter's (stub systemctl, cgroup and /proc trees, loadavg, nproc, CLK_TCK) and a stand-in sleep (logs every
# request; a request of 5 s or more returns at once, as if that time had passed; a shorter one really sleeps; STUB_ON_SLEEP
# runs first, so a test can change the reading "while" it waits).
set -uo pipefail
R="$(cd "$(dirname "$0")/.." && pwd)"; S="${HR_SCRIPT:-$R/scripts/heavy-run.sh}"
pass=0; fail=0
ok()  { echo "PASS: $*"; pass=$((pass + 1)); }
bad() { echo "FAIL: $*"; fail=$((fail + 1)); }
T=$(mktemp -d "${XDG_RUNTIME_DIR:-$HOME/.cache}/test-hr-admit.XXXXXX") || { echo "FAIL: mktemp"; exit 1; }
BGS=()
cleanup() { local p; for p in "${BGS[@]}"; do kill "$p" 2>/dev/null; done; wait 2>/dev/null; rm -rf -- "$T"; }
trap cleanup EXIT
mkdir -p -- "$T/cwd" "$T/home/.cache" "$T/sb" "$T/cg" "$T/proc" && cd -- "$T/cwd" || { echo "FAIL: cd"; exit 1; }
REAL_SLEEP=$(type -P sleep); export REAL_SLEEP
unset LANE LANE_TMP_BASE LANE_TMP_ALLOW_TMPFS AGENT_MAIL_FROM ASK_WHO CLAUDECODE HEAVY_RUN_HOST_SLOTS HEAVY_RUN_MAX_HOLD HEAVY_RUN_MEMINFO \
  HEAVY_RUN_MAX_LOAD HEAVY_RUN_MAX_PAYLOAD HEAVY_RUN_ADMIT_POLL HEAVY_RUN_ADMIT_SETTLE HEAVY_RUN_ADMIT_LOCK HEAVY_RUN_METER HEAVY_RUN_SSH
export HOME="$T/home" HEAVY_RUN_LOCK="$T/lock" HEAVY_RUN_POLL=1 HEAVY_RUN_QPOLL=1 HEAVY_RUN_SLOTS=1 HEAVY_RUN_MEM_FLOOR_MB=0 \
  HEAVY_RUN_MIN_FREE_GB=0 HEAVY_RUN_CONFIG=/nonexistent/config.json HEAVY_RUN_HOSTS="gate-a gate-b" HEAVY_RUN_LANE_HOSTS="" \
  HEAVY_RUN_SMALL_WARN=0 HEAVY_RUN_JOBLOG="$T/jobs.log" HEAVY_RUN_SMALL_LOCK="$T/small" HEAVY_RUN_LONG_LOCK="$T/long"
export HEAVY_RUN_ADMIT_SETTLE=0   # the settle has its own section (10); elsewhere each case starts with the lock free
ALOCK="$T/home/.cache/heavy-admit.lock"

# the meter's world (see tests/test-heavy-run-meter.sh): uptime 1000.00 s at CLK_TCK 100
cat > "$T/sb/systemctl" <<'EOF'
#!/usr/bin/env bash
echo "$*" >> "$STUB_DIR/sclog"
[ ! -e "$STUB_DIR/scfail" ] || exit 1
case " $* " in
  *" list-units "*) cat "$STUB_DIR/units" 2>/dev/null; exit 0 ;;
  *" show "*) u=${*: -1}; cat "$STUB_DIR/cg.$u" 2>/dev/null; exit 0 ;;
esac
exit 1
EOF
cat > "$T/sb/sleep" <<'EOF'
#!/usr/bin/env bash
echo "$*" >> "$STUB_DIR/sleeplog"
[ -z "${STUB_ON_SLEEP:-}" ] || bash -c "$STUB_ON_SLEEP"
case $1 in ''|*[!0-9.]*) exec "$REAL_SLEEP" "$@" ;; esac
awk -v s="$1" 'BEGIN { exit !(s >= 5) }' && exit 0
exec "$REAL_SLEEP" "$@"
EOF
printf '#!/bin/sh\nprintf "Type\\next4\\n"\n' > "$T/sb/df"   # lane-tmp-run asks df for the fs type; the temp dir is a tmpfs
chmod +x "$T/sb/systemctl" "$T/sb/sleep" "$T/sb/df"
export PATH="$T/sb:$PATH" STUB_DIR="$T" HEAVY_RUN_SYSTEMCTL="$T/sb/systemctl" HEAVY_RUN_CGROOT="$T/cg" HEAVY_RUN_PROC="$T/proc" \
  HEAVY_RUN_LOADAVG="$T/loadavg" HEAVY_RUN_NPROC=8 HEAVY_RUN_CLK_TCK=100
echo "1000.00 4000.00" > "$T/proc/uptime"
setload() { echo "$1 1.00 1.00 1/100 999" > "$T/loadavg"; }
NEXTPID=1000
reset() { rm -rf -- "$T/cg" "$T/proc"/[0-9]* "$T"/cg.* "$T/sleeplog" "$T/sclog" "$T/scfail" "$T/ran"; mkdir -p "$T/cg"; : > "$T/units"; setload 1.00; unset STUB_ON_SLEEP; }
unit() {   # unit NAME AGE ARGV...: an active heavy-run unit holding one process AGE seconds old
  local u=$1 age=$2 pid; shift 2
  printf '%s loaded active running x\n' "$u" >> "$T/units"
  echo "/app.slice/$u" > "$T/cg.$u"; mkdir -p "$T/cg/app.slice/$u"
  NEXTPID=$((NEXTPID + 1)); pid=$NEXTPID; mkdir -p "$T/proc/$pid"
  echo "$pid" >> "$T/cg/app.slice/$u/cgroup.procs"
  printf '%s\0' "$@" > "$T/proc/$pid/cmdline"
  printf '%s (x) S 1 1 1 0 -1 0 0 0 0 0 0 0 0 0 20 0 1 0 %s 0 0\n' "$pid" "$(( (1000 - age) * 100 ))" > "$T/proc/$pid/stat"
}
working() { local i; for ((i = 1; i <= $1; i++)); do unit "heavy-run-w$i-1-$i.service" 60 bash tests/run.sh; done; }
sleeps() { grep -c . "$T/sleeplog" 2>/dev/null || echo 0; }
hr() { bash "$S" "$@" 2> "$T/err"; rc=$?; }

# 1. under both limits (load 1.00 < 12.0, no units): the job runs at once, nothing said, no sleep
reset; hr --wait 60 --who a1 -- bash -c "touch '$T/ran'; exit 7"
[ $rc -eq 7 ] && [ -e "$T/ran" ] && ok "under the cap: runs, CMD's status" || bad "under: rc $rc $(cat "$T/err")"
! grep -q 'admission' "$T/err" && [ "$(sleeps)" = 0 ] && ok "under the cap: nothing said, no sleep" || bad "under said: $(cat "$T/err")"
grep -q 'list-units' "$T/sclog" 2>/dev/null && ok "the meter was read (stub systemctl asked)" || bad "the meter was never read"

# 2. over the load (20.00 >= 1.5 x 8 = 12.0): waits 30 s, says the reading, runs once the load falls
reset; setload 20.00; export STUB_ON_SLEEP="echo '2.00 1 1 1/1 1' > '$T/loadavg'"
hr --wait 600 --who a2 -- touch "$T/ran"
[ $rc -eq 0 ] && [ -e "$T/ran" ] && ok "over the load: waited, then ran" || bad "over load: rc $rc $(cat "$T/err")"
grep -q 'admission: .* over the cap: load 20.00 (limit 12.0 = 1.5 x 8 cpus), 0 working heavy-run units (limit 6); reading again in 30s' "$T/err" \
  && ok "over the load: one line names the reading and the 30 s" || bad "over-load line: $(cat "$T/err")"
[ "$(sleeps)" = 1 ] && grep -qx '30.000000' "$T/sleeplog" && ok "one wait of 30 s" || bad "sleeps: $(cat "$T/sleeplog" 2>/dev/null)"

# 3. over the payload (6 working units): waits; runs when they end
reset; working 6; export STUB_ON_SLEEP=": > '$T/units'"
hr --wait 600 --who a3 -- touch "$T/ran"
[ $rc -eq 0 ] && [ -e "$T/ran" ] && ok "over the payload: waited, then ran" || bad "over payload: rc $rc $(cat "$T/err")"
grep -q 'over the cap: load 1.00 (limit 12.0 = 1.5 x 8 cpus), 6 working heavy-run units (limit 6)' "$T/err" && ok "over-payload line names 6 of 6" || bad "payload line: $(cat "$T/err")"

# 4. 5 working + waiter-only units + fresh helpers: under (waiters and helpers are not payload)
reset; working 5
unit heavy-run-x-1-1.service 900 bash /x/scripts/heavy-run.sh --wait 60 -- bash j.sh
unit heavy-run-x-2-2.service 900 sleep 30
unit heavy-run-x-3-3.service 4 python3 -I -c x
unit heavy-run-x-4-4.service 900 flock -w 60 9
hr --wait 0 --who a4 -- touch "$T/ran"
[ $rc -eq 0 ] && [ -e "$T/ran" ] && ok "5 working + waiter-only + fresh-helper units: under, runs" || bad "waiters counted: rc $rc $(cat "$T/err")"

# 5. the wait expires: 75, CMD not run, said, recorded
reset; setload 50.00
t0=$SECONDS; hr --wait 2 --who a5 -- touch "$T/ran"; el=$((SECONDS - t0))
[ $rc -eq 75 ] && [ ! -e "$T/ran" ] && ok "over the cap to the deadline: 75, CMD not run (${el}s)" || bad "expiry: rc $rc ran=$([ -e "$T/ran" ] && echo y) $(cat "$T/err")"
[ "$el" -ge 2 ] && [ "$el" -lt 15 ] && ok "expiry waited about --wait (${el}s)" || bad "expiry took ${el}s"
grep -q 'over the cap to the 2s deadline\|still over the cap at the 2s deadline' "$T/err" && ok "expiry said" || bad "expiry line: $(cat "$T/err")"
grep -q 'who=a5 .* exit=75 ' "$T/jobs.log" && ok "expiry recorded exit=75" || bad "jobrec: $(tail -n 1 "$T/jobs.log" 2>/dev/null)"
[ ! -e "$T/lock.holder" ] && ok "expiry: holder file gone" || bad "holder left: $(cat "$T/lock.holder")"

# a reading that falls at the deadline does not run late: the deadline is read after every wait, before the meter
reset; setload 50.00; export STUB_ON_SLEEP="echo '1.00 1 1 1/1 1' > '$T/loadavg'"
hr --wait 2 --who a5b -- touch "$T/ran"
[ $rc -eq 75 ] && [ ! -e "$T/ran" ] && ok "the load falls only at the deadline: 75, CMD not run" || bad "late reading ran: rc $rc $(cat "$T/err")"

# 6. --wait 0 over the cap: 75 at once
reset; working 6; hr --wait 0 --who a6 -- touch "$T/ran"
[ $rc -eq 75 ] && [ ! -e "$T/ran" ] && grep -q 'not waiting (--wait 0)' "$T/err" && [ "$(sleeps)" = 0 ] && ok "--wait 0 over: 75 at once, said, no sleep" || bad "--wait 0: rc $rc $(cat "$T/err")"

# 7. the holder line says admitting while it waits; HEAVY_RUN_ADMIT_POLL under 30 is 30
reset; setload 20.00; export STUB_ON_SLEEP="cp '$T/lock.holder' '$T/hadm'; echo '1.00 1 1 1/1 1' > '$T/loadavg'"
HEAVY_RUN_ADMIT_POLL=1 hr --wait 600 --who a7 -- bash -c "cat '$T/lock.holder' > '$T/hrun'"
grep -q '^who=a7 .* slot=1/1 admitting cwd=' "$T/hadm" 2>/dev/null && ok "holder line while waiting: admitting" || bad "admitting line: $(cat "$T/hadm" 2>&1)"
grep -q '^who=a7 .* slot=1/1 until=' "$T/hrun" && ! grep -q admitting "$T/hrun" && ok "holder line once running: no admitting" || bad "run holder: $(cat "$T/hrun" 2>&1)"
grep -qx '30.000000' "$T/sleeplog" && ok "HEAVY_RUN_ADMIT_POLL=1 still waits 30 s" || bad "poll floor: $(cat "$T/sleeplog")"
reset; setload 20.00; export STUB_ON_SLEEP="echo '1.00 1 1 1/1 1' > '$T/loadavg'"
HEAVY_RUN_ADMIT_POLL=45 hr --wait 600 -- true
grep -qx '45.000000' "$T/sleeplog" && ok "HEAVY_RUN_ADMIT_POLL=45: waits 45 s" || bad "poll 45: $(cat "$T/sleeplog")"

# 8. an unreadable meter counts as over, said; it runs once the meter reads. A missing meter script, too.
reset; touch "$T/scfail"; export STUB_ON_SLEEP="rm -f '$T/scfail'"
hr --wait 600 --who a8 -- touch "$T/ran"
[ $rc -eq 0 ] && [ -e "$T/ran" ] && grep -q 'the meter cannot read (rc 3: heavy-run-meter: cannot read: systemctl' "$T/err" && ok "meter unreadable: over, said; runs when it reads" || bad "meter fail: rc $rc $(cat "$T/err")"
reset; HEAVY_RUN_METER="$T/no-meter.sh" hr --wait 2 -- touch "$T/ran"
[ $rc -eq 75 ] && [ ! -e "$T/ran" ] && grep -q 'the meter cannot read' "$T/err" && ok "no meter script: over to the deadline, 75" || bad "no meter: rc $rc $(cat "$T/err")"

# 9. every class obeys; 0 turns a limit off; an explicit load limit replaces the default; --probe never limited
reset; setload 50.00
hr --small --wait 0 -- touch "$T/ran"; [ $rc -eq 75 ] && [ ! -e "$T/ran" ] && ok "--small over the cap: 75" || bad "--small: rc $rc $(cat "$T/err")"
hr --long --wait 0 -- touch "$T/ran"; [ $rc -eq 75 ] && [ ! -e "$T/ran" ] && ok "--long over the cap: 75" || bad "--long: rc $rc $(cat "$T/err")"
reset; setload 50.00; working 9; touch "$T/scfail"
HEAVY_RUN_ADMIT_LOCK="$T/off.lock" HEAVY_RUN_MAX_LOAD=0 HEAVY_RUN_MAX_PAYLOAD=0 hr --wait 0 -- touch "$T/ran"
[ $rc -eq 0 ] && [ -e "$T/ran" ] && [ ! -e "$T/sclog" ] && [ ! -e "$T/off.lock" ] && ok "both limits 0: runs, no meter, no lock" || bad "off: rc $rc sclog=$([ -e "$T/sclog" ] && echo y) $(cat "$T/err")"
reset; setload 50.00
HEAVY_RUN_MAX_LOAD=0.0 hr --wait 0 -- touch "$T/ran"; [ $rc -eq 0 ] && [ -e "$T/ran" ] && ok "load limit 0.0: no load limit (payload 0 < 6)" || bad "load off: rc $rc $(cat "$T/err")"
reset; working 6
HEAVY_RUN_MAX_PAYLOAD=0 hr --wait 0 -- touch "$T/ran"; [ $rc -eq 0 ] && [ -e "$T/ran" ] && ok "payload limit 0: no payload limit" || bad "payload off: rc $rc $(cat "$T/err")"
reset; working 6
HEAVY_RUN_MAX_PAYLOAD=7 hr --wait 0 -- touch "$T/ran"; [ $rc -eq 0 ] && ok "payload limit 7: 6 working is under" || bad "payload 7: rc $rc"
reset; setload 20.00
HEAVY_RUN_MAX_LOAD=25 hr --wait 0 -- touch "$T/ran"; [ $rc -eq 0 ] && ok "HEAVY_RUN_MAX_LOAD=25: load 20 is under" || bad "max load 25: rc $rc $(cat "$T/err")"
HEAVY_RUN_MAX_LOAD=19.5 hr --wait 0 -- touch "$T/ran"; [ $rc -eq 75 ] && grep -q 'limit 19.5, HEAVY_RUN_MAX_LOAD' "$T/err" && ok "HEAVY_RUN_MAX_LOAD=19.5: load 20 is over, named" || bad "max load 19.5: rc $rc $(cat "$T/err")"
reset; setload 50.00; working 9
out=$(bash "$S" --probe 2>&1); rc=$?
[ $rc -eq 0 ] && [ "$out" = "heavy-run: free" ] && [ ! -e "$T/sclog" ] && ok "--probe over the cap: free, the meter never read" || bad "--probe: rc $rc '$out'"
out=$(HEAVY_RUN_MAX_LOAD=junk bash "$S" --probe 2>&1); rc=$?
[ $rc -eq 0 ] && ok "--probe ignores a bad admission knob" || bad "--probe bad knob: rc $rc '$out'"

# the defaults, read from the script: payload 6, poll 30, settle 15, load 1.5 x nproc
d=$(sed -n 's/.*HEAVY_RUN_MAX_PAYLOAD:-\([0-9]*\)}.*/\1/p; s/.*HEAVY_RUN_ADMIT_POLL:-\([0-9]*\)}.*/\1/p; s/.*HEAVY_RUN_ADMIT_SETTLE:-\([0-9]*\)}.*/\1/p' "$S" | tr '\n' ' ')
[ "$d" = "6 30 15 " ] && ok "defaults: payload 6, poll 30, settle 15" || bad "defaults: '$d'"

# bad knobs: 22, CMD not run (a --host run before any ssh)
reset
for kv in HEAVY_RUN_MAX_LOAD=x HEAVY_RUN_MAX_LOAD=1.2.3 HEAVY_RUN_MAX_LOAD=-1 HEAVY_RUN_MAX_LOAD=1.2345 HEAVY_RUN_MAX_PAYLOAD=a \
  HEAVY_RUN_MAX_PAYLOAD=1.5 HEAVY_RUN_MAX_PAYLOAD=1000 HEAVY_RUN_ADMIT_POLL=abc HEAVY_RUN_ADMIT_SETTLE=x HEAVY_RUN_MAX_HOLD=abc HEAVY_RUN_MAX_HOLD=1e3; do
  env "$kv" bash "$S" --wait 5 -- touch "$T/ran" 2> "$T/err"; rc=$?
  [ $rc -eq 22 ] && [ ! -e "$T/ran" ] && grep -q "${kv%%=*}" "$T/err" && ok "$kv: 22, named, CMD not run" || bad "$kv: rc $rc $(cat "$T/err")"
done
printf '#!/bin/sh\necho "$@" >> %s/sshlog\n' "$T" > "$T/sb/ssh-nope"; chmod +x "$T/sb/ssh-nope"
HEAVY_RUN_SSH="$T/sb/ssh-nope" HEAVY_RUN_MAX_HOLD=12x bash "$S" --host gate-a --wait 5 -- touch "$T/ran" 2>/dev/null; rc=$?
[ $rc -eq 22 ] && [ ! -e "$T/sshlog" ] && ok "--host with a bad HEAVY_RUN_MAX_HOLD: 22 before any ssh" || bad "--host bad hold: rc $rc ssh=$(cat "$T/sshlog" 2>/dev/null)"
ln -s "$T/elsewhere" "$T/alink"
HEAVY_RUN_ADMIT_LOCK="$T/alink" hr --wait 5 -- touch "$T/ran"
[ $rc -eq 22 ] && [ ! -e "$T/ran" ] && [ ! -e "$T/elsewhere" ] && ok "a symlinked admission lock: 22, not followed" || bad "admit lock link: rc $rc $(cat "$T/err")"

# 10. the settle: a sleep of ours holds the admission lock past the start; the job never holds it; two runs released
#     together start a settle apart
reset
HEAVY_RUN_ADMIT_SETTLE=3 hr --wait 30 -- bash -c 'readlink /proc/$$/fd/8 > "$0"; exit 0' "$T/fd8"
[ $rc -eq 0 ] && ! flock -n "$ALOCK" true && ok "settle: the admission lock is still held after the run returned" || bad "settle: lock free at once (rc $rc)"
[ ! -s "$T/fd8" ] && ok "the job holds no fd 8 (the admission lock)" || bad "job got fd 8: $(cat "$T/fd8")"
for _i in $(seq 1 100); do flock -n "$ALOCK" true && break; "$REAL_SLEEP" 0.1; done
flock -n "$ALOCK" true && ok "settle: the lock frees after about 3 s" || bad "settle: lock never freed"
reset; rm -f "$T/t1" "$T/t2"
export HEAVY_RUN_SLOTS=2
HEAVY_RUN_ADMIT_SETTLE=3 bash "$S" --wait 60 --who r1 -- bash -c "date +%s.%N > '$T/t1'" 2>/dev/null & BGS+=($!)
HEAVY_RUN_ADMIT_SETTLE=3 bash "$S" --wait 60 --who r2 -- bash -c "date +%s.%N > '$T/t2'" 2>/dev/null & BGS+=($!)
wait; BGS=()
if [ -s "$T/t1" ] && [ -s "$T/t2" ]; then
  gap=$(awk -v a="$(cat "$T/t1")" -v b="$(cat "$T/t2")" 'BEGIN { d = a - b; if (d < 0) d = -d; printf "%.1f", d }')
  awk -v g="$gap" 'BEGIN { exit !(g >= 2.5) }' && ok "two runs released together start a settle apart (${gap}s)" || bad "two starts ${gap}s apart (settle 3)"
else bad "two settle runs: one did not run"; fi
export HEAVY_RUN_SLOTS=1

# 11. --host carries HEAVY_RUN_MAX_HOLD, HEAVY_RUN_MAX_LOAD and HEAVY_RUN_MAX_PAYLOAD; a stub ssh drops them from the
#     environment (as ssh does) and logs the command; the far job prints what it sees
reset
cat > "$T/sb/ssh" <<'EOF'
#!/usr/bin/env bash
while [ "${1:-}" = -o ]; do shift 2; done
h=$1; shift
printf '%s\n' "$*" >> "$STUB_DIR/sshlog"
mkdir -p "$STUB_DIR/hosts/$h/.cache"
exec env -u HEAVY_RUN_LOCK -u HEAVY_RUN_MAX_HOLD -u HEAVY_RUN_MAX_LOAD -u HEAVY_RUN_MAX_PAYLOAD -u CLAUDECODE HOME="$STUB_DIR/hosts/$h" bash -c "$*"
EOF
chmod +x "$T/sb/ssh"; rm -f "$T/sshlog"
show='echo "hold=${HEAVY_RUN_MAX_HOLD-unset} load=${HEAVY_RUN_MAX_LOAD-unset} pay=${HEAVY_RUN_MAX_PAYLOAD-unset}" > "$0"'
HEAVY_RUN_SSH="$T/sb/ssh" HEAVY_RUN_MAX_HOLD=7200 HEAVY_RUN_MAX_LOAD=40.5 HEAVY_RUN_MAX_PAYLOAD=9 \
  bash "$S" --host gate-b --dir "$T/cwd" --wait 30 -- bash -c "$show" "$T/far1" 2> "$T/err"; rc=$?
[ $rc -eq 0 ] && [ "$(cat "$T/far1" 2>/dev/null)" = "hold=7200 load=40.5 pay=9" ] && ok "--host: the far side sees the hold cap and both admission limits" || bad "--host forward: rc $rc '$(cat "$T/far1" 2>/dev/null)' $(cat "$T/err")"
HEAVY_RUN_SSH="$T/sb/ssh" bash "$S" --host gate-b --dir "$T/cwd" --wait 30 -- bash -c "$show" "$T/far2" 2> "$T/err"; rc=$?
[ $rc -eq 0 ] && [ "$(cat "$T/far2" 2>/dev/null)" = "hold=unset load=unset pay=unset" ] && ok "--host: nothing set here, nothing sent" || bad "--host unset: rc $rc '$(cat "$T/far2" 2>/dev/null)'"
grep -q 'export HEAVY_RUN_MAX_HOLD=7200 && export HEAVY_RUN_MAX_LOAD=40.5 && export HEAVY_RUN_MAX_PAYLOAD=9 && exec bash' "$T/sshlog" && ok "--host run string exports the three before heavy-run" || bad "run string: $(cat "$T/sshlog")"
# the far side applies the cap on the far host: over its load there, 75 with --wait 0
setload 50.00
HEAVY_RUN_SSH="$T/sb/ssh" bash "$S" --host gate-b --dir "$T/cwd" --wait 0 -- touch "$T/ran" 2> "$T/err"; rc=$?
[ $rc -eq 75 ] && [ ! -e "$T/ran" ] && grep -q 'admission: .* over the cap' "$T/err" && ok "--host: the far host's heavy-run applies the cap" || bad "--host far cap: rc $rc $(cat "$T/err")"

echo "test-heavy-run-admit: $pass passed, $fail failed"
[ "$fail" -eq 0 ]
