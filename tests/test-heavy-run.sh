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
# --bulk (19): below normal, by ticket name; auto-class from perturb-*/*mutant*/mut-* CMD words; --normal overrides;
# --bulk with --priority is 22; an older normal-only copy (tests/fixtures/heavy-run-normal-only.sh) stays in order.
set -uo pipefail
R="$(cd "$(dirname "$0")/.." && pwd)"; S="$R/scripts/heavy-run.sh"
pass=0; fail=0
ok()  { echo "PASS: $*"; pass=$((pass + 1)); }
bad() { echo "FAIL: $*"; fail=$((fail + 1)); }
T=$(mktemp -d "${XDG_RUNTIME_DIR:-$HOME/.cache}/test-heavy-run.XXXXXX") || { echo "FAIL: mktemp"; exit 1; }
cleanup() { [ -n "${BG:-}" ] && kill $BG 2>/dev/null; wait 2>/dev/null; rm -rf -- "$T"; }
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

# 16. the job starts with SIGHUP and SIGINT at their default (friction 36a929a, Sen 16:3x 2026-12-17): a gate launched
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
  || bad "16: control bits $c, rc $rc, job bits $j, stderr [$(cat "$T/e16")]"
# 16b. the reset keeps the job's own status and its arguments exactly (a dash-led one among them)
bash -c "trap '' HUP INT; exec bash '$S' --wait 20 -- bash -c 'printf \"%s|\" \"\$@\"; exit 9' x -i 'a b'" > "$T/o16b" 2>&1; rc=$?
[ $rc -eq 9 ] && [ "$(cat "$T/o16b")" = "-i|a b|" ] && ok "after the reset: CMD's status (9) and its arguments arrive exactly" \
  || bad "16b: rc $rc out [$(cat "$T/o16b")]"
# 16c. an env with no --default-signal: said on stderr, the job still runs with its own status
mkdir -p "$T/oldenv"
printf '#!/bin/sh\ncase "$1" in --default-signal*) echo "env: unrecognized option" >&2; exit 125 ;; esac\nexec /usr/bin/env "$@"\n' > "$T/oldenv/env"
chmod +x "$T/oldenv/env"
PATH="$T/oldenv:$PATH" bash "$S" --wait 20 -- bash -c 'exit 6' 2> "$T/e16c"; rc=$?
[ $rc -eq 6 ] && grep -q 'no --default-signal; the job keeps the signal dispositions it inherited' "$T/e16c" \
  && ok "an env without --default-signal: said, the job still runs (6)" || bad "16c: rc $rc $(cat "$T/e16c")"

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

# 18. --priority WHY: the NEXT slot after the current job (never a preemption), one slot at a time, logged with who
# and why; the lead's own runs (HEAVY_RUN_LEADS, else config.json .flow.leads) give any reason, a lane's must quote the
# lead's word with its time (lead HH:MM: "..."). A convention with a log, not an authorization boundary.
export HEAVY_RUN_LEADS="lead-x"
PL="$T/lock.priority.log"; rm -f -- "$PL"
# 18a. order: a holder, then a normal waiter, then a priority waiter: the priority one runs second, the normal one third
bash "$S" --wait 30 --who holder18 -- sleep 3 & BG=$!
waitfor "[ -s '$H' ]" || bad "18a: holder never appeared"
bash "$S" --wait 30 --who lane-n -- bash -c "echo normal >> '$T/ord18'" 2>/dev/null & W1=$!
waitfor "[ \$(qcount) -ge 1 ]" || bad "18a: the normal waiter never queued"
bash "$S" --wait 30 --who lead-x --priority "a gate for a fixed head outranks a rerun" -- bash -c "echo priority >> '$T/ord18'; cat '$H' > '$T/h18'" 2>/dev/null & W2=$!
wait $W1 $W2 $BG; BG=""
[ "$(tr '\n' ' ' < "$T/ord18")" = "priority normal " ] && ok "18a: the priority run takes the next slot, ahead of an earlier waiter" \
  || bad "18a: order [$(tr '\n' ' ' < "$T/ord18" 2>/dev/null)]"
grep -q '^who=lead-x .* priority=a gate for a fixed head outranks a rerun$' "$T/h18" && ok "18a: the holder line carries the priority reason" \
  || bad "18a holder: $(cat "$T/h18" 2>/dev/null)"
[ "$(grep -c . "$PL" 2>/dev/null)" = 1 ] && grep -q ' who=lead-x .*why=a gate for a fixed head outranks a rerun .*cmd=bash -c ' "$PL" \
  && ok "18a: one line in the priority log, with who, why and the command" || bad "18a log: [$(cat "$PL" 2>/dev/null)]"
# 18b. a lane without the lead's quoted word: 22, nothing run, nothing logged, no ticket left
bash "$S" --wait 5 --who lane-b --priority "I am in a hurry" -- touch "$T/ran18b" 2> "$T/e18b"; rc=$?
[ $rc -eq 22 ] && [ ! -e "$T/ran18b" ] && [ "$(grep -c . "$PL")" = 1 ] && [ "$(qcount)" -eq 0 ] \
  && grep -q "quote the lead's word" "$T/e18b" && ok "18b: a lane's priority without the lead's word: 22, not run, not logged" \
  || bad "18b: rc $rc, log $(grep -c . "$PL"), q $(qcount), $(cat "$T/e18b")"
# 18c. a lane WITH the lead's quoted word and time runs, and is logged
bash "$S" --wait 5 --who lane-c --priority 'lead 08:4x: "a gate that merges a fixed head outranks a rerun"' -- touch "$T/ran18c" 2>/dev/null; rc=$?
[ $rc -eq 0 ] && [ -e "$T/ran18c" ] && grep -q ' who=lane-c .*why=lead 08:4x: "a gate' "$PL" && ok "18c: a lane quoting the lead runs, logged" \
  || bad "18c: rc $rc, log [$(tail -n 1 "$PL")]"
# 18d. one slot: while a live priority run waits, a second --priority is 75 at once, names the first, CMD not run
bash "$S" --wait 30 --who holder18d -- sleep 3 & BG=$!
waitfor "[ -s '$H' ]"
bash "$S" --wait 30 --who lead-x --priority "first" -- true 2>/dev/null & W1=$!
waitfor "[ \$(qcount) -ge 1 ]"
bash "$S" --wait 30 --who lead-x --priority "second" -- touch "$T/ran18d" 2> "$T/e18d"; rc=$?
[ $rc -eq 75 ] && [ ! -e "$T/ran18d" ] && grep -q 'the priority slot is taken: who=lead-x why=first' "$T/e18d" \
  && ok "18d: one priority slot: a second is 75, names the first, not run" || bad "18d: rc $rc $(cat "$T/e18d")"
wait $W1 $BG; BG=""
# 18e. usage: an empty reason, a missing reason, a reason with a control character
bash "$S" --who lead-x --priority "" -- touch "$T/ran18e" 2>/dev/null; rc=$?
[ $rc -eq 22 ] && [ ! -e "$T/ran18e" ] && ok "18e: an empty reason: 22" || bad "18e empty: rc $rc"
bash "$S" --priority >/dev/null 2>&1; rc=$?
[ $rc -eq 22 ] && ok "18e: --priority without a reason: 22" || bad "18e missing: rc $rc"
bash "$S" --who lead-x --priority "$(printf 'a\nb')" -- touch "$T/ran18e" 2>/dev/null; rc=$?
[ $rc -eq 22 ] && [ ! -e "$T/ran18e" ] && ok "18e: a reason with a control character: 22" || bad "18e ctl: rc $rc"
# 18f. the lead list from config.json .flow.leads when HEAVY_RUN_LEADS is unset (a positive control: an unlisted name is refused)
unset HEAVY_RUN_LEADS
first=$(jq -r '.flow.leads[0] // empty' "$R/config.json" 2>/dev/null)
if [ -n "$first" ]; then
  bash "$S" --wait 5 --who "$first" --priority "config lead" -- true 2>/dev/null; rc=$?
  bash "$S" --wait 5 --who "not-$first" --priority "config lead" -- true 2>/dev/null; rc2=$?
  [ $rc -eq 0 ] && [ $rc2 -eq 22 ] && ok "18f: leads from config.json .flow.leads (an unlisted name is refused)" || bad "18f: listed $rc, unlisted $rc2"
else bad "18f: config.json has no .flow.leads"; fi
export HEAVY_RUN_LEADS="lead-x"
# 18g. a priority ticket's name still matches an older copy's ticket pattern and sorts before a normal ticket made later
# or earlier, so an older heavy-run waiting in the queue yields to it as well
bash "$S" --wait 30 --who holder18g -- sleep 3 & BG=$!
waitfor "[ -s '$H' ]"
bash "$S" --wait 30 --who lane-g -- true 2>/dev/null & W1=$!
waitfor "[ \$(qcount) -ge 1 ]"
bash "$S" --wait 30 --who lead-x --priority "g" -- true 2>/dev/null & W2=$!
waitfor "[ \$(qcount) -ge 2 ]"
names=$(ls "$L.queue" | sort)
p=$(head -n 1 <<<"$names"); n=$(tail -n 1 <<<"$names")
[[ "$p" =~ ^[0-9]{20}\.[0-9]{1,9}\.[0-9]{1,20}$ ]] && [[ "$p" == 00* ]] && [[ "$n" != 00* ]] \
  && ok "18g: the priority ticket fits the old pattern and sorts first" || bad "18g: [$names]"
wait $W1 $W2 $BG; BG=""
# 18h. --host passes the priority through: the remote holder line carries it
SB2="$T/stub2"; mkdir -p "$SB2" "$T/hosts2"
printf '#!/usr/bin/env bash\nwhile [ "${1:-}" = -o ]; do shift 2; done\nh=$1; shift\nmkdir -p "%s/$h"\nexec env -u HEAVY_RUN_LOCK HOME="%s/$h" bash -c "$*"\n' "$T/hosts2" "$T/hosts2" > "$SB2/ssh"
chmod +x "$SB2/ssh"
HEAVY_RUN_SSH="$SB2/ssh" bash "$S" --host hz --who lead-x --priority "remote reason" -- bash -c 'cat "$HOME/.cache/heavy-job.lock.holder" > "$0"' "$T/w18h" 2>/dev/null
grep -q '^who=lead-x .* priority=remote reason$' "$T/w18h" && ok "18h: --host passes --priority to the host" || bad "18h: $(cat "$T/w18h" 2>/dev/null)"
unset HEAVY_RUN_LEADS

# 19. --bulk: a class below normal for mutation and perturbation loops and long reruns, so a gate never queues behind
# them. A bulk ticket is "1" and 19 digits (the arrival in tenths of a microsecond): the old 20-digit pattern, sorting
# after every normal ("0...") and priority ("00...") ticket, among bulk tickets by arrival. Auto-class: a CMD word whose
# basename matches perturb-*, *mutant* or mut-* (any case) makes the run bulk unless --normal; --bulk with --priority
# is 22. A running job is never preempted; bulk waits while normal tickets keep arriving (a known limit).
export HEAVY_RUN_LEADS="lead-x"
ord() { tr '\n' ' ' < "$1" 2>/dev/null; }
# 19a. a holder, then two bulk waiters, then a normal one: the normal one runs next, the bulk ones after, in arrival order
rm -f "$T/ord19a"
bash "$S" --wait 30 --who holder19 -- sleep 3 & BG=$!
waitfor "[ -s '$H' ]" || bad "19a: holder never appeared"
bash "$S" --wait 40 --who lane-b1 --bulk -- bash -c "echo b1 >> '$T/ord19a'" 2>/dev/null & W1=$!
waitfor "[ \$(qcount) -ge 1 ]" || bad "19a: b1 never queued"
bash "$S" --wait 40 --who lane-b2 --bulk -- bash -c "echo b2 >> '$T/ord19a'" 2>/dev/null & W2=$!
waitfor "[ \$(qcount) -ge 2 ]" || bad "19a: b2 never queued"
bash "$S" --wait 40 --who lane-n -- bash -c "echo n >> '$T/ord19a'" 2>/dev/null & W3=$!
wait $W1 $W2 $W3 $BG; BG=""
[ "$(ord "$T/ord19a")" = "n b1 b2 " ] && ok "19a: a normal run queued after two bulk runs goes first; bulk runs keep arrival order" \
  || bad "19a: order [$(ord "$T/ord19a")]"
# 19b. a bulk run waits behind an earlier normal one
rm -f "$T/ord19b"
bash "$S" --wait 30 --who holder19 -- sleep 2 & BG=$!
waitfor "[ -s '$H' ]"
bash "$S" --wait 30 --who lane-n -- bash -c "echo n >> '$T/ord19b'" 2>/dev/null & W1=$!
waitfor "[ \$(qcount) -ge 1 ]"
bash "$S" --wait 30 --who lane-b --bulk -- bash -c "echo b >> '$T/ord19b'" 2>/dev/null & W2=$!
wait $W1 $W2 $BG; BG=""
[ "$(ord "$T/ord19b")" = "n b " ] && ok "19b: a bulk run waits behind an earlier normal one" || bad "19b: order [$(ord "$T/ord19b")]"
# 19c. priority beats normal beats bulk, whatever the arrival order (bulk first, normal next, priority last)
rm -f "$T/ord19c"
bash "$S" --wait 30 --who holder19 -- sleep 3 & BG=$!
waitfor "[ -s '$H' ]"
bash "$S" --wait 40 --who lane-b --bulk -- bash -c "echo b >> '$T/ord19c'" 2>/dev/null & W1=$!
waitfor "[ \$(qcount) -ge 1 ]"
bash "$S" --wait 40 --who lane-n -- bash -c "echo n >> '$T/ord19c'" 2>/dev/null & W2=$!
waitfor "[ \$(qcount) -ge 2 ]"
bash "$S" --wait 40 --who lead-x --priority "c" -- bash -c "echo p >> '$T/ord19c'" 2>/dev/null & W3=$!
wait $W1 $W2 $W3 $BG; BG=""
[ "$(ord "$T/ord19c")" = "p n b " ] && ok "19c: priority, then normal, then bulk" || bad "19c: order [$(ord "$T/ord19c")]"
# 19d. auto-class from the CMD words' basenames (any case); a plain script stays normal
mkdir -p "$T/auto"
for f in perturb-x.sh run-mutants.sh mut-job.sh MUT-Upper.sh run.sh; do
  printf '#!/usr/bin/env bash\ncat "$HEAVY_RUN_LOCK.holder" > "$1"\n' > "$T/auto/$f"
done
for f in perturb-x.sh run-mutants.sh mut-job.sh MUT-Upper.sh; do
  rm -f "$T/h19d"; bash "$S" --wait 10 --who lane-a -- bash "$T/auto/$f" "$T/h19d" 2>/dev/null
  grep -q ' class=bulk(auto)$' "$T/h19d" && ok "19d: $f is bulk by itself" || bad "19d $f: [$(cat "$T/h19d" 2>/dev/null)]"
done
rm -f "$T/h19d"; bash "$S" --wait 10 --who lane-a -- bash "$T/auto/run.sh" "$T/h19d" 2>/dev/null
[ -s "$T/h19d" ] && ! grep -q 'class=' "$T/h19d" && ok "19d: run.sh stays normal" || bad "19d run.sh: [$(cat "$T/h19d" 2>/dev/null)]"
# ... and an auto-bulk run really queues as bulk: behind a normal run that arrives after it
rm -f "$T/ord19d"
printf '#!/usr/bin/env bash\necho auto >> "$1"\n' > "$T/auto/perturb-y.sh"
bash "$S" --wait 30 --who holder19 -- sleep 2 & BG=$!
waitfor "[ -s '$H' ]"
bash "$S" --wait 30 --who lane-a -- bash "$T/auto/perturb-y.sh" "$T/ord19d" 2>/dev/null & W1=$!
waitfor "[ \$(qcount) -ge 1 ]"
bash "$S" --wait 30 --who lane-n -- bash -c "echo n >> '$T/ord19d'" 2>/dev/null & W2=$!
wait $W1 $W2 $BG; BG=""
[ "$(ord "$T/ord19d")" = "n auto " ] && ok "19d: an auto-bulk run waits behind a later normal one" || bad "19d order: [$(ord "$T/ord19d")]"
# 19e. --normal overrides the auto-class (holder line and queue order)
rm -f "$T/h19e"; bash "$S" --wait 10 --who lane-a --normal -- bash "$T/auto/perturb-x.sh" "$T/h19e" 2>/dev/null
[ -s "$T/h19e" ] && ! grep -q 'class=' "$T/h19e" && ok "19e: --normal: a perturb-* run is not bulk" || bad "19e: [$(cat "$T/h19e" 2>/dev/null)]"
rm -f "$T/ord19e"
bash "$S" --wait 30 --who holder19 -- sleep 2 & BG=$!
waitfor "[ -s '$H' ]"
bash "$S" --wait 30 --who lane-a --normal -- bash "$T/auto/perturb-y.sh" "$T/ord19e" 2>/dev/null & W1=$!
waitfor "[ \$(qcount) -ge 1 ]"
bash "$S" --wait 30 --who lane-n -- bash -c "echo n >> '$T/ord19e'" 2>/dev/null & W2=$!
wait $W1 $W2 $BG; BG=""
[ "$(ord "$T/ord19e")" = "auto n " ] && ok "19e: --normal keeps its arrival place" || bad "19e order: [$(ord "$T/ord19e")]"
# 19f. usage: --bulk with --priority, --bulk with --normal, --bulk with --probe: 22, nothing run, no ticket
bash "$S" --wait 5 --who lead-x --bulk --priority "x" -- touch "$T/ran19f" 2> "$T/e19f"; rc=$?
[ $rc -eq 22 ] && [ ! -e "$T/ran19f" ] && [ "$(qcount)" -eq 0 ] && ok "19f: --bulk with --priority: 22, not run" || bad "19f: rc $rc $(cat "$T/e19f")"
bash "$S" --wait 5 --who lead-x --priority "x" --bulk -- touch "$T/ran19f" 2>/dev/null; rc=$?
[ $rc -eq 22 ] && [ ! -e "$T/ran19f" ] && ok "19f: --priority then --bulk: 22" || bad "19f order: rc $rc"
bash "$S" --wait 5 --bulk --normal -- touch "$T/ran19f" 2>/dev/null; rc=$?
[ $rc -eq 22 ] && [ ! -e "$T/ran19f" ] && ok "19f: --bulk with --normal: 22" || bad "19f normal: rc $rc"
bash "$S" --probe --bulk >/dev/null 2>&1; rc=$?
[ $rc -eq 22 ] && ok "19f: --probe with --bulk: 22" || bad "19f probe: rc $rc"
# 19g. compatibility with an older copy (normal-only: main's heavy-run before --priority, tests/fixtures): it waits
# while a bulk run holds the lock, and a bulk ticket that arrives after it never gets ahead of it
OLD="$R/tests/fixtures/heavy-run-normal-only.sh"
rm -f "$T/ord19g"
bash "$S" --wait 30 --who lane-b --bulk -- bash -c "echo bulk-start >> '$T/ord19g'; sleep 2; echo bulk-end >> '$T/ord19g'" 2>/dev/null & BG=$!
waitfor "[ -s '$H' ]"
bash "$OLD" --wait 30 --who lane-old -- bash -c "echo old >> '$T/ord19g'" 2>/dev/null & W1=$!
wait $W1 $BG; BG=""
[ "$(ord "$T/ord19g")" = "bulk-start bulk-end old " ] && ok "19g: an older copy waits while a bulk run holds the lock" || bad "19g hold: [$(ord "$T/ord19g")]"
rm -f "$T/ord19g"
bash "$S" --wait 30 --who holder19 -- sleep 3 & BG=$!
waitfor "[ -s '$H' ]"
bash "$OLD" --wait 40 --who lane-old -- bash -c "echo old >> '$T/ord19g'" 2>/dev/null & W1=$!
waitfor "[ \$(qcount) -ge 1 ]"
bash "$S" --wait 40 --who lane-b --bulk -- bash -c "echo bulk >> '$T/ord19g'" 2>/dev/null & W2=$!
waitfor "[ \$(qcount) -ge 2 ]"
names=$(ls "$Q" | sort); bt=$(tail -n 1 <<<"$names")
[[ "$bt" =~ ^1[0-9]{19}\.[0-9]{1,9}\.[0-9]{1,20}$ ]] && ok "19g: a bulk ticket fits the old 20-digit pattern and sorts last" || bad "19g ticket: [$names]"
wait $W1 $W2 $BG; BG=""
[ "$(ord "$T/ord19g")" = "old bulk " ] && ok "19g: an older copy is not starved by a bulk run waiting behind it" || bad "19g order: [$(ord "$T/ord19g")]"
# ... and an older copy that arrives AFTER a bulk waiter still goes first (its "0..." ticket sorts before "1...")
rm -f "$T/ord19g"
bash "$S" --wait 30 --who holder19 -- sleep 3 & BG=$!
waitfor "[ -s '$H' ]"
bash "$S" --wait 40 --who lane-b --bulk -- bash -c "echo bulk >> '$T/ord19g'" 2>/dev/null & W1=$!
waitfor "[ \$(qcount) -ge 1 ]"
bash "$OLD" --wait 40 --who lane-old -- bash -c "echo old >> '$T/ord19g'" 2>/dev/null & W2=$!
wait $W1 $W2 $BG; BG=""
[ "$(ord "$T/ord19g")" = "old bulk " ] && ok "19g: an older copy arriving after a bulk waiter goes first" || bad "19g late old: [$(ord "$T/ord19g")]"
# 19h. the holder line, the ticket and the waiting line say class=bulk; --host passes --bulk on
bash "$S" --wait 10 --who lane-b --bulk -- bash -c "cat '$H' > '$T/h19h'" 2>/dev/null
grep -q '^who=lane-b host=.* cmd=bash -c cat .* class=bulk$' "$T/h19h" && ok "19h: the holder line shows class=bulk" || bad "19h holder: [$(cat "$T/h19h" 2>/dev/null)]"
bash "$S" --wait 30 --who holder19 -- sleep 2 & BG=$!
waitfor "[ -s '$H' ]"
bash "$S" --wait 30 --who lane-b --bulk -- true 2> "$T/e19h" & W1=$!
waitfor "[ \$(qcount) -ge 1 ]"
tk=$(ls "$Q" | head -n 1); grep -q '^who=lane-b class=bulk$' "$Q/$tk" 2>/dev/null && ok "19h: the bulk ticket names who and class" || bad "19h ticket: [$tk: $(cat "$Q/$tk" 2>/dev/null)]"
wait $W1 $BG; BG=""
grep -q 'waiting up to 30s (one heavy job per host, class=bulk)' "$T/e19h" && ok "19h: the waiting line says class=bulk" || bad "19h wait: $(cat "$T/e19h")"
HEAVY_RUN_SSH="$SB2/ssh" bash "$S" --host hz --who lane-b --bulk -- bash -c 'cat "$HOME/.cache/heavy-job.lock.holder" > "$0"' "$T/w19h" 2>/dev/null
grep -q '^who=lane-b .* class=bulk$' "$T/w19h" && ok "19h: --host passes --bulk to the host" || bad "19h host: $(cat "$T/w19h" 2>/dev/null)"
printf '#!/usr/bin/env bash\ncat "$HOME/.cache/heavy-job.lock.holder" > "$1"\n' > "$T/auto/perturb-r.sh"
printf '#!/usr/bin/env bash\ncat "$HEAVY_RUN_LOCK.holder"\n' > "$T/auto/perturb-r2.sh"
HEAVY_RUN_SSH="$SB2/ssh" bash "$S" --host hz --who lane-b --normal -- bash "$T/auto/perturb-r.sh" "$T/w19n" 2>/dev/null
[ -s "$T/w19n" ] && ! grep -q 'class=' "$T/w19n" && ok "19h: --host passes --normal to the host" || bad "19h host normal: $(cat "$T/w19n" 2>/dev/null)"
# 19i. --detach carries the class and the priority to its unit: the unit's holder line says so
mkdir -p "$T/d19"
CLAUDECODE=1 bash "$S" --detach "$T/d19/b.log" --who lane-b --bulk --wait 20 -- bash -c 'cat "$HEAVY_RUN_LOCK.holder"' 2>/dev/null
waitfor "grep -q '^heavy-run: exit' '$T/d19/b.log' 2>/dev/null" || sleep 5
grep -q '^who=lane-b .* class=bulk$' "$T/d19/b.log" && ok "19i: --detach --bulk: the unit's run is bulk" || bad "19i bulk: $(cat "$T/d19/b.log")"
CLAUDECODE=1 bash "$S" --detach "$T/d19/n.log" --who lane-b --normal --wait 20 -- bash "$T/auto/perturb-r2.sh" 2>/dev/null
waitfor "grep -q '^heavy-run: exit' '$T/d19/n.log' 2>/dev/null" || sleep 5
grep -q '^who=lane-b ' "$T/d19/n.log" && ! grep -q 'class=' "$T/d19/n.log" && ok "19i: --detach --normal: a perturb-* run stays normal" || bad "19i normal: $(cat "$T/d19/n.log")"
CLAUDECODE=1 bash "$S" --detach "$T/d19/p.log" --who lead-x --priority "detached gate" --wait 20 -- bash -c 'cat "$HEAVY_RUN_LOCK.holder"' 2>/dev/null
waitfor "grep -q '^heavy-run: exit' '$T/d19/p.log' 2>/dev/null" || sleep 5
grep -q '^who=lead-x .* priority=detached gate$' "$T/d19/p.log" && ok "19i: --detach --priority: the unit's run holds the priority" || bad "19i priority: $(cat "$T/d19/p.log")"
# 19j. the session cap's re-run keeps the class: an attached --bulk run inside a session is still bulk
CLAUDECODE=1 HEAVY_RUN_ATTACHED_MAX=20 bash "$S" --who lane-b --bulk --wait 10 -- bash -c "cat '$H' > '$T/h19j'" 2>/dev/null
grep -q '^who=lane-b .* class=bulk$' "$T/h19j" && ok "19j: capped inside a session, --bulk stays bulk" || bad "19j: $(cat "$T/h19j" 2>/dev/null)"
# 19k. every class's ticket names the waiter's pid and that pid's start time, as a normal one does (13): a ticket without
# it reads as a reused pid, and the next reader removes it as stale, so the waiter loses its place
bash "$S" --wait 20 --who holder19k -- sleep 3 & BG=$!
waitfor "[ -s '$H' ]"
HEAVY_RUN_LEADS=lead-k bash "$S" --wait 30 --who lead-k --priority "19k check" -- true 2>/dev/null & WP=$!
bash "$S" --wait 30 --who lane-k --bulk -- true 2>/dev/null & WB=$!
waitfor "[ \$(qcount) -ge 2 ]"
names=$(ls "$Q" | sort)
grep -qxE '00[0-9]{18}\.'"$WP"'\.'"$(pst $WP)" <<<"$names" && ok "19k: a priority ticket = 00ns.pid.start time of the waiter" || bad "19k priority ticket: [$names] (pid $WP)"
grep -qxE '1[0-9]{19}\.'"$WB"'\.'"$(pst $WB)" <<<"$names" && ok "19k: a bulk ticket = 1ns.pid.start time of the waiter" || bad "19k bulk ticket: [$names] (pid $WB)"
wait $WP $WB $BG; BG=""
unset HEAVY_RUN_LEADS

# 20. xreview r1 (#526). Barriers, not timing: a holder that runs until a file appears; a waiter seen blocked in flock(1)
# as its child process; a stub date (first on PATH) that can stop a run right after it reads the clock, and can read any
# clock. HEAVY_RUN_POLL is the production 60 s where a blocked flock wait matters.
export HEAVY_RUN_LEADS="lead-x"
mkdir -p "$T/dstub"
cat > "$T/dstub/date" <<EOF
#!/usr/bin/env bash
if [ "\${1:-}" = +%s%N ] && [ -n "\${STUB_NS:-}" ]; then
  if [ -n "\${STUB_DATE_HOLD:-}" ]; then : > "\$STUB_DATE_HOLD.in"; while [ ! -e "\$STUB_DATE_HOLD" ]; do sleep 0.05; done; fi
  echo "\$STUB_NS"; exit 0
fi
if [ "\${1:-}" = +%s ] && [ -n "\${STUB_S:-}" ]; then echo "\$STUB_S"; exit 0; fi
exec $(command -v date) "\$@"
EOF
chmod +x "$T/dstub/date"
hold() { bash "$S" --wait 30 --who "$1" -- bash -c "while [ ! -e '$T/go-$1' ]; do sleep 0.05; done" 2>/dev/null & BG=$!; waitfor "[ -s '$H' ]" || bad "$1: the holder never appeared"; }
release() { touch "$T/go-$1"; wait $BG 2>/dev/null; BG=""; }
inflock() { pgrep -P "$1" -x flock >/dev/null; }
pcount() { local f c=0; for f in "$Q"/00*; do [ -e "$f" ] && c=$((c + 1)); done; echo $c; }
rm -f -- "$H" "$Q"/* 2>/dev/null
# 20a (F1). a normal waiter already blocked in flock(1) when a priority ticket appears: when the holder ends and the waiter
# wins the flock, it looks at the queue again, gives the lock back, and runs only once the run ahead is gone
hold h20a
HEAVY_RUN_POLL=60 bash "$S" --wait 60 --who lane-w -- bash -c "echo normal >> '$T/ord20a'" 2> "$T/e20a" & W1=$!
waitfor "grep -q 'waiting up to' '$T/e20a' && inflock $W1" || bad "20a: the waiter never blocked in flock"
sleep 30 & SP=$!; waitfor "[ -r /proc/$SP/stat ]"
: > "$Q/00000000000000000001.$SP.$(pst $SP)"   # a live priority run, queued while the waiter sits in flock
release h20a
sleep 1.5   # a waiter that does not look again holds and runs at once (the flock wakes it)
[ ! -e "$T/ord20a" ] && ok "20a: a waiter that wins the flock while a priority run is queued gives it back, CMD not run" \
  || bad "20a: the displaced waiter ran: [$(cat "$T/ord20a")]"
kill $SP 2>/dev/null; wait $SP 2>/dev/null
wait $W1; rc=$?
[ $rc -eq 0 ] && [ "$(cat "$T/ord20a" 2>/dev/null)" = normal ] && ok "20a: it runs once the run ahead is gone (0)" || bad "20a after: rc $rc $(cat "$T/e20a")"
# 20b (F2). two priority runs, one stopped between reading the clock and writing its ticket: exactly one gets the slot
hold h20b
PATH="$T/dstub:$PATH" STUB_NS=1000000000000000000 STUB_DATE_HOLD="$T/hold20b" bash "$S" --wait 30 --who lead-x --priority A \
  -- bash -c "echo A >> '$T/ord20b'" 2> "$T/e20bA" & WA=$!
waitfor "[ -e '$T/hold20b.in' ]" || bad "20b: A never read the clock"
bash "$S" --wait 30 --who lead-x --priority B -- bash -c "echo B >> '$T/ord20b'" 2> "$T/e20bB" & WB=$!
waitfor "inflock $WB" || bad "20b: B never reached a flock"
touch "$T/hold20b"
waitfor "! kill -0 $WA 2>/dev/null || ! kill -0 $WB 2>/dev/null"
release h20b
wait $WA; rcA=$?; wait $WB; rcB=$?
[ "$(grep -c . "$T/ord20b" 2>/dev/null)" = 1 ] && { [ $rcA -eq 75 ] || [ $rcB -eq 75 ]; } && cat "$T/e20bA" "$T/e20bB" | grep -q 'the priority slot is taken' \
  && ok "20b: a run stopped after reading the clock: still one priority slot (the other 75)" || bad "20b: ran [$(tr '\n' ' ' < "$T/ord20b" 2>/dev/null)] rc A $rcA B $rcB"
# 20b2. the clock stepped back: a second priority run whose ticket sorts first is still refused while the first waits
hold h20b2
bash "$S" --wait 30 --who lead-x --priority first -- true 2>/dev/null & W1=$!
waitfor "[ \$(qcount) -ge 1 ]"
PATH="$T/dstub:$PATH" STUB_NS=1000000000000000000 bash "$S" --wait 0 --who lead-x --priority second -- touch "$T/ran20b2" 2> "$T/e20b2"; rc=$?
[ $rc -eq 75 ] && [ ! -e "$T/ran20b2" ] && grep -q 'the priority slot is taken: who=lead-x why=first' "$T/e20b2" \
  && ok "20b2: an earlier-sorting second priority run is refused (75), names the first" || bad "20b2: rc $rc $(cat "$T/e20b2")"
release h20b2; wait $W1
# 20b3. the reservation is serialized: while the slot mutex is held, a priority run writes no ticket
hold h20b3
flock "$L.slot" bash -c "while [ ! -e '$T/go20b3' ]; do sleep 0.05; done" & SM=$!
waitfor "! flock -n '$L.slot' true" || bad "20b3: the test never held the slot mutex"
bash "$S" --wait 30 --who lead-x --priority m -- true 2>/dev/null & WM=$!
waitfor "inflock $WM" || bad "20b3: the priority run never reached a flock"
[ "$(pcount)" = 0 ] && ok "20b3: a priority run writes its ticket only under the slot mutex" || bad "20b3: ticket written: [$(ls "$Q")]"
touch "$T/go20b3"; wait $SM
waitfor "[ \$(pcount) -ge 1 ]" || bad "20b3: no ticket after the mutex freed"
release h20b3; wait $WM; rc=$?
[ $rc -eq 0 ] && ok "20b3: it runs once the mutex frees (0)" || bad "20b3: rc $rc"
# 20c (F6). the priority log cannot be written: the run is refused (74), CMD not run, the lock free after
rm -rf -- "$PL"; : > "$PL"; chmod 444 "$PL"
bash "$S" --wait 5 --who lead-x --priority c -- touch "$T/ran20c" 2> "$T/e20c"; rc=$?
[ $rc -eq 74 ] && [ ! -e "$T/ran20c" ] && grep -q 'priority log .* could not be written' "$T/e20c" \
  && ok "20c: an unwritable priority log: 74, CMD not run" || bad "20c: rc $rc $(cat "$T/e20c")"
chmod 644 "$PL"; rm -f -- "$PL"; mkdir "$PL"
bash "$S" --wait 5 --who lead-x --priority c -- touch "$T/ran20c" 2> "$T/e20c2"; rc=$?
[ $rc -eq 74 ] && [ ! -e "$T/ran20c" ] && grep -q 'priority log .* is not a regular file' "$T/e20c2" \
  && ok "20c: a priority log that is a directory: 74, CMD not run" || bad "20c dir: rc $rc $(cat "$T/e20c2")"
rmdir "$PL"
bash "$S" --wait 0 -- true 2>/dev/null; [ $? -eq 0 ] && [ ! -e "$H" ] && ok "20c: the lock is free after a refusal" || bad "20c: lock held after the refusal"
# 20d (F5). HEAVY_RUN_LEADS is a list of names, never a glob: '*' does not make a name that is a file here a lead
: > "$T/cwd/glob-who"
HEAVY_RUN_LEADS='*' bash "$S" --wait 5 --who glob-who --priority "any reason" -- touch "$T/ran20d" 2>/dev/null; rc=$?
[ $rc -eq 22 ] && [ ! -e "$T/ran20d" ] && ok "20d: HEAVY_RUN_LEADS='*' is no glob (22)" || bad "20d: rc $rc"
HEAVY_RUN_LEADS='lead-y glob-who' bash "$S" --wait 5 --who glob-who --priority "any reason" -- touch "$T/ran20d" 2>/dev/null; rc=$?
[ $rc -eq 0 ] && [ -e "$T/ran20d" ] && ok "20d: a name listed among others is a lead (control, 0)" || bad "20d control: rc $rc"
rm -f -- "$T/cwd/glob-who" "$T/ran20d"
# 20e (F3). ticket names past 2^63 ns (the year 2262) are still exact; a clock outside 19 digits is refused (22)
hold h20e
declare -A W20
for c in normal priority bulk; do
  case $c in normal) a=() ;; priority) a=(--priority e) ;; bulk) a=(--bulk) ;; esac
  PATH="$T/dstub:$PATH" STUB_NS=9223372036854775808 bash "$S" --wait 30 --who lead-x "${a[@]}" -- true 2>/dev/null & W20[$c]=$!
done
waitfor "[ \$(qcount) -ge 3 ]" || bad "20e: the three never queued [$(ls "$Q")]"
names=$(ls "$Q")
grep -qx "09223372036854775808\.${W20[normal]}\.$(pst ${W20[normal]})" <<<"$names" && grep -qx "00922337203685477580\.${W20[priority]}\.$(pst ${W20[priority]})" <<<"$names" \
  && grep -qx "10922337203685477580\.${W20[bulk]}\.$(pst ${W20[bulk]})" <<<"$names" && ok "20e: past 2^63 ns each class's ticket is exact" || bad "20e: [$(tr '\n' ' ' <<<"$names")]"
release h20e; wait ${W20[normal]} ${W20[priority]} ${W20[bulk]}
PATH="$T/dstub:$PATH" STUB_NS=junk STUB_S=999999999 bash "$S" --wait 5 -- touch "$T/ran20e" 2> "$T/e20e"; rc=$?
[ $rc -eq 22 ] && [ ! -e "$T/ran20e" ] && grep -q "outside the tickets' range" "$T/e20e" && ok "20e: a clock before 2001-09-09 is refused (22)" || bad "20e range: rc $rc $(cat "$T/e20e")"
unset HEAVY_RUN_LEADS

echo "heavy-run: $pass passed, $fail failed"
[ $fail -eq 0 ]
