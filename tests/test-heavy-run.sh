#!/usr/bin/env bash
# scripts/heavy-run.sh: one heavy job per host through one shared flock (Sen 2026-12-15 00:24).
# Covers: a free lock runs CMD and returns its status; CMD and anything it leaves behind never hold the lock; the holder file names the run while it holds and is gone after;
# a busy lock with --wait 0 is 75 and names the holder, CMD not run; a waiter runs after the holder ends, never beside
# it; a wait that runs out is 75 and CMD never runs; three concurrent runs never overlap; a lock with no holder file
# or a stale one is said as such; a SIGKILLed wrapper frees the lock; a stale holder file with a free lock does not
# block; control characters in --who and CMD never reach the holder line raw; the default path is ~/.cache/heavy-job.lock;
# a symlinked or non-regular lock path is refused (22) and its target untouched; usage errors are 22; waiters run first
# come, first served (a live ticket ahead keeps a newcomer off even a free lock; a dead, reused-pid or SIGKILLed
# waiter's ticket never blocks; four staggered waiters run in arrival order; no ticket outlives its run).
# --host (stub ssh): auto takes the first free host, skips busy, unreachable, DIR-less and script-less hosts and says
# so, waits on the first busy host when none is free, is 75 with CMD not run when no host is usable; --dir; arguments
# arrive exactly; the job holds the remote host's lock with ~/.local/bin and the mise shims first on PATH; this host
# in the list runs here without ssh; bad names and an empty list are 22.
# Inside a Claude Code session (CLAUDECODE): an attached run past HEAVY_RUN_ATTACHED_MAX is stopped (124, lock freed,
# job gone), --attached and no CLAUDECODE are uncapped, a short job keeps its status, a bad cap is 60, --probe and
# this host by --host cap at most once; --detach returns at once and its log ends with the job's status, the unit
# gets only PATH and HEAVY_RUN_*; a relative or dir-less log, --attached or --probe with it are 22; no unit is 75.
set -uo pipefail
R="$(cd "$(dirname "$0")/.." && pwd)"; S="$R/scripts/heavy-run.sh"
pass=0; fail=0
ok()  { echo "PASS: $*"; pass=$((pass + 1)); }
bad() { echo "FAIL: $*"; fail=$((fail + 1)); }
T=$(mktemp -d "${XDG_RUNTIME_DIR:-$HOME/.cache}/test-heavy-run.XXXXXX") || { echo "FAIL: mktemp"; exit 1; }
cleanup() {   # also any side loop a red run leaves behind (section 15 records each one's pid)
  [ -n "${BG:-}" ] && kill $BG 2>/dev/null
  [ -s "$T/allsides" ] && while read -r p; do kill -KILL "$p" 2>/dev/null; done < "$T/allsides"
  wait 2>/dev/null; rm -rf -- "$T"; }
trap cleanup EXIT
# run from a private directory: a mutant that mangles a command line ("args not quoted") once wrote a stray file into the repo
mkdir -p -- "$T/cwd" && cd -- "$T/cwd" || { echo "FAIL: cd to the test's own directory"; exit 1; }
export HEAVY_RUN_LOCK="$T/lock" HEAVY_RUN_POLL=1
L="$T/lock"; H="$T/lock.holder"
unset AGENT_MAIL_FROM ASK_WHO
unset CLAUDECODE   # the suite runs inside a session too; section 17 sets it where it means to
waitfor() { local i; for i in $(seq 1 100); do eval "$1" && return 0; sleep 0.05; done; return 1; }

# 1. free lock: CMD runs, its status comes back
bash "$S" --wait 20 -- true; [ $? -eq 0 ] && ok "free lock: rc 0" || bad "free lock: rc 0"
bash "$S" --wait 20 -- bash -c 'exit 7'; [ $? -eq 7 ] && ok "CMD's own status (7)" || bad "CMD's own status (7)"

# 2. the holder file names the run while it holds, and is gone after
bash "$S" --wait 20 --who lane-a -- bash -c "cat '$H' > '$T/seen'"
grep -q '^who=lane-a host=.* pid=[0-9]* start=20.* cwd=.* cmd=bash -c cat ' "$T/seen" && ok "holder line while held" || bad "holder line while held: $(cat "$T/seen")"
[ ! -e "$H" ] && ok "holder file removed after" || bad "holder file removed after"
AGENT_MAIL_FROM=lane-env bash "$S" --wait 20 -- bash -c "cat '$H' > '$T/seen2'"
grep -q '^who=lane-env ' "$T/seen2" && ok "who from AGENT_MAIL_FROM" || bad "who from AGENT_MAIL_FROM"

# 3. busy + --wait 0: 75, names the holder, CMD not run
bash "$S" --wait 20 --who holder-one -- sleep 3 & BG=$!
waitfor "[ -s '$H' ]" || bad "holder never appeared"
bash "$S" --wait 0 -- touch "$T/ran3" 2> "$T/err3"; rc=$?
[ $rc -eq 75 ] && ok "busy, --wait 0: 75" || bad "busy, --wait 0: rc $rc"
[ ! -e "$T/ran3" ] && ok "busy: CMD not run" || bad "busy: CMD ran"
grep -q 'busy: who=holder-one ' "$T/err3" && ok "busy names the holder" || bad "busy names the holder: $(cat "$T/err3")"

# 4. a waiter runs after the holder ends, never beside it
bash "$S" --wait 30 -- bash -c "date +%s.%N > '$T/t4'" 2> "$T/err4"; rc=$?
wait $BG; BG=""; end1=$(date +%s.%N)
[ $rc -eq 0 ] && [ -s "$T/t4" ] && ok "waiter ran (rc 0)" || bad "waiter ran: rc $rc"
grep -q 'waiting up to 30s (one heavy job per host): who=holder-one' "$T/err4" && ok "waiter says who it waits on" || bad "waiter message: $(cat "$T/err4")"

# 5. a wait that runs out: 75, CMD never runs, the message names the holder
bash "$S" --wait 20 --who long-one -- sleep 6 & BG=$!
waitfor "[ -s '$H' ]"
t0=$SECONDS
bash "$S" --wait 2 -- touch "$T/ran5" 2> "$T/err5"; rc=$?
el=$((SECONDS - t0))
[ $rc -eq 75 ] && ok "timeout: 75" || bad "timeout: rc $rc"
[ ! -e "$T/ran5" ] && ok "timeout: CMD never ran" || bad "timeout: CMD ran"
[ $el -ge 1 ] && [ $el -le 4 ] && ok "timeout bounded (${el}s)" || bad "timeout took ${el}s"
grep -q 'not acquired in 2s; held by: who=long-one' "$T/err5" && ok "timeout names the holder" || bad "timeout message: $(cat "$T/err5")"
kill $BG 2>/dev/null; wait $BG 2>/dev/null; BG=""

# 6. three concurrent runs never overlap
: > "$T/log6"
job='echo "start $$" >> "$0"; sleep 0.4; echo "end $$" >> "$0"'
pids=""
for i in 1 2 3; do bash "$S" --wait 30 -- bash -c "$job" "$T/log6" 2>/dev/null & pids="$pids $!"; done
wait $pids
seq6=$(awk '{print $1}' "$T/log6" | tr '\n' ' ')
[ "$seq6" = "start end start end start end " ] && ok "three runs, never overlapping" || bad "overlap: $seq6"
paired=$(awk '$1=="start"{s=$2} $1=="end"{if ($2!=s) print "x"}' "$T/log6")
[ -z "$paired" ] && ok "each end follows its own start" || bad "interleaved pids"

# 7. a process the job leaves behind never holds the lock (serialhub 2026-12-15: a suite's stray sleep held it 45+ min)
bash "$S" --wait 20 --who leaky -- bash -c "sleep 30 & echo \$! > '$T/leak7'"; rc=$?
[ $rc -eq 0 ] && ok "leaky job: rc 0" || bad "leaky job: rc $rc"
bash "$S" --wait 0 -- true 2> "$T/err7"; rc=$?
[ $rc -eq 0 ] && ok "a leaked child does not hold the lock" || bad "leaked child holds the lock: rc $rc $(cat "$T/err7")"
LP=$(cat "$T/leak7" 2>/dev/null); [ -n "$LP" ] && kill "$LP" 2>/dev/null
bash "$S" --wait 20 -- bash -c 'ls -l /proc/$$/fd' > "$T/fds7" 2>&1
grep -qF "$L" "$T/fds7" && bad "CMD sees the lock fd" || ok "CMD runs without the lock fd"
# a lock held by something with no holder file, or a stale holder file with a dead pid: said, never guessed
flock "$L" sleep 3 & BG=$!
waitfor "! flock -n '$L' true"
rm -f "$H"
bash "$S" --wait 0 -- true 2> "$T/err7b"
grep -q 'holder unknown (no .*lock.holder: an older heavy-run, or a raw flock on the lock)' "$T/err7b" && ok "no holder file: said" || bad "no holder: $(cat "$T/err7b")"
echo "who=ghost host=x pid=999999 start=2020 cwd=/ cmd=old" > "$H"
bash "$S" --wait 0 -- true 2> "$T/err7c"
grep -q 'pid 999999 gone: a stale holder file; the lock is held by something else' "$T/err7c" && ok "stale holder while held: said" || bad "stale: $(cat "$T/err7c")"
wait $BG; BG=""; rm -f "$H"
# the trade-off, pinned: a SIGKILLed wrapper frees the lock (its job may run on)
bash "$S" --wait 20 --who killed-wrapper -- sleep 4 & W=$!
waitfor "[ -s '$H' ]"
kill -9 $W; wait $W 2>/dev/null
bash "$S" --wait 3 -- true 2>/dev/null; [ $? -eq 0 ] && ok "a SIGKILLed wrapper frees the lock" || bad "lock kept after wrapper died"

# 8. a stale holder file with a free lock does not block
echo "who=ghost host=x pid=999999 start=2020 cwd=/ cmd=old" > "$H"
bash "$S" --wait 0 -- true; [ $? -eq 0 ] && ok "stale holder file, free lock: runs" || bad "stale holder blocked"

# 9. control characters never reach the holder line raw
bash "$S" --wait 20 --who "$(printf 'evil\033[31m\nwho=fake')" -- bash -c "cat '$H' > '$T/seen9'" "$(printf 'x\ry')"
lines=$(wc -l < "$T/seen9")
if [ "$lines" -eq 1 ] && ! LC_ALL=C grep -q $'[\x01-\x08\x0b-\x1f\x7f]' "$T/seen9"; then ok "holder line: one line, no control byte"
else bad "holder line not clean: $(od -c "$T/seen9" | head -3)"; fi
grep -q '^who=evil?\[31m?who=fake host=' "$T/seen9" && ok "who cleaned in place" || bad "who: $(cat "$T/seen9")"

# 10. default path ~/.cache/heavy-job.lock (HOME in the temp dir)
mkdir -p "$T/home"
HOME="$T/home" HEAVY_RUN_LOCK= bash -c 'unset HEAVY_RUN_LOCK; bash "$0" -- true' "$S"
[ -f "$T/home/.cache/heavy-job.lock" ] && ok "default lock path" || bad "default lock path missing"

# 11. a symlinked or non-regular lock path is refused, its target untouched
echo keep > "$T/target"; ln -s "$T/target" "$T/link"
HEAVY_RUN_LOCK="$T/link" bash "$S" --wait 20 -- touch "$T/ran11" 2>/dev/null; rc=$?
[ $rc -eq 22 ] && [ ! -e "$T/ran11" ] && [ "$(cat "$T/target")" = keep ] && ok "symlinked lock refused (22)" || bad "symlink: rc $rc"
mkdir "$T/dirlock"
HEAVY_RUN_LOCK="$T/dirlock" bash "$S" --wait 20 -- touch "$T/ran11b" 2>/dev/null; rc=$?
[ $rc -eq 22 ] && [ ! -e "$T/ran11b" ] && ok "directory as lock refused (22)" || bad "dir lock: rc $rc"

# 12. usage
for args in "" "--" "true" "--wait -- true" "--wait x -- true" "--wait -1 -- true" "--wait 1234567 -- true" "--bogus -- true"; do
  # shellcheck disable=SC2086
  bash "$S" $args >/dev/null 2>&1; rc=$?
  [ $rc -eq 22 ] && ok "usage '$args': 22" || bad "usage '$args': rc $rc"
done
# --wait 009 is nine seconds, counted in base 10 (as octal it is an arithmetic error, and the wait would break)
: > "$T/log12"
bash "$S" --wait 20 --who octal-holder -- bash -c 'sleep 2; echo holder-end >> "$0"' "$T/log12" & BG=$!
waitfor "[ -s '$H' ]"
bash "$S" --wait 009 -- bash -c 'echo waiter-ran >> "$0"' "$T/log12" 2>/dev/null; rc=$?
wait $BG; BG=""
[ $rc -eq 0 ] && [ "$(tr '\n' ' ' < "$T/log12")" = "holder-end waiter-ran " ] && ok "--wait 009 waits (base 10), runs after the holder" \
  || bad "--wait 009: rc $rc, order: $(tr '\n' ' ' < "$T/log12")"

# 13. first come, first served (realmwatch-dt, serialhub 2026-12-15: queued 04:42, three later arrivals took the lock
# ahead of it, exit 75 after 2700 s). Tickets live in LOCK.queue/, named <20-digit ns>.<pid>.<pid start time>.
Q="$L.queue"
pst() { local s f; s=$(cat "/proc/$1/stat") || return 1; s=${s##*) }; read -r -a f <<<"$s"; printf '%s' "${f[19]}"; }
qcount() { local f c=0; for f in "$Q"/*; do [ -e "$f" ] && c=$((c + 1)); done; echo $c; }
rm -f "$H"
# a live run queued ahead (its pid running, its start time matching) keeps a newcomer off a FREE lock
sleep 3 & SP=$!; BG=$SP
waitfor "[ -r /proc/$SP/stat ]"
tk="$Q/00000000000000000001.$SP.$(pst $SP)"; mkdir -p "$Q"; : > "$tk"
bash "$S" --wait 0 -- touch "$T/ran13" 2> "$T/err13"; rc=$?
[ $rc -eq 75 ] && [ ! -e "$T/ran13" ] && ok "free lock, live run queued ahead, --wait 0: 75, CMD not run" || bad "jumped the queue: rc $rc"
grep -q 'busy: no holder; 1 queued ahead; not waiting' "$T/err13" && ok "says the queue ahead" || bad "queue message: $(cat "$T/err13")"
# ... and with a wait, the newcomer runs only once that run is gone
bash "$S" --wait 15 -- bash -c "date +%s.%N > '$T/t13'" 2>/dev/null; rc=$?
wait $SP 2>/dev/null; BG=""
[ $rc -eq 0 ] && [ -s "$T/t13" ] && ok "runs after the run ahead leaves" || bad "never ran after the queue cleared: rc $rc"
[ ! -e "$tk" ] && ok "the dead ticket was removed" || bad "dead ticket left in the queue"
# a dead pid, and a reused pid (live, but a different start time), are stale: never waited on, removed
: > "$Q/00000000000000000001.999999.12345"
bash "$S" --wait 0 -- true 2>/dev/null; rc=$?
[ $rc -eq 0 ] && [ ! -e "$Q/00000000000000000001.999999.12345" ] && ok "dead-pid ticket: not waited on, removed" || bad "dead-pid ticket blocked: rc $rc"
sleep 3 & SP=$!; BG=$SP
waitfor "[ -r /proc/$SP/stat ]"
: > "$Q/00000000000000000001.$SP.$(( $(pst $SP) + 1 ))"
bash "$S" --wait 0 -- true 2>/dev/null; rc=$?
[ $rc -eq 0 ] && [ "$(qcount)" -eq 0 ] && ok "reused pid (start time differs): stale, removed" || bad "reused-pid ticket blocked: rc $rc, $(qcount) left"
kill $SP 2>/dev/null; wait $SP 2>/dev/null; BG=""
# a waiter's own ticket names its pid and that pid's start time, and is gone once it holds
bash "$S" --wait 20 --who holder13 -- sleep 2 & BG=$!
waitfor "[ -s '$H' ]"
bash "$S" --wait 30 -- true 2>/dev/null & WP=$!
waitfor "[ \"\$(qcount)\" -ge 1 ]"
tn=$(cd "$Q" && echo *)
[ "$tn" = "$(printf '%s' "$tn" | grep -E '^[0-9]{20}\.'"$WP"'\.'"$(pst $WP)"'$')" ] && ok "ticket = ns.pid.start time of the waiter" || bad "ticket name: $tn (pid $WP)"
wait $WP; rc=$?; wait $BG; BG=""
[ $rc -eq 0 ] && [ "$(qcount)" -eq 0 ] && ok "queue empty after the waiter ran" || bad "after run: rc $rc, $(qcount) tickets"
# while a run holds, its own ticket is already gone (else the next in line would wait on a run that is not waiting)
bash "$S" --wait 20 -- bash -c "ls -A '$Q' > '$T/q13own'"
[ -e "$T/q13own" ] && [ ! -s "$T/q13own" ] && ok "a holding run has left the queue" || bad "holder still queued: $(cat "$T/q13own")"
# Sen 2026-12-15: a waiter SIGKILLed in line must never block the one behind it
bash "$S" --wait 20 --who holder13b -- sleep 2 & BG=$!
waitfor "[ -s '$H' ]"
bash "$S" --wait 30 -- touch "$T/ranA" 2>/dev/null & A=$!
waitfor "[ \"\$(qcount)\" -ge 1 ]"
bash "$S" --wait 30 -- bash -c "date +%s > '$T/ranB'" 2>/dev/null & B=$!
waitfor "[ \"\$(qcount)\" -ge 2 ]"
kill -9 $A; wait $A 2>/dev/null
t0=$SECONDS; wait $B; rc=$?; el=$((SECONDS - t0)); wait $BG; BG=""
[ ! -e "$T/ranA" ] && ok "the killed waiter never ran" || bad "killed waiter ran"
[ $rc -eq 0 ] && [ -s "$T/ranB" ] && [ $el -le 8 ] && ok "the next waiter proceeds past a SIGKILLed one (${el}s)" || bad "blocked behind a killed waiter: rc $rc after ${el}s"
[ "$(qcount)" -eq 0 ] && ok "no ticket left behind" || bad "$(qcount) tickets left"
# arrival order is run order: four waiters, staggered, behind one holder
: > "$T/log13"
bash "$S" --wait 20 --who holder13c -- sleep 2 & BG=$!
waitfor "[ -s '$H' ]"
pids=""
for i in 1 2 3 4; do
  bash "$S" --wait 60 -- bash -c 'echo "$1" >> "$0"; sleep 0.3' "$T/log13" "$i" 2>/dev/null & pids="$pids $!"
  waitfor "[ \"\$(qcount)\" -ge $i ]"
done
wait $pids; wait $BG; BG=""
[ "$(tr '\n' ' ' < "$T/log13")" = "1 2 3 4 " ] && ok "four waiters run in arrival order" || bad "order: $(tr '\n' ' ' < "$T/log13")"
# a wait that runs out leaves no ticket; a symlinked or non-directory queue path is refused (22)
bash "$S" --wait 20 --who holder13d -- sleep 4 & BG=$!
waitfor "[ -s '$H' ]"
bash "$S" --wait 1 -- true 2>/dev/null; rc=$?
[ $rc -eq 75 ] && [ "$(qcount)" -eq 0 ] && ok "timeout: 75 and its ticket removed" || bad "timeout: rc $rc, $(qcount) tickets"
kill $BG 2>/dev/null; wait $BG 2>/dev/null; BG=""
mkdir "$T/qtarget"; touch "$T/q2lock"; ln -s "$T/qtarget" "$T/q2lock.queue"
HEAVY_RUN_LOCK="$T/q2lock" bash "$S" --wait 20 -- touch "$T/ran13q" 2>/dev/null; rc=$?
[ $rc -eq 22 ] && [ ! -e "$T/ran13q" ] && [ -z "$(ls -A "$T/qtarget")" ] && ok "symlinked queue refused (22)" || bad "symlinked queue: rc $rc"
touch "$T/q3lock" "$T/q3lock.queue"
HEAVY_RUN_LOCK="$T/q3lock" bash "$S" --wait 20 -- touch "$T/ran13r" 2>/dev/null; rc=$?
[ $rc -eq 22 ] && [ ! -e "$T/ran13r" ] && ok "file as queue refused (22)" || bad "file queue: rc $rc"

# 14. --probe (ubox0's --host auto, Flow 2c575e47): 0 only when no live run is queued AND the lock is free; takes no
# ticket and runs nothing; PROBE in the environment never turns a run into a probe
rm -f "$H"; rm -f "$Q"/* 2>/dev/null
out=$(bash "$S" --probe 2>&1); rc=$?
[ $rc -eq 0 ] && [ "$out" = "heavy-run: free" ] && ok "probe: free host, 0" || bad "probe free: rc $rc $out"
bash "$S" --wait 20 --who probe-holder -- sleep 2 & BG=$!
waitfor "[ -s '$H' ]"
out=$(bash "$S" --probe 2>&1); rc=$?
[ $rc -eq 75 ] && [[ "$out" == "heavy-run: busy: who=probe-holder "* ]] && ok "probe: held lock, 75 and who" || bad "probe held: rc $rc $out"
wait $BG; BG=""
sleep 3 & SP=$!; BG=$SP
waitfor "[ -r /proc/$SP/stat ]"
: > "$Q/00000000000000000001.$SP.$(pst $SP)"
out=$(bash "$S" --probe 2>&1); rc=$?
[ $rc -eq 75 ] && [ "$out" = "heavy-run: busy: no holder; 1 queued ahead" ] && ok "probe: free lock but a live run queued, 75" || bad "probe queued: rc $rc $out"
[ "$(qcount)" -eq 1 ] && ok "probe takes no ticket" || bad "probe left $(qcount) tickets"
kill $SP 2>/dev/null; wait $SP 2>/dev/null; BG=""
out=$(bash "$S" --probe 2>&1); rc=$?
[ $rc -eq 0 ] && [ "$(qcount)" -eq 0 ] && ok "probe: a dead queued run does not count, and is removed" || bad "probe dead: rc $rc $out, $(qcount) left"
out=$(bash "$S" --probe 2>&1); rc=$?
bash "$S" --wait 0 -- true 2>/dev/null; rc2=$?
[ $rc -eq 0 ] && [ $rc2 -eq 0 ] && ok "a probe leaves the lock free" || bad "after probe: probe $rc, run $rc2"
bash "$S" --probe -- touch "$T/ran14" 2>/dev/null; rc=$?
[ $rc -eq 22 ] && [ ! -e "$T/ran14" ] && ok "probe with a command: 22, nothing run" || bad "probe + cmd: rc $rc"
PROBE=1 bash "$S" --wait 20 -- touch "$T/ran14b" 2>/dev/null; rc=$?
[ $rc -eq 0 ] && [ -e "$T/ran14b" ] && ok "PROBE in the environment is ignored" || bad "env PROBE: rc $rc"
# 15. --host: the job runs on a lane host. A stub ssh plays the hosts: each host is a HOME under $T/hosts (so each has
# its own default lock), a host named in STUB_DOWN answers 255, and every call is logged by host.
SB="$T/stub"; mkdir -p "$SB" "$T/hosts" "$T/d15"
cat > "$SB/ssh" <<'EOF'
#!/usr/bin/env bash
while [ "${1:-}" = -o ]; do shift 2; done
h=$1; shift
echo "$h" >> "$STUB_LOG"
case " ${STUB_DOWN:-} " in *" $h "*) exit 255 ;; esac
mkdir -p "$STUB_HOSTS/$h"
exec env -u HEAVY_RUN_LOCK -u CLAUDECODE HOME="$STUB_HOSTS/$h" bash -c "$*"   # ssh carries no CLAUDECODE
EOF
chmod +x "$SB/ssh"
export HEAVY_RUN_SSH="$SB/ssh" STUB_HOSTS="$T/hosts" STUB_LOG="$T/sshlog" HEAVY_RUN_HOSTS="ha hb hc"
hl() { mkdir -p "$T/hosts/$1/.cache"; echo "$T/hosts/$1/.cache/heavy-job.lock"; }
where='echo "$HOME" > "$0"'

# 15a. all free: the first host, CMD's own status, the choice said
bash "$S" --host auto -- bash -c "$where; exit 7" "$T/w15a" 2> "$T/e15a"; rc=$?
[ $rc -eq 7 ] && [ "$(cat "$T/w15a")" = "$T/hosts/ha" ] && ok "--host auto: first free host, CMD's status" || bad "15a: rc $rc on $(cat "$T/w15a" 2>/dev/null)"
grep -q '^heavy-run: on ha (ha free)$' "$T/e15a" && ok "--host auto says its choice" || bad "15a said: $(cat "$T/e15a")"
# 15b. the first host busy: the next free one, never the busy one
flock "$(hl ha)" sleep 5 & BG=$!; waitfor "! flock -n '$(hl ha)' true"
bash "$S" --host auto -- bash -c "$where" "$T/w15b" 2> "$T/e15b"
[ "$(cat "$T/w15b")" = "$T/hosts/hb" ] && ok "--host auto skips a busy host" || bad "15b ran on $(cat "$T/w15b" 2>/dev/null)"
grep -q 'on hb (ha busy; hb free)' "$T/e15b" && ok "busy host said" || bad "15b said: $(cat "$T/e15b")"
kill $BG 2>/dev/null; wait $BG 2>/dev/null; BG=""
# 15c. a host that does not answer is skipped and said
STUB_DOWN=ha bash "$S" --host auto -- bash -c "$where" "$T/w15c" 2> "$T/e15c"
[ "$(cat "$T/w15c")" = "$T/hosts/hb" ] && grep -q 'ha unreachable (rc 255); hb free' "$T/e15c" && ok "unreachable host skipped and said" || bad "15c: $(cat "$T/e15c")"
# 15d. all busy: waits on the first busy host; --wait 0 there is 75 and CMD never runs
flock "$(hl ha)" sleep 3 & B1=$!; flock "$(hl hb)" sleep 8 & B2=$!; flock "$(hl hc)" sleep 8 & B3=$!
waitfor "! flock -n '$(hl ha)' true && ! flock -n '$(hl hb)' true && ! flock -n '$(hl hc)' true"
bash "$S" --host auto --wait 0 -- touch "$T/ran15d" 2> "$T/e15d"; rc=$?
[ $rc -eq 75 ] && [ ! -e "$T/ran15d" ] && ok "all busy, --wait 0: 75, CMD not run" || bad "15d: rc $rc"
grep -q 'on ha (ha busy; hb busy; hc busy)' "$T/e15d" && ok "all busy: waits on the first" || bad "15d said: $(cat "$T/e15d")"
bash "$S" --host auto --wait 30 -- bash -c "$where" "$T/w15d" 2>/dev/null; rc=$?
[ $rc -eq 0 ] && [ "$(cat "$T/w15d")" = "$T/hosts/ha" ] && ok "all busy: runs on the first once it frees" || bad "15d wait: rc $rc on $(cat "$T/w15d" 2>/dev/null)"
kill $B1 $B2 $B3 2>/dev/null; wait $B1 $B2 $B3 2>/dev/null
# 15e. no host answers: 75, CMD never runs, each host said
STUB_DOWN="ha hb hc" bash "$S" --host auto -- touch "$T/ran15e" 2> "$T/e15e"; rc=$?
[ $rc -eq 75 ] && [ ! -e "$T/ran15e" ] && ok "no host: 75, CMD not run" || bad "15e: rc $rc"
grep -q 'no host can run it (ha unreachable (rc 255); hb unreachable (rc 255); hc unreachable (rc 255)); CMD not run' "$T/e15e" && ok "no host: each said" || bad "15e said: $(cat "$T/e15e")"
# 15f. --dir: the job runs there; a DIR no host has is skipped everywhere (75)
bash "$S" --host auto --dir "$T/d15" -- bash -c 'pwd > "$0"' "$T/w15f" 2>/dev/null
[ "$(cat "$T/w15f")" = "$T/d15" ] && ok "--dir: the job runs there" || bad "15f pwd: $(cat "$T/w15f" 2>/dev/null)"
bash "$S" --host auto --dir "$T/nope" -- touch "$T/ran15f" 2> "$T/e15f"; rc=$?
[ $rc -eq 75 ] && [ ! -e "$T/ran15f" ] && grep -q "ha has no $T/nope" "$T/e15f" && ok "missing DIR: skipped, 75" || bad "15f: rc $rc $(cat "$T/e15f")"
# 15g. no copy of the script on the host: skipped
HEAVY_RUN_REMOTE_SCRIPT="$T/none.sh" bash "$S" --host auto -- touch "$T/ran15g" 2> "$T/e15g"; rc=$?
[ $rc -eq 75 ] && [ ! -e "$T/ran15g" ] && grep -q "hb has no $T/none.sh" "$T/e15g" && ok "missing script: skipped, 75" || bad "15g: rc $rc $(cat "$T/e15g")"
# 15h. an explicit host
bash "$S" --host hc -- bash -c "$where" "$T/w15h" 2>/dev/null
[ "$(cat "$T/w15h")" = "$T/hosts/hc" ] && ok "--host NAME runs there" || bad "15h on $(cat "$T/w15h" 2>/dev/null)"
# 15i. arguments reach the host exactly (spaces, quotes, $, globs)
bash "$S" --host hb -- bash -c 'printf "%s|" "$@" > "$0"' "$T/w15i" "a b" "c'd" '$HOME' '*' 2>/dev/null
[ "$(cat "$T/w15i")" = "a b|c'd|\$HOME|*|" ] && ok "arguments arrive exactly" || bad "15i: $(cat "$T/w15i" 2>/dev/null)"
# 15j. on the host the job takes THAT host's lock, and finds ~/.local/bin and the mise shims first on PATH
bash "$S" --host hb --who lane-remote -- bash -c 'cat "$HOME/.cache/heavy-job.lock.holder" > "$0"; echo "$PATH" >> "$0"' "$T/w15j" 2>/dev/null
grep -q '^who=lane-remote ' "$T/w15j" && ok "the remote job holds the remote lock" || bad "15j holder: $(cat "$T/w15j")"
grep -q "^$T/hosts/hb/.local/bin:$T/hosts/hb/.local/share/mise/shims:" "$T/w15j" && ok "remote PATH: ~/.local/bin and mise shims first" || bad "15j PATH: $(tail -n 1 "$T/w15j")"
# 15k. this host in the list runs here, without ssh, under this host's lock
: > "$STUB_LOG"
HEAVY_RUN_HOSTS="$(hostname -s 2>/dev/null || hostname) ha" bash "$S" --host auto -- bash -c "cat '$H' > \"\$0\"" "$T/w15k" 2>/dev/null
[ ! -s "$STUB_LOG" ] && grep -q '^who=' "$T/w15k" && ok "this host: run here, no ssh, local lock" || bad "15k: ssh log [$(cat "$STUB_LOG")] holder [$(cat "$T/w15k" 2>/dev/null)]"
# 15l. usage: a bad host name, an empty list, --dir without --host
for args in "--host a;b -- true" "--host -x -- true" "--dir /tmp -- true" "--host"; do
  # shellcheck disable=SC2086
  bash "$S" $args >/dev/null 2>&1; rc=$?
  [ $rc -eq 22 ] && ok "usage '$args': 22" || bad "usage '$args': rc $rc"
done
HEAVY_RUN_HOSTS="ok -bad" bash "$S" --host auto -- touch "$T/ran15l" 2>/dev/null; rc=$?
[ $rc -eq 22 ] && [ ! -e "$T/ran15l" ] && ok "a bad name in HEAVY_RUN_HOSTS: 22" || bad "bad list: rc $rc"
HEAVY_RUN_HOSTS="" bash "$S" --host auto -- touch "$T/ran15l" 2>/dev/null; rc=$?
[ $rc -eq 22 ] && [ ! -e "$T/ran15l" ] && ok "an empty HEAVY_RUN_HOSTS: 22" || bad "empty list: rc $rc"
# 15m. the look is the host's own --probe, so a live run QUEUED there (lock free) makes it busy, never a free pick
sleep 4 & SP=$!; BG=$SP
waitfor "[ -r /proc/$SP/stat ]"
mkdir -p "$T/hosts/ha/.cache/heavy-job.lock.queue"; : > "$T/hosts/ha/.cache/heavy-job.lock"
: > "$T/hosts/ha/.cache/heavy-job.lock.queue/00000000000000000001.$SP.$(pst $SP)"
bash "$S" --host auto -- bash -c "$where" "$T/w15m" 2> "$T/e15m"
[ "$(cat "$T/w15m")" = "$T/hosts/hb" ] && grep -q 'on hb (ha busy; hb free)' "$T/e15m" && ok "--host auto: a live run queued on a host (lock free) is busy" \
  || bad "15m ran on $(cat "$T/w15m" 2>/dev/null): $(cat "$T/e15m")"
kill $SP 2>/dev/null; wait $SP 2>/dev/null; BG=""
# 15n. a copy older than the queue (no --probe: usage, 22) is skipped and said, never taken as free
printf '#!/usr/bin/env bash\nexit 22\n' > "$T/old-heavy-run.sh"
HEAVY_RUN_REMOTE_SCRIPT="$T/old-heavy-run.sh" bash "$S" --host auto -- touch "$T/ran15n" 2> "$T/e15n"; rc=$?
[ $rc -eq 75 ] && [ ! -e "$T/ran15n" ] && grep -q 'ha refuses --probe (an older heavy-run, or a bad lock path)' "$T/e15n" \
  && ok "an older copy (no --probe): skipped and said, 75" || bad "15n: rc $rc $(cat "$T/e15n")"
# 15o. --probe asks this host; with --host it is a usage error
: > "$STUB_LOG"
bash "$S" --probe --host auto >/dev/null 2> "$T/e15o"; rc=$?
[ $rc -eq 22 ] && [ ! -s "$STUB_LOG" ] && grep -q 'does not go with --host' "$T/e15o" \
  && ok "--probe with --host: 22, said, no host asked" || bad "15o: rc $rc ssh log [$(cat "$STUB_LOG")] $(cat "$T/e15o")"
unset HEAVY_RUN_SSH STUB_HOSTS STUB_LOG HEAVY_RUN_HOSTS

# 16. --side: load or side processes beside the job (TOOLING-FRICTION 2026-12-16 08:28: a load test's 8 CPU hogs,
# started as `timeout 900 sh -c loop` and stopped by SIGKILL to the timeout pids, ran orphaned on serialhub
# 06:44-08:24 and skewed every timed job there). Each side runs in one process group of its own, started only once the
# lock is held, without the lock fd; the group is stopped (TERM, then KILL) when CMD ends, whatever its status; a
# watchdog inside the group ends it when the wrapper dies or --side-max runs out; no group process outlives the run.
SP="$T/sidepids"
side="echo \$\$ >> '$T/allsides'; echo \"\$\$ \$(cut -d' ' -f5 /proc/\$\$/stat)\" >> '$SP'; while :; do sleep 0.2; done"   # pid, pgid; allsides is never truncated, for cleanup
live() {   # how many recorded side pids still run (a zombie does not)
  local p s c=0
  [ -s "$1" ] || { echo 0; return; }
  while read -r p _; do s=$(cat "/proc/$p/stat" 2>/dev/null) || continue; s=${s##*) }; [ "${s%% *}" = Z ] || c=$((c + 1)); done < "$1"
  echo "$c"
}
upto() {   # CMD text: wait for N sides, then exit R (R "-": go on); none in 10 s exits 9
  local then="exit $2"; [ "$2" = - ] && then=break
  echo "for i in \$(seq 200); do [ \$(wc -l < '$SP') -ge $1 ] && $then; sleep 0.05; [ \$i = 200 ] && exit 9; done"; }
# control: SIGKILL to a loop's parent leaves the loop running, and live() sees it (a positive control for the
# instrument). The parent is a plain bash, not timeout: GNU coreutils 9.4's timeout (serialhub, the 08:28 incident)
# leaves its child running when SIGKILLed, but uutils coreutils 0.10.0's (gpu0, 2026-12-16) takes its child down
# with it, so a timeout parent made this control host-dependent.
: > "$SP"
bash -c "bash -c \"\$0\" & wait" "$side" & TP=$!
waitfor "[ -s '$SP' ]"
kill -KILL $TP; wait $TP 2>/dev/null; sleep 0.3
[ "$(live "$SP")" -ge 1 ] && ok "control: SIGKILL to its parent leaves the loop running" || bad "control: live() saw no orphan"
while read -r p _; do kill -KILL "$p" 2>/dev/null; done < "$SP"
waitfor "[ \$(live '$SP') -eq 0 ]" || bad "control: orphan not cleaned"
# three sides, CMD ends: rc 0, none survives, all in one group that is not the caller's
: > "$SP"
bash "$S" --wait 20 --side "$side" --side "$side" --side "$side" -- bash -c "$(upto 3 0)"; rc=$?
[ $rc -eq 0 ] && ok "side: 3 sides ran beside CMD (rc 0)" || bad "side: rc $rc"
[ "$(live "$SP")" -eq 0 ] && ok "side: no side outlives the run" || bad "side: $(live "$SP") sides survive"
g=$(awk '{print $2}' "$SP" | sort -u)
[ "$(wc -l <<<"$g")" -eq 1 ] && [ -n "$g" ] && [ "$g" != "$(cut -d' ' -f5 /proc/$$/stat)" ] \
  && ok "side: one group of their own" || bad "side: groups '$g' (caller $(cut -d' ' -f5 /proc/$$/stat))"
# CMD's own status comes back, and the sides still stop
: > "$SP"
bash "$S" --wait 20 --side "$side" -- bash -c "$(upto 1 7)"; rc=$?
[ $rc -eq 7 ] && [ "$(live "$SP")" -eq 0 ] && ok "side: CMD's status (7), sides stopped" || bad "side rc 7: rc $rc, $(live "$SP") live"
# a side that ignores TERM is KILLed
: > "$SP"
bash "$S" --wait 20 --side "trap '' TERM; $side" -- bash -c "$(upto 1 0)"; rc=$?
[ $rc -eq 0 ] && [ "$(live "$SP")" -eq 0 ] && ok "side: a TERM-proof side is killed" || bad "TERM-proof: rc $rc, $(live "$SP") live"
# the wrapper SIGKILLed mid-job: the watchdog inside the group ends the sides
: > "$SP"
bash "$S" --wait 20 --side "$side" -- sleep 8 & W=$!
waitfor "[ -s '$SP' ]"
kill -KILL $W; wait $W 2>/dev/null
waitfor "[ \$(live '$SP') -eq 0 ]" && ok "side: wrapper SIGKILLed, the watchdog ends the sides" || bad "wrapper killed: $(live "$SP") sides survive"
# --side-max bounds the sides even while CMD runs on
: > "$SP"
bash "$S" --wait 20 --side-max 1 --side "$side" -- bash -c "$(upto 1 -); sleep 3.5; read -r p _ < '$SP'; s=\$(cat /proc/\$p/stat 2>/dev/null); s=\${s##*) }; [ -n \"\$s\" ] && [ \"\${s%% *}\" != Z ] && echo alive > '$T/mid' || echo gone > '$T/mid'"
[ "$(cat "$T/mid" 2>/dev/null)" = gone ] && ok "side: --side-max 1 ends the sides while CMD runs" || bad "side-max: $(cat "$T/mid" 2>/dev/null)"
# a side never holds the lock fd
bash "$S" --wait 20 --side "ls -l /proc/\$\$/fd > '$T/sfd'; sleep 30" -- bash -c "for i in \$(seq 100); do [ -s '$T/sfd' ] && exit 0; sleep 0.05; done; exit 9"; rc=$?
[ $rc -eq 0 ] && ! grep -qF "$L" "$T/sfd" && ok "side: runs without the lock fd" || bad "side fd: rc $rc $(grep -F "$L" "$T/sfd")"
# a side starts only once the lock is held: busy + --wait 0 runs neither CMD nor side
bash "$S" --wait 20 --who side-holder -- sleep 2 & BG=$!
waitfor "[ -s '$H' ]"
: > "$SP"
bash "$S" --wait 0 --side "$side" -- touch "$T/ran15" 2>/dev/null; rc=$?
sleep 0.3
[ $rc -eq 75 ] && [ ! -s "$SP" ] && [ ! -e "$T/ran15" ] && ok "side: busy lock, no side started" || bad "busy side: rc $rc, $(wc -l < "$SP") sides"
wait $BG; BG=""
# usage
bash "$S" --wait 20 --side 2>/dev/null; rc=$?; [ $rc -eq 22 ] && ok "side: --side without a command is 22" || bad "--side bare: rc $rc"
for m in 0 x 1234567; do
  bash "$S" --wait 20 --side-max "$m" --side true -- touch "$T/ran15m" 2>/dev/null; rc=$?
  [ $rc -eq 22 ] && [ ! -e "$T/ran15m" ] && ok "side: --side-max $m is 22" || bad "--side-max $m: rc $rc"
done
bash "$S" --probe --side true 2>/dev/null; rc=$?; [ $rc -eq 22 ] && ok "side: --probe with --side is 22" || bad "probe + side: rc $rc"
# the group gets TERM first (a side that cleans up on TERM is let to), not only KILL (xreview 476 r1 6)
: > "$SP"; rm -f "$T/term16"
bash "$S" --wait 20 --side "trap 'echo term >> \"$T/term16\"; exit 0' TERM; $side" -- bash -c "$(upto 1 0)"; rc=$?
[ $rc -eq 0 ] && [ "$(cat "$T/term16" 2>/dev/null)" = term ] && ok "side: TERM reaches the group before KILL" || bad "side TERM: rc $rc, [$(cat "$T/term16" 2>/dev/null)]"
# setsid that forks (it does when its caller leads a group): the sides' real group is still found, run and stopped
# (xreview 476 r1 4); a stand-in setsid on PATH that always forks
mkdir -p "$T/fork16" "$T/nogrp16"
RS=$(command -v setsid)   # each case runs in a session of its own: a red one (a watchdog's `kill -KILL 0` in the
# caller's group) once SIGKILLed this whole test
printf '#!/usr/bin/env bash\nexec %q -f "$@"\n' "$RS" > "$T/fork16/setsid"
printf '#!/usr/bin/env bash\nexec "$@"\n' > "$T/nogrp16/setsid"   # never a group of its own
chmod +x "$T/fork16/setsid" "$T/nogrp16/setsid"
: > "$SP"
"$RS" -w env PATH="$T/fork16:$PATH" bash "$S" --wait 20 --side "$side" -- bash -c "$(upto 1 0)" 2> "$T/e16f"; rc=$?
[ $rc -eq 0 ] && [ "$(wc -l < "$SP")" -ge 1 ] && [ "$(live "$SP")" -eq 0 ] && ok "side: a forking setsid still gives one stopped group" \
  || bad "forking setsid: rc $rc, $(wc -l < "$SP") started, $(live "$SP") live: $(cat "$T/e16f")"
# no group of its own: 70, CMD not run, and no side ever started
: > "$SP"; rm -f "$T/ran16n"
"$RS" -w env PATH="$T/nogrp16:$PATH" bash "$S" --wait 20 --side "$side" -- touch "$T/ran16n" 2> "$T/e16n"; rc=$?
sleep 0.5
[ $rc -eq 70 ] && [ ! -e "$T/ran16n" ] && [ ! -s "$SP" ] && ok "side: no group of their own: 70, neither CMD nor a side ran" \
  || bad "no group: rc $rc, CMD $([ -e "$T/ran16n" ] && echo ran || echo not run), $(wc -l < "$SP") sides: $(cat "$T/e16n")"
# the leader's pid is no file another process can write: a racer that keeps writing a canary group's pid at the old
# predictable path ($LOCK.sides.<wrapper pid>) while the real leader is slow to start never makes the run take the
# canary's group for its sides (xreview 476 r2 1). The canary leads a group of its own, so a pgrp check alone passes it.
mkdir -p "$T/slow16"
printf '#!/usr/bin/env bash\nsleep 1\nexec %q "$@"\n' "$RS" > "$T/slow16/setsid"; chmod +x "$T/slow16/setsid"
"$RS" -f bash -c 'echo $$ > "$0"; exec sleep 600' "$T/canary16"
waitfor "[ -s '$T/canary16' ]"; C16=$(cat "$T/canary16"); echo "$C16" >> "$T/allsides"
: > "$SP"
env PATH="$T/slow16:$PATH" bash "$S" --wait 20 --side "$side" -- bash -c "$(upto 1 0)" 2> "$T/e16r" & W=$!
( while kill -0 "$W" 2>/dev/null; do echo "$C16" > "$L.sides.$W" 2>/dev/null; sleep 0.02; done ) & RP=$!
wait "$W"; rc=$?; wait "$RP" 2>/dev/null; rm -f "$L.sides.$W" "$L.sides.$W.tmp"
s=$(cat "/proc/$C16/stat" 2>/dev/null); s=${s##*) }
[ $rc -eq 0 ] && [ -n "$s" ] && [ "${s%% *}" != Z ] && waitfor "[ \$(live '$SP') -eq 0 ]" \
  && ok "side: a pid written at the old handshake path is never taken; the canary group lives, the sides stop" \
  || bad "handshake racer: rc $rc, canary $([ -n "$s" ] && echo "state ${s%% *}" || echo gone), $(live "$SP") sides live: $(cat "$T/e16r")"
# a forged report on the pipe itself (a process that reached the write end): the canary leads its own group AND
# session, so only the argv tie to this launch refuses it: 70, CMD not run, the canary lives
mkdir -p "$T/forge16"
printf '#!/usr/bin/env bash\necho "%s %s" >&3\nexec %q "$@"\n' "$C16" "$C16" "$RS" > "$T/forge16/setsid"; chmod +x "$T/forge16/setsid"
: > "$SP"; rm -f "$T/ran16f"
env PATH="$T/forge16:$PATH" bash "$S" --wait 20 --side "$side" -- touch "$T/ran16f" 2> "$T/e16g"; rc=$?
s=$(cat "/proc/$C16/stat" 2>/dev/null); s=${s##*) }
[ $rc -eq 70 ] && [ ! -e "$T/ran16f" ] && [ -n "$s" ] && [ "${s%% *}" != Z ] && waitfor "[ \$(live '$SP') -eq 0 ]" \
  && ok "side: a forged pid on the pipe is refused by the argv tie: 70, CMD not run, the canary lives" \
  || bad "forged pipe report: rc $rc, CMD $([ -e "$T/ran16f" ] && echo ran || echo not run), canary $([ -n "$s" ] && echo "state ${s%% *}" || echo gone), $(live "$SP") sides live: $(cat "$T/e16g")"
kill -KILL "$C16" 2>/dev/null
# the watchdog guards the whole cleanup: the wrapper SIGKILLed during the TERM grace (a TERM-proof side still up) still
# leaves no side behind (xreview 476 r2 2)
: > "$SP"; rm -f "$T/end16"
bash "$S" --wait 20 --side "trap '' TERM; $side" -- bash -c "$(upto 1 -); touch '$T/end16'" 2>/dev/null & W=$!
waitfor "[ -e '$T/end16' ]"; sleep 0.5
kill -KILL "$W"; wait "$W" 2>/dev/null
waitfor "[ \$(live '$SP') -eq 0 ]" && ok "side: wrapper SIGKILLed in the TERM grace, the watchdog still ends a TERM-proof side" \
  || bad "killed in the grace: $(live "$SP") sides survive"
# no side requested: an inherited HF (or any) variable names no file the run removes (xreview 476 r2 3)
echo keep > "$T/hf16"; echo keep > "$T/hf16.tmp"
HF="$T/hf16" bash "$S" --wait 20 -- true; rc=$?
[ $rc -eq 0 ] && [ -e "$T/hf16" ] && [ -e "$T/hf16.tmp" ] && ok "no side: an inherited HF names no file the run deletes" \
  || bad "inherited HF: rc $rc, $(ls "$T"/hf16* 2>/dev/null | wc -l) of 2 files left"
# the group's number is signalled only while a process of this launch still holds it (xreview 476 r3 3): --side-max
# ends the group while CMD runs on, its number is then free for any new group, so the cleanup at CMD's end signals
# nothing, says so, and CMD's own status stands
: > "$SP"
bash "$S" --wait 20 --side-max 1 --side "$side" -- bash -c "$(upto 1 -); sleep 3.5; exit 5" 2> "$T/e16m"; rc=$?
g16=$(sed -n 's/.* in process group \([0-9]*\);.*/\1/p' "$T/e16m")
[ $rc -eq 5 ] && [ -n "$g16" ] && grep -q "side group $g16 already ended.*not signalled" "$T/e16m" && [ "$(live "$SP")" -eq 0 ] \
  && ok "side: a group --side-max already ended is never signalled at CMD's end; CMD's status (5) stands" \
  || bad "ended group: rc $rc, group [$g16]: $(cat "$T/e16m")"
# the watchdog ignores TERM before the run is told the group is ready (xreview 476 r3 2): CMD starts only after that,
# so at CMD's start the watchdog (and any sleep it runs, which inherits the ignore) ignores TERM
cat > "$T/ign16.sh" <<EOF
g=\$(sed -n 's/.* in process group \([0-9]*\);.*/\1/p' '$T/e16w'); c=0
for d in /proc/[0-9]*; do
  s=\$(cat "\$d/stat" 2>/dev/null) || continue; s=\${s##*) }; set -- \$s; [ "\$3" = "\$g" ] || continue
  m=\$(sed -n 's/^SigIgn:[[:space:]]*//p' "\$d/status" 2>/dev/null); [ -n "\$m" ] && [ \$((16#\$m & 16384)) -ne 0 ] && c=\$((c + 1))
done
echo "\$g \$c" > '$T/ign16'
EOF
: > "$SP"; rm -f "$T/ign16"
bash "$S" --wait 20 --side "$side" -- bash "$T/ign16.sh" 2> "$T/e16w"; rc=$?
read -r g16 c16 < "$T/ign16" 2>/dev/null
[ $rc -eq 0 ] && [ -n "$g16" ] && [ "${c16:-0}" -ge 1 ] && ok "side: at CMD's start the watchdog already ignores TERM" \
  || bad "watchdog ready: rc $rc, group [$g16], TERM-ignoring members [$c16]"
# the leader reports only once the watchdog's TERM ignore is in place (read from its SigIgn), never before; and the
# failure path signals no pid it could not tie to this launch (xreview 476 r3 1): no scalar KILL of $LP
ign=$(grep -nF '& 16384)) -ne 0 ]; do' "$S" | head -1 | cut -d: -f1); rep=$(grep -n '>&3 || exit 70' "$S" | head -1 | cut -d: -f1)
[ -n "$ign" ] && [ -n "$rep" ] && [ "$ign" -lt "$rep" ] && ok "side: the leader's report follows the watchdog's SigIgn check" \
  || bad "report order: SigIgn at [$ign], report at [$rep]"
! grep -qE 'kill -KILL "?\$LP' "$S" && ok "side: no KILL of the launch's scalar pid" || bad "a KILL of \$LP remains: $(grep -nE 'kill -KILL "?\$LP' "$S")"

# 17. --host carries --side and --side-max to the host: the run there starts the sides, bounds them and stops them.
# Never silently dropped (16 and 15 met on a rebase, 2026-12-17).
export HEAVY_RUN_SSH="$SB/ssh" STUB_HOSTS="$T/hosts" STUB_LOG="$T/sshlog" HEAVY_RUN_HOSTS="ha hb hc"
: > "$SP"
bash "$S" --host hb --wait 20 --side "$side" -- bash -c "$(upto 1 0)" 2>/dev/null; rc=$?
[ $rc -eq 0 ] && [ "$(wc -l < "$SP")" -ge 1 ] && [ "$(live "$SP")" -eq 0 ] && ok "--host: the side runs on the host and stops with CMD" \
  || bad "17 side: rc $rc, $(wc -l < "$SP") started, $(live "$SP") live"
: > "$SP"; rm -f "$T/mid17"
bash "$S" --host hb --wait 20 --side-max 1 --side "$side" -- bash -c "$(upto 1 -); sleep 3.5; read -r p _ < '$SP'; s=\$(cat /proc/\$p/stat 2>/dev/null); s=\${s##*) }; [ -n \"\$s\" ] && [ \"\${s%% *}\" != Z ] && echo alive > '$T/mid17' || echo gone > '$T/mid17'" 2>/dev/null
[ "$(cat "$T/mid17" 2>/dev/null)" = gone ] && ok "--host: --side-max reaches the host" || bad "17 side-max: $(cat "$T/mid17" 2>/dev/null)"
# every side goes, each byte for byte (spaces, quotes, $, ;, a newline) (xreview 476 r1 6)
: > "$SP"; rm -f "$T/bytes17"
odd=$'printf \'%s\\n\' \'a b;"c"$x\' > '"'$T/bytes17'"$'\nprintf second >> '"'$T/bytes17'"
bash "$S" --host hb --wait 20 --side "$side" --side "$odd" --side "$side" -- bash -c "$(upto 2 -); for i in \$(seq 100); do grep -q second '$T/bytes17' 2>/dev/null && exit 0; sleep 0.05; done; exit 9" 2>/dev/null; rc=$?
[ $rc -eq 0 ] && [ "$(wc -l < "$SP")" -eq 2 ] && [ "$(live "$SP")" -eq 0 ] && ok "--host: three sides go, two loops stopped" || bad "17 three sides: rc $rc, $(wc -l < "$SP") loops, $(live "$SP") live"
[ "$(cat "$T/bytes17" 2>/dev/null)" = $'a b;"c"$x\nsecond' ] && ok "--host: side text arrives byte for byte" || bad "17 bytes: [$(cat "$T/bytes17" 2>/dev/null)]"
# a host copy older than --side: a job without sides still runs there; one with sides is 22 there, CMD never run
# (xreview 476 r1 3)
grep -v -e '^ *--side) ' -e '^ *--side-max) ' "$S" > "$T/old17.sh"
grep -q -e '--side) ' "$T/old17.sh" && bad "17: the old copy still parses --side" || ok "17: the old copy has no --side"
HEAVY_RUN_REMOTE_SCRIPT="$T/old17.sh" bash "$S" --host hb --wait 20 -- bash -c 'exit 7' 2>/dev/null; rc=$?
[ $rc -eq 7 ] && ok "--host: no sides, an older copy still runs the job" || bad "17 old copy, no sides: rc $rc"
: > "$SP"; rm -f "$T/ran17o"
HEAVY_RUN_REMOTE_SCRIPT="$T/old17.sh" bash "$S" --host hb --wait 20 --side "$side" -- touch "$T/ran17o" 2>/dev/null; rc=$?
[ $rc -eq 22 ] && [ ! -e "$T/ran17o" ] && [ ! -s "$SP" ] && ok "--host: sides on an older copy: 22, CMD not run" || bad "17 old copy with sides: rc $rc"
unset HEAVY_RUN_SSH STUB_HOSTS STUB_LOG HEAVY_RUN_HOSTS
# 18. the job starts with SIGHUP and SIGINT at their default (friction 36a929a, Sen 16:3x 2026-12-17): a gate launched
# detached (nohup … &, setsid … & from a script) hands this wrapper both ignored, bash cannot reset an ignore it
# inherits, and dreamteam's own signal suites then failed for the launch (#488, #490). Positive control first: the
# same probe outside heavy-run, under the same ignores, sees both bits set, or a clear mask below proves nothing.
sigbits() { local v; v=$(sed -n 's/^SigIgn:[[:space:]]*//p' "$1"); [ -n "$v" ] || { echo x; return; }; echo $(( 0x$v & 3 )); }
bash -c 'trap "" HUP INT; exec grep ^SigIgn: /proc/self/status' > "$T/ign-ctl"
c=$(sigbits "$T/ign-ctl")
bash -c "trap '' HUP INT; exec bash '$S' --wait 20 -- grep ^SigIgn: /proc/self/status" > "$T/ign16" 2> "$T/e16"; rc=$?
j=$(sigbits "$T/ign16")
[ "$c" = 3 ] && [ $rc -eq 0 ] && [ "$j" = 0 ] && [ ! -s "$T/e16" ] \
  && ok "inherited HUP+INT ignores are reset to default in the job (control saw both set)" \
  || bad "18: control bits $c, rc $rc, job bits $j, stderr [$(cat "$T/e16")]"
# 18b. the reset keeps the job's own status and its arguments exactly (a dash-led one among them)
bash -c "trap '' HUP INT; exec bash '$S' --wait 20 -- bash -c 'printf \"%s|\" \"\$@\"; exit 9' x -i 'a b'" > "$T/o16b" 2>&1; rc=$?
[ $rc -eq 9 ] && [ "$(cat "$T/o16b")" = "-i|a b|" ] && ok "after the reset: CMD's status (9) and its arguments arrive exactly" \
  || bad "18b: rc $rc out [$(cat "$T/o16b")]"
# 18c. an env with no --default-signal: said on stderr, the job still runs with its own status
mkdir -p "$T/oldenv"
printf '#!/bin/sh\ncase "$1" in --default-signal*) echo "env: unrecognized option" >&2; exit 125 ;; esac\nexec /usr/bin/env "$@"\n' > "$T/oldenv/env"
chmod +x "$T/oldenv/env"
PATH="$T/oldenv:$PATH" bash "$S" --wait 20 -- bash -c 'exit 6' 2> "$T/e16c"; rc=$?
[ $rc -eq 6 ] && grep -q 'no --default-signal; the job keeps the signal dispositions it inherited' "$T/e16c" \
  && ok "an env without --default-signal: said, the job still runs (6)" || bad "18c: rc $rc $(cat "$T/e16c")"

# 17. detached, or capped (friction ffbb05b, 2026-12-19): Claude Code reaps a session's background shells under memory
# pressure, so inside a session (CLAUDECODE set) an attached run is stopped after HEAVY_RUN_ATTACHED_MAX seconds
# unless --attached, and --detach LOG hands the run to a transient user unit. A stub systemd-run plays the user
# manager: it logs its arguments, keeps only the -E variables (as a unit would), appends stdout and stderr to the
# StandardOutput= file and returns at once with the job still running.
cat > "$SB/systemd-run" <<'EOF'
#!/usr/bin/env bash
printf '%s\n' "$@" > "$STUB_SDR_LOG"
[ -z "${STUB_SDR_FAIL:-}" ] || exit 1
envs=(); out=""; wd=""
while [ $# -gt 0 ]; do
  case "$1" in
    -E) envs+=("$2"); shift 2 ;;
    -p) case "$2" in StandardOutput=append:*) out=${2#StandardOutput=append:} ;; esac; shift 2 ;;
    --working-directory=*) wd=${1#--working-directory=}; shift ;;
    --) shift; break ;;
    *) shift ;;
  esac
done
[ -n "$out" ] && [ -n "$wd" ] || exit 9
( cd "$wd" && setsid env -i "${envs[@]}" "$@" >> "$out" 2>&1 < /dev/null & )
exit 0
EOF
chmod +x "$SB/systemd-run"
export HEAVY_RUN_SYSTEMD_RUN="$SB/systemd-run" STUB_SDR_LOG="$T/sdrlog"

# 17a. inside a session, attached, longer than the cap: stopped, 124, the way out said; the lock is free after
t0=$SECONDS
CLAUDECODE=1 HEAVY_RUN_ATTACHED_MAX=2 bash "$S" --wait 20 -- bash -c "sleep 4; touch '$T/ran17a'" 2> "$T/e17a"; rc=$?
el=$((SECONDS - t0))
[ $rc -eq 124 ] && [ $el -lt 4 ] && ok "inside a session, attached past the cap: stopped (124) after ${el}s" || bad "17a: rc $rc after ${el}s $(cat "$T/e17a")"
grep -q 'stopped after 2s (attached inside a Claude Code session); run it again with --detach LOG' "$T/e17a" \
  && ok "the stop names the cap and --detach" || bad "17a message: $(cat "$T/e17a")"
sleep 4; [ ! -e "$T/ran17a" ] && ok "the stopped job did not run on" || bad "17a: the job ran on after the stop"
bash "$S" --wait 0 -- true; [ $? -eq 0 ] && ok "the lock is free after a stop" || bad "17a: the lock is held after a stop"
# 17b. --attached lifts the cap; outside a session (no CLAUDECODE) there is none (negative controls)
CLAUDECODE=1 HEAVY_RUN_ATTACHED_MAX=1 bash "$S" --attached --wait 20 -- bash -c 'sleep 3; exit 5' 2> "$T/e17b"; rc=$?
[ $rc -eq 5 ] && ! grep -q 'limited to' "$T/e17b" && ok "--attached: no cap, CMD's own status (5)" || bad "17b: rc $rc $(cat "$T/e17b")"
HEAVY_RUN_ATTACHED_MAX=1 bash "$S" --wait 20 -- bash -c 'sleep 3; exit 5' 2> "$T/e17b2"; rc=$?
[ $rc -eq 5 ] && ! grep -q 'limited to' "$T/e17b2" && ok "no CLAUDECODE: no cap (5)" || bad "17b2: rc $rc $(cat "$T/e17b2")"
# 17c. under the cap a short job keeps its own status and its arguments exactly, and the limit is said once
CLAUDECODE=1 HEAVY_RUN_ATTACHED_MAX=20 bash "$S" --wait 20 -- bash -c 'printf "%s|" "$@"; exit 7' x -i 'a b' > "$T/o17c" 2> "$T/e17c"; rc=$?
[ $rc -eq 7 ] && [ "$(cat "$T/o17c")" = "-i|a b|" ] && [ "$(grep -c 'limited to 20s' "$T/e17c")" = 1 ] \
  && ok "under the cap: CMD's status (7), arguments exact, said once" || bad "17c: rc $rc out [$(cat "$T/o17c")] $(cat "$T/e17c")"
# 17d. a bad HEAVY_RUN_ATTACHED_MAX is the default, never no cap; --probe is never capped
CLAUDECODE=1 HEAVY_RUN_ATTACHED_MAX=0 bash "$S" --wait 20 -- true 2> "$T/e17d"
grep -q 'limited to 60s' "$T/e17d" && ok "a bad cap value is 60" || bad "17d: $(cat "$T/e17d")"
CLAUDECODE=1 HEAVY_RUN_ATTACHED_MAX=1 bash "$S" --probe 2> "$T/e17d2"; rc=$?
[ $rc -eq 0 ] && ! grep -q 'limited to' "$T/e17d2" && ok "--probe: never capped (0)" || bad "17d2: rc $rc $(cat "$T/e17d2")"
# 17e. this host picked by --host, inside a session: capped once, never twice (the inner run is --attached)
CLAUDECODE=1 HEAVY_RUN_ATTACHED_MAX=20 HEAVY_RUN_HOSTS="$(hostname -s 2>/dev/null || hostname)" bash "$S" --host auto -- bash -c 'exit 4' 2> "$T/e17e"; rc=$?
[ $rc -eq 4 ] && [ "$(grep -c 'limited to' "$T/e17e")" = 1 ] && ok "this host by --host: capped once (4)" || bad "17e: rc $rc $(cat "$T/e17e")"
CLAUDECODE=1 HEAVY_RUN_ATTACHED_MAX=1 HEAVY_RUN_HOSTS="$(hostname -s 2>/dev/null || hostname)" bash "$S" --attached --host auto -- bash -c 'sleep 3; exit 4' 2> "$T/e17e2"; rc=$?
[ $rc -eq 4 ] && ! grep -q 'limited to' "$T/e17e2" && ok "this host by --host: --attached carried to the inner run (4)" || bad "17e2: rc $rc $(cat "$T/e17e2")"
# 17i. a run inside a capped run (HEAVY_RUN_CAPPED) is not capped again: the outer limit bounds it
CLAUDECODE=1 HEAVY_RUN_CAPPED=1 HEAVY_RUN_ATTACHED_MAX=1 bash "$S" --wait 20 -- bash -c 'sleep 3; exit 3' 2> "$T/e17i"; rc=$?
[ $rc -eq 3 ] && ! grep -q 'limited to' "$T/e17i" && ok "inside a capped run: not capped again (3)" || bad "17i: rc $rc $(cat "$T/e17i")"
# 17f. --detach: returns at once (0) while the job runs; the log gets the job's output and, last, its status
mkdir -p "$T/d17"
t0=$SECONDS
CLAUDECODE=1 NOT_PASSED=x bash "$S" --detach "$T/d17/job.log" --who 'lane x' --wait 20 -- bash -c 'sleep 2; echo "cc=${CLAUDECODE:-none} np=${NOT_PASSED:-none} lock=${HEAVY_RUN_LOCK:-none}"; exit 7' 2> "$T/e17f"; rc=$?
el=$((SECONDS - t0))
[ $rc -eq 0 ] && [ $el -lt 2 ] && ok "--detach: back at once (0, ${el}s)" || bad "17f: rc $rc after ${el}s $(cat "$T/e17f")"
grep -q 'detached as heavy-run-lane_x-[0-9]*-[0-9]*\.service' "$T/e17f" && ok "--detach names the unit" || bad "17f message: $(cat "$T/e17f")"
waitfor "grep -q '^heavy-run: exit' '$T/d17/job.log' 2>/dev/null" || sleep 5
tail -n 1 "$T/d17/job.log" | grep -q '^heavy-run: exit 7 at 20' && ok "the log's last line is the job's status (7)" || bad "17f log: $(cat "$T/d17/job.log")"
grep -qx "cc=none np=none lock=$T/lock" "$T/d17/job.log" && ok "the unit gets PATH and HEAVY_RUN_*, not CLAUDECODE or the rest" \
  || bad "17f env: $(cat "$T/d17/job.log")"
grep -qx -- '--user' "$STUB_SDR_LOG" && grep -qx -- '--collect' "$STUB_SDR_LOG" && grep -qx -- '--attached' "$STUB_SDR_LOG" \
  && ok "a collected user unit, its inner run --attached" || bad "17f args: $(tr '\n' ' ' < "$STUB_SDR_LOG")"
# 17g. --detach refusals: a relative log, a log with no directory, with --attached, with --probe (22); CMD never runs
for args in "--detach rel.log" "--detach $T/nodir/x.log" "--detach $T/d17/y.log --attached"; do
  bash "$S" $args --wait 20 -- touch "$T/ran17g" 2>/dev/null; rc=$?
  [ $rc -eq 22 ] && [ ! -e "$T/ran17g" ] && ok "refused (22): $args" || bad "17g: rc $rc for $args"
done
for args in "--probe --detach $T/d17/z.log" "--probe --attached"; do
  bash "$S" $args 2>/dev/null; rc=$?; [ $rc -eq 22 ] && ok "refused (22): $args" || bad "17g: rc $rc for $args"
done
# 17h. systemd-run cannot start the unit: 75, CMD not run, said
STUB_SDR_FAIL=1 bash "$S" --detach "$T/d17/f.log" --wait 20 -- touch "$T/ran17h" 2> "$T/e17h"; rc=$?
sleep 1; [ $rc -eq 75 ] && [ ! -e "$T/ran17h" ] && grep -q 'could not start the job' "$T/e17h" \
  && ok "systemd-run failing: 75, CMD not run" || bad "17h: rc $rc $(cat "$T/e17h")"
# 17i. the run again (the unit's, and the capped one's) keeps its sides and their bound: --side met --detach in a merge
bash "$S" --detach "$T/d17/s.log" --wait 20 --side-max 7 --side "touch '$T/side17i'" -- sleep 1 2> "$T/e17i"; rc=$?
for _ in 1 2 3 4 5 6 7 8 9 10; do grep -q '^heavy-run: exit' "$T/d17/s.log" 2>/dev/null && break; sleep 1; done
[ $rc -eq 0 ] && [ -e "$T/side17i" ] && grep -q '^heavy-run: exit 0 ' "$T/d17/s.log" \
  && ok "--detach with a side: the side ran in the unit, exit 0" || bad "17i: rc $rc side $([ -e "$T/side17i" ] && echo ran || echo missing) $(cat "$T/e17i" "$T/d17/s.log" 2>/dev/null)"
grep -qx -- '--side-max' "$STUB_SDR_LOG" && grep -A1 -x -- '--side-max' "$STUB_SDR_LOG" | grep -qx 7 \
  && ok "--detach passes --side-max 7 to the unit" || bad "17i: the unit's arguments lost --side-max 7: $(tr '\n' ' ' < "$STUB_SDR_LOG")"
CLAUDECODE=1 HEAVY_RUN_ATTACHED_MAX=10 bash "$S" --wait 20 --side "touch '$T/side17j'" -- sleep 1 2> "$T/e17j"; rc=$?
[ $rc -eq 0 ] && [ -e "$T/side17j" ] && ok "capped with a side: the side ran under the cap, 0" \
  || bad "17j: rc $rc side $([ -e "$T/side17j" ] && echo ran || echo missing) $(cat "$T/e17j")"

echo "heavy-run: $pass passed, $fail failed"
[ $fail -eq 0 ]
