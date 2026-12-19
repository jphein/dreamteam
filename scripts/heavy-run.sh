#!/usr/bin/env bash
# heavy-run.sh: run one heavy job (a full test suite, a mutant run, a build) on this host only when no other lane's
# heavy job is running (Sen 2026-12-15 00:24). Two full suites at once on serialhub turned a timing test red
# (realmwatch #653 run 1, 905 s under double load; it passed 5/5 alone); a per-lane lock queued only that lane's own runs.
#
#   heavy-run.sh [--wait SECS] [--timeout SECS] [--who NAME] -- CMD [ARG...]
#   heavy-run.sh --probe      is this host free for a heavy job? 0 free (no live run queued, the lock free) · 75 busy
#                             (the line says who); takes no ticket, runs nothing. For a host picker (--host auto).
#
# One flock on one path per host (HEAVY_RUN_LOCK, default ~/.cache/heavy-job.lock). Free: CMD runs at once. Held:
# it says who holds it (lane, host, pid, start time, working dir, command), waits up to SECS (default 2700 = 45 min;
# 0 = do not wait), and says again whenever the holder changes. Not acquired in time: exit 75, CMD never ran.
# Otherwise the exit status is CMD's own. Waiters are served first come, first served through a ticket queue
# (LOCK.queue/, below): a run never takes the lock while an earlier live run is still waiting for it. A heavy-run
# older than the queue still shares the lock (one job at a time holds) but does not wait its turn.
#
# Only this wrapper holds the lock; CMD runs with fd 9 closed. A job that leaves a process behind (a test suite's
# stray `sleep infinity`, measured on serialhub 2026-12-15: it held the host for 45+ min after its suite ended) can
# never keep the host locked. The trade-off: if this wrapper itself is killed, the lock frees while CMD may still run.
# The holder file (LOCK.holder) is for people to read, never trusted for a decision: the flock alone decides.
# NAME: --who, else AGENT_MAIL_FROM, else ASK_WHO, else the login user.
# Exit: CMD's status · 124 the job ran past --timeout and was killed (said on stderr: TIMEOUT) · 75 CMD never ran (not
# acquired in time; with --host, also no usable host, or a host whose copy has no --timeout) · 22 usage (also a lock
# path that is a symlink or not a regular file, or a queue path that is a symlink or not a directory) · 128+N a stop
# (signal N) that came before the job started: CMD never ran. A CMD that exits 124 itself is told apart by the TIMEOUT
# line, which only this wrapper prints. 75 is kept for "never ran": a CMD that ran and exited 75 is reported as 1, and
# a line says so (dreamteam#520 r1: a caller retrying on 75 would run it twice).
#
# --timeout SECS, the step timeout (Flow 140dd8ea; palace-daemon#405, 2026-12-17: one deliberate break hung for 79 min
# and held a lane host). Else HEAVY_RUN_TIMEOUT, else 7200 (2 h); 0 = no limit. The clock starts when the job starts
# (after the wait for the lock). Past it, the job's whole process group gets TERM, then KILL after
# HEAVY_RUN_KILL_GRACE seconds (default 10), and the exit is 124 with a TIMEOUT line on stderr: a hang is a result
# (for a break or mutant run: RED, named as a timeout), never a host held. With a limit the job runs in its own process
# group (stdin from /dev/null when it is a terminal), and THE JOB IS THAT GROUP (dreamteam#520 r1): the lock is held
# and the clock runs until every process in it has ended, not only CMD itself. CMD's status is the exit when the group
# empties inside the limit; what CMD leaves running in its group holds the host until it ends or the limit kills it
# (124, and the TIMEOUT line says CMD had exited). A process that leaves the group (setsid, a daemon) is beyond the
# kill and the lock: that is the limit of a process group, and nothing here claims more.
# A stop sent to this wrapper (TERM, INT or HUP) goes to the job's group as that same signal, and the wrapper still
# waits for the group; what the job does with it (a handler, an ignore) is the job's. A stop that comes before the job
# has started is held, and CMD is then never started (128+N). A signal this wrapper inherited as ignored (nohup
# ignores HUP; a non-interactive shell's `cmd &` ignores INT) cannot be trapped by bash, so it is not forwarded.
# Env: HEAVY_RUN_LOCK, HEAVY_RUN_POLL (seconds per flock wait, default 60), HEAVY_RUN_QPOLL (seconds between queue
# checks while others are ahead, default 2), HEAVY_RUN_TIMEOUT and HEAVY_RUN_KILL_GRACE (above).
#   heavy-run.sh --caps   prints "timeout" (this copy has --timeout); for --host, which refuses a copy without it.
#
#   heavy-run.sh --host auto|HOST [--dir DIR] [--wait SECS] [--timeout SECS] [--who NAME] -- CMD [ARG...]
#   heavy-run.sh --detach LOG [any of the above] -- CMD [ARG...]
#
# DETACHED, or capped (friction ffbb05b, 2026-12-19): under memory pressure Claude Code reaps a session's
# background shells, and every gate that ran as one died with it (the lead's watches, a lane's mutant run, two gpu0
# ssh gates). --detach LOG starts this same run (its --host/--dir/--wait/--timeout/--who) as a transient user unit
# (systemd-run --user --collect, unit heavy-run-<who>-<epoch>-<pid>), stdout and stderr appended to LOG (an absolute
# path in an existing directory), and returns at once: 0 with the unit's name, or 75 when systemd-run could not
# start it (CMD not run). The unit gets PATH and every HEAVY_RUN_* variable, nothing else of the caller's
# environment; LOG's last line is `heavy-run: exit N at <time>`, N the run's own status. The unit belongs to the user
# manager, not to the session, so the session's reaper cannot reach it (needs lingering for a run that must outlive
# the login; serialhub and gpu0 linger). An ATTACHED run inside a Claude Code session (CLAUDECODE set) is stopped
# after HEAVY_RUN_ATTACHED_MAX seconds (default 60; the queue wait counts) with exit 124 and a line saying to run it
# with --detach LOG; --attached lifts the limit for a caller that is not reaped (a script, a unit, a person's shell
# under Claude Code that knows better). The cap keys on CLAUDECODE, not on the host: the reaper belongs to the
# session, wherever it calls from, and a session on familiar or katana is reaped the same as one on a lane host.
# Outside a Claude Code session nothing changes. --probe is never limited. A capped run sets HEAVY_RUN_CAPPED=1 for
# what it starts, and a run that finds it set is not capped again: the outer limit already bounds it, and a copy
# that ignored --attached could otherwise cap itself again and again, each in a new process group.
#
# --host runs the job on a lane host instead of here (Sen 2026-12-15 05:10, Flow 2c575e47: serialhub, gpu0, gpu1).
# `auto` looks at the hosts in HEAVY_RUN_HOSTS (default "serialhub gpu0 gpu1"), in that order, and takes the FIRST
# that its own `heavy-run.sh --probe` calls free (no live run queued, the lock free); when none is free it waits (up to
# SECS) on the first that is reachable and busy, in that host's queue. A host that does not answer over ssh, has no DIR,
# has no copy of this script at the same path (HEAVY_RUN_REMOTE_SCRIPT overrides) or a copy that refuses --probe (older
# than the queue) is skipped and said. The choice is a look, not a claim: the job itself queues and takes the lock on the
# chosen host with this same script, so two jobs never run at once on one host, and a host taken between the look and
# the run only means a wait there. DIR defaults to the current directory; it must exist on the chosen host (a synced tree lags, so
# a gate runs from a clone at the PR head). On the host the job runs in DIR with ~/.local/bin and the mise shims first
# on PATH (go, node, uv). This host in the list is run here, without ssh. No host usable: 75, CMD never ran. The exit
# status is otherwise the remote job's; 255 can also be ssh's own. The remote login shell must be bash (%q quoting).
set -uo pipefail

usage() { echo "usage: heavy-run.sh [--detach LOG | --attached] [--host auto|HOST [--dir DIR]] [--wait SECS] [--timeout SECS] [--who NAME] -- CMD [ARG...]  |  heavy-run.sh --probe" >&2; exit 22; }
clean() { printf '%s' "$1" | LC_ALL=C tr -c '[:print:]' '?' | head -c "${2:-200}"; }   # printf: a here-string adds a newline

WAIT=2700; PROBE=0   # never from the environment
TIMEOUT=${HEAVY_RUN_TIMEOUT:-7200}
WHO="${AGENT_MAIL_FROM:-${ASK_WHO:-${USER:-$(id -un)}}}"
HOST=""; DIR=""; DIRSET=0; DETACH=""; ATTACHED=0
while [ $# -gt 0 ]; do
  case "$1" in
    --wait) [ $# -ge 2 ] || usage; WAIT=$2; shift 2 ;;
    --timeout) [ $# -ge 2 ] || usage; TIMEOUT=$2; shift 2 ;;
    --who)  [ $# -ge 2 ] || usage; WHO=$2; shift 2 ;;
    --probe) PROBE=1; shift ;;
    --caps) echo timeout; exit 0 ;;
    --host) [ $# -ge 2 ] || usage; HOST=$2; shift 2 ;;
    --dir)  [ $# -ge 2 ] || usage; DIR=$2; DIRSET=1; shift 2 ;;
    --detach) [ $# -ge 2 ] || usage; DETACH=$2; [ -n "$DETACH" ] || usage; shift 2 ;;
    --attached) ATTACHED=1; shift ;;
    --) shift; break ;;
    *) usage ;;
  esac
done
if [ "${PROBE:-0}" = 1 ]; then [ $# -eq 0 ] || usage; else [ $# -ge 1 ] || usage; fi
[[ "$WAIT" =~ ^[0-9]{1,6}$ ]] || { echo "heavy-run: --wait must be whole seconds (0-999999)" >&2; exit 22; }
WAIT=$((10#$WAIT))
[[ "$TIMEOUT" =~ ^[0-9]{1,6}$ ]] || { echo "heavy-run: --timeout (or HEAVY_RUN_TIMEOUT) must be whole seconds (0-999999; 0 = no limit)" >&2; exit 22; }
TIMEOUT=$((10#$TIMEOUT))
GRACE=${HEAVY_RUN_KILL_GRACE:-10}
[[ "$GRACE" =~ ^[0-9]{1,4}$ ]] || GRACE=10
[ "$DIRSET" = 0 ] || [ -n "$HOST" ] || { echo "heavy-run: --dir goes with --host" >&2; exit 22; }
[ "$PROBE" = 0 ] || [ -z "$HOST" ] || { echo "heavy-run: --probe asks this host; it does not go with --host" >&2; exit 22; }
[ "$PROBE" = 0 ] || { [ -z "$DETACH" ] && [ "$ATTACHED" = 0 ]; } || { echo "heavy-run: --probe runs nothing; it takes no --detach or --attached" >&2; exit 22; }
[ -z "$DETACH" ] || [ "$ATTACHED" = 0 ] || { echo "heavy-run: --detach and --attached are opposites" >&2; exit 22; }

# the same run again, for the unit or under the cap: its own options, never --detach, always --attached
again() { AGAIN=(--wait "$WAIT" --timeout "$TIMEOUT" --who "$WHO" --attached); [ -z "$HOST" ] || AGAIN+=(--host "$HOST"); [ "$DIRSET" = 0 ] || AGAIN+=(--dir "$DIR"); }
if [ -n "$DETACH" ]; then
  case $DETACH in /*) ;; *) echo "heavy-run: --detach takes an absolute log path" >&2; exit 22 ;; esac
  [ -d "$(dirname -- "$DETACH")" ] || { echo "heavy-run: no directory for the log: $(clean "$DETACH" 160)" >&2; exit 22; }
  again
  unit="heavy-run-$(printf '%s' "$WHO" | LC_ALL=C tr -c 'A-Za-z0-9_-' '_' | head -c 40)-$(date +%s)-$$"
  envs=(-E "PATH=$PATH"); for v in ${!HEAVY_RUN_@}; do envs+=(-E "$v=${!v}"); done
  "${HEAVY_RUN_SYSTEMD_RUN:-systemd-run}" --user --collect --quiet --unit="$unit" --working-directory="$PWD" "${envs[@]}" \
    -p "StandardOutput=append:$DETACH" -p "StandardError=append:$DETACH" -- \
    bash -c 'bash "$@"; echo "heavy-run: exit $? at $(date +%Y-%m-%dT%H:%M:%S%z)"' heavy-run "$(readlink -f -- "$0")" "${AGAIN[@]}" -- "$@" < /dev/null
  r=$?
  [ "$r" = 0 ] || { echo "heavy-run: systemd-run could not start the job (rc $r); CMD not run" >&2; exit 75; }
  echo "heavy-run: detached as $unit.service; log $(clean "$DETACH" 160) (its last line: heavy-run: exit N)" >&2
  exit 0
fi
if [ "$PROBE" = 0 ] && [ "$ATTACHED" = 0 ] && [ -n "${CLAUDECODE:-}" ] && [ -z "${HEAVY_RUN_CAPPED:-}" ]; then
  MAX=${HEAVY_RUN_ATTACHED_MAX:-60}; [[ "$MAX" =~ ^[1-9][0-9]{0,5}$ ]] || MAX=60
  echo "heavy-run: attached inside a Claude Code session: limited to ${MAX}s (its reaper kills session background shells); a long job: --detach LOG" >&2
  again
  HEAVY_RUN_CAPPED=1 timeout -k 5 "$MAX" bash "$(readlink -f -- "$0")" "${AGAIN[@]}" -- "$@"; r=$?
  case $r in
    124|137) echo "heavy-run: stopped after ${MAX}s (attached inside a Claude Code session); run it again with --detach LOG" >&2; exit 124 ;;
  esac
  exit "$r"
fi

if [ -n "$HOST" ]; then   # run on a lane host (see the header); this host's lock is never touched here
  okname() { [[ "$1" =~ ^[A-Za-z0-9][A-Za-z0-9.-]{0,62}$ ]]; }
  if [ "$HOST" = auto ]; then read -r -a HOSTS <<< "${HEAVY_RUN_HOSTS-serialhub gpu0 gpu1}"; else HOSTS=("$HOST"); fi
  [ "${#HOSTS[@]}" -ge 1 ] || { echo "heavy-run: HEAVY_RUN_HOSTS is empty" >&2; exit 22; }
  for h in "${HOSTS[@]}"; do okname "$h" || { echo "heavy-run: not a host name: $(clean "$h" 64)" >&2; exit 22; }; done
  [ -n "$DIR" ] || DIR=$PWD
  SELF=${HEAVY_RUN_REMOTE_SCRIPT:-$(readlink -f -- "$0")}
  ME=$(hostname -s 2>/dev/null || hostname)
  SSH=${HEAVY_RUN_SSH:-ssh}
  q() { printf '%q' "$1"; }
  # the look, by the host's own heavy-run --probe (the queue and the lock): 0 free · 75 busy · 22 a copy that refuses
  # --probe · 3 no DIR · 4 no script · anything else (ssh's 255) unreachable
  probe="cd -- $(q "$DIR") 2>/dev/null || exit 3; [ -f $(q "$SELF") ] || exit 4; bash $(q "$SELF") --probe >/dev/null 2>&1"
  pick=""; busy=""; seen=()
  for h in "${HOSTS[@]}"; do
    if [ "$h" = "$ME" ]; then bash -c "$probe" < /dev/null; r=$?
    else "$SSH" -o BatchMode=yes -o ConnectTimeout=8 "$h" "$probe" < /dev/null; r=$?; fi
    case $r in
      0) seen+=("$h free"); pick=$h; break ;;
      75) seen+=("$h busy"); [ -n "$busy" ] || busy=$h ;;
      3) seen+=("$h has no $(clean "$DIR" 160)") ;;
      4) seen+=("$h has no $(clean "$SELF" 160)") ;;
      22) seen+=("$h refuses --probe (an older heavy-run, or a bad lock path)") ;;
      *) seen+=("$h unreachable (rc $r)") ;;
    esac
  done
  said=$(IFS=';'; printf '%s' "${seen[*]}" | sed 's/;/; /g')
  [ -n "$pick" ] || pick=$busy
  [ -n "$pick" ] || { echo "heavy-run: no host can run it ($said); CMD not run" >&2; exit 75; }
  echo "heavy-run: on $pick ($said)" >&2
  run="cd -- $(q "$DIR") && export PATH=\"\$HOME/.local/bin:\$HOME/.local/share/mise/shims:\$PATH\""
  # here, this run already chose attached or capped: --attached keeps the inner run from capping again. Never sent over
  # ssh, where an older copy of this script would refuse it; ssh does not carry CLAUDECODE.
  att=""; [ "$pick" != "$ME" ] || att=" --attached"
  # the limit in force here always goes on (given, from HEAVY_RUN_TIMEOUT, or the default), and the grace with it; a
  # copy on the host without --timeout would run the job with no limit at all, so it is refused (dreamteam#520 r1)
  run="$run && { bash $(q "$SELF") --caps 2>/dev/null | grep -qx timeout || { echo \"heavy-run: the copy on that host has no --timeout; CMD not run\" >&2; exit 75; }; }"
  run="$run && HEAVY_RUN_KILL_GRACE=$GRACE exec bash $(q "$SELF")$att --wait $WAIT --timeout $TIMEOUT --who $(q "$WHO") --"
  for a in "$@"; do run="$run $(q "$a")"; done
  if [ "$pick" = "$ME" ]; then exec bash -c "$run"; fi
  exec "$SSH" -o BatchMode=yes -o ConnectTimeout=8 "$pick" "$run"
fi
POLL=${HEAVY_RUN_POLL:-60}
[[ "$POLL" =~ ^[1-9][0-9]{0,4}$ ]] || POLL=60

LOCK=${HEAVY_RUN_LOCK:-$HOME/.cache/heavy-job.lock}
HOLDER="$LOCK.holder"
if [ -L "$LOCK" ] || { [ -e "$LOCK" ] && [ ! -f "$LOCK" ]; }; then
  echo "heavy-run: $LOCK is not a regular file; refusing to lock through it" >&2; exit 22
fi
mkdir -p -- "$(dirname -- "$LOCK")" || exit 22
exec 9>>"$LOCK" || { echo "heavy-run: cannot open $LOCK" >&2; exit 22; }

holder() {   # one line about the current holder, for people; a missing or junk file says so
  local h pid
  h=$(head -c 600 -- "$HOLDER" 2>/dev/null | head -n 1)
  [ -n "$h" ] || { echo "holder unknown (no $HOLDER: an older heavy-run, or a raw flock on the lock)"; return; }
  pid=$(sed -n 's/.*\bpid=\([0-9]\{1,9\}\)\b.*/\1/p' <<<"$h")
  if [ -n "$pid" ] && ! kill -0 "$pid" 2>/dev/null; then h="$h (pid $pid gone: a stale holder file; the lock is held by something else)"; fi
  clean "$h" 600
}

# The queue: one ticket file per waiting run, named <20-digit ns arrival>.<pid>.<pid's start time in clock ticks>.
# Only the run whose ticket is the oldest LIVE one may try the flock, so the lock goes to waiters in arrival order and
# a newcomer can never jump the line (realmwatch-dt, serialhub 2026-12-15: queued 04:42, waited 2700 s while three
# later arrivals each took the lock; exit 75). A ticket is live only while its pid runs AND that pid's start time still
# matches (a reused pid is a different process); a dead or stale ticket is removed by whoever meets it, never waited on.
pstart() {   # field 22 of /proc/PID/stat (start time in clock ticks); the comm field may hold spaces or ')'
  local s f; s=$(cat "/proc/$1/stat" 2>/dev/null) || return 1
  s=${s##*) }; read -r -a f <<<"$s"; [[ "${f[19]:-}" =~ ^[0-9]+$ ]] || return 1; printf '%s' "${f[19]}"
}
alive() { local s; s=$(pstart "$1") || return 1; [ "$2" = 0 ] || [ "$s" = "$2" ]; }
ahead() {    # how many live tickets are before ours; dead or stale ones are removed on the way
  local f b c=0
  for f in "$QDIR"/*; do
    b=${f##*/}
    [[ "$b" =~ ^[0-9]{20}\.([0-9]{1,9})\.([0-9]{1,20})$ ]] || continue
    [[ "$b" < "$ME" ]] || continue
    if alive "${BASH_REMATCH[1]}" "${BASH_REMATCH[2]}"; then c=$((c + 1)); else rm -f -- "$f"; fi
  done
  printf '%s' "$c"
}
says() {     # the holder, plus the queue ahead of us when there is one
  local n=$1
  [ "$n" -gt 0 ] || { holder; return; }
  if [ -s "$HOLDER" ]; then printf '%s; %s queued ahead' "$(holder)" "$n"; else printf 'no holder; %s queued ahead' "$n"; fi
}

QDIR="$LOCK.queue"
if [ -L "$QDIR" ] || { [ -e "$QDIR" ] && [ ! -d "$QDIR" ]; }; then
  echo "heavy-run: $QDIR is not a directory; refusing to queue through it" >&2; exit 22
fi
mkdir -p -m 700 -- "$QDIR" || { echo "heavy-run: cannot create $QDIR" >&2; exit 22; }
if [ "${PROBE:-0}" = 1 ]; then   # is this host free? no live ticket queued AND the flock free; takes no ticket, runs nothing
  ME=99999999999999999999; n=$(ahead)
  [ "$n" = 0 ] || { echo "heavy-run: busy: $(says "$n")" ; exit 75; }
  flock -n 9 || { echo "heavy-run: busy: $(holder)"; exit 75; }
  flock -u 9; echo "heavy-run: free"; exit 0
fi
ns=$(date +%s%N); [[ "$ns" =~ ^[0-9]{1,20}$ ]] || ns="$(date +%s)000000000"
ME="$(printf '%020d' "$((10#$ns))").$$.$(pstart $$ || echo 0)"
trap 'rm -f -- "$QDIR/$ME"' EXIT
: > "$QDIR/$ME" || { echo "heavy-run: cannot write a ticket in $QDIR" >&2; exit 22; }
QPOLL=${HEAVY_RUN_QPOLL:-2}
[[ "$QPOLL" =~ ^[1-9][0-9]{0,3}$ ]] || QPOLL=2

have=0   # set ONLY by a flock that succeeded: any other way out of the loop below (an error included) never runs CMD
deadline=$((SECONDS + WAIT)); said=0
while :; do
  n=$(ahead)
  if [ "$n" = 0 ]; then   # first in line: only now may we try the lock
    step=$((deadline - SECONDS)); [ $step -gt "$POLL" ] && step=$POLL
    if [ "$said" = 0 ] || [ $step -le 0 ]; then flock -n 9 && { have=1; break; }
    else flock -w "$step" 9 && { have=1; break; }; fi
  fi
  if [ "$said" = 0 ]; then
    last=$(says "$n")
    if [ "$WAIT" -eq 0 ]; then echo "heavy-run: busy: $last; not waiting (--wait 0)" >&2; exit 75; fi
    echo "heavy-run: waiting up to ${WAIT}s (one heavy job per host): $last" >&2; said=1
  else
    now=$(says "$n"); [ "$now" != "$last" ] && { echo "heavy-run: still waiting: $now" >&2; last=$now; }
  fi
  [ $SECONDS -lt $deadline ] || break
  if [ "$n" != 0 ]; then s=$((deadline - SECONDS)); [ $s -gt "$QPOLL" ] && s=$QPOLL; sleep "$s"; fi
done
rm -f -- "$QDIR/$ME"   # holding, or giving up: either way we are out of the line
[ "$have" = 1 ] || { echo "heavy-run: not acquired in ${WAIT}s; held by: $(says "$(ahead)"); CMD not run" >&2; exit 75; }

# ours: say so in the holder file (written whole, then renamed), and take it away only while it is still ours
tok="pid=$$ start=$(date +%Y-%m-%dT%H:%M:%S%z)"
line="who=$(clean "$WHO" 64) host=$(clean "$(hostname -s 2>/dev/null || hostname)" 64) $tok cwd=$(clean "$PWD" 160) cmd=$(clean "$*" 200)"
printf '%s\n' "$line" > "$HOLDER.$$" && mv -f -- "$HOLDER.$$" "$HOLDER"
trap 'grep -qF -- "$tok" "$HOLDER" 2>/dev/null && rm -f -- "$HOLDER"; rm -f -- "$HOLDER.$$" "$QDIR/$ME"' EXIT
# The job starts with SIGHUP and SIGINT at their default (friction 36a929a, Sen 16:3x 2026-12-17): a gate launched
# detached (nohup … &, or setsid … & from a script) hands this wrapper both ignored, bash cannot reset an ignore it
# inherits (trap - does nothing there), and a suite that tests its own signal handling then fails for the launch, not
# the code (#488, #490). env --default-signal resets both in the job (GNU coreutils 9.0+, uutils); an env without it
# is said, and the job runs with what it inherited. "--" keeps a dash-led CMD the job's, never env's option.
# Either way fd 9 is closed for the job: a process the job leaves behind must not hold the host.
# shellcheck disable=SC2054  # HUP,INT is one option value, not two elements
JOB=(env --default-signal=HUP,INT --)
if ! env --default-signal=HUP,INT true 2>/dev/null; then
  echo "heavy-run: this env has no --default-signal; the job keeps the signal dispositions it inherited" >&2
  JOB=()
fi
# 75 means CMD never ran; a CMD that ran and exited 75 is reported as 1, said (dreamteam#520 r1)
finish() {
  if [ "$1" -eq 75 ]; then echo "heavy-run: the job ran and exited 75; reported as 1 (75 means CMD never ran)" >&2; exit 1; fi
  exit "$1"
}
if [ "$TIMEOUT" -eq 0 ]; then "${JOB[@]}" "$@" 9>&-; finish $?; fi   # no limit: as before

# The step timeout (see the header). Signals first, before anything starts (dreamteam#520 r1): each stop is forwarded
# as itself to the job's group once there is one; before that it is held, and the job is never started.
pid=""; pending=""; woke=""; timed=""
# shellcheck disable=SC2329  # called from the traps below
fwd() { woke=1; if [ -n "$pid" ]; then kill -s "$1" -- -"$pid" 2>/dev/null; else pending=$1; fi; }
trap 'fwd TERM' TERM; trap 'fwd INT' INT; trap 'fwd HUP' HUP
trap 'woke=1; timed=1' USR1                            # the clock's alarm
notrun() { echo "heavy-run: stopped by SIG$1 before the job started; CMD not run" >&2; exit $((128 + $(kill -l "$1"))); }
# test-only: HEAVY_RUN_TEST_HOLD=FILE makes the wrapper create FILE and wait, traps set and nothing started, until
# FILE is removed (tests/test-heavy-run.sh 18p: a stop in the launch window, deterministically)
if [ -n "${HEAVY_RUN_TEST_HOLD:-}" ]; then : > "$HEAVY_RUN_TEST_HOLD"; while [ -e "$HEAVY_RUN_TEST_HOLD" ]; do sleep 0.05; done; fi
[ -z "$pending" ] || notrun "$pending"
# The job gets its own process group (job control for this one launch), so the kill reaches everything it started
# that stayed in the group. A background job of a non-interactive shell has no terminal input: stdin is /dev/null
# when it is a terminal (a read would otherwise stop the job, SIGTTIN, until the limit), and is passed on as it is
# otherwise (never reopened: /dev/stdin on a socket is ENXIO).
set -m
if [ -t 0 ]; then "${JOB[@]}" "$@" 9>&- < /dev/null & else "${JOB[@]}" "$@" 9>&- & fi
pid=$!
set +m
[ -z "$pending" ] || kill -s "$pending" -- -"$pid" 2>/dev/null   # a stop that came during the launch itself
# the clock: a poller that sends this wrapper USR1 at the limit, and ends within a second of the wrapper (a SIGKILLed
# wrapper left a 2 h sleep behind, holding the caller's output pipe open); it holds none of our stdio and not the lock.
# It is never waited on with the job: `wait -n` over both lost a fast job's exit and could loop on 127 (#520 r1).
clock() { local end=$((SECONDS + $1)); while [ "$SECONDS" -lt "$end" ]; do kill -0 "$2" 2>/dev/null || exit 0; sleep 1; done; kill -USR1 "$2" 2>/dev/null; }
clock "$TIMEOUT" "$$" < /dev/null > /dev/null 2>&1 9>&- & spid=$!
# shellcheck disable=SC2217  # the redirections are deliberate: the pause holds none of our stdio
nap() { sleep "$1" < /dev/null > /dev/null 2>&1 9>&- & wait $! 2>/dev/null; }   # a pause any trapped signal ends
# CMD itself: `wait PID` returns its status even when it ended before the wait began (bash keeps it), and returns
# early, >128, only for a trapped signal; `woke` tells the two apart
while :; do
  woke=""; wait "$pid"; rc=$?
  [ -n "$woke" ] || break
  [ -z "$timed" ] || break
done
# what CMD left in its group: the job is the group, so the lock and the clock stay until it is empty
left=""
if [ -z "$timed" ]; then
  while kill -0 -- -"$pid" 2>/dev/null && [ -z "$timed" ]; do left=1; nap 0.2; done
fi
if [ -z "$timed" ]; then kill "$spid" 2>/dev/null; wait "$spid" 2>/dev/null; finish "$rc"; fi
if [ -n "$left" ]; then
  echo "heavy-run: TIMEOUT: the job exited ($rc) but left processes in its group past --timeout ${TIMEOUT}s; killing process group $pid (TERM, then KILL after ${GRACE}s)" >&2
else
  echo "heavy-run: TIMEOUT: the job ran past --timeout ${TIMEOUT}s; killing its process group $pid (TERM, then KILL after ${GRACE}s)" >&2
fi
kill -TERM -- -"$pid" 2>/dev/null
end=$((SECONDS + GRACE))
while kill -0 -- -"$pid" 2>/dev/null && [ "$SECONDS" -lt "$end" ]; do nap 0.2; done
kill -KILL -- -"$pid" 2>/dev/null   # whatever of the group outlived the TERM (the job itself, or what it left)
wait "$pid" 2>/dev/null; kill "$spid" 2>/dev/null; wait "$spid" 2>/dev/null
echo "heavy-run: TIMEOUT after ${TIMEOUT}s: exit 124 (for a break or mutant run this is RED: a hang, named as one)" >&2
exit 124
