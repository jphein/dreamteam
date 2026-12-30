#!/usr/bin/env bash
# heavy-run: (1) a unit's description says whether it WAITS or holds a slot, so `systemctl --user list-units 'heavy-run-*'`
# tells them apart (2026-12-29: 19 units listed "active running" on one host, 2 of them running their job); (2) --job NAME: a
# newer submission of the same lane, job and shard replaces an older one whose CMD has not started (exit 73).
# No real systemd, ssh or meter: systemd-run and systemctl are stubs, every lock is private. tests/perturb-heavy-run-state.sh
# holds the mutants.
set -uo pipefail
S="$(cd "$(dirname "$0")/.." && pwd)/scripts/heavy-run.sh"; pass=0; fail=0
ok()  { echo "PASS: $*"; pass=$((pass + 1)); }
bad() { echo "FAIL: $*"; fail=$((fail + 1)); }
if [ -z "${PART:-}" ]; then   # the two halves share nothing: side by side, each with its own directory
  O=$(mktemp -d "${XDG_RUNTIME_DIR:-$HOME/.cache}/test-heavy-run-state.XXXXXX") || { echo "FAIL: mktemp"; exit 1; }
  trap 'rm -rf -- "$O"' EXIT
  PART=1 bash "$0" > "$O/1" 2>&1 & p1=$!; PART=2 bash "$0" > "$O/2" 2>&1 & p2=$!
  wait "$p1"; r1=$?; wait "$p2"; r2=$?; cat "$O/1" "$O/2"
  awk '/^heavy-run-state part/ { p += $4; f += $6; n++ } END { printf "heavy-run-state: %d passed, %d failed\n", p, f; exit !(n == 2 && f == 0) }' "$O/1" "$O/2" && [ "$r1$r2" = 00 ]; exit
fi
T=$(mktemp -d "${XDG_RUNTIME_DIR:-$HOME/.cache}/test-heavy-run-state.XXXXXX") || { echo "FAIL: mktemp"; exit 1; }
trap '[ "$BASHPID" != "$$" ] || { touch "$T/rel" "$T/up" "$T/lrel"; wait 2>/dev/null; rm -rf -- "$T"; }' EXIT
export HOME="$T/home"; mkdir -p "$HOME/.cache" "$T/bin" "$T/cwd" "$T/logs"; cd "$T/cwd" || exit 1
printf '#!/bin/sh\nprintf "Type\\next4\\n"\n' > "$T/bin/df"
unset AGENT_MAIL_FROM ASK_WHO CLAUDECODE LANE LANE_TMP_BASE LANE_TMP_ALLOW_TMPFS HEAVY_RUN_HOST_SLOTS HEAVY_RUN_MAX_HOLD HEAVY_RUN_LANE_CAP HEAVY_RUN_UNIT
export HEAVY_RUN_SLOTS=1 HEAVY_RUN_MEM_FLOOR_MB=0 HEAVY_RUN_MAX_LOAD=0 HEAVY_RUN_MAX_PAYLOAD=0 HEAVY_RUN_QPOLL=1 HEAVY_RUN_QPOLL_MIN=1 \
  HEAVY_RUN_HOSTS=gate-host-x HEAVY_RUN_POLL=1 HEAVY_RUN_MIN_FREE_GB=0 HEAVY_RUN_CONFIG=/nonexistent/config.json HEAVY_RUN_JOBLOG="$T/jobs.log"
# systemd-run: logs each argument on a line, then runs the job in the background with only the unit's environment
cat > "$T/bin/systemd-run" <<'STUB'
#!/bin/bash
printf '%s\n' "$@" >> "$SDR_LOG"; envs=(); out=""; wd=""
while [ $# -gt 0 ]; do case "$1" in
  -E) envs+=("$2"); shift 2 ;;
  -p) case "$2" in StandardOutput=append:*) out=${2#StandardOutput=append:} ;; esac; shift 2 ;;
  --working-directory=*) wd=${1#--working-directory=}; shift ;;
  --) shift; break ;;
  *) shift ;;
esac; done
( cd "$wd" && setsid env -i HOME="$HOME" SCT_LOG="$SCT_LOG" SCT_FAIL="${SCT_FAIL:-}" "${envs[@]}" "$@" >> "$out" 2>&1 < /dev/null & )
STUB
# systemctl: one line per call; SCT_FAIL makes it fail as for a unit that is gone
printf '#!/bin/bash\n[ -z "${SCT_FAIL:-}" ] || { echo "Unit not found." >&2; exit 1; }\nprintf "%%s\\n" "$*" >> "$SCT_LOG"\n' > "$T/bin/systemctl"
# ssh: logs its last argument, runs nothing but answers a probe as free
printf '#!/bin/bash\nprintf "%%s\\n" "${@: -1}" >> "%s/ssh.log"\nexit 0\n' "$T" > "$T/bin/ssh"
# the meter: over the cap until $T/up exists
printf '#!/bin/bash\n[ -e "%s/up" ] && echo "payload=0 load=0.10 nproc=8" || echo "payload=0 load=99.00 nproc=8"\n' "$T" > "$T/bin/meter"
# sleep: the admission wait is never under 30 s (HEAVY_RUN_ADMIT_POLL); here that one sleep takes 0.5 s
printf '#!/bin/bash\ncase $1 in 30.*|29.*) exec /usr/bin/sleep 0.5 ;; esac\nexec /usr/bin/sleep "$@"\n' > "$T/bin/sleep"
chmod +x "$T"/bin/*; export PATH="$T/bin:$PATH" SDR_LOG="$T/sdr.log" SCT_LOG="$T/sct.log"
export HEAVY_RUN_SYSTEMD_RUN="$T/bin/systemd-run" HEAVY_RUN_SYSTEMCTL="$T/bin/systemctl" HEAVY_RUN_SSH="$T/bin/ssh" HEAVY_RUN_METER="$T/bin/meter"
waitfor() { local i; for i in $(seq 1 "${2:-200}"); do eval "$1" 2>/dev/null && return 0; sleep 0.05; done; return 1; }
ended() { waitfor "grep -q '^heavy-run: exit' '$T/logs/$1'" 300; }
n=0
case_() { n=$((n + 1)); L="$T/lock$n"; export HEAVY_RUN_LOCK="$L"; rm -f "$T/rel" "$T/up"; : > "$SDR_LOG"; : > "$SCT_LOG"; : > "$T/ssh.log"; }   # a lock of its own
hold() { bash "$S" --who holder --wait 30 "$@" -- bash -c 'while [ ! -e "$0" ]; do sleep 0.05; done' "$T/rel" 2>/dev/null & HP=$!; waitfor "[ -s '$L.holder' ]" || bad "the holder never took the slot"; }
lanehold() { rm -f "$T/lrel"; flock "$T/heavy-lane.$1.lock" bash -c 'while [ ! -e "$0" ]; do sleep 0.05; done' "$T/lrel" & LP=$!; waitfor "! flock -n '$T/heavy-lane.$1.lock' true"; }   # the lane lock, held until $T/lrel
inclaim() { waitfor "! flock -n '$L' true" && sleep 0.5; [ ! -e "$L.holder" ] || bad "$1: the run is past the lane lock"; }   # a run holds the slot and waits for its lane's lock
tickets() { ls "$L.queue" 2>/dev/null | wc -l; }
queued() { waitfor "[ \$(ls '$L.queue' | wc -l) -ge $1 ]" || bad "ticket $1 never appeared"; }

me=$(hostname -s 2>/dev/null || hostname)
if [ "$PART" = 1 ]; then
# ---- 1. the description
# 1a. a unit starts as WAITING, with who, class, job, shard, the submit time and CMD
case_; hold
bash "$S" --detach "$T/logs/a" --who 'lane a' --job pr-7 --shard 1/2 --wait 30 -- bash -c 'echo ran perturb $HEAVY_RUN_SHARD; cp "$0" "$1"' "$SCT_LOG" "$T/seen1" 2> "$T/e"; rc=$?
u=$(grep -oE 'heavy-run-lane_a-[0-9]+-[0-9]+\.service' "$T/e" | head -n 1); d=$(grep '^--description=' "$SDR_LOG")
[ $rc = 0 ] && [[ "$d" =~ ^--description=heavy-run\ WAITING\ \(no\ slot\)\ who=lane\ a\ class=heavy\ shard=1/2\ job=pr-7\ submitted=20[0-9T:+-]+\ cmd=bash\ -c\ echo\ ran\ perturb ]] \
  && ok "1a: a detached unit starts as WAITING, with who, class, shard, job, submit time and cmd" || bad "1a: rc $rc [$d] $(cat "$T/e")"
# 1b. a waiting unit is never called RUNNING; the slot taken, it is, before CMD starts
queued 1; sleep 1.5; [ ! -s "$SCT_LOG" ] && ok "1b: a unit waiting in line stays WAITING" || bad "1b: $(cat "$SCT_LOG")"
touch "$T/rel"; ended a
l="--user set-property --runtime $u Description=heavy-run RUNNING (slot 1/1 since "
grep -qF -- "$l" "$T/seen1" 2>/dev/null && ok "1c: the slot taken, the unit says RUNNING before CMD starts" || bad "1c: want [$l] have [$(cat "$T/seen1" 2>&1)]"
grep -qE 'RUNNING \(slot 1/1 since [0-9]{2}:[0-9]{2}\) who=lane a class=heavy shard=1/2 job=pr-7 submitted=20.* cmd=bash -c echo ran' "$SCT_LOG" \
  && ok "1d: RUNNING keeps who, class, shard, job, submit time and cmd" || bad "1d: $(cat "$SCT_LOG")"
[ "$(grep -c . "$SCT_LOG")" = 1 ] && ok "1e: no ADMITTING with the admission cap off: one change" || bad "1e: $(cat "$SCT_LOG")"
wait "$HP" 2>/dev/null
# 1f. over the admission cap: the unit says it holds a slot and has not started; then RUNNING
case_; HEAVY_RUN_MAX_LOAD=5 HEAVY_RUN_ADMIT_SETTLE=0 bash "$S" --detach "$T/logs/f" --who lf --wait 60 -- touch "$T/ranf" 2>/dev/null
waitfor "grep -q 'ADMITTING' '$SCT_LOG'" && grep -qF 'Description=heavy-run ADMITTING (holds slot 1/1, not started: load) who=lf class=heavy submitted=' "$SCT_LOG" && [ ! -e "$T/ranf" ] \
  && ok "1f: over the admission cap: ADMITTING, a slot held, CMD not started" || bad "1f: $(cat "$SCT_LOG") $(cat "$T/logs/f")"
touch "$T/up"; ended f; [ "$(sed -n 's/.*heavy-run \([A-Z]*\) .*/\1/p' "$SCT_LOG" | tr '\n' ' ')" = "ADMITTING RUNNING " ] && [ -e "$T/ranf" ] \
  && ok "1g: admitted: RUNNING" || bad "1g: $(cat "$SCT_LOG")"
# 1h. on a two-slot host the slot is named
case_; HEAVY_RUN_SLOTS=2 hold; HEAVY_RUN_SLOTS=2 bash "$S" --detach "$T/logs/h" --who lh --wait 30 -- true 2>/dev/null; ended h
grep -q 'RUNNING (slot 2/2 since ' "$SCT_LOG" && ok "1h: the second slot is named (2/2)" || bad "1h: $(cat "$SCT_LOG") $(cat "$T/logs/h")"
touch "$T/rel"; wait "$HP" 2>/dev/null
# 1i. the job never sees the unit's name, so a heavy-run inside it cannot rename the unit
printf '#!/bin/bash\necho "unit=[${HEAVY_RUN_UNIT:-none}]"; HEAVY_RUN_LOCK="%s" bash "%s" --who inner --wait 5 -- true\n' "$T/inner" "$S" > "$T/bin/inner"; chmod +x "$T/bin/inner"
case_; bash "$S" --detach "$T/logs/i" --who li --wait 30 -- "$T/bin/inner" 2>/dev/null; ended i
grep -qx 'unit=\[none\]' "$T/logs/i" && ! grep -q 'who=inner' "$SCT_LOG" && [ "$(grep -c . "$SCT_LOG")" = 1 ] \
  && ok "1i: the job does not get the unit's name, and a heavy-run inside it changes nothing" || bad "1i: $(cat "$T/logs/i") / $(cat "$SCT_LOG")"
# 1j. systemctl fails: said once, the job runs and keeps its status
case_; SCT_FAIL=1 bash "$S" --detach "$T/logs/j" --who lj --wait 30 -- bash -c 'exit 7' 2>/dev/null; ended j
grep -q '^heavy-run: exit 7 ' "$T/logs/j" && [ "$(grep -c 'cannot say so in the unit' "$T/logs/j")" = 1 ] \
  && ok "1j: a description that cannot be set is said, and the job's status stands (7)" || bad "1j: $(cat "$T/logs/j")"
# 1k. an attached run is no unit: nothing is renamed
case_; bash "$S" --who lk --wait 5 -- true 2>/dev/null; [ ! -s "$SCT_LOG" ] && ok "1k: an attached run calls no systemctl" || bad "1k: $(cat "$SCT_LOG")"
# 1l. a specifier or a control byte in CMD cannot reach the description
case_; bash "$S" --detach "$T/logs/l" --who ll --wait 5 -- printf $'%%h %s\n\e[1m' x 2>/dev/null; ended l
! grep '^--description=' "$SDR_LOG" | grep -q '%' && ! grep -q '%' "$SCT_LOG" && [ "$(grep -c . "$SCT_LOG")" = 1 ] \
  && ok "1l: no % and no line break in a description" || bad "1l: $(grep '^--desc' "$SDR_LOG") / $(cat -v "$SCT_LOG")"
# 1m. sent to another host, the unit here only relays: it says so and never says RUNNING
case_; bash "$S" --detach "$T/logs/m" --host far-host --dir /x --who lm --wait 5 -- true 2>/dev/null; ended m
grep -q 'Description=heavy-run RELAY (runs on far-host; ask its own list) who=lm ' "$SCT_LOG" && ! grep -q RUNNING "$SCT_LOG" \
  && ok "1m: a unit that sent its job to another host says RELAY and names the host" || bad "1m: $(cat "$SCT_LOG") $(cat "$T/logs/m")"
# 1n. --host that picks this host still says RUNNING
case_; bash "$S" --detach "$T/logs/n" --host "${me%%.*}" --who ln --wait 20 -- true 2>/dev/null; ended n
grep -q 'RUNNING (slot 1/1' "$SCT_LOG" && ! grep -q RELAY "$SCT_LOG" && ok "1n: --host naming this host: RUNNING here" || bad "1n: $(cat "$SCT_LOG") $(cat "$T/logs/n")"

# 1o. a slot held while another start of the lane holds the lane lock: the unit says it holds the slot; then RUNNING
case_; lanehold lo; bash "$S" --detach "$T/logs/o" --who lo --wait 30 -- true 2>/dev/null; inclaim 1o
grep -qF 'Description=heavy-run ADMITTING (holds slot 1/1, not started: lane lock) who=lo class=heavy submitted=' "$SCT_LOG" && ok "1o: waiting for the lane lock with a slot held: ADMITTING, and why" || bad "1o: $(cat "$SCT_LOG")"
touch "$T/lrel"; ended o; [ "$(sed -n 's/.*heavy-run \([A-Z]*\) .*/\1/p' "$SCT_LOG" | tr '\n' ' ')" = "ADMITTING RUNNING " ] && ok "1q: the lane lock free: RUNNING" || bad "1q: $(cat "$SCT_LOG")"
wait "$LP" 2>/dev/null
# 1p. ...and when the slot is let go there (the lane reached its cap meanwhile), it says WAITING again
case_; lanehold lp; sleep 60 & FP=$!; HEAVY_RUN_LANE_CAP=1 bash "$S" --detach "$T/logs/p1" --who lp --wait 30 -- true 2>/dev/null; inclaim 1p
echo "who=lp host=x class=heavy pid=$FP start=x" > "$L.2.holder"; touch "$T/lrel"; waitfor "grep -q 'the slot is let go' '$T/logs/p1'"; sleep 0.3
tail -n 1 "$SCT_LOG" | grep -qF 'Description=heavy-run WAITING (no slot) who=lp ' && ok "1p: the slot let go: WAITING again" || bad "1p: $(cat "$SCT_LOG") $(cat "$T/logs/p1")"
kill "$FP"; wait "$FP" "$LP" 2>/dev/null; rm -f "$L.2.holder"; ended p1
fi
if [ "$PART" = 2 ]; then
# ---- 2. --job NAME
sub() { local t=$1; shift; bash "$S" --wait 40 "$@" -- bash -c 'echo "$0" >> "$1"' "$t" "$L.ran" ${JARG:-} 2> "$T/err-$t" & eval "P_$t=\$!"; }
rc_of() { local v="P_$1" s=$SECONDS; wait "${!v}"; R=$?; E=$((SECONDS - s)); }   # sets R, and E: seconds waited (never in $( ): wait needs this shell's own child)
# A replaced run that only leaves at its own deadline (40 s here) ends 73 too, so the rows below also ask that it left early.
ran() { tr '\n' ' ' < "$L.ran" 2>/dev/null; }
# 2a. the first in line, blocked on the one slot, is replaced; so is a second; the newest runs
case_; hold; sub old --who w --job j; queued 1; sleep 1.2; sub mid --who w --job j; queued 2; sub new --who w --job j
rc_of old; r1=$R; e1=$E; rc_of mid; r2=$R; [ ! -e "$T/rel" ] && [ $((e1 + E)) -lt 20 ] && ok "2a: replaced waiters leave at once, while the slot is still held" || bad "2a: they left after ${e1}s and ${E}s"
touch "$T/rel"; rc_of new; [ "$r1 $r2 $R" = "73 73 0" ] && [ "$(ran)" = "new " ] && ok "2b: three submissions of one job: 73, 73, and only the newest runs" || bad "2b: $r1 $r2 $R ran [$(ran)]"
grep -qE '^heavy-run: superseded: a newer submission of job j by w is in line \(this one: 20[^)]*\); CMD not run$' "$T/err-old" && ok "2c: the replaced run says why" || bad "2c: $(cat "$T/err-old")"
[ "$(grep -c ' who=w .* exit=73 ' "$T/jobs.log")" = 2 ] && ok "2d: the job log records 73" || bad "2d: $(cat "$T/jobs.log")"
[ "$(tickets)" = 0 ] && ok "2e: no ticket is left behind" || bad "2e: $(ls "$L.queue")"
wait "$HP" 2>/dev/null
# 2f. another lane, another job, another shard, no job name: each stays in line and runs
case_; hold; sub base --who w --job j; queued 1; sub lane --who x --job j; sub jobb --who w --job k; JARG='perturb-$HEAVY_RUN_SHARD' sub shard --who w --job j --shard 1/2; sub none --who w; sub none2 --who w; queued 6
sleep 1.5; [ "$(tickets)" = 6 ] && ok "2f: another lane, job or shard, or no --job, replaces nothing" || bad "2f: $(tickets) tickets of 6"
touch "$T/rel"; rr=""; for x in base lane jobb shard none none2; do rc_of $x; rr="$rr$R "; done; [ "$rr" = "0 0 0 0 0 0 " ] && ok "2g: all six run" || bad "2g: $rr"
wait "$HP" 2>/dev/null
# 2h. a job that has started is never touched
case_; bash "$S" --who w --job j --wait 5 -- bash -c 'while [ ! -e "$0" ]; do sleep 0.05; done; echo first >> "$1"; exit 4' "$T/rel" "$L.ran" 2>/dev/null & P_first=$!
waitfor "[ -s '$L.holder' ]"; sub second --who w --job j; queued 1; sleep 1.5; kill -0 "$P_first" 2>/dev/null && [ "$(tickets)" = 1 ] && ok "2h: a running job is left alone, the newer one waits" || bad "2h: tickets $(tickets)"
touch "$T/rel"; rc_of first; r1=$R; rc_of second; [ "$r1 $R" = "4 0" ] && [ "$(ran)" = "first second " ] && ok "2i: both ran, in order, each with its own status" || bad "2i: $r1 $R [$(ran)]"
# 2j. a waiter with no slot in sight (under its memory floor) is replaced too, even after the newer one has come and gone
case_; export HEAVY_RUN_SMALL_LOCK="$L" HEAVY_RUN_LANE_HOSTS="${me%%.*}"; printf 'MemAvailable: 1024 kB\n' > "$T/mem"
export HEAVY_RUN_MEMINFO="$T/mem"
HEAVY_RUN_MEM_FLOOR_MB=9000 HEAVY_RUN_QPOLL=3 bash "$S" --small --who w --job j --wait 40 -- touch "$T/ran-mem" 2> "$T/err-mem" & P_mem=$!
waitfor "grep -q 'waiting for memory' '$T/err-mem'"; bash "$S" --small --who w --job j --wait 5 -- true 2>/dev/null; r1=$?
rc_of mem; [ "$r1 $R" = "0 73" ] && [ "$E" -lt 20 ] && [ ! -e "$T/ran-mem" ] && ok "2j: a memory waiter is replaced by a newer run that has already ended" || bad "2j: $r1 $R after ${E}s $(cat "$T/err-mem")"
unset HEAVY_RUN_MEMINFO HEAVY_RUN_SMALL_LOCK HEAVY_RUN_LANE_HOSTS
# 2k. a waiter at its lane's running cap is replaced
case_; export HEAVY_RUN_SLOTS=2 HEAVY_RUN_LANE_CAP=1
bash "$S" --who w --wait 5 -- bash -c 'while [ ! -e "$0" ]; do sleep 0.05; done' "$T/rel" 2>/dev/null & HP=$!; waitfor "[ -s '$L.holder' ]"
sub capd --who w --job j; waitfor "grep -q 'lane cap' '$T/err-capd'"; sub capn --who w --job j; rc_of capd; r1=$R; e1=$E; touch "$T/rel"; rc_of capn
[ "$r1 $R" = "73 0" ] && [ "$e1" -lt 20 ] && [ "$(ran)" = "capn " ] && ok "2k: a waiter at the lane cap is replaced" || bad "2k: $r1 $R [$(ran)], the older after ${e1}s"
export HEAVY_RUN_SLOTS=1; unset HEAVY_RUN_LANE_CAP; wait "$HP" 2>/dev/null
# 2l. a run that holds a slot but waits for load has not started: replaced, and its slot goes to the newer one
case_; export HEAVY_RUN_MAX_LOAD=5 HEAVY_RUN_ADMIT_SETTLE=0 HEAVY_RUN_ADMIT_LOCK="$T/admit"
sub adm --who w --job j; waitfor "grep -q ' admitting ' '$L.holder'"; sub admn --who w --job j; rc_of adm; r1=$R
waitfor "grep -q ' admitting ' '$L.holder'"; touch "$T/up"; rc_of admn
[ "$r1 $R" = "73 0" ] && [ "$(ran)" = "admn " ] && ok "2l: a run waiting for load gives its slot to the newer one" || bad "2l: $r1 $R [$(ran)] $(cat "$T/err-adm")"
export HEAVY_RUN_MAX_LOAD=0; unset HEAVY_RUN_ADMIT_SETTLE HEAVY_RUN_ADMIT_LOCK
# 2m. two slots: the same
case_; export HEAVY_RUN_SLOTS=2; hold; H1=$HP; bash "$S" --who h2 --wait 30 -- bash -c 'while [ ! -e "$0" ]; do sleep 0.05; done' "$T/rel" 2>/dev/null & H2=$!
waitfor "[ -s '$L.2.holder' ]"; sub two --who w --job j; queued 1; sub twon --who w --job j; rc_of two; r1=$R; touch "$T/rel"; rc_of twon
[ "$r1 $R" = "73 0" ] && [ "$(ran)" = "twon " ] && ok "2m: replaced on a two-slot host" || bad "2m: $r1 $R [$(ran)]"
export HEAVY_RUN_SLOTS=1; wait "$H1" "$H2" 2>/dev/null
# 2n. names that are not names, and --job where nothing is submitted: 22, CMD not run
case_; long=$(printf 'x%.0s' $(seq 1 65)); for j in "" "a b" "../x" $'a\nb' "-x" "$long"; do bash "$S" --job "$j" --wait 5 -- touch "$T/ran-n" 2>/dev/null; rc=$?
  [ $rc = 22 ] && [ ! -e "$T/ran-n" ] && ok "2n: --job $(printf '%q' "${j:0:12}") refused (22)" || bad "2n: rc $rc for $(printf '%q' "$j")"; done
for o in --probe --queue; do bash "$S" $o --job j 2>/dev/null; rc=$?; [ $rc = 22 ] && ok "2o: --job with $o is 22" || bad "2o: $o rc $rc"; done
# 2p. the name goes with the run: into a unit, over ssh, and under the session cap
case_; bash "$S" --detach "$T/logs/p" --who w --job pr-9 --wait 5 -- true 2>/dev/null; ended p
grep -A1 -x -- '--job' "$SDR_LOG" | grep -qx 'pr-9' && ok "2p: --detach carries --job" || bad "2p: $(tr '\n' ' ' < "$SDR_LOG")"
bash "$S" --host far-host --dir /x --who w --job pr-9 --wait 5 -- true 2>/dev/null; grep -q -- '--who w .*--job pr-9 --' "$T/ssh.log" && ok "2q: --host carries --job" || bad "2q: $(cat "$T/ssh.log")"
hold; CLAUDECODE=1 HEAVY_RUN_ATTACHED_MAX=30 bash "$S" --who w --job pr-9 --wait 20 -- touch "$T/ran-cc" 2>/dev/null & P_cc=$!; queued 1; sub ccn --who w --job pr-9; rc_of cc; r1=$R; touch "$T/rel"; rc_of ccn
[ "$r1 $R" = "73 0" ] && [ ! -e "$T/ran-cc" ] && ok "2r: a run under the session cap carries --job (73)" || bad "2r: $r1 $R"
wait "$HP" 2>/dev/null
# 2u. the first in line stands blocked on the lock (a long poll) when the newer one comes, then wins the lock: it gives it up
case_; hold; HEAVY_RUN_POLL=30 sub blk --who w --job j; queued 1; sleep 2.5; sub blkn --who w --job j; queued 2; sleep 0.3; touch "$T/rel"; rc_of blk; r1=$R; rc_of blkn
[ "$r1 $R" = "73 0" ] && [ "$(ran)" = "blkn " ] && ok "2u: a slot won after the newer one came is given up" || bad "2u: $r1 $R [$(ran)]"
wait "$HP" 2>/dev/null
# 2z. the same with the lane lock held: the slot is given up at once, not after the wait for that lock (up to 30 s)
case_; hold; lanehold w; HEAVY_RUN_POLL=30 sub zb --who w --job j; queued 1; sleep 2.5; sub zbn --who w --job j; queued 2; sleep 0.3; touch "$T/rel"; rc_of zb; r1=$R; e1=$E; touch "$T/lrel"; rc_of zbn
[ "$r1 $R" = "73 0" ] && [ "$e1" -lt 15 ] && [ "$(ran)" = "zbn " ] && ok "2z: a slot won after the newer one came does not wait for the lane lock" || bad "2z: $r1 $R [$(ran)], the older after ${e1}s"
wait "$HP" "$LP" 2>/dev/null
# 2w. the newer one comes while the older holds the slot and waits for the lane lock: the older gives the slot up once it has that lock
case_; lanehold w; sub ll --who w --job j; inclaim 2w; sub lln --who w --job j; queued 1; sleep 0.3; touch "$T/lrel"; rc_of ll; r1=$R; rc_of lln
[ "$r1 $R" = "73 0" ] && [ "$(ran)" = "lln " ] && [ ! -e "$L.holder" ] && ok "2w: replaced while it waited for the lane lock: 73, only the newer one runs" || bad "2w: $r1 $R [$(ran)] $(cat "$T/err-ll")"
wait "$LP" 2>/dev/null
# 2x. replaced during that wait, then at its lane's cap with its own deadline past: 73 (do not submit again), never 75
case_; lanehold w; sleep 60 & FP=$!; HEAVY_RUN_LANE_CAP=1 sub dl --who w --job j --wait 3; inclaim 2x; sub dln --who w --job j; queued 1
echo "who=w host=x class=heavy pid=$FP start=x" > "$L.2.holder"; sleep 3; touch "$T/lrel"; rc_of dl; r1=$R; kill "$FP"; wait "$FP" "$LP" 2>/dev/null; rm -f "$L.2.holder"; rc_of dln
[ "$r1 $R" = "73 0" ] && [ "$(ran)" = "dln " ] && grep -q superseded "$T/err-dl" && ok "2x: replaced and out of time: 73, not 75" || bad "2x: $r1 $R [$(ran)] $(cat "$T/err-dl")"
# 2x2. the same where the slot goes to the lead's next mark (#823): nx, first in line, wins the slot, finds the mark on nm and waits
# for the queue lock, held here, to hand the slot over. In that wait it is replaced and its deadline passes: 73, not that branch's 75.
# The record is written by hand, as a newer submission would write it: a real one needs the queue lock too, so it cannot land there.
case_; hold; t0=$SECONDS; HEAVY_RUN_POLL=30 sub nx --who w --job j --wait 16; queued 1; HEAVY_RUN_QPOLL=20 sub nm --who m; queued 2
waitfor "grep -q 'waiting up to' '$T/err-nx'"; m=$(grep -l '^who=m ' "$L.queue"/*); m=${m##*/}
while [ $((SECONDS - t0)) -lt 10 ]; do sleep 0.2; done
printf 'ticket=%s who=m by=lead@t at=x reason=deploy\n' "$m" > "$L.next"
rm -f "$T/qrel"; flock "$L.queue.lock" bash -c 'while [ ! -e "$0" ]; do sleep 0.05; done' "$T/qrel" & QP=$!; waitfor "! flock -n '$L.queue.lock' true"
touch "$T/rel"; waitfor "grep -q 'next mark came while this job took the slot' '$T/err-nx'"; for f in "$L.jobs"/*; do printf '%s\n' "$m" > "$f"; done
while [ $((SECONDS - t0)) -lt 19 ]; do sleep 0.2; done; touch "$T/qrel"; rc_of nx; r1=$R; rc_of nm; wait "$HP" "$QP" 2>/dev/null
[ "$r1 $R" = "73 0" ] && [ "$(ran)" = "nm " ] && grep -q "the slot went to the lead's next mark; not acquired" "$T/err-nx" && grep -q superseded "$T/err-nx" \
  && ok "2x2: replaced and out of time as its slot went to the lead's next mark: 73, not 75; the marked one runs" || bad "2x2: $r1 $R [$(ran)] $(cat "$T/err-nx")"
# 2y. a job that ran and itself exited 75 keeps its 75, though a newer one waits
case_; bash "$S" --who w --job j --wait 5 -- bash -c 'while [ ! -e "$0" ]; do sleep 0.05; done; exit 75' "$T/rel" 2>/dev/null & P_own=$!
waitfor "[ -s '$L.holder' ]"; sub ownn --who w --job j; queued 1; touch "$T/rel"; rc_of own; r1=$R; rc_of ownn
[ "$r1 $R" = "75 0" ] && ok "2y: a job's own 75 stays 75" || bad "2y: $r1 $R"
# 2s. the record of the newest submission is a plain file of ours: a link there is not written through, and the run goes on
case_; ln -s "$T/elsewhere" "$L.jobs"; bash "$S" --who w --job j --wait 5 -- true 2> "$T/e"; rc=$?
[ $rc = 0 ] && [ ! -e "$T/elsewhere" ] && grep -q 'cannot record --job j' "$T/e" && ok "2s: a link at the record's place is not followed; the job runs, and it is said" || bad "2s: rc $rc $(cat "$T/e")"
case_; mkdir "$T/realdir"; ln -s "$T/realdir" "$L.jobs"; bash "$S" --who w --job j --wait 5 -- true 2> "$T/e"; rc=$?
[ $rc = 0 ] && [ -z "$(ls -A "$T/realdir")" ] && grep -q 'cannot record --job j' "$T/e" && ok "2v: nor is a link to a real directory written into" || bad "2v: rc $rc $(ls "$T/realdir") $(cat "$T/e")"
# 2t. old records go: one not written for 7 days is removed by the next submission, a fresh one stays
case_; mkdir -p "$L.jobs"; a=$(printf 'a%.0s' $(seq 1 64)); b=$(printf 'b%.0s' $(seq 1 64)); : > "$L.jobs/$a"; : > "$L.jobs/$b"; : > "$L.jobs/notes.txt"; touch -d '8 days ago' "$L.jobs/$a" "$L.jobs/notes.txt"
bash "$S" --who w --job j --wait 5 -- true 2>/dev/null; [ ! -e "$L.jobs/$a" ] && [ -e "$L.jobs/$b" ] && [ -e "$L.jobs/notes.txt" ] && ok "2t: a record 8 days old is removed, a fresh one and a file that is no record stay" || bad "2t: $(ls "$L.jobs")"

fi
echo "heavy-run-state part $PART: $pass passed, $fail failed"
[ $fail -eq 0 ]
