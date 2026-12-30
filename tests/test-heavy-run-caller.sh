#!/usr/bin/env bash
# dreamteam - tests/test-heavy-run-caller.sh: a run whose ssh caller is gone ends (scripts/heavy-run.sh, THE CALLER).
# sshd does not signal a command without a terminal when its client goes away: the waiter stayed in the far host's queue and later
# ran a stale head. Pinned: a queued run leaves the queue and its CMD never runs; a running job is ended and the slot is free; a
# caller that is only silent (its host sleeps) counts as gone after a limit, one that cannot be read never does; the same for
# "ssh HOST heavy-run.sh --attached"; a run nobody holds that way is left alone, and so is a job whose caller is there.
# So does a caller whose ssh config shares connections, and a --detach unit when it is stopped; a unit is never ended for silence.
# Hermetic: the stub ssh becomes a process named sshd-session with the far command as its child, as sshd does; `ss` is a stub;
# locks and HOME are temp files. The groups run side by side.   Run standalone:  bash tests/test-heavy-run-caller.sh
set -uo pipefail
R="$(cd "$(dirname "$0")/.." && pwd)"; S="$R/scripts/heavy-run.sh"
T=$(mktemp -d "${XDG_RUNTIME_DIR:-$HOME/.cache}/test-hr-caller.XXXXXX") || { echo "FAIL: mktemp"; exit 1; }
cleanup() { [ "$BASHPID" = "$$" ] || return 0; pkill -KILL -f "$T/" 2>/dev/null; rm -rf -- "$T"; }
trap cleanup EXIT
ok()  { echo "PASS: $*"; }
bad() { echo "FAIL: $*"; }
is()  { if [ "$2" = "$3" ]; then ok "$1"; else bad "$1 (got: $(printf '%s' "$2" | tr '\n' '|' | head -c 300))"; fi; }
unset CLAUDECODE AGENT_MAIL_FROM ASK_WHO LANE LANE_TMP_BASE LANE_TMP_ALLOW_TMPFS SSH_CONNECTION HEAVY_RUN_LOCK HEAVY_RUN_JOBLOG
unset HEAVY_RUN_HOST_SLOTS HEAVY_RUN_MAX_HOLD HEAVY_RUN_LANE_CAP HEAVY_RUN_CALLER HEAVY_RUN_CALLER_SILENT
export HEAVY_RUN_SLOTS=1 HEAVY_RUN_MEM_FLOOR_MB=0 HEAVY_RUN_MAX_LOAD=0 HEAVY_RUN_MAX_PAYLOAD=0 HEAVY_RUN_QPOLL=2 HEAVY_RUN_QPOLL_MIN=1
export HEAVY_RUN_MIN_FREE_GB=0 HEAVY_RUN_CONFIG=/nonexistent/config.json HEAVY_RUN_HOSTS="ha" HEAVY_RUN_CALLER_POLL=1
mkdir -p "$T/bin"; printf '#!/bin/sh\nprintf "Type\\next4\\n"\n' > "$T/bin/df"
cat > "$T/bin/sshd-session" <<'EOF'
#!/bin/bash
export SSH_CONNECTION="192.0.2.7 50022 192.0.2.9 22"
unset HEAVY_RUN_CALLER HEAVY_RUN_CALLER_SILENT   # ssh carries no environment
bash -c "$1"; exit $?
EOF
cat > "$T/bin/ssh" <<'EOF'
#!/bin/bash
printf '%s\n' "$*" >> "$SSHLOG"
own=${SHARED:+no}   # SHARED: the caller's config shares connections, so the far process belongs to a master that stays
while [ "${1:-}" = -o ]; do [ "$2" != ControlPath=none ] || own=""; shift 2; done
shift; [ -n "$own" ] || exec "$(dirname "$0")/sshd-session" "$*"
setsid "$(dirname "$0")/sshd-session" "$*" & wait $!
EOF
cat > "$T/bin/systemd-run" <<'EOF'
#!/bin/bash
# the unit: a session of its own with the -E variables; its pid in $HOME/unit.pid
while [ $# -gt 0 ]; do case $1 in -E) export "$2"; shift 2 ;; -p) shift 2 ;; --) shift; break ;; *) shift ;; esac; done
setsid "$@" > "$HOME/unit.log" 2>&1 & echo $! > "$HOME/unit.pid"
EOF
chmod +x "$T/bin/"*
export PATH="$T/bin:$PATH" HEAVY_RUN_SSH="$T/bin/ssh" HEAVY_RUN_SYSTEMD_RUN="$T/bin/systemd-run"
until_() { local i; for i in $(seq 1 "${2:-120}"); do eval "$1" && return 0; sleep 0.1; done; return 1; }
world() { W="$T/$1"; mkdir -p "$W/.cache" "$W/.local/bin"; export HOME="$W" SSHLOG="$W/ssh.log"; LK="$W/.cache/heavy-job.lock"; cd "$W" || exit 1; }
tickets() { find "$LK".queue* -type f -name '0*' 2>/dev/null | wc -l; }
queued() { flock "$LK" sleep 60 & LP=$!; until_ '! flock -n "$LK" true'; }            # another job holds the slot
unlock() { pkill -P "$LP"; kill "$LP" 2>/dev/null; wait "$LP" 2>/dev/null; }
JOB='echo $$ > "$0.pid"; sleep 301 & echo $! >> "$0.pid"; wait'                        # a job with a child of its own
up() { local p; for p in $(cat "$1.pid" 2>/dev/null); do [ -d "/proc/$p" ] && printf up; done; }

g_queue() {   # a waiter whose caller is killed
  world queue; queued
  bash "$S" --host ha -- touch "$W/ran" 2> /dev/null & c=$!
  until_ '[ "$(tickets)" = 1 ]'; is "(control: it is in the far queue)" "$(tickets)" 1
  sleep 2.5; is "a waiter whose caller is there stays in line" "$(tickets)" 1
  kill -KILL "$c"; until_ '[ "$(tickets)" = 0 ]' 60; is "its caller is killed: it leaves the queue" "$(tickets)" 0
  is "with a line in the job record" "$(grep -c 'exit=143' "$W/.local/state/heavy-run/jobs.log" 2>/dev/null)" 1
  unlock; sleep 3; [ ! -e "$W/ran" ] && ok "the slot frees later: CMD never runs" || bad "the slot frees later: CMD ran without its caller"
}
g_run() {   # a running job whose caller is killed
  world run; bash "$S" --host ha -- bash -c "$JOB" "$W/job" 2> /dev/null & c=$!
  until_ '[ "$(wc -l < "$W/job.pid" 2>/dev/null)" = 2 ]'; kill -KILL "$c"
  until_ '[ -z "$(up "$W/job")" ]' 80; is "a running job whose caller is killed is ended, its child too" "$(up "$W/job")" ""
  until_ 'flock -n "$LK" true' 30; flock -n "$LK" true && ok "and the slot is free" || bad "and the slot is free"
  is "with its status in the job record" "$(grep -cE 'exit=(143|124)' "$W/.local/state/heavy-run/jobs.log" 2>/dev/null)" 1
}
g_there() {   # the caller is there: nothing changes
  world there; o=$(HEAVY_RUN_CALLER_SILENT=50 bash "$S" --host ha -- bash -c 'sleep 3.5; echo "out:${HEAVY_RUN_CALLER-unset}${HEAVY_RUN_CALLER_SILENT-unset}"; exit 7' 2> "$W/err"); rc=$?
  is "a caller that stays gets its job's status and output; the job does not see the marker or the limit" "$rc $o" "7 out:unsetunset"
  grep -q 'ServerAliveInterval=30' "$SSHLOG" && ok "the caller's ssh sends a sign of life" || bad "the caller's ssh sends a sign of life"
}
g_shared() {   # the caller's ssh config shares connections (ControlMaster) and a master is open
  world shared; SHARED=1 bash "$S" --host ha -- bash -c "$JOB" "$W/job" 2> /dev/null & c=$!
  until_ '[ "$(wc -l < "$W/job.pid" 2>/dev/null)" = 2 ]'; kill -KILL "$c"
  until_ '[ -z "$(up "$W/job")" ]' 80; is "a killed caller that shares connections: its job is ended" "$(up "$W/job")" ""
  is "the run's ssh opens no shared connection and uses none" "$(grep 'heavy-run.sh' "$SSHLOG" | grep -v -- --probe | grep -c -- '-o ControlMaster=no -o ControlPath=none')" 1
}
detach() {   # detach <name> <ms>: a --detach unit here holds a job on another host; the connection has been silent for that long
  world "$1"; printf '#!/bin/sh\n[ "$(wc -l < "$HOME/job.pid")" = 2 ] || exit 1\necho " cubic lastsnd:9 lastrcv:%s lastack:%s pacing"\n' "$2" "$2" > "$W/.local/bin/ss"; chmod +x "$W/.local/bin/ss"
  bash "$S" --detach "$W/log" --host ha -- bash -c "$JOB" "$W/job" 2> /dev/null
  until_ '[ "$(wc -l < "$W/job.pid" 2>/dev/null)" = 2 ]'
}
stopunit() { pkill -KILL -s "$(cat "$W/unit.pid")" -x sshd-session; }   # the unit's ssh ends, and sshd's process with it (one process here)
g_unit() { unset HEAVY_RUN_CALLER_SILENT; detach unit 9000000; sleep 4; is "a --detach unit is not ended for a silent connection" "$(up "$W/job")" upup
  stopunit; until_ '[ -z "$(up "$W/job")" ]' 80; is "the unit is stopped: its job on the other host ends" "$(up "$W/job")" ""; }
g_unitlimit() { export HEAVY_RUN_CALLER_SILENT=60; detach unitlimit 90000; until_ '[ -z "$(up "$W/job")" ]' 80; is "a limit set for the unit counts" "$(up "$W/job")" ""; }
g_none() { export HEAVY_RUN_CALLER=none; detach none 9000000; stopunit; sleep 4; is "HEAVY_RUN_CALLER=none: the unit is stopped, its job runs on" "$(up "$W/job")" upup; }
g_nonehost() { export HEAVY_RUN_CALLER=none; world nonehost; bash "$S" --host ha -- bash -c "$JOB" "$W/job" 2> /dev/null & c=$!
  until_ '[ "$(wc -l < "$W/job.pid" 2>/dev/null)" = 2 ]'; kill -KILL "$c"; sleep 4; is "and so with --host alone" "$(up "$W/job")" upup; }
g_nonehand() { hand nonehand --attached "env HEAVY_RUN_CALLER=none"; is "and so typed by hand" "$st" runs; }
g_left() {   # the connection outlives the run (a script or a shell on the far side): nothing of the run is left behind
  world left; "$T/bin/ssh" ha "bash $S --attached -- bash -c 'sleep 2' $W/job; echo over > $W/over; sleep 60" > /dev/null 2>&1 & c=$!
  until_ '[ -n "$(pgrep -f "[h]eavy-run.sh --attached.*$W/job")" ]' && until_ '[ -e "$W/over" ]' && ok "(control: the check sees the run)" || bad "(control: the check sees the run)"
  until_ '[ -z "$(pgrep -f "^bash [^ ]*heavy-run.sh --attached.*$W/job")" ]' 40
  is "its look at the caller ends with it" "$(pgrep -f "^bash [^ ]*heavy-run.sh --attached.*$W/job" | wc -l)" 0
}
g_early() {   # the caller went away before the far run began
  world early
  bash -c '( sleep 0.6; exec env HEAVY_RUN_CALLER=ssh SSH_CONNECTION="192.0.2.7 50022 192.0.2.9 22" bash "$0" -- touch "$1/ran" ) & sleep 0.2' "$S" "$W" > /dev/null 2>&1
  until_ '[ -s "$W/.local/state/heavy-run/jobs.log" ]' 200   # the run's own record: however it ended, it has ended
  is "a caller gone before the start: CMD never runs" "$(grep -oE 'exit=[0-9]+' "$W/.local/state/heavy-run/jobs.log" 2>/dev/null) $(ls "$W/ran" 2>/dev/null)" "exit=143 "
}
silent() {   # silent <name> <what ss prints> <seconds>: once the job runs; "ended" or "runs" after a few looks
  world "$1"; printf '#!/bin/sh\nprintf "%%s\\n" "$*" > "$HOME/ss.args"\n[ "$(wc -l < "$HOME/job.pid")" = 2 ] || exit 1\n%s\n' "$2" > "$W/.local/bin/ss"; chmod +x "$W/.local/bin/ss"
  HEAVY_RUN_CALLER_SILENT=$3 bash "$S" --host ha -- bash -c "$JOB" "$W/job" 2> "$W/err" & c=$!
  until_ '[ "$(wc -l < "$W/job.pid" 2>/dev/null)" = 2 ]' || { st="not started"; return; }; until_ '[ -z "$(up "$W/job")" ]' 45 && st=ended || st=runs
}
g_silent() { silent silent 'echo " cubic lastsnd:9 lastrcv:90000 lastack:80000 pacing"' 60; is "a caller silent for longer than the limit is gone" "$st" ended
  until_ 'grep -q "silent for 60s" "$W/err"' 30; is "and is told why, should it wake" "$(grep -c 'silent for 60s' "$W/err")" 1
  is "its connection is the one looked at" "$(cat "$W/ss.args")" "-tniH state established sport = :22 and dst = 192.0.2.7 and dport = :50022"; }
g_acks() { silent acks 'echo " cubic lastsnd:9 lastrcv:90000 lastack:20 pacing"' 60; is "a caller that still answers is there" "$st" runs; }
g_noss() { silent noss 'exit 1' 60; is "a connection that cannot be read ends nothing" "$st" runs; }
g_off() { silent off 'echo " cubic lastsnd:9 lastrcv:9000000 lastack:9000000 pacing"' 0; is "limit 0 turns the silence rule off" "$st" runs; }
hand() {   # hand <name> <options> [<prefix>]: typed by hand, ssh HOST heavy-run.sh …; the caller is killed
  world "$1"; "$T/bin/ssh" ha "exec ${3:-} bash $S $2 -- bash -c '$JOB' $W/job" > /dev/null 2>&1 & c=$!
  until_ '[ "$(wc -l < "$W/job.pid" 2>/dev/null)" = 2 ]'; kill -KILL "$c"; until_ '[ -z "$(up "$W/job")" ]' 60 && st=ended || st=runs
}
g_hand() { hand hand --attached; is "ssh HOST heavy-run.sh --attached: ended with its caller" "$st" ended; }
g_plain() { hand plain ""; is "without --attached it runs on, as before" "$st" runs; }
g_nohup() { hand nohup --attached nohup; is "under nohup it was told to outlive its caller" "$st" runs; }
g_local() {   # --attached under a parent that is no sshd: SSH_CONNECTION alone (a tmux session begun over ssh) is no caller
  world local; SSH_CONNECTION="192.0.2.7 50022 192.0.2.9 22" bash -c 'bash "$0" --attached -- bash -c "$1" "$2"; :' "$S" "$JOB" "$W/job" > /dev/null 2>&1 & c=$!
  until_ '[ "$(wc -l < "$W/job.pid" 2>/dev/null)" = 2 ]'; kill -KILL "$c"; sleep 3; is "SSH_CONNECTION with no sshd above it is no caller" "$(up "$W/job")" upup
}
g_long() { hand long "--long --attached"; is "a long job, which has no cap and so no group of its own: its child ends too" "$st" ended; }
n=0; for g in ${ONLY:-queue run there left early silent acks noss off hand plain nohup local long shared unit unitlimit none nonehost nonehand}; do n=$((n + 1)); ( "g_$g" > "$T/$g.res" 2>&1 ) & done; wait
cat "$T"/*.res | grep -E '^(PASS|FAIL): '
p=$(cat "$T"/*.res | grep -c '^PASS: '); f=$(cat "$T"/*.res | grep -c '^FAIL: ')
echo "heavy-run caller: $p passed, $f failed"
[ "$f" = 0 ] && [ "$p" -ge "$n" ]
