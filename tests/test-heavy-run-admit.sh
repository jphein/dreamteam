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
# Only the suite's own shell cleans up: a child killed between its fork and its exec (section 12b) can run this EXIT trap
# itself (bash 5.2, about 1 in 800 here), and would remove the suite's temp dir under it.
cleanup() { [ "$BASHPID" = "$$" ] || return 0; local p; for p in "${BGS[@]}"; do kill "$p" 2>/dev/null; done; wait 2>/dev/null; rm -rf -- "$T"; }
trap cleanup EXIT
mkdir -p -- "$T/cwd" "$T/home/.cache" "$T/sb" "$T/cg" "$T/proc" && cd -- "$T/cwd" || { echo "FAIL: cd"; exit 1; }
REAL_SLEEP=$(type -P sleep); REAL_DATE=$(type -P date); REAL_FLOCK=$(type -P flock); REAL_ENV=$(type -P env); export REAL_SLEEP REAL_DATE REAL_FLOCK REAL_ENV
unset LANE LANE_TMP_BASE LANE_TMP_ALLOW_TMPFS AGENT_MAIL_FROM ASK_WHO CLAUDECODE HEAVY_RUN_HOST_SLOTS HEAVY_RUN_MAX_HOLD HEAVY_RUN_PARALLEL HEAVY_RUN_MEMINFO \
  HEAVY_RUN_MAX_LOAD HEAVY_RUN_MAX_PAYLOAD HEAVY_RUN_ADMIT_POLL HEAVY_RUN_ADMIT_SETTLE HEAVY_RUN_ADMIT_LOCK HEAVY_RUN_METER HEAVY_RUN_SSH \
  HEAVY_RUN_CAPPED HEAVY_RUN_PROC HEAVY_RUN_CGROOT STUB_SC_FAIL STUB_SHOW_FAIL STUB_SLEEP_REAL STUB_SLEEP_ALLREAL STUB_ON_SLEEP \
  STUB_SLOW_LAUNCH STUB_SLOW_DATE STUB_SLOW_DATE_TAG STUB_FLOCK_SLOW_AT STUB_FLOCK_SLOW_SECS STUB_FLOCK_TAG SPAWNLOG   # never the caller's (xreview r1 of #681, item 7)
export HOME="$T/home" HEAVY_RUN_LOCK="$T/lock" HEAVY_RUN_POLL=1 HEAVY_RUN_QPOLL=1 HEAVY_RUN_QPOLL_MIN=1 HEAVY_RUN_SLOTS=1 HEAVY_RUN_MEM_FLOOR_MB=0 \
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
[ -z "${SPAWNLOG:-}" ] || echo "sleep $*" >> "$SPAWNLOG"
[ -z "${STUB_SLEEP_REAL:-}" ] || exec "$REAL_SLEEP" "$STUB_SLEEP_REAL"   # section 16: a short real nap for any request
[ -z "${STUB_SLEEP_ALLREAL:-}" ] || exec "$REAL_SLEEP" "$@"              # section 10: real time, as asked
[ -z "${STUB_ON_SLEEP:-}" ] || bash -c "$STUB_ON_SLEEP"
case $1 in ''|*[!0-9.]*) exec "$REAL_SLEEP" "$@" ;; esac
awk -v s="$1" 'BEGIN { exit !(s >= 5) }' && exit 0
exec "$REAL_SLEEP" "$@"
EOF
printf '#!/bin/sh\nprintf "Type\\next4\\n"\n' > "$T/sb/df"   # lane-tmp-run asks df for the fs type; the temp dir is a tmpfs
# env: STUB_SLOW_LAUNCH makes heavy-run's signal probe (before the job's launch) take that long, and says it started
cat > "$T/sb/env" <<'EOF'
#!/usr/bin/env bash
if [ -n "${STUB_SLOW_LAUNCH:-}" ] && [ "$*" = "--default-signal=HUP,INT,PIPE true" ]; then : > "$STUB_DIR/probing"; "$REAL_SLEEP" "$STUB_SLOW_LAUNCH"; fi
exec "$REAL_ENV" "$@"
EOF
chmod +x "$T/sb/systemctl" "$T/sb/sleep" "$T/sb/df" "$T/sb/env"
# section 18 only (on PATH for two runs): a date slow ONCE on the submit-time format, a flock slow on its Nth call
mkdir -p "$T/sb2"
cat > "$T/sb2/date" <<'EOF'
#!/usr/bin/env bash
if [ -n "${STUB_SLOW_DATE:-}" ] && [ "$*" = "+%Y-%m-%dT%H:%M:%S%z" ] && [ ! -e "$STUB_DIR/slowdate.$STUB_SLOW_DATE_TAG" ]; then
  : > "$STUB_DIR/slowdate.$STUB_SLOW_DATE_TAG"; "$REAL_SLEEP" "$STUB_SLOW_DATE"; fi
exec "$REAL_DATE" "$@"
EOF
cat > "$T/sb2/flock" <<'EOF'
#!/usr/bin/env bash
if [ -n "${STUB_FLOCK_SLOW_AT:-}" ]; then
  c=$(( $(cat "$STUB_DIR/flockn.$STUB_FLOCK_TAG" 2>/dev/null || echo 0) + 1 )); echo "$c" > "$STUB_DIR/flockn.$STUB_FLOCK_TAG"
  [ "$c" != "$STUB_FLOCK_SLOW_AT" ] || "$REAL_SLEEP" "$STUB_FLOCK_SLOW_SECS"
fi
exec "$REAL_FLOCK" "$@"
EOF
chmod +x "$T/sb2/date" "$T/sb2/flock"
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

# the deadline after a reading (xreview r1 of #681, item 2): a meter that is slow but reads under the cap, returning
# after --wait, runs nothing; the meter is bounded by the time left; --wait 0's one first reading keeps its time
printf '#!/usr/bin/env bash\n"$REAL_SLEEP" "${SLOWM:-3}"\necho "payload=0 load=1.00 nproc=8"\n' > "$T/slowmeter.sh"
# a time limit that did not fire (sb3/timeout runs the command whole): the re-check after the reading is what stops it
mkdir -p "$T/sb3"; printf '#!/usr/bin/env bash\n[ "$1" != -k ] || shift 2\nshift\nexec "$@"\n' > "$T/sb3/timeout"; chmod +x "$T/sb3/timeout"
reset; PATH="$T/sb3:$PATH" SLOWM=8 HEAVY_RUN_METER="$T/slowmeter.sh" hr --wait 6 --who a5c -- touch "$T/ran"
[ $rc -eq 75 ] && [ ! -e "$T/ran" ] && grep -q 'came at or after the 6s deadline' "$T/err" && ok "slow-successful-meter: an under reading that returns after --wait: 75, CMD not run" || bad "slow meter ran late: rc $rc $(cat "$T/err")"
reset; t0=$SECONDS; SLOWM=40 HEAVY_RUN_METER="$T/slowmeter.sh" hr --wait 2 --who a5d -- touch "$T/ran"; el=$((SECONDS - t0))
[ $rc -eq 75 ] && [ ! -e "$T/ran" ] && [ "$el" -lt 10 ] && ok "meter-bounded: a 40 s meter under --wait 2 is cut at the deadline (${el}s), 75" || bad "meter bound: rc $rc ${el}s $(cat "$T/err")"
reset; SLOWM=2 HEAVY_RUN_METER="$T/slowmeter.sh" hr --wait 0 --who a5e -- touch "$T/ran"
[ $rc -eq 0 ] && [ -e "$T/ran" ] && ok "control: --wait 0's first reading may take its time (2 s) and run" || bad "--wait 0 slow meter: rc $rc $(cat "$T/err")"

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
  HEAVY_RUN_MAX_PAYLOAD=1.5 HEAVY_RUN_MAX_PAYLOAD=1000 HEAVY_RUN_ADMIT_POLL=abc HEAVY_RUN_ADMIT_SETTLE=x HEAVY_RUN_ADMIT_SETTLE=1 \
  HEAVY_RUN_ADMIT_SETTLE=9 HEAVY_RUN_ADMIT_SETTLE=05 HEAVY_RUN_MAX_HOLD=abc HEAVY_RUN_MAX_HOLD=1e3; do
  env "$kv" bash "$S" --wait 5 -- touch "$T/ran" 2> "$T/err"; rc=$?
  [ $rc -eq 22 ] && [ ! -e "$T/ran" ] && grep -q "${kv%%=*}" "$T/err" && ok "$kv: 22, named, CMD not run" || bad "$kv: rc $rc $(cat "$T/err")"
done
printf '#!/bin/sh\necho "$@" >> %s/sshlog\n' "$T" > "$T/sb/ssh-nope"; chmod +x "$T/sb/ssh-nope"
HEAVY_RUN_SSH="$T/sb/ssh-nope" HEAVY_RUN_MAX_HOLD=12x bash "$S" --host gate-a --wait 5 -- touch "$T/ran" 2>/dev/null; rc=$?
[ $rc -eq 22 ] && [ ! -e "$T/sshlog" ] && ok "--host with a bad HEAVY_RUN_MAX_HOLD: 22 before any ssh" || bad "--host bad hold: rc $rc ssh=$(cat "$T/sshlog" 2>/dev/null)"
ln -s "$T/elsewhere" "$T/alink"
HEAVY_RUN_ADMIT_LOCK="$T/alink" hr --wait 5 -- touch "$T/ran"
[ $rc -eq 22 ] && [ ! -e "$T/ran" ] && [ ! -e "$T/elsewhere" ] && ok "a symlinked admission lock: 22, not followed" || bad "admit lock link: rc $rc $(cat "$T/err")"

# 10. the settle record (xreview r1 of #681, item 1): under the cap the run writes its start time to the admission
#     lock's .start file, at admission and again right after the launch, holding the lock between the two; the next
#     admitter waits until that time plus HEAVY_RUN_ADMIT_SETTLE before it reads the meter. No helper holds the lock;
#     the job never gets the lock's descriptor, and a caller's fd 8 still reaches it.
reset; rm -f "$ALOCK.start"
t0us=$(( $(date +%s%N) / 1000 ))
HEAVY_RUN_ADMIT_SETTLE=10 hr --wait 30 -- bash -c 'for f in /proc/$$/fd/*; do readlink "$f"; done > "$0"; echo via-fd8 >&8' "$T/fds" 8> "$T/fd8"
rec=$(cat "$ALOCK.start" 2>/dev/null)
[ $rc -eq 0 ] && [[ "$rec" =~ ^[0-9]+$ ]] && [ "$rec" -ge "$t0us" ] && ok "settle: the run wrote its start time to the record" || bad "settle record: rc $rc '$rec' $(cat "$T/err")"
[ -s "$T/fds" ] && ! grep -qF -- "$ALOCK" "$T/fds" && ok "the job holds no descriptor of the admission lock" || bad "job got the admission lock: $(tr '\n' ' ' < "$T/fds")"
[ "$(cat "$T/fd8" 2>/dev/null)" = via-fd8 ] && ok "a caller's fd 8 reaches the job with the admission cap on" || bad "caller fd 8 lost: rc $rc [$(cat "$T/fd8" 2>/dev/null)] $(cat "$T/err")"
flock -n "$ALOCK" true && ok "settle: no helper holds the admission lock once the run is over" || bad "settle: the admission lock is still held"
# a second start inside the window waits for the rest of it, said, then runs (the stand-in sleep: at once)
rm -f "$T/sleeplog"
HEAVY_RUN_ADMIT_SETTLE=10 hr --wait 30 --who s2 -- touch "$T/ran"
w=$(awk '$1 >= 1 && $1 <= 10' "$T/sleeplog" 2>/dev/null | head -n 1)
[ $rc -eq 0 ] && [ -e "$T/ran" ] && [ -n "$w" ] && grep -q 'admission: the last start on this host was under 10s ago; waiting' "$T/err" \
  && ok "settle: a start inside the window waits the rest of it (${w}s), said, then runs" || bad "settle wait: rc $rc sleeps '$(cat "$T/sleeplog" 2>/dev/null)' $(cat "$T/err")"
# --wait 0 inside the window: 75 at once
rm -f "$T/ran"; HEAVY_RUN_ADMIT_SETTLE=10 hr --wait 0 -- touch "$T/ran"
[ $rc -eq 75 ] && [ ! -e "$T/ran" ] && grep -q 'not waiting (--wait 0)' "$T/err" && ok "settle: --wait 0 inside the window: 75, CMD not run" || bad "settle --wait 0: rc $rc $(cat "$T/err")"
# a record from the future (the clock went back) holds one settle at most (--wait 20: a record that held forever ends in 75)
reset; echo $(( $(date +%s%N) / 1000 + 3600000000 )) > "$ALOCK.start"
HEAVY_RUN_ADMIT_SETTLE=10 hr --wait 20 -- touch "$T/ran"
big=$(awk '$1 > 10.000001' "$T/sleeplog" 2>/dev/null | head -n 1)
[ $rc -eq 0 ] && [ -e "$T/ran" ] && [ -z "$big" ] && ok "settle: a record an hour ahead waits one settle at most, then runs" || bad "future record: rc $rc sleeps '$(cat "$T/sleeplog" 2>/dev/null)'"
rm -f "$ALOCK.start"
# Sen 06:43 (a) settle-slow-launch: a slow launch must not let a second admission in inside the window. Run A's launch
# takes 12 s, longer than the settle (its env probe, before the job); run B arrives meanwhile. Real time here
# (STUB_SLEEP_ALLREAL): B's job must start at least a settle (10 s) after A's job, never a settle after A's admission
# (and never before A's job: a lock let go at admission would let B read the meter while A is still launching).
reset; rm -f "$T/t1" "$T/t2" "$T/probing"; export HEAVY_RUN_SLOTS=2
STUB_SLEEP_ALLREAL=1 STUB_SLOW_LAUNCH=12 HEAVY_RUN_ADMIT_SETTLE=10 bash "$S" --wait 60 --who sa -- bash -c "date +%s.%N > '$T/t1'" 2>/dev/null & A=$!; BGS+=($A)
for _i in $(seq 1 100); do [ -e "$T/probing" ] && break; "$REAL_SLEEP" 0.05; done
STUB_SLEEP_ALLREAL=1 HEAVY_RUN_ADMIT_SETTLE=10 bash "$S" --wait 60 --who sb -- bash -c "date +%s.%N > '$T/t2'" 2>/dev/null & B=$!; BGS+=($B)
wait $A $B 2>/dev/null; BGS=()
if [ -s "$T/t1" ] && [ -s "$T/t2" ]; then
  gap=$(awk -v a="$(cat "$T/t1")" -v b="$(cat "$T/t2")" 'BEGIN { printf "%.1f", b - a }')
  awk -v g="$gap" 'BEGIN { exit !(g >= 9.5) }' && ok "settle-slow-launch: a second start waits a settle from the slow launch (${gap}s)" || bad "settle-slow-launch: the second job started ${gap}s after the first (settle 10)"
else bad "settle-slow-launch: a run did not run ($(cat "$T/t1" 2>/dev/null) / $(cat "$T/t2" 2>/dev/null))"; fi
# settle-record-outlives-wrapper: run A's whole process group is killed after admission (in its slow launch); the record
# still keeps run B out for the window (a helper sleep in A's group would have died with it)
reset; rm -f "$T/probing" "$ALOCK.start"
STUB_SLOW_LAUNCH=4 HEAVY_RUN_ADMIT_SETTLE=10 setsid bash "$S" --wait 60 --who sk -- touch "$T/ranA" 2>/dev/null & A=$!; BGS+=($A)
for _i in $(seq 1 100); do [ -e "$T/probing" ] && break; "$REAL_SLEEP" 0.05; done
kill -KILL -- "-$A" 2>/dev/null; wait $A 2>/dev/null; BGS=()
HEAVY_RUN_ADMIT_SETTLE=10 hr --wait 60 --who sk2 -- touch "$T/ran"
[ $rc -eq 0 ] && [ -e "$T/ran" ] && [ ! -e "$T/ranA" ] && grep -q 'waiting .*for it to show in the meter' "$T/err" \
  && ok "settle-record-outlives-wrapper: A killed after admission, B still waits out A's window" || bad "record outlives wrapper: rc $rc ranA=$([ -e "$T/ranA" ] && echo y) $(cat "$T/err")"
# settle-launch-signal (Oracle on the merge, Low): a TERM that reaches only the wrapper while it writes the record again
# after the launch (a stand-in mv holds that second write open) ends the job too: it never runs on behind a freed slot
reset; rm -f "$T/jobpid" "$T/mv1" "$T/mv2" "$ALOCK.start"; mkdir -p "$T/sb4"
cat > "$T/sb4/mv" <<'EOS'
#!/usr/bin/env bash
if [ "${*: -1}" = "$MVREC" ]; then
  if [ ! -e "$STUB_DIR/mv1" ]; then : > "$STUB_DIR/mv1"
  else
    for _i in $(seq 1 200); do [ ! -s "$STUB_DIR/jobpid" ] || break; "$REAL_SLEEP" 0.05; done
    : > "$STUB_DIR/mv2"; "$REAL_SLEEP" 2
  fi
fi
exec "$REAL_MV" "$@"
EOS
chmod +x "$T/sb4/mv"; REAL_MV=$(type -P mv); export REAL_MV   # looked up before the stand-in is on PATH
PATH="$T/sb4:$PATH" MVREC="$ALOCK.start" HEAVY_RUN_ADMIT_SETTLE=10 \
  bash "$S" --wait 60 --who sig -- bash -c 'echo $$ > "$0"; exec "$REAL_SLEEP" 25' "$T/jobpid" 2> "$T/err" & W=$!; BGS+=($W)
for _i in $(seq 1 400); do [ ! -e "$T/mv2" ] || break; "$REAL_SLEEP" 0.05; done
jpid=$(cat "$T/jobpid" 2>/dev/null); alive() { [ -n "$jpid" ] && kill -0 "$jpid" 2>/dev/null; }; kill -TERM "$W" 2>/dev/null; wait "$W" 2>/dev/null; rc=$?; BGS=()
for _i in $(seq 1 60); do alive || break; "$REAL_SLEEP" 0.05; done
if [ -e "$T/mv2" ] && [ -n "$jpid" ] && ! alive && [ $rc -ne 0 ]; then ok "settle-launch-signal: TERM during the second record write ends the job with the wrapper (rc $rc)"
else bad "settle-launch-signal: rc $rc, job '$jpid' $(alive && echo 'still running') $(cat "$T/err")"; [ -z "$jpid" ] || kill "$jpid" 2>/dev/null; fi
export HEAVY_RUN_SLOTS=1; rm -f "$ALOCK.start"

# 11. --host carries HEAVY_RUN_MAX_HOLD, HEAVY_RUN_MAX_LOAD and HEAVY_RUN_MAX_PAYLOAD; a stub ssh drops them from the
#     environment (as ssh does) and logs the command; the far job prints what it sees
reset
cat > "$T/sb/ssh" <<'EOF'
#!/usr/bin/env bash
while [ "${1:-}" = -o ]; do shift 2; done
h=$1; shift
printf '%s\n' "$*" >> "$STUB_DIR/sshlog"
mkdir -p "$STUB_DIR/hosts/$h/.cache"
exec env -u HEAVY_RUN_LOCK -u HEAVY_RUN_MAX_HOLD -u HEAVY_RUN_MAX_LOAD -u HEAVY_RUN_MAX_PAYLOAD -u HEAVY_RUN_PARALLEL -u CLAUDECODE HOME="$STUB_DIR/hosts/$h" bash -c "$*"
EOF
chmod +x "$T/sb/ssh"; rm -f "$T/sshlog"
show='echo "hold=${HEAVY_RUN_MAX_HOLD-unset} load=${HEAVY_RUN_MAX_LOAD-unset} pay=${HEAVY_RUN_MAX_PAYLOAD-unset}" > "$0"'
HEAVY_RUN_SSH="$T/sb/ssh" HEAVY_RUN_MAX_HOLD=7200 HEAVY_RUN_MAX_LOAD=40.5 HEAVY_RUN_MAX_PAYLOAD=9 \
  bash "$S" --host gate-b --dir "$T/cwd" --wait 30 -- bash -c "$show" "$T/far1" 2> "$T/err"; rc=$?
[ $rc -eq 0 ] && [ "$(cat "$T/far1" 2>/dev/null)" = "hold=7200 load=40.5 pay=9" ] && ok "--host: the far side sees the hold cap and both admission limits" || bad "--host forward: rc $rc '$(cat "$T/far1" 2>/dev/null)' $(cat "$T/err")"
HEAVY_RUN_SSH="$T/sb/ssh" bash "$S" --host gate-b --dir "$T/cwd" --wait 30 -- bash -c "$show" "$T/far2" 2> "$T/err"; rc=$?
[ $rc -eq 0 ] && [ "$(cat "$T/far2" 2>/dev/null)" = "hold=unset load=unset pay=unset" ] && ok "--host: nothing set here, nothing sent" || bad "--host unset: rc $rc '$(cat "$T/far2" 2>/dev/null)'"
grep -q 'export HEAVY_RUN_MAX_HOLD=7200 && export HEAVY_RUN_MAX_LOAD=40.5 && export HEAVY_RUN_MAX_PAYLOAD=9 && exec bash' "$T/sshlog" && ok "--host run string exports the three before heavy-run" || bad "run string: $(cat "$T/sshlog")"
# the parallel cap set here goes too: a caller who asks for one at a time on a lane host got the far side's two
HEAVY_RUN_SSH="$T/sb/ssh" HEAVY_RUN_PARALLEL=1 bash "$S" --host gate-b --dir "$T/cwd" --wait 30 -- \
  bash -c 'echo "par=${HEAVY_RUN_PARALLEL-unset}" > "$0"' "$T/far3" 2> "$T/err"; rc=$?
[ $rc -eq 0 ] && [ "$(cat "$T/far3" 2>/dev/null)" = "par=1" ] && ok "--host: the far side sees the parallel cap" || bad "--host parallel: rc $rc '$(cat "$T/far3" 2>/dev/null)' $(tail -n 2 "$T/err")"
rm -f "$T/sshlog"; HEAVY_RUN_SSH="$T/sb/ssh" bash "$S" --host gate-b --dir "$T/cwd" --wait 30 -- true 2> "$T/err"; rc=$?
[ $rc -eq 0 ] && [ -s "$T/sshlog" ] && ! grep -q HEAVY_RUN_PARALLEL "$T/sshlog" && ok "--host: no parallel cap set here, none sent" || bad "--host no parallel: rc $rc $(cat "$T/sshlog" 2>&1)"
# the far side applies the cap on the far host: over its load there, 75 with --wait 0
setload 50.00
HEAVY_RUN_SSH="$T/sb/ssh" bash "$S" --host gate-b --dir "$T/cwd" --wait 0 -- touch "$T/ran" 2> "$T/err"; rc=$?
[ $rc -eq 75 ] && [ ! -e "$T/ran" ] && grep -q 'admission: .* over the cap' "$T/err" && ok "--host: the far host's heavy-run applies the cap" || bad "--host far cap: rc $rc $(cat "$T/err")"

# 12. FIFO per class (Flow ad0149a0 add-on, 05:00): the oldest live waiter of a class takes a freed slot. The ticket queue
#     (LOCK.queue/, since 2026-12-15) already did this; these pin it for the small class, across classes and on two
#     slots. The cap is off from here: only the queue decides.
export HEAVY_RUN_MAX_LOAD=0 HEAVY_RUN_MAX_PAYLOAD=0
reset
pst() { local s; s=$(cat "/proc/$1/stat") && s=${s##*) } && set -- $s && printf '%s' "${20}"; }
"$REAL_SLEEP" 120 & LIVE=$!; BGS+=($LIVE)
tick() { local st; st=$(pst $LIVE) || { echo "FAIL: the live stand-in waiter is gone" >&2; return 1; }; printf '%s/00000000000000000001.%s.%s' "$1" "$LIVE" "$st"; }   # an OLDER live waiter's ticket in queue dir $1
mkdir -p "$T/small.queue" "$T/lock.queue" "$T/long.queue"
# 12a. a younger small run, the small lock free, an older live small waiter queued: it must not take the slot
echo "who=old class=small since=x" > "$(tick "$T/small.queue")"
hr --small --wait 0 -- touch "$T/ran"
[ $rc -eq 75 ] && [ ! -e "$T/ran" ] && ok "small: an older live waiter keeps a younger run off a free slot (75, CMD not run)" || bad "small jumped the queue: rc $rc $(cat "$T/err")"
# 12c. per class: that small waiter does not hold back a heavy or a long run
hr --wait 0 -- touch "$T/ran"; [ $rc -eq 0 ] && [ -e "$T/ran" ] && ok "an older small waiter does not block a heavy run" || bad "small ticket blocked heavy: rc $rc"
rm -f "$T/ran"; hr --long --wait 0 -- touch "$T/ran"; [ $rc -eq 0 ] && [ -e "$T/ran" ] && ok "an older small waiter does not block a long run" || bad "small ticket blocked long: rc $rc"
rm -f "$T/small.queue"/*; echo "who=old class=heavy since=x" > "$(tick "$T/lock.queue")"
rm -f "$T/ran"; hr --small --wait 0 -- touch "$T/ran"; [ $rc -eq 0 ] && [ -e "$T/ran" ] && ok "an older heavy waiter does not block a small run" || bad "heavy ticket blocked small: rc $rc"
# 12d. two slots, one held, an older live heavy waiter: the younger run must not take the last free slot
export HEAVY_RUN_SLOTS=2
flock "$T/lock" "$REAL_SLEEP" 3 & HOLD=$!; BGS+=($HOLD)   # waited for, never killed: a killed flock leaves its sleep holding the lock
for _i in $(seq 1 100); do flock -n "$T/lock" true || break; "$REAL_SLEEP" 0.05; done
rm -f "$T/ran"; hr --wait 0 -- touch "$T/ran"
[ $rc -eq 75 ] && [ ! -e "$T/ran" ] && ok "two slots: an older live waiter keeps the last free slot from a younger run" || bad "two-slot jump: rc $rc"
wait $HOLD 2>/dev/null; export HEAVY_RUN_SLOTS=1; rm -f "$T/lock.queue"/*
# 12b. a dead older waiter's ticket never blocks: the younger run proceeds and the ticket is reaped
"$REAL_SLEEP" 30 & DEAD=$!; dst=$(pst $DEAD); kill $DEAD; wait $DEAD 2>/dev/null
echo "who=gone class=small since=x" > "$T/small.queue/00000000000000000001.$DEAD.$dst"
rm -f "$T/ran"; hr --small --wait 0 -- touch "$T/ran"
[ $rc -eq 0 ] && [ -e "$T/ran" ] && [ ! -e "$T/small.queue/00000000000000000001.$DEAD.$dst" ] && ok "a dead older small ticket: the younger run proceeds, the ticket reaped" || bad "dead ticket blocked: rc $rc"
# 12e. two real small waiters behind a held lock: the older runs first, whichever looks first after the release
flock "$T/small" "$REAL_SLEEP" 3 & HOLD=$!; BGS+=($HOLD)
for _i in $(seq 1 100); do flock -n "$T/small" true || break; "$REAL_SLEEP" 0.05; done
bash "$S" --small --wait 60 --who older -- bash -c "date +%s.%N > '$T/o1'" 2>/dev/null & W1=$!; BGS+=($W1)
"$REAL_SLEEP" 1
bash "$S" --small --wait 60 --who younger -- bash -c "date +%s.%N > '$T/o2'" 2>/dev/null & W2=$!; BGS+=($W2)
wait $HOLD $W1 $W2 2>/dev/null; BGS=($LIVE)   # never a bare wait: LIVE is a child too
if [ -s "$T/o1" ] && [ -s "$T/o2" ] && awk -v a="$(cat "$T/o1")" -v b="$(cat "$T/o2")" 'BEGIN { exit !(a < b) }'; then ok "small: the older waiter ran first"
else bad "small order: older $(cat "$T/o1" 2>/dev/null) younger $(cat "$T/o2" 2>/dev/null)"; fi

# 13. the stated exception (friction 0a8ffd0): an older small waiter UNDER its memory floor ("mem ..." ticket) does not
#     hold back a younger run whose floor holds
rm -f "$T/small.queue"/*
echo "mem who=old floor=6144MB since=04:00" > "$(tick "$T/small.queue")"
rm -f "$T/ran"; hr --small --wait 0 -- touch "$T/ran"
[ $rc -eq 0 ] && [ -e "$T/ran" ] && ok "memory-floor exception: an older waiter under its floor does not block a younger run" || bad "mem waiter blocked: rc $rc $(cat "$T/err")"
rm -f "$T/small.queue"/*; kill $LIVE 2>/dev/null; wait $LIVE 2>/dev/null; BGS=()

# 14. the holder line says when the run was submitted (submitted=, its queue entry) beside start= (when it took the
#     slot): a waiting line names both, so start= is never read as the submit time
flock "$T/lock" "$REAL_SLEEP" 2 & HOLD=$!; BGS+=($HOLD)
for _i in $(seq 1 100); do flock -n "$T/lock" true || break; "$REAL_SLEEP" 0.05; done
hr --wait 30 --who sub -- bash -c "cat '$T/lock.holder' > '$T/h14'"
wait $HOLD 2>/dev/null; BGS=()
if [[ "$(cat "$T/h14" 2>/dev/null)" =~ \ pid=[0-9]+\ start=([^ ]+)\ submitted=([^ ]+)\ slot= ]]; then
  st=$(date -d "${BASH_REMATCH[1]}" +%s 2>/dev/null); sb=$(date -d "${BASH_REMATCH[2]}" +%s 2>/dev/null)
  [ -n "$st" ] && [ -n "$sb" ] && [ $((st - sb)) -ge 1 ] && ok "holder line: submitted= (queue entry) before start= (slot taken, $((st - sb))s later)" || bad "submitted vs start: ${BASH_REMATCH[*]}"
else bad "holder line has no submitted=: $(cat "$T/h14" 2>&1)"; fi

# 15. --queue inside a Claude Code session (CLAUDECODE set) is a read: never the attached-run cap, which dropped --queue
out=$(CLAUDECODE=1 bash "$S" --queue 2>&1); rc=$?
[ $rc -eq 0 ] && [[ "$out" == "heavy-run: free; nothing queued" ]] && ok "--queue under CLAUDECODE: the read, rc 0" || bad "--queue capped: rc $rc '$out'"
out=$(CLAUDECODE=1 bash "$S" --queue --json --small 2>/dev/null); rc=$?
[ $rc -eq 0 ] && printf '%s' "$out" | python3 -c 'import json, sys; d = json.load(sys.stdin); sys.exit(d["class"] != "small")' 2>/dev/null && ok "--queue --json --small under CLAUDECODE: the read" || bad "--queue --json capped: rc $rc '$out'"
out=$(CLAUDECODE=1 bash "$S" --queue --json --long 2>/dev/null); rc=$?
[ $rc -eq 0 ] && printf '%s' "$out" | python3 -c 'import json, sys; d = json.load(sys.stdin); sys.exit(d["class"] != "long")' 2>/dev/null && ok "--queue --json --long under CLAUDECODE: the read" || bad "--queue --json capped (long): rc $rc '$out'"

# 16. what a waiter costs (Flow ad0149a0 item nine, Sen 05:43: about 30 waiters with payload 0 held a gate host's load at
#     38; the top of ps was their python3 ticket reads, one per live ticket per look, and `sleep 2`). Between two looks a
#     waiter sleeps at least 30 s (HEAVY_RUN_QPOLL default 30, never under HEAVY_RUN_QPOLL_MIN, default 30), each look
#     starts ONE python3 whatever the ticket count, and nothing else but sleep and flock: every other program heavy-run
#     could start is a spy on PATH that logs its name. The stand-in sleep naps 0.3 s whatever it is asked. A queued waiter
#     waits in `flock -s -w N` on a HELD slot lock (THE WAIT COSTS NO CPU), so the oldest ticket's process holds the lock here,
#     and the flock spy logs that wait as `sleep N` and cuts it to 0.3 s. The naps are read before the holder ends: a lock
#     just let go is the one case with a 1 s sleep (test-heavy-run-wait-cpu.sh, 4).
#     A wait asks for what is left of its 30 s plus jitter, a few ms after they were set: 29.99 is 30, so the bound is 29.
mkdir -p "$T/spy"
for c in python3 cat head sed tr date grep awk stat hostname flock mkdir rm dpkg-query systemctl readlink dirname basename od mktemp; do
  real=$(PATH=${PATH#"$T/sb:"} type -P "$c") || continue
  printf '#!/bin/sh\necho %s >> "$SPAWNLOG"\nexec %s "$@"\n' "$c" "$real" > "$T/spy/$c"; chmod +x "$T/spy/$c"
done
printf '#!/bin/sh\nif [ "$1" = -s ]; then echo "sleep $3" >> "$SPAWNLOG"; exec %s -s -w 0.3 "$4"; fi\necho flock >> "$SPAWNLOG"\nexec %s "$@"\n' "$REAL_FLOCK" "$REAL_FLOCK" > "$T/spy/flock"
spywait() {   # spywait ENV...: one heavy waiter behind THREE older live tickets until it has looked four times, then their waiters end
  rm -f "$T/spawn.log" "$T/lock.queue"/* "$T/ran"
  bash -c 'exec 7>>"$1"; "$REAL_FLOCK" 7; exec "$REAL_SLEEP" 60' _ "$T/lock" & LIVE=$!; BGS+=($LIVE)
  local st i n; st=$(pst $LIVE)
  for i in {1..50}; do "$REAL_FLOCK" -n "$T/lock" true || break; "$REAL_SLEEP" 0.1; done   # held from here on
  for a in 1 2 3; do echo "who=old$a class=heavy since=x" > "$T/lock.queue/0000000000000000000$a.$LIVE.$st"; done
  env -u HEAVY_RUN_QPOLL -u HEAVY_RUN_QPOLL_MIN "$@" PATH="$T/spy:$PATH" SPAWNLOG="$T/spawn.log" STUB_SLEEP_REAL=0.3 \
    bash "$S" --wait 100 --who spy -- touch "$T/ran" 2>/dev/null & W=$!; BGS+=($W)
  for i in {1..100}; do n=$(grep -c '^sleep ' "$T/spawn.log" 2>/dev/null); [ "${n:-0}" -lt 4 ] || break; "$REAL_SLEEP" 0.2; done   # four looks, however loaded the host is (20 s at most)
  cp -- "$T/spawn.log" "$T/spawn.held"; kill $LIVE; wait $LIVE 2>/dev/null; wait $W 2>/dev/null; BGS=()
}
# per look: the programs started between one nap and the next (the run's entry and its job lie outside the naps)
perlook() { awk '/^sleep /{ if (seen) print (line == "" ? "-" : line); seen = 1; line = ""; next } seen { line = line " " $1 }' "$T/spawn.held"; }
spywait
naps=$(grep -c '^sleep ' "$T/spawn.held" 2>/dev/null); naps=${naps:-0}
[ -e "$T/ran" ] && [ "$naps" -ge 3 ] && ok "a waiter behind three older live tickets looked $naps times, then ran" || bad "16 waiter: ran=$([ -e "$T/ran" ] && echo y) naps=$naps"
looks=$(perlook | head -n $((naps - 1)))
bad_looks=$(printf '%s\n' "$looks" | awk '{ n = 0; for (i = 1; i <= NF; i++) if ($i == "python3") n++; if (n != 1) print "python3 x" n ": " $0 }' | head -n 3)
[ -n "$looks" ] && [ -z "$bad_looks" ] && ok "each look starts exactly one python3 for three tickets" || bad "16 python3 per look: $bad_looks | $(printf '%s' "$looks" | head -n 3 | tr '\n' ';')"
others=$(printf '%s\n' "$looks" | tr ' ' '\n' | grep -vE '^(python3|flock|-|)$' | sort | uniq -c | tr -s ' ' | tr '\n' ';')
[ -z "$others" ] && ok "between looks nothing else but sleep and flock (no cat, sed, head, tr, date)" || bad "16 also started: $others"
bad_naps=$(grep '^sleep ' "$T/spawn.held" | awk '$2 < 29' | head -n 3 | tr '\n' ';')
[ -z "$bad_naps" ] && ok "every nap between looks is 30 s or more (default)" || bad "16 short naps: $bad_naps"
spywait HEAVY_RUN_QPOLL=2
bad_naps=$(grep '^sleep ' "$T/spawn.held" | awk '$2 < 29' | head -n 3 | tr '\n' ';')
[ -z "$bad_naps" ] && [ "$(grep -c '^sleep ' "$T/spawn.held")" -ge 1 ] && ok "HEAVY_RUN_QPOLL=2 still naps 30 s (the floor)" || bad "16 QPOLL=2 naps: $bad_naps"
spywait HEAVY_RUN_QPOLL_MIN=1   # the floor at 1: the naps are HEAVY_RUN_QPOLL's own default (a runtime check, item 7)
bad_naps=$(grep '^sleep ' "$T/spawn.held" | awk '$2 < 29' | head -n 3 | tr '\n' ';')
[ -z "$bad_naps" ] && [ "$(grep -c '^sleep ' "$T/spawn.held")" -ge 1 ] && ok "qpoll-default: with the floor at 1, HEAVY_RUN_QPOLL unset naps 30 s (its default)" || bad "16 QPOLL default naps: $bad_naps"
# the queue dir is checked once, at entry: a group- or world-writable one is made this user's alone (0700)
rm -rf "$T/lock.queue"; mkdir -m 777 "$T/lock.queue"; chmod 777 "$T/lock.queue"
hr --wait 5 -- true
[ $rc -eq 0 ] && [ "$(stat -c %a "$T/lock.queue")" = 700 ] && ok "a world-writable queue dir is made 0700 at entry" || bad "queue dir mode: rc $rc $(stat -c %a "$T/lock.queue")"

# 17. a frozen waiter does not count as ahead (Sen 05:44, 2026-12-25: three head waiters in an older freeze stalled a
#     gate host's heavy class with two slots free for 30+ min). SYNTHETIC fixtures (xreview r1 of #681, item 7): the
#     waiter's /proc entry is this test's (HEAVY_RUN_PROC: its stat, copied from the stand-in so the ticket's start time
#     matches, and a cgroup line naming a path under this test's HEAVY_RUN_CGROOT); no real cgroup path is used.
reset; rm -rf "$T/lock.queue" "$T/outside" "$T/cgoutside"; mkdir -m 700 "$T/lock.queue"
"$REAL_SLEEP" 120 & LIVE=$!; BGS+=($LIVE)
fixproc() {   # fixproc CGLINE [STAT]: the stand-in's synthetic /proc entry
  mkdir -p "$T/proc/$LIVE"; printf '%s\n' "$1" > "$T/proc/$LIVE/cgroup"
  if [ -n "${2:-}" ]; then printf '%s\n' "$2" > "$T/proc/$LIVE/stat"; else cat "/proc/$LIVE/stat" > "$T/proc/$LIVE/stat"; fi
}
CGP=/fz.slice/heavy-run-w-1-1.service/sub
fixproc "0::$CGP"; mkdir -p "$T/cg$CGP"; FZ="$T/cg$CGP/cgroup.freeze"
echo "who=frozen class=heavy since=x" > "$(tick "$T/lock.queue")"
echo 1 > "$FZ"
hr --wait 0 -- touch "$T/ran"
[ $rc -eq 0 ] && [ -e "$T/ran" ] && ok "an older live ticket in a frozen cgroup, the slot free: the younger run takes it" || bad "frozen ticket blocked: rc $rc $(cat "$T/err")"
echo 0 > "$FZ"; rm -f "$T/ran"
hr --wait 0 -- touch "$T/ran"
[ $rc -eq 75 ] && [ ! -e "$T/ran" ] && ok "control: the same ticket thawed blocks again (its place kept)" || bad "thawed ticket did not block: rc $rc"
echo 1 > "$T/cg/fz.slice/cgroup.freeze"
hr --wait 0 -- touch "$T/ran"
[ $rc -eq 0 ] && [ -e "$T/ran" ] && ok "a freeze on a cgroup above counts too" || bad "parent freeze ignored: rc $rc"
echo 0 > "$T/cg/fz.slice/cgroup.freeze"; rm -f "$T/ran"
echo 1 > "$T/cg/cgroup.freeze"
hr --wait 0 -- touch "$T/ran"
[ $rc -eq 0 ] && [ -e "$T/ran" ] && ok "a freeze on the root cgroup counts too (its own freeze file is read)" || bad "root freeze ignored: rc $rc"
rm -f "$T/cg/cgroup.freeze" "$T/ran"
# Sen 06:43 (c) frozen-confined: a waiter's cgroup path with ".." or that is not absolute is refused and never read
# outside HEAVY_RUN_CGROOT: a "1" planted where such a path would land outside the root must not count, so the older
# ticket keeps blocking (75)
mkdir -p "$T/outside" "$T/cgoutside"; echo 1 > "$T/outside/cgroup.freeze"; echo 1 > "$T/cgoutside/cgroup.freeze"
fixproc "0::/../outside"
rm -f "$T/ran"
hr --wait 0 -- touch "$T/ran"
[ $rc -eq 75 ] && [ ! -e "$T/ran" ] && ok "frozen-confined-dotdot: a path /../outside is refused, the freeze outside the root never read" || bad "frozen-confined-dotdot: rc $rc ran=$([ -e "$T/ran" ] && echo y)"
fixproc "0::/fz.slice/../../outside"
rm -f "$T/ran"
hr --wait 0 -- touch "$T/ran"
[ $rc -eq 75 ] && [ ! -e "$T/ran" ] && ok "frozen-confined-dotdot: a path with .. in the middle is refused" || bad "frozen-confined-dotdot mid: rc $rc"
fixproc "0::outside"
rm -f "$T/ran"
hr --wait 0 -- touch "$T/ran"
[ $rc -eq 75 ] && [ ! -e "$T/ran" ] && ok "frozen-confined-relative: a path that is not absolute is refused" || bad "frozen-confined-relative: rc $rc"
# identity: the pid's start time is read with its cgroup; a pid whose start time is not the ticket's (reused) is
# another process, and its cgroup's freeze is not the ticket's
fixproc "0::$CGP" "$LIVE (sleep) S 1 1 1 0 -1 0 0 0 0 0 0 0 0 0 20 0 1 0 1 0 0"; echo 1 > "$FZ"
rm -f "$T/ran"
hr --wait 0 -- touch "$T/ran"
[ $rc -eq 75 ] && [ ! -e "$T/ran" ] && ok "frozen-identity: a pid whose start time is not the ticket's: its frozen cgroup does not count" || bad "pid reuse frozen: rc $rc"
fixproc "0::$CGP"
# the gate host's case: two slots, one held, a frozen head ticket: the younger run takes the free slot
export HEAVY_RUN_SLOTS=2; echo 1 > "$FZ"; rm -f "$T/ran"
flock "$T/lock" "$REAL_SLEEP" 4 & HOLD=$!; BGS+=($HOLD)   # waited for, never killed
for _i in $(seq 1 100); do flock -n "$T/lock" true || break; "$REAL_SLEEP" 0.05; done
hr --wait 0 -- touch "$T/ran"
[ $rc -eq 0 ] && [ -e "$T/ran" ] && ok "two slots, one held, a frozen head ticket: the younger run takes the free slot" || bad "two slots frozen: rc $rc $(cat "$T/err")"
out=$(bash "$S" --probe 2>&1); rc=$?
[ $rc -eq 0 ] && ok "--probe: a frozen head ticket does not make the host busy" || bad "probe with frozen head: rc $rc $out"
echo 0 > "$FZ"; out=$(bash "$S" --probe 2>&1); rc=$?
[ $rc -eq 75 ] && ok "--probe control: thawed, the head ticket makes it busy (one slot free, one ahead)" || bad "probe thawed: rc $rc $out"
wait $HOLD 2>/dev/null; export HEAVY_RUN_SLOTS=1
kill $LIVE 2>/dev/null; wait $LIVE 2>/dev/null; BGS=(); rm -rf "$T/proc/$LIVE"

# 18. Sen 06:43 (b) take-atomic (xreview r1 of #681, item 6): two younger waiters on 3 free slots must not both start
#     ahead of two older live tickets. Y1 (the older of the two) is slow between naming its ticket and writing it (its
#     submit-time date, 2 s); Y2 arrives 0.5 s later and is slow just before it takes (its 7th flock call, 3 s). With
#     the queue lock, Y2 waits for Y1's ticket and counts it: only Y1 runs. Without it, Y2 misses Y1, both run, and
#     one slot is left for the two older tickets.
reset; rm -f "$T/lock.queue"/* "$T/ran1" "$T/ran2" "$T"/slowdate.* "$T"/flockn.*
"$REAL_SLEEP" 120 & LIVE=$!; BGS+=($LIVE)
echo "who=old1 class=heavy since=x" > "$(tick "$T/lock.queue")"
echo "who=old2 class=heavy since=x" > "$T/lock.queue/00000000000000000002.$LIVE.$(pst $LIVE)"
export HEAVY_RUN_SLOTS=3
PATH="$T/sb2:$PATH" STUB_SLOW_DATE=2 STUB_SLOW_DATE_TAG=y1 bash "$S" --wait 0 --who y1 -- touch "$T/ran1" 2> "$T/err1" & Y1=$!; BGS+=($Y1)
"$REAL_SLEEP" 0.5
PATH="$T/sb2:$PATH" STUB_FLOCK_SLOW_AT=7 STUB_FLOCK_SLOW_SECS=3 STUB_FLOCK_TAG=y2 bash "$S" --wait 0 --who y2 -- touch "$T/ran2" 2> "$T/err2" & Y2=$!; BGS+=($Y2)
wait $Y1 $Y2 2>/dev/null
[ -e "$T/ran1" ] && [ ! -e "$T/ran2" ] && ok "take-atomic: of two younger waiters on 3 free slots behind 2 older tickets, only the older one starts" \
  || bad "take-atomic: ran1=$([ -e "$T/ran1" ] && echo y) ran2=$([ -e "$T/ran2" ] && echo y) | $(cat "$T/err1") | $(cat "$T/err2")"
export HEAVY_RUN_SLOTS=1; kill $LIVE 2>/dev/null; wait $LIVE 2>/dev/null; BGS=(); rm -f "$T/lock.queue"/*

# 19. a FIFO at a .holder never blocks a look (xreview r1 of #681, item 6): every holder file is read by the bounded
#     reader (no follow, non-blocking, a regular file). Slot 1's holder is a FIFO nobody writes; slot 2's names a run;
#     two older live tickets make --probe say who holds, so it reads both.
reset; rm -f "$T/lock.queue"/* "$T/lock.holder" "$T/lock.2.holder"
"$REAL_SLEEP" 120 & LIVE=$!; BGS+=($LIVE)
echo "who=old1 class=heavy since=x" > "$(tick "$T/lock.queue")"
echo "who=old2 class=heavy since=x" > "$T/lock.queue/00000000000000000002.$LIVE.$(pst $LIVE)"
mkfifo "$T/lock.holder"; echo "who=other host=h class=heavy pid=$LIVE start=x slot=2/2" > "$T/lock.2.holder"
out=$(HEAVY_RUN_SLOTS=2 timeout 15 bash "$S" --probe 2>&1); rc=$?
[ $rc -eq 75 ] && [[ "$out" == *"who=other"* ]] && ok "holder-fifo: a FIFO at slot 1's holder does not block --probe; slot 2's holder is said" || bad "holder-fifo: rc $rc '$out'"
rm -f "$T/lock.holder" "$T/lock.2.holder" "$T/lock.queue"/*; kill $LIVE 2>/dev/null; wait $LIVE 2>/dev/null; BGS=()

# 20. the lead's next mark reaches a waiter that holds the slot over the cap and has not started its job (friction
#     2026-12-30 20:11: a marked ticket, set aside when the slot came free, waited out the other run's admission and job).
#     A holds the slot at load 50; B is not limited itself. No mark, or a mark on a set-aside
#     ticket: A keeps the slot. A mark on B: A gives the slot back, B runs first, then A, once each.
reset; setload 50.00; rm -f "$T/lock.queue"/* "$T/lock.next" "$T/order"; export STUB_SLEEP_REAL=0.3
"$REAL_SLEEP" 120 & LIVE=$!; BGS+=($LIVE)
HEAVY_RUN_MAX_LOAD=12 bash "$S" --wait 90 --who m-a -- bash -c "echo a >> '$T/order'" 2> "$T/errA" & A=$!; BGS+=($A)
for _i in $(seq 1 150); do grep -q 'over the cap' "$T/errA" 2>/dev/null && break; "$REAL_SLEEP" 0.1; done
HEAVY_RUN_MAX_LOAD=0 HEAVY_RUN_MAX_PAYLOAD=0 bash "$S" --wait 90 --who m-b -- bash -c "echo b >> '$T/order'" 2> "$T/errB" & B=$!; BGS+=($B)
for _i in $(seq 1 150); do bt=$(grep -l '^who=m-b ' "$T/lock.queue"/* 2>/dev/null) && [ -n "$bt" ] && break; "$REAL_SLEEP" 0.1; done
more() { local n i; n=$(grep -c 'over the cap' "$T/errA"); for i in $(seq 1 200); do [ "$(grep -c 'over the cap' "$T/errA")" -ge $((n + 3)) ] && return 0; "$REAL_SLEEP" 0.1; done; return 1; }   # three more readings by A
keeps() { more && grep -q '^who=m-a .* admitting ' "$T/lock.holder" 2>/dev/null && [ ! -e "$T/order" ] && ! grep -q 'let go' "$T/errA" && ok "$1" || bad "$1: $(tail -n 2 "$T/errA") holder=$(cat "$T/lock.holder" 2>&1)"; }
keeps "mark-admit: no mark, a younger waiter: the slot stays with the run that waits on the cap"
AS="$(tick "$T/lock.queue")"; echo "mem who=m-c floor=0MB since=20:00 on=lane" > "$AS"
printf 'ticket=%s who=m-c by=lead@t at=x reason=aside\n' "${AS##*/}" > "$T/lock.next"
keeps "mark-admit: a mark on a ticket set aside by its lane cap: the slot stays"
rm -f "$AS"; printf 'ticket=%s who=m-b by=lead@t at=x reason=first please\n' "${bt##*/}" > "$T/lock.next"
for _i in $(seq 1 300); do [ -s "$T/order" ] && break; "$REAL_SLEEP" 0.1; done
[ "$(cat "$T/order" 2>/dev/null)" = b ] && ok "mark-admit: a mark on a waiting ticket: it runs while the other is still over the cap" || bad "mark-admit: order '$(cat "$T/order" 2>&1)' A: $(tail -n 3 "$T/errA") B: $(tail -n 2 "$T/errB")"
grep -q 'the slot is let go to it; next: m-b (first please)' "$T/errA" && ok "mark-admit: the run that lets go says so and names the mark" || bad "mark-admit said: $(tail -n 3 "$T/errA")"
setload 1.00; wait $B; rb=$?; wait $A; ra=$?
[ "$ra $rb $(tr '\n' ' ' < "$T/order")" = "0 0 b a " ] && ok "mark-admit: then the first run takes the slot again and runs, each once" || bad "mark-admit end: a=$ra b=$rb order=$(tr '\n' ' ' < "$T/order") $(tail -n 3 "$T/errA")"
[ -z "$(ls -A "$T/lock.queue")" ] && [ ! -e "$T/lock.next" ] && [ ! -e "$T/lock.holder" ] && ok "mark-admit: no ticket, mark or holder file left" || bad "mark-admit left: $(ls "$T/lock.queue") $(ls "$T"/lock.*)"
# 20b. right after the hand-over, before the marked run has taken anything (a stand-in that never does): the lock is free, no
#      holder file says otherwise, and the run that let go is back in the queue, set aside for the mark.
reset; setload 50.00; rm -f "$T/order" "$T/errA"
HEAVY_RUN_MAX_LOAD=12 bash "$S" --wait 90 --who m-a -- bash -c "echo a >> '$T/order'" 2> "$T/errA" & A=$!; BGS+=($A)
for _i in $(seq 1 150); do grep -q 'over the cap' "$T/errA" 2>/dev/null && break; "$REAL_SLEEP" 0.1; done
W="$(tick "$T/lock.queue")"; echo "who=m-d class=heavy since=x" > "$W"
printf 'ticket=%s who=m-d by=lead@t at=x reason=stand-in\n' "${W##*/}" > "$T/lock.next"
for _i in $(seq 1 200); do grep -q 'the slot is let go to it' "$T/errA" && break; "$REAL_SLEEP" 0.1; done
gone=0; for _i in $(seq 1 30); do flock -n "$T/lock" true && { gone=1; break; }; "$REAL_SLEEP" 0.1; done
[ "$gone" = 1 ] && [ ! -e "$T/lock.holder" ] && ok "mark-admit: after the hand-over the lock is free and no holder file is left" || bad "mark-admit hand-over holder: free=$gone holder=$(cat "$T/lock.holder" 2>&1)"
qa=$(cat "$T/lock.queue"/* 2>/dev/null | grep -c '^mem who=m-a .* on=next$')
[ "$qa" = 1 ] && [ "$(ls "$T/lock.queue" | wc -l)" = 2 ] && [ ! -e "$T/order" ] && ok "mark-admit: ...and its ticket is back in the queue, set aside for the mark" || bad "mark-admit hand-over ticket: $qa set aside, queue: $(cat "$T/lock.queue"/* 2>&1 | tr '\n' '|')"
rm -f "$W" "$T/lock.next"; setload 1.00; wait $A; ra=$?
[ "$ra" = 0 ] && [ "$(cat "$T/order" 2>/dev/null)" = a ] && [ -z "$(ls -A "$T/lock.queue")" ] && ok "mark-admit: the mark gone, it takes the slot and runs once" || bad "mark-admit hand-over end: rc $ra order '$(cat "$T/order" 2>&1)' $(tail -n 2 "$T/errA")"
unset STUB_SLEEP_REAL; kill $LIVE 2>/dev/null; wait $LIVE 2>/dev/null; BGS=(); rm -f "$T/lock.next"

echo "test-heavy-run-admit: $pass passed, $fail failed"
[ "$fail" -eq 0 ]
