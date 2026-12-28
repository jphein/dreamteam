#!/usr/bin/env bash
# scripts/serial-submit.sh: one serial gate step on a shared heavy-run host (or a chain of them). Every wait rule is
# pinned here with stubs: ssh runs the remote command locally, systemctl answers from state files, heavy-run is a fake
# that answers --queue --json from a sequence and "detaches" by writing the unit's log, and the meter prints a sequence.
# A sequence is NAME.1, NAME.2, ...: each read takes the next file and stays on the last one.
set -uo pipefail
R="$(cd "$(dirname "$0")/.." && pwd)"; S="$R/scripts/serial-submit.sh"
pass=0; fail=0
ok()  { echo "PASS: $*"; pass=$((pass + 1)); }
bad() { echo "FAIL: $*"; fail=$((fail + 1)); }
T=$(mktemp -d "${XDG_RUNTIME_DIR:-$HOME/.cache}/test-serial-submit.XXXXXX") || { echo "FAIL: mktemp"; exit 1; }
trap 'rm -rf -- "$T"' EXIT
mkdir -p "$T/bin" "$T/home" "$T/st" "$T/lock"
export HOME="$T/home" SERIAL_LOCK_DIR="$T/lock" SERIAL_HEAVY_RUN="$T/hr.sh"
export SERIAL_POLL_EXIT=0 SERIAL_POLL_SLOT=0 SERIAL_POLL_METER=0
unset CLAUDECODE HEAVY_RUN_MAX_HOLD SERIAL_MAX_PAYLOAD SERIAL_MAX_LOAD SERIAL_STOP_LOAD

# seq NAME: print the next file of the sequence $T/st/NAME.N (sticks on the last), counting reads in NAME.n
cat > "$T/bin/seqread" <<'EOF'
#!/usr/bin/env bash
d=$ST; n=$(cat "$d/$1.n" 2>/dev/null || echo 0); n=$((n + 1)); echo "$n" > "$d/$1.n"
while [ "$n" -gt 1 ] && [ ! -e "$d/$1.$n" ]; do n=$((n - 1)); done
cat "$d/$1.$n" 2>/dev/null
EOF
# ssh [-o X]... HOST CMD: run CMD here, stdin passed through
cat > "$T/bin/ssh" <<'EOF'
#!/usr/bin/env bash
while [ "$#" -gt 0 ]; do case $1 in -o) shift 2 ;; -*) shift ;; *) break ;; esac; done
echo "$1" >> "$ST/ssh.hosts"; shift
# ssh-fail: the next call fails as ssh does on an unknown host key (once)
if [ -e "$ST/ssh-fail" ]; then rm -f "$ST/ssh-fail"; echo "Host key verification failed." >&2; exit 255; fi
exec bash -c "$*"
EOF
# systemctl --user show [-p P --value] UNIT: ActiveState from the sequence state-UNIT, Environment from env-UNIT
cat > "$T/bin/systemctl" <<'EOF'
#!/usr/bin/env bash
p=""; u=""
for a in "$@"; do case $a in --user|show|--value) ;; -p) p=next ;; *) if [ "$p" = next ]; then p=$a; else u=${a%.service}; fi ;; esac; done
case $p in
  ActiveState) seqread "state-$u" ;;
  Environment) cat "$ST/env-$u" 2>/dev/null ;;
esac
EOF
# fake heavy-run: --queue --json reads the sequence "queue"; --detach writes the unit, its log and its env
cat > "$T/hr.sh" <<'EOF'
#!/usr/bin/env bash
echo "$*" >> "$ST/hr-args"
if [ "$1" = --queue ]; then seqread queue; exit 0; fi
who="" log=""; while [ "$#" -gt 0 ]; do case $1 in --who) who=$2; shift 2 ;; --detach) log=$2; shift 2 ;; --wait) echo "$2" > "$ST/last-wait"; shift 2 ;; --) shift; break ;; *) shift ;; esac; done
n=$(cat "$ST/units" 2>/dev/null || echo 0); n=$((n + 1)); echo "$n" > "$ST/units"
u="heavy-run-$who-1000$n-4242"
echo "$u ${HEAVY_RUN_MAX_HOLD:-unset} $*" >> "$ST/submits"
echo "Environment=PATH=/x HEAVY_RUN_MAX_HOLD=${HEAVY_RUN_MAX_HOLD:-}" | sed 's/^Environment=//' > "$ST/env-$u"
[ -e "$ST/state-$u.1" ] || echo active > "$ST/state-$u.1"
echo "heavy-run: unit $u.service, class heavy, started 2026-12-25T11:00:00-0800" >> "$log"
rc=$(cat "$ST/job-rc" 2>/dev/null || echo 0)
[ "$rc" = never ] || { echo "GATE fake $u"; echo "heavy-run: exit $rc at 2026-12-25T11:30:00-0800"; } >> "$log"
echo "heavy-run: detached as $u.service, class heavy; log $log (its last line: heavy-run: exit N)" >&2
EOF
cat > "$T/meter.sh" <<'EOF'
seqread meter
EOF
chmod +x "$T/bin/"* "$T/hr.sh"
export ST="$T/st" PATH="$T/bin:$PATH"

T0=2026-12-25T10:00:00-0800; BEFORE=2026-12-25T09:59:00-0800; AFTER=2026-12-25T10:01:00-0800
reset() { rm -rf -- "$T/st" "$T/lock" "$T/jobs"; mkdir -p "$T/st" "$T/lock" "$T/jobs"; }
job() { mkdir -p "$T/jobs"; mkdir -m 700 "$T/jobs/$1"; printf 'echo job %s\n' "$1" > "$T/jobs/$1/job.sh"; }
prevlog() { mkdir -p "$T/jobs/prev"; printf '%s\n' "heavy-run: unit heavy-run-lane-a-555-1.service, class heavy, started $BEFORE" "$@" > "$T/jobs/prev/run.log"; }
q() { echo "$2" > "$T/st/queue.$1"; }
meter() { echo "$2" > "$T/st/meter.$1"; }
free_none_queued='{"free_slots":1,"slots":2,"holders":[{"slot":1,"who":"other","since":"'$BEFORE'"}],"queue":[]}'
run() { timeout 20 bash "$S" --host h1 --lane lane-a --meter "$T/meter.sh" "$@" > "$T/out" 2>&1; echo $? > "$T/rc"; }
rc() { cat "$T/rc"; }
out() { cat "$T/out"; }
n() { cat "$T/st/$1.n" 2>/dev/null || echo 0; }
submits() { [ -e "$T/st/submits" ] && wc -l < "$T/st/submits" || echo 0; }

# 1. the plain step: prev has its exit line, a slot is free and nobody else queues, the meter is quiet
reset; job a; prevlog "heavy-run: exit 0 at $T0"; q 1 "$free_none_queued"; meter 1 "payload=1 cpu=0 load=1.5"
echo active > "$T/st/state-heavy-run-lane-a-555-1.1"
run --prev 555-1 --prev-log "$T/jobs/prev/run.log" "$T/jobs/a"
[ "$(rc)" = 0 ] && grep -q "^SUBMITTED h1 $T/jobs/a unit 10001-4242 " "$T/out" && grep -q "^STEP-DONE h1 $T/jobs/a 10001-4242 exit 0" "$T/out" \
  && ok "a step submits, waits for its unit's exit line and says STEP-DONE with the job's exit" || bad "plain step rc $(rc) [$(out | tail -5)]"
grep -q "^heavy-run-lane-a-10001-4242 7200 bash $T/jobs/a/job.sh\$" "$T/st/submits" && [ "$(cat "$T/st/last-wait")" = 28800 ] \
  && ok "heavy-run gets HEAVY_RUN_MAX_HOLD=7200, --wait 28800, --who the lane and bash DIR/job.sh" || bad "submit [$(cat "$T/st/submits" 2>/dev/null)] wait $(cat "$T/st/last-wait" 2>/dev/null)"
grep -q "^heavy-run-lane-a-10001-4242 at [0-9:]* HEAVY_RUN_MAX_HOLD=7200\$" "$T/jobs/a/serial-submitted" && [ -d "$T/jobs/a/serial-submitted.lock" ] \
  && ok "the marker names the unit and the hold read back from the unit's Environment" || bad "marker [$(cat "$T/jobs/a/serial-submitted" 2>/dev/null)]"
grep -qx "h1" "$T/st/ssh.hosts" && ! grep -qvx "h1" "$T/st/ssh.hosts" && ok "every remote call goes to --host" || bad "hosts [$(sort -u "$T/st/ssh.hosts" | tr '\n' ' ')]"

# 2. prev wait, rule 1: the exit line ends the wait even while systemd still calls the unit active
grep -q "prev 555-1 exit line: heavy-run: exit 0 at $T0" "$T/out" && ok "rule 1: the exit line after the unit's own start line ends the wait" || bad "rule 1 [$(out | head -3)]"
# an exit line from an EARLIER run in the same log (before this unit's start line) does not count
reset; job a; mkdir -p "$T/jobs/prev"; printf '%s\n' "heavy-run: exit 0 at $BEFORE" "heavy-run: unit heavy-run-lane-a-555-1.service, class heavy, started $T0" > "$T/jobs/prev/run.log"
printf 'active\n' > "$T/st/state-heavy-run-lane-a-555-1.1"; printf 'active\n' > "$T/st/state-heavy-run-lane-a-555-1.2"; printf 'inactive\n' > "$T/st/state-heavy-run-lane-a-555-1.3"
q 1 "$free_none_queued"; meter 1 "payload=0 load=0.5"
run --prev 555-1 --prev-log "$T/jobs/prev/run.log" "$T/jobs/a"
[ "$(rc)" = 0 ] && [ "$(n state-heavy-run-lane-a-555-1)" -ge 3 ] && ok "an exit line from before the unit's start line is not its exit (the wait went on)" || bad "older exit line counted: reads $(n state-heavy-run-lane-a-555-1) [$(out | head -3)]"

# 3. prev wait, rule 2: active, active, then inactive with no exit line -> ended, said as withdrawn or killed
grep -q "prev 555-1 is inactive with no exit line (withdrawn or killed)" "$T/out" && [ "$(submits)" = 1 ] \
  && ok "rule 2: a unit that goes inactive with no exit line ends the wait, and says so" || bad "rule 2 [$(out | head -4)]"
# while it stays active, nothing is submitted
reset; job a; prevlog; echo active > "$T/st/state-heavy-run-lane-a-555-1.1"; q 1 "$free_none_queued"; meter 1 "payload=0 load=0.5"
timeout 3 bash "$S" --host h1 --lane lane-a --meter "$T/meter.sh" --prev 555-1 --prev-log "$T/jobs/prev/run.log" "$T/jobs/a" > "$T/out" 2>&1
[ "$(submits)" = 0 ] && [ "$(n state-heavy-run-lane-a-555-1)" -ge 2 ] && ok "a prev unit still active with no exit line holds the step (polled, nothing submitted)" || bad "submitted under an active prev"

# 4. prev wait, rule 3: the prev job dir is gone (withdrawn) -> ended, even with systemd saying active
reset; job a; echo active > "$T/st/state-heavy-run-lane-a-555-1.1"; q 1 "$free_none_queued"; meter 1 "payload=0 load=0.5"
run --prev 555-1 --prev-log "$T/jobs/gone/run.log" "$T/jobs/a"
[ "$(rc)" = 0 ] && grep -q "prev 555-1: its job dir $T/jobs/gone is gone (withdrawn)" "$T/out" && [ "$(submits)" = 1 ] \
  && ok "rule 3: a withdrawn prev (its job dir gone) ends the wait" || bad "rule 3 rc $(rc) [$(out | head -3)]"

# 5. slot wait: a slot must go to ANOTHER lane's ticket AFTER prev's exit; a holder from before does not count
reset; job a; prevlog "heavy-run: exit 0 at $T0"; meter 1 "payload=0 load=0.5"
q 1 '{"free_slots":0,"slots":2,"holders":[{"slot":1,"who":"other","since":"'$BEFORE'"},{"slot":2,"who":"lane-b","since":"'$BEFORE'"}],"queue":[{"position":1,"who":"lane-b"}]}'
q 2 '{"free_slots":0,"slots":2,"holders":[{"slot":1,"who":"other","since":"'$BEFORE'"},{"slot":2,"who":"lane-b","since":"'$AFTER'"}],"queue":[]}'
run --prev 555-1 --prev-log "$T/jobs/prev/run.log" "$T/jobs/a"
[ "$(rc)" = 0 ] && [ "$(n queue)" = 2 ] && grep -q "another lane took a slot" "$T/out" \
  && ok "slot rule: waits until another lane's ticket takes a slot after prev's exit (2 queue reads)" || bad "slot rule: reads $(n queue) rc $(rc) [$(out | tail -4)]"

# 6. slot wait: a free slot only when no other lane is queued
reset; job a; prevlog "heavy-run: exit 0 at $T0"; meter 1 "payload=0 load=0.5"
q 1 '{"free_slots":1,"slots":2,"holders":[{"slot":1,"who":"other","since":"'$BEFORE'"}],"queue":[{"position":1,"who":"lane-b"}]}'
q 2 "$free_none_queued"
run --prev 555-1 --prev-log "$T/jobs/prev/run.log" "$T/jobs/a"
[ "$(rc)" = 0 ] && [ "$(n queue)" = 2 ] && grep -q "no other lane queued and a slot free" "$T/out" \
  && ok "free-slot rule: a free slot with another lane queued waits; free and nobody queued goes" || bad "free-slot rule: reads $(n queue) [$(out | tail -4)]"

# 7. lane cap: this lane holds at most one slot and has nothing queued
reset; job a; prevlog "heavy-run: exit 0 at $T0"; meter 1 "payload=0 load=0.5"
q 1 '{"free_slots":1,"slots":2,"holders":[{"slot":1,"who":"lane-a","since":"'$BEFORE'"}],"queue":[{"position":1,"who":"lane-a"}]}'
q 2 '{"free_slots":0,"slots":2,"holders":[{"slot":1,"who":"lane-a","since":"'$BEFORE'"},{"slot":2,"who":"lane-a","since":"'$AFTER'"}],"queue":[]}'
q 3 "$free_none_queued"
run --prev 555-1 --prev-log "$T/jobs/prev/run.log" "$T/jobs/a"
[ "$(rc)" = 0 ] && [ "$(n queue)" = 3 ] && ok "lane cap: waits while the lane has a ticket queued or holds 2 slots (3 queue reads)" || bad "lane cap: reads $(n queue) [$(out | tail -4)]"

# 8. meter: payload at the cap or load at the cap waits; then goes
reset; job a; prevlog "heavy-run: exit 0 at $T0"; q 1 "$free_none_queued"
meter 1 "payload=6 cpu=1 load=2.0"; meter 2 "payload=1 cpu=1 load=24.0"; meter 3 "payload=5 cpu=1 load=23.9"
run --prev 555-1 --prev-log "$T/jobs/prev/run.log" "$T/jobs/a"
[ "$(rc)" = 0 ] && [ "$(n meter)" = 3 ] && grep -q "meter h1 payload=5 load=23.9" "$T/out" \
  && ok "meter: payload 6 waits, load 24 waits, payload 5 load 23.9 goes" || bad "meter: reads $(n meter) [$(out | tail -4)]"
# load over the stop line ends the step, nothing submitted
reset; job a; prevlog "heavy-run: exit 0 at $T0"; q 1 "$free_none_queued"; meter 1 "payload=0 load=32.5"
run --prev 555-1 --prev-log "$T/jobs/prev/run.log" "$T/jobs/a"
[ "$(rc)" = 3 ] && [ "$(submits)" = 0 ] && grep -q "load 32.5 over 32: stop" "$T/out" && ok "meter: load over 32 stops the step (exit 3), nothing submitted" || bad "stop line rc $(rc) submits $(submits)"
# a meter with no answer is retried, never read as quiet
reset; job a; prevlog "heavy-run: exit 0 at $T0"; q 1 "$free_none_queued"; meter 1 "garbage"; meter 2 "payload=0 load=0.1"
run --prev 555-1 --prev-log "$T/jobs/prev/run.log" "$T/jobs/a"
[ "$(rc)" = 0 ] && [ "$(n meter)" = 2 ] && grep -q "meter gave no reading; retry" "$T/out" && ok "meter: no reading is retried, not taken as quiet" || bad "meter garbage: reads $(n meter)"

# 9. own wait: the step waits for its own unit; a withdrawn unit ends it as withdrawn, a job's red exit is reported
reset; job a; q 1 "$free_none_queued"; meter 1 "payload=0 load=0.5"; echo never > "$T/st/job-rc"
printf 'active\n' > "$T/st/state-heavy-run-lane-a-10001-4242.1"; printf 'failed\n' > "$T/st/state-heavy-run-lane-a-10001-4242.3"
run --prev none "$T/jobs/a"
[ "$(rc)" = 0 ] && [ "$(n state-heavy-run-lane-a-10001-4242)" -ge 3 ] && grep -q "^STEP-DONE h1 $T/jobs/a 10001-4242 exit none (failed with no exit line" "$T/out" \
  && ok "own wait: polls its unit until it ends; failed with no exit line says so" || bad "own wait [$(out | tail -3)]"
reset; job a; q 1 "$free_none_queued"; meter 1 "payload=0 load=0.5"; echo 1 > "$T/st/job-rc"
run --prev none "$T/jobs/a"
[ "$(rc)" = 0 ] && grep -q "^STEP-DONE h1 $T/jobs/a 10001-4242 exit 1" "$T/out" && grep -q "^GATE fake" "$T/out" \
  && ok "own wait: a red job is reported (exit 1, its GATE line), not a failed step" || bad "red job [$(out | tail -3)]"

# 10. refusals: a dir not 0700, no job.sh, a second submit, a relative dir
reset; job a; chmod 755 "$T/jobs/a"; q 1 "$free_none_queued"; meter 1 "payload=0 load=0.5"
run --prev none "$T/jobs/a"
[ "$(rc)" = 5 ] && [ "$(submits)" = 0 ] && grep -q "REFUSED: $T/jobs/a is mode 755, not 700" "$T/out" && ok "refused: a job dir that is not 0700 (exit 5, nothing submitted)" || bad "755 rc $(rc) [$(out | tail -2)]"
reset; job a; mkdir "$T/jobs/a/serial-submitted.lock"; echo "earlier unit" > "$T/jobs/a/serial-submitted"; q 1 "$free_none_queued"; meter 1 "payload=0 load=0.5"
run --prev none "$T/jobs/a"
[ "$(rc)" = 5 ] && [ "$(submits)" = 0 ] && grep -q "REFUSED: already submitted: earlier unit" "$T/out" && ok "refused: a dir already submitted" || bad "resubmit rc $(rc)"
reset; mkdir -m 700 "$T/jobs/a"; q 1 "$free_none_queued"; meter 1 "payload=0 load=0.5"
run --prev none "$T/jobs/a"
[ "$(rc)" = 5 ] && grep -q "REFUSED: no job.sh" "$T/out" && ok "refused: no job.sh" || bad "no job.sh rc $(rc)"
out2=$(bash "$S" --host h1 --lane lane-a --prev none jobs/a 2>&1); rc2=$?
[ "$rc2" = 22 ] && grep -q "absolute" <<<"$out2" && ok "usage: a relative job dir is 22" || bad "relative rc $rc2"
out2=$(bash "$S" --host h1 --lane 'bad lane' --prev none "$T/jobs/a" 2>&1); rc2=$?
[ "$rc2" = 22 ] && ok "usage: a lane name outside [A-Za-z0-9_-] is 22" || bad "lane rc $rc2"
out2=$(bash "$S" --lane lane-a --prev none "$T/jobs/a" 2>&1); rc2=$?
[ "$rc2" = 22 ] && ok "usage: no --host is 22" || bad "no host rc $rc2"
out2=$(bash "$S" --host h1 --lane lane-a --prev 555-1 "$T/jobs/a" 2>&1); rc2=$?
[ "$rc2" = 22 ] && ok "usage: --prev without --prev-log is 22" || bad "prev no log rc $rc2"

# 11. one step per lane and host at a time
reset; job a; q 1 "$free_none_queued"; meter 1 "payload=0 load=0.5"
( exec 8>"$T/lock/serial-submit.lane-a.h1.lock"; flock 8; sleep 3 ) & lh=$!; sleep 0.5
run --prev none "$T/jobs/a"
[ "$(rc)" = 7 ] && [ "$(submits)" = 0 ] && grep -q "another step holds" "$T/out" && ok "a second step for the same lane and host is refused (exit 7)" || bad "lock rc $(rc)"
wait "$lh" 2>/dev/null

# 12. chain: each step's prev is the unit the step before submitted; a refused step stops the chain
reset; job a; job b; q 1 "$free_none_queued"; meter 1 "payload=0 load=0.5"
run --prev none "$T/jobs/a" "$T/jobs/b"
[ "$(rc)" = 0 ] && [ "$(submits)" = 2 ] && grep -q "prev 10001-4242 exit line" "$T/out" && grep -q "^CHAIN-DONE h1 2 steps" "$T/out" \
  && ok "chain: two dirs, the second waits on the first's unit, CHAIN-DONE" || bad "chain rc $(rc) submits $(submits) [$(out | tail -4)]"
reset; job a; job b; job c; chmod 755 "$T/jobs/b"; q 1 "$free_none_queued"; meter 1 "payload=0 load=0.5"
run --prev none "$T/jobs/a" "$T/jobs/b" "$T/jobs/c"
[ "$(rc)" = 4 ] && [ "$(submits)" = 1 ] && grep -q "^CHAIN-STOP h1 at $T/jobs/b" "$T/out" && ok "chain: a refused step stops the chain (exit 4), later dirs untouched" || bad "chain stop rc $(rc) submits $(submits)"

# 13. --class small|long: heavy-run gets the class on the submit and on every queue read (a mutant run is refused in the
#     default heavy class on a gate host; friction 36e3a0c); the default passes neither; any other class is usage
reset; job a; q 1 "$free_none_queued"; meter 1 "payload=0 load=0.5"
run --prev none --class long "$T/jobs/a"
[ "$(rc)" = 0 ] && grep -qE -- "--long .*--detach $T/jobs/a/run.log" "$T/st/hr-args" && grep -q -- "^--queue --json --long$" "$T/st/hr-args" \
  && ! grep -qvE -- '--long' "$T/st/hr-args" && ok "--class long: the submit and every queue read carry --long" || bad "class long rc $(rc) [$(cat "$T/st/hr-args" 2>/dev/null | tr '\n' '|')]"
reset; job a; q 1 "$free_none_queued"; meter 1 "payload=0 load=0.5"
run --prev none --class small "$T/jobs/a"
[ "$(rc)" = 0 ] && grep -qE -- "--small .*--detach" "$T/st/hr-args" && grep -q -- "^--queue --json --small$" "$T/st/hr-args" \
  && ok "--class small: the submit and the queue read carry --small" || bad "class small rc $(rc) [$(cat "$T/st/hr-args" 2>/dev/null | tr '\n' '|')]"
reset; job a; q 1 "$free_none_queued"; meter 1 "payload=0 load=0.5"
run --prev none "$T/jobs/a"
[ "$(rc)" = 0 ] && ! grep -qE -- '--(small|long)' "$T/st/hr-args" && grep -q -- "^--queue --json$" "$T/st/hr-args" \
  && ok "no --class: heavy-run gets no class flag (the heavy class, as before)" || bad "default class [$(cat "$T/st/hr-args" 2>/dev/null | tr '\n' '|')]"
reset; job a
out2=$(bash "$S" --host h1 --lane lane-a --class gpu --prev none "$T/jobs/a" 2>&1); rc2=$?
[ "$rc2" = 22 ] && [ "$(submits)" = 0 ] && ok "usage: a class outside heavy|small|long is 22" || bad "bad class rc $rc2"

# 14. the host it runs on: no ssh to itself (it fails there on the host key; friction c692f83), the remote half runs here
reset; job a; q 1 "$free_none_queued"; meter 1 "payload=0 load=0.5"
SERIAL_THIS_HOST=h1 run --prev none "$T/jobs/a"
[ "$(rc)" = 0 ] && [ ! -e "$T/st/ssh.hosts" ] && [ "$(submits)" = 1 ] && grep -q "^STEP-DONE h1 $T/jobs/a 10001-4242 exit 0" "$T/out" \
  && ok "this host: the step runs with no ssh at all" || bad "local rc $(rc) ssh $(cat "$T/st/ssh.hosts" 2>/dev/null | tr '\n' ' ') [$(out | tail -3)]"
reset; job a; q 1 "$free_none_queued"; meter 1 "payload=0 load=0.5"
SERIAL_THIS_HOST=h1.lan run --prev none "$T/jobs/a"
[ "$(rc)" = 0 ] && [ ! -e "$T/st/ssh.hosts" ] && ok "this host: a full name matches its short --host" || bad "local fqdn rc $(rc) ssh $(cat "$T/st/ssh.hosts" 2>/dev/null | tr '\n' ' ')"
reset; job a; q 1 "$free_none_queued"; meter 1 "payload=0 load=0.5"
SERIAL_THIS_HOST=h2 run --prev none "$T/jobs/a"
[ "$(rc)" = 0 ] && grep -qx h1 "$T/st/ssh.hosts" && ok "another host: still ssh (control)" || bad "remote control rc $(rc)"
reset; job a; q 1 "$free_none_queued"; meter 1 "payload=0 load=0.5"
SERIAL_THIS_HOST=h1 SERIAL_SSH=ssh run --prev none "$T/jobs/a"
[ "$(rc)" = 0 ] && grep -qx h1 "$T/st/ssh.hosts" && ok "this host with SERIAL_SSH set: the seam wins" || bad "seam rc $(rc)"

# 15. a queue read that ssh itself failed names ssh's error, not a bare retry
reset; job a; q 1 "$free_none_queued"; meter 1 "payload=0 load=0.5"; : > "$T/st/ssh-fail"
SERIAL_THIS_HOST=h2 run --prev none "$T/jobs/a"
[ "$(rc)" = 0 ] && grep -q "queue gave no reading (Host key verification failed.); retry" "$T/out" && [ "$(submits)" = 1 ] \
  && ok "a failed queue read prints ssh's error line, then retries" || bad "ssh error [$(out | grep -m1 'no reading')]"

# 16. a step killed in a wait leaves no child holding the lane's lock (12-27 09:18: an orphaned `sleep 120` of the slot wait
#     held fd 9 and refused the next step with exit 7 for two minutes)
reset; job a; job b
held='{"free_slots":0,"slots":2,"holders":[{"slot":1,"who":"lane-a","since":"'$BEFORE'"},{"slot":2,"who":"lane-a","since":"'$BEFORE'"}],"queue":[]}'
q 1 "$held"; meter 1 "payload=0 load=0.5"
SERIAL_POLL_SLOT=30 bash "$S" --host h1 --lane lane-a --meter "$T/meter.sh" --prev none "$T/jobs/a" > "$T/out-a" 2>&1 & pa=$!
for _ in 1 2 3 4 5 6 7 8 9 10; do [ "$(n queue)" -ge 1 ] && break; sleep 0.3; done; sleep 0.5
kill "$pa"; wait "$pa" 2>/dev/null
q 1 "$free_none_queued"; rm -f "$T/st/queue.n"
run --prev none "$T/jobs/b"
[ "$(rc)" = 0 ] && ! grep -q "another step holds" "$T/out" && ok "a killed step's sleeping child does not hold the lock (the next step runs)" \
  || bad "lock left behind: rc $(rc) [$(out | tail -1)]"

echo "serial-submit: $pass passed, $fail failed"
[ "$fail" = 0 ]
