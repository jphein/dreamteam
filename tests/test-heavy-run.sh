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
# --bulk (18): below normal, by ticket name; auto-class from perturb-*/*mutant*/mut-* CMD words; --normal overrides;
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
exec env -u HEAVY_RUN_LOCK HOME="$STUB_HOSTS/$h" bash -c "$*"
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

# 17. --priority WHY: the NEXT slot after the current job (never a preemption), one slot at a time, logged with who
# and why; the lead's own runs (HEAVY_RUN_LEADS, else config.json .flow.leads) give any reason, a lane's must quote the
# lead's word with its time (lead HH:MM: "..."). A convention with a log, not an authorization boundary.
export HEAVY_RUN_LEADS="lead-x"
PL="$T/lock.priority.log"; rm -f -- "$PL"
# 17a. order: a holder, then a normal waiter, then a priority waiter: the priority one runs second, the normal one third
bash "$S" --wait 30 --who holder17 -- sleep 3 & BG=$!
waitfor "[ -s '$H' ]" || bad "17a: holder never appeared"
bash "$S" --wait 30 --who lane-n -- bash -c "echo normal >> '$T/ord17'" 2>/dev/null & W1=$!
waitfor "[ \$(qcount) -ge 1 ]" || bad "17a: the normal waiter never queued"
bash "$S" --wait 30 --who lead-x --priority "a gate for a fixed head outranks a rerun" -- bash -c "echo priority >> '$T/ord17'; cat '$H' > '$T/h17'" 2>/dev/null & W2=$!
wait $W1 $W2 $BG; BG=""
[ "$(tr '\n' ' ' < "$T/ord17")" = "priority normal " ] && ok "17a: the priority run takes the next slot, ahead of an earlier waiter" \
  || bad "17a: order [$(tr '\n' ' ' < "$T/ord17" 2>/dev/null)]"
grep -q '^who=lead-x .* priority=a gate for a fixed head outranks a rerun$' "$T/h17" && ok "17a: the holder line carries the priority reason" \
  || bad "17a holder: $(cat "$T/h17" 2>/dev/null)"
[ "$(grep -c . "$PL" 2>/dev/null)" = 1 ] && grep -q ' who=lead-x .*why=a gate for a fixed head outranks a rerun .*cmd=bash -c ' "$PL" \
  && ok "17a: one line in the priority log, with who, why and the command" || bad "17a log: [$(cat "$PL" 2>/dev/null)]"
# 17b. a lane without the lead's quoted word: 22, nothing run, nothing logged, no ticket left
bash "$S" --wait 5 --who lane-b --priority "I am in a hurry" -- touch "$T/ran17b" 2> "$T/e17b"; rc=$?
[ $rc -eq 22 ] && [ ! -e "$T/ran17b" ] && [ "$(grep -c . "$PL")" = 1 ] && [ "$(qcount)" -eq 0 ] \
  && grep -q "quote the lead's word" "$T/e17b" && ok "17b: a lane's priority without the lead's word: 22, not run, not logged" \
  || bad "17b: rc $rc, log $(grep -c . "$PL"), q $(qcount), $(cat "$T/e17b")"
# 17c. a lane WITH the lead's quoted word and time runs, and is logged
bash "$S" --wait 5 --who lane-c --priority 'lead 08:4x: "a gate that merges a fixed head outranks a rerun"' -- touch "$T/ran17c" 2>/dev/null; rc=$?
[ $rc -eq 0 ] && [ -e "$T/ran17c" ] && grep -q ' who=lane-c .*why=lead 08:4x: "a gate' "$PL" && ok "17c: a lane quoting the lead runs, logged" \
  || bad "17c: rc $rc, log [$(tail -n 1 "$PL")]"
# 17d. one slot: while a live priority run waits, a second --priority is 75 at once, names the first, CMD not run
bash "$S" --wait 30 --who holder17d -- sleep 3 & BG=$!
waitfor "[ -s '$H' ]"
bash "$S" --wait 30 --who lead-x --priority "first" -- true 2>/dev/null & W1=$!
waitfor "[ \$(qcount) -ge 1 ]"
bash "$S" --wait 30 --who lead-x --priority "second" -- touch "$T/ran17d" 2> "$T/e17d"; rc=$?
[ $rc -eq 75 ] && [ ! -e "$T/ran17d" ] && grep -q 'the priority slot is taken: who=lead-x why=first' "$T/e17d" \
  && ok "17d: one priority slot: a second is 75, names the first, not run" || bad "17d: rc $rc $(cat "$T/e17d")"
wait $W1 $BG; BG=""
# 17e. usage: an empty reason, a missing reason, a reason with a control character
bash "$S" --who lead-x --priority "" -- touch "$T/ran17e" 2>/dev/null; rc=$?
[ $rc -eq 22 ] && [ ! -e "$T/ran17e" ] && ok "17e: an empty reason: 22" || bad "17e empty: rc $rc"
bash "$S" --priority >/dev/null 2>&1; rc=$?
[ $rc -eq 22 ] && ok "17e: --priority without a reason: 22" || bad "17e missing: rc $rc"
bash "$S" --who lead-x --priority "$(printf 'a\nb')" -- touch "$T/ran17e" 2>/dev/null; rc=$?
[ $rc -eq 22 ] && [ ! -e "$T/ran17e" ] && ok "17e: a reason with a control character: 22" || bad "17e ctl: rc $rc"
# 17f. the lead list from config.json .flow.leads when HEAVY_RUN_LEADS is unset (a positive control: an unlisted name is refused)
unset HEAVY_RUN_LEADS
first=$(jq -r '.flow.leads[0] // empty' "$R/config.json" 2>/dev/null)
if [ -n "$first" ]; then
  bash "$S" --wait 5 --who "$first" --priority "config lead" -- true 2>/dev/null; rc=$?
  bash "$S" --wait 5 --who "not-$first" --priority "config lead" -- true 2>/dev/null; rc2=$?
  [ $rc -eq 0 ] && [ $rc2 -eq 22 ] && ok "17f: leads from config.json .flow.leads (an unlisted name is refused)" || bad "17f: listed $rc, unlisted $rc2"
else bad "17f: config.json has no .flow.leads"; fi
export HEAVY_RUN_LEADS="lead-x"
# 17g. a priority ticket's name still matches an older copy's ticket pattern and sorts before a normal ticket made later
# or earlier, so an older heavy-run waiting in the queue yields to it as well
bash "$S" --wait 30 --who holder17g -- sleep 3 & BG=$!
waitfor "[ -s '$H' ]"
bash "$S" --wait 30 --who lane-g -- true 2>/dev/null & W1=$!
waitfor "[ \$(qcount) -ge 1 ]"
bash "$S" --wait 30 --who lead-x --priority "g" -- true 2>/dev/null & W2=$!
waitfor "[ \$(qcount) -ge 2 ]"
names=$(ls "$L.queue" | sort)
p=$(head -n 1 <<<"$names"); n=$(tail -n 1 <<<"$names")
[[ "$p" =~ ^[0-9]{20}\.[0-9]{1,9}\.[0-9]{1,20}$ ]] && [[ "$p" == 00* ]] && [[ "$n" != 00* ]] \
  && ok "17g: the priority ticket fits the old pattern and sorts first" || bad "17g: [$names]"
wait $W1 $W2 $BG; BG=""
# 17h. --host passes the priority through: the remote holder line carries it
SB2="$T/stub2"; mkdir -p "$SB2" "$T/hosts2"
printf '#!/usr/bin/env bash\nwhile [ "${1:-}" = -o ]; do shift 2; done\nh=$1; shift\nmkdir -p "%s/$h"\nexec env -u HEAVY_RUN_LOCK HOME="%s/$h" bash -c "$*"\n' "$T/hosts2" "$T/hosts2" > "$SB2/ssh"
chmod +x "$SB2/ssh"
HEAVY_RUN_SSH="$SB2/ssh" bash "$S" --host hz --who lead-x --priority "remote reason" -- bash -c 'cat "$HOME/.cache/heavy-job.lock.holder" > "$0"' "$T/w17h" 2>/dev/null
grep -q '^who=lead-x .* priority=remote reason$' "$T/w17h" && ok "17h: --host passes --priority to the host" || bad "17h: $(cat "$T/w17h" 2>/dev/null)"
unset HEAVY_RUN_LEADS

# 18. --bulk: a class below normal for mutation and perturbation loops and long reruns, so a gate never queues behind
# them. A bulk ticket is "1" and 19 digits (the arrival in tenths of a microsecond): the old 20-digit pattern, sorting
# after every normal ("0...") and priority ("00...") ticket, among bulk tickets by arrival. Auto-class: a CMD word whose
# basename matches perturb-*, *mutant* or mut-* (any case) makes the run bulk unless --normal; --bulk with --priority
# is 22. A running job is never preempted; bulk waits while normal tickets keep arriving (a known limit).
export HEAVY_RUN_LEADS="lead-x"
ord() { tr '\n' ' ' < "$1" 2>/dev/null; }
# 18a. a holder, then two bulk waiters, then a normal one: the normal one runs next, the bulk ones after, in arrival order
rm -f "$T/ord18a"
bash "$S" --wait 30 --who holder18 -- sleep 3 & BG=$!
waitfor "[ -s '$H' ]" || bad "18a: holder never appeared"
bash "$S" --wait 40 --who lane-b1 --bulk -- bash -c "echo b1 >> '$T/ord18a'" 2>/dev/null & W1=$!
waitfor "[ \$(qcount) -ge 1 ]" || bad "18a: b1 never queued"
bash "$S" --wait 40 --who lane-b2 --bulk -- bash -c "echo b2 >> '$T/ord18a'" 2>/dev/null & W2=$!
waitfor "[ \$(qcount) -ge 2 ]" || bad "18a: b2 never queued"
bash "$S" --wait 40 --who lane-n -- bash -c "echo n >> '$T/ord18a'" 2>/dev/null & W3=$!
wait $W1 $W2 $W3 $BG; BG=""
[ "$(ord "$T/ord18a")" = "n b1 b2 " ] && ok "18a: a normal run queued after two bulk runs goes first; bulk runs keep arrival order" \
  || bad "18a: order [$(ord "$T/ord18a")]"
# 18b. a bulk run waits behind an earlier normal one
rm -f "$T/ord18b"
bash "$S" --wait 30 --who holder18 -- sleep 2 & BG=$!
waitfor "[ -s '$H' ]"
bash "$S" --wait 30 --who lane-n -- bash -c "echo n >> '$T/ord18b'" 2>/dev/null & W1=$!
waitfor "[ \$(qcount) -ge 1 ]"
bash "$S" --wait 30 --who lane-b --bulk -- bash -c "echo b >> '$T/ord18b'" 2>/dev/null & W2=$!
wait $W1 $W2 $BG; BG=""
[ "$(ord "$T/ord18b")" = "n b " ] && ok "18b: a bulk run waits behind an earlier normal one" || bad "18b: order [$(ord "$T/ord18b")]"
# 18c. priority beats normal beats bulk, whatever the arrival order (bulk first, normal next, priority last)
rm -f "$T/ord18c"
bash "$S" --wait 30 --who holder18 -- sleep 3 & BG=$!
waitfor "[ -s '$H' ]"
bash "$S" --wait 40 --who lane-b --bulk -- bash -c "echo b >> '$T/ord18c'" 2>/dev/null & W1=$!
waitfor "[ \$(qcount) -ge 1 ]"
bash "$S" --wait 40 --who lane-n -- bash -c "echo n >> '$T/ord18c'" 2>/dev/null & W2=$!
waitfor "[ \$(qcount) -ge 2 ]"
bash "$S" --wait 40 --who lead-x --priority "c" -- bash -c "echo p >> '$T/ord18c'" 2>/dev/null & W3=$!
wait $W1 $W2 $W3 $BG; BG=""
[ "$(ord "$T/ord18c")" = "p n b " ] && ok "18c: priority, then normal, then bulk" || bad "18c: order [$(ord "$T/ord18c")]"
# 18d. auto-class from the CMD words' basenames (any case); a plain script stays normal
mkdir -p "$T/auto"
for f in perturb-x.sh run-mutants.sh mut-job.sh MUT-Upper.sh run.sh; do
  printf '#!/usr/bin/env bash\ncat "$HEAVY_RUN_LOCK.holder" > "$1"\n' > "$T/auto/$f"
done
for f in perturb-x.sh run-mutants.sh mut-job.sh MUT-Upper.sh; do
  rm -f "$T/h18d"; bash "$S" --wait 10 --who lane-a -- bash "$T/auto/$f" "$T/h18d" 2>/dev/null
  grep -q ' class=bulk(auto)$' "$T/h18d" && ok "18d: $f is bulk by itself" || bad "18d $f: [$(cat "$T/h18d" 2>/dev/null)]"
done
rm -f "$T/h18d"; bash "$S" --wait 10 --who lane-a -- bash "$T/auto/run.sh" "$T/h18d" 2>/dev/null
[ -s "$T/h18d" ] && ! grep -q 'class=' "$T/h18d" && ok "18d: run.sh stays normal" || bad "18d run.sh: [$(cat "$T/h18d" 2>/dev/null)]"
# ... and an auto-bulk run really queues as bulk: behind a normal run that arrives after it
rm -f "$T/ord18d"
printf '#!/usr/bin/env bash\necho auto >> "$1"\n' > "$T/auto/perturb-y.sh"
bash "$S" --wait 30 --who holder18 -- sleep 2 & BG=$!
waitfor "[ -s '$H' ]"
bash "$S" --wait 30 --who lane-a -- bash "$T/auto/perturb-y.sh" "$T/ord18d" 2>/dev/null & W1=$!
waitfor "[ \$(qcount) -ge 1 ]"
bash "$S" --wait 30 --who lane-n -- bash -c "echo n >> '$T/ord18d'" 2>/dev/null & W2=$!
wait $W1 $W2 $BG; BG=""
[ "$(ord "$T/ord18d")" = "n auto " ] && ok "18d: an auto-bulk run waits behind a later normal one" || bad "18d order: [$(ord "$T/ord18d")]"
# 18e. --normal overrides the auto-class (holder line and queue order)
rm -f "$T/h18e"; bash "$S" --wait 10 --who lane-a --normal -- bash "$T/auto/perturb-x.sh" "$T/h18e" 2>/dev/null
[ -s "$T/h18e" ] && ! grep -q 'class=' "$T/h18e" && ok "18e: --normal: a perturb-* run is not bulk" || bad "18e: [$(cat "$T/h18e" 2>/dev/null)]"
rm -f "$T/ord18e"
bash "$S" --wait 30 --who holder18 -- sleep 2 & BG=$!
waitfor "[ -s '$H' ]"
bash "$S" --wait 30 --who lane-a --normal -- bash "$T/auto/perturb-y.sh" "$T/ord18e" 2>/dev/null & W1=$!
waitfor "[ \$(qcount) -ge 1 ]"
bash "$S" --wait 30 --who lane-n -- bash -c "echo n >> '$T/ord18e'" 2>/dev/null & W2=$!
wait $W1 $W2 $BG; BG=""
[ "$(ord "$T/ord18e")" = "auto n " ] && ok "18e: --normal keeps its arrival place" || bad "18e order: [$(ord "$T/ord18e")]"
# 18f. usage: --bulk with --priority, --bulk with --normal, --bulk with --probe: 22, nothing run, no ticket
bash "$S" --wait 5 --who lead-x --bulk --priority "x" -- touch "$T/ran18f" 2> "$T/e18f"; rc=$?
[ $rc -eq 22 ] && [ ! -e "$T/ran18f" ] && [ "$(qcount)" -eq 0 ] && ok "18f: --bulk with --priority: 22, not run" || bad "18f: rc $rc $(cat "$T/e18f")"
bash "$S" --wait 5 --who lead-x --priority "x" --bulk -- touch "$T/ran18f" 2>/dev/null; rc=$?
[ $rc -eq 22 ] && [ ! -e "$T/ran18f" ] && ok "18f: --priority then --bulk: 22" || bad "18f order: rc $rc"
bash "$S" --wait 5 --bulk --normal -- touch "$T/ran18f" 2>/dev/null; rc=$?
[ $rc -eq 22 ] && [ ! -e "$T/ran18f" ] && ok "18f: --bulk with --normal: 22" || bad "18f normal: rc $rc"
bash "$S" --probe --bulk >/dev/null 2>&1; rc=$?
[ $rc -eq 22 ] && ok "18f: --probe with --bulk: 22" || bad "18f probe: rc $rc"
# 18g. compatibility with an older copy (normal-only: main's heavy-run before --priority, tests/fixtures): it waits
# while a bulk run holds the lock, and a bulk ticket that arrives after it never gets ahead of it
OLD="$R/tests/fixtures/heavy-run-normal-only.sh"
rm -f "$T/ord18g"
bash "$S" --wait 30 --who lane-b --bulk -- bash -c "echo bulk-start >> '$T/ord18g'; sleep 2; echo bulk-end >> '$T/ord18g'" 2>/dev/null & BG=$!
waitfor "[ -s '$H' ]"
bash "$OLD" --wait 30 --who lane-old -- bash -c "echo old >> '$T/ord18g'" 2>/dev/null & W1=$!
wait $W1 $BG; BG=""
[ "$(ord "$T/ord18g")" = "bulk-start bulk-end old " ] && ok "18g: an older copy waits while a bulk run holds the lock" || bad "18g hold: [$(ord "$T/ord18g")]"
rm -f "$T/ord18g"
bash "$S" --wait 30 --who holder18 -- sleep 3 & BG=$!
waitfor "[ -s '$H' ]"
bash "$OLD" --wait 40 --who lane-old -- bash -c "echo old >> '$T/ord18g'" 2>/dev/null & W1=$!
waitfor "[ \$(qcount) -ge 1 ]"
bash "$S" --wait 40 --who lane-b --bulk -- bash -c "echo bulk >> '$T/ord18g'" 2>/dev/null & W2=$!
waitfor "[ \$(qcount) -ge 2 ]"
names=$(ls "$Q" | sort); bt=$(tail -n 1 <<<"$names")
[[ "$bt" =~ ^1[0-9]{19}\.[0-9]{1,9}\.[0-9]{1,20}$ ]] && ok "18g: a bulk ticket fits the old 20-digit pattern and sorts last" || bad "18g ticket: [$names]"
wait $W1 $W2 $BG; BG=""
[ "$(ord "$T/ord18g")" = "old bulk " ] && ok "18g: an older copy is not starved by a bulk run waiting behind it" || bad "18g order: [$(ord "$T/ord18g")]"
# ... and an older copy that arrives AFTER a bulk waiter still goes first (its "0..." ticket sorts before "1...")
rm -f "$T/ord18g"
bash "$S" --wait 30 --who holder18 -- sleep 3 & BG=$!
waitfor "[ -s '$H' ]"
bash "$S" --wait 40 --who lane-b --bulk -- bash -c "echo bulk >> '$T/ord18g'" 2>/dev/null & W1=$!
waitfor "[ \$(qcount) -ge 1 ]"
bash "$OLD" --wait 40 --who lane-old -- bash -c "echo old >> '$T/ord18g'" 2>/dev/null & W2=$!
wait $W1 $W2 $BG; BG=""
[ "$(ord "$T/ord18g")" = "old bulk " ] && ok "18g: an older copy arriving after a bulk waiter goes first" || bad "18g late old: [$(ord "$T/ord18g")]"
# 18h. the holder line, the ticket and the waiting line say class=bulk; --host passes --bulk on
bash "$S" --wait 10 --who lane-b --bulk -- bash -c "cat '$H' > '$T/h18h'" 2>/dev/null
grep -q '^who=lane-b host=.* cmd=bash -c cat .* class=bulk$' "$T/h18h" && ok "18h: the holder line shows class=bulk" || bad "18h holder: [$(cat "$T/h18h" 2>/dev/null)]"
bash "$S" --wait 30 --who holder18 -- sleep 2 & BG=$!
waitfor "[ -s '$H' ]"
bash "$S" --wait 30 --who lane-b --bulk -- true 2> "$T/e18h" & W1=$!
waitfor "[ \$(qcount) -ge 1 ]"
tk=$(ls "$Q" | head -n 1); grep -q '^who=lane-b class=bulk$' "$Q/$tk" 2>/dev/null && ok "18h: the bulk ticket names who and class" || bad "18h ticket: [$tk: $(cat "$Q/$tk" 2>/dev/null)]"
wait $W1 $BG; BG=""
grep -q 'waiting up to 30s (one heavy job per host, class=bulk)' "$T/e18h" && ok "18h: the waiting line says class=bulk" || bad "18h wait: $(cat "$T/e18h")"
HEAVY_RUN_SSH="$SB2/ssh" bash "$S" --host hz --who lane-b --bulk -- bash -c 'cat "$HOME/.cache/heavy-job.lock.holder" > "$0"' "$T/w18h" 2>/dev/null
grep -q '^who=lane-b .* class=bulk$' "$T/w18h" && ok "18h: --host passes --bulk to the host" || bad "18h host: $(cat "$T/w18h" 2>/dev/null)"
printf '#!/usr/bin/env bash\ncat "$HOME/.cache/heavy-job.lock.holder" > "$1"\n' > "$T/auto/perturb-r.sh"
HEAVY_RUN_SSH="$SB2/ssh" bash "$S" --host hz --who lane-b --normal -- bash "$T/auto/perturb-r.sh" "$T/w18n" 2>/dev/null
[ -s "$T/w18n" ] && ! grep -q 'class=' "$T/w18n" && ok "18h: --host passes --normal to the host" || bad "18h host normal: $(cat "$T/w18n" 2>/dev/null)"
unset HEAVY_RUN_LEADS

echo "heavy-run: $pass passed, $fail failed"
[ $fail -eq 0 ]
