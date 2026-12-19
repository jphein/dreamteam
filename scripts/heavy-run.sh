#!/usr/bin/env bash
# heavy-run.sh: run one heavy job (a full test suite, a mutant run, a build) on this host only when no other lane's
# heavy job is running (Sen 2026-12-15 00:24). Two full suites at once on serialhub turned a timing test red
# (realmwatch #653 run 1, 905 s under double load; it passed 5/5 alone); a per-lane lock queued only that lane's own runs.
#
#   heavy-run.sh [--wait SECS] [--who NAME] [--side SHELLCMD]... [--side-max SECS] -- CMD [ARG...]
#   heavy-run.sh --probe      is this host free for a heavy job? 0 free (no live run queued, the lock free) · 75 busy
#                             (the line says who); takes no ticket, runs nothing. For a host picker (--host auto).
#
# --side: a load generator or other side process to run beside CMD (repeatable; each is a `bash -c` string). The
# sides start once the lock is held, all in ONE process group of their own (setsid), without the lock fd. When CMD
# ends, whatever its status, the group gets TERM, then KILL, and the run checks that 0 of its processes survive. A
# watchdog inside the group KILLs the group when this wrapper is gone (SIGKILL included) or after --side-max SECS
# (default 3600); it ignores TERM, so it also guards the cleanup itself. The group's leader reports its pid over a
# private pipe, and the wrapper signals a group only after tying that pid to this launch. Why (TOOLING-FRICTION 2026-12-16 08:28): a load test's 8 CPU hogs, started as `timeout 900 sh -c
# loop` and stopped by SIGKILL to the timeout pids, never reached the loops; they ran orphaned on serialhub
# 06:44-08:24 and skewed every timed job there. The group is the boundary, and sides are the lane's own commands, not
# untrusted code: a side that leaves the group (its own setsid or setpgid) is not stopped, and one that stops the whole
# group (`kill -STOP 0`, the watchdog included) is ended only by the TERM and KILL when CMD ends, not by the watchdog
# if this wrapper is killed too. Containing any descendant would take a cgroup (systemd-run --scope), not a group.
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
# Exit: CMD's status · 75 not acquired in time · 22 usage (also a lock path that is a symlink or not a regular file,
# or a queue path that is a symlink or not a directory) · 70 a side group could not be set up (CMD not run) or a
# process of it survived the KILL (the message gives CMD's own status).
# Env: HEAVY_RUN_LOCK, HEAVY_RUN_POLL (seconds per flock wait, default 60), HEAVY_RUN_QPOLL (seconds between queue
# checks while others are ahead, default 2).
#
#   heavy-run.sh --host auto|HOST [--dir DIR] [--wait SECS] [--who NAME] [--side SHELLCMD]... [--side-max SECS] -- CMD [ARG...]
#   heavy-run.sh --detach LOG [any of the above] -- CMD [ARG...]
#
# DETACHED, or capped (friction ffbb05b, 2026-12-19): under memory pressure Claude Code reaps a session's
# background shells, and every gate that ran as one died with it (the lead's watches, a lane's mutant run, two gpu0
# ssh gates). --detach LOG starts this same run (its --host/--dir/--wait/--who) as a transient user unit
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
# --side and --side-max go with the job to the host: the sides run there, beside CMD, under that host's lock. A host
# whose copy predates --side refuses it (22, CMD not run), never runs CMD without its sides.
set -uo pipefail

usage() { echo "usage: heavy-run.sh [--detach LOG | --attached] [--host auto|HOST [--dir DIR]] [--wait SECS] [--who NAME] [--side SHELLCMD]... [--side-max SECS] -- CMD [ARG...]  |  heavy-run.sh --probe" >&2; exit 22; }
clean() { printf '%s' "$1" | LC_ALL=C tr -c '[:print:]' '?' | head -c "${2:-200}"; }   # printf: a here-string adds a newline

WAIT=2700; PROBE=0; SIDES=(); SIDEMAX=3600   # never from the environment
WHO="${AGENT_MAIL_FROM:-${ASK_WHO:-${USER:-$(id -un)}}}"
HOST=""; DIR=""; DIRSET=0; DETACH=""; ATTACHED=0
while [ $# -gt 0 ]; do
  case "$1" in
    --wait) [ $# -ge 2 ] || usage; WAIT=$2; shift 2 ;;
    --who)  [ $# -ge 2 ] || usage; WHO=$2; shift 2 ;;
    --side) [ $# -ge 2 ] || usage; SIDES+=("$2"); shift 2 ;;
    --side-max) [ $# -ge 2 ] || usage; SIDEMAX=$2; shift 2 ;;
    --probe) PROBE=1; shift ;;
    --host) [ $# -ge 2 ] || usage; HOST=$2; shift 2 ;;
    --dir)  [ $# -ge 2 ] || usage; DIR=$2; DIRSET=1; shift 2 ;;
    --detach) [ $# -ge 2 ] || usage; DETACH=$2; [ -n "$DETACH" ] || usage; shift 2 ;;
    --attached) ATTACHED=1; shift ;;
    --) shift; break ;;
    *) usage ;;
  esac
done
if [ "${PROBE:-0}" = 1 ]; then [ $# -eq 0 ] && [ ${#SIDES[@]} -eq 0 ] || usage; else [ $# -ge 1 ] || usage; fi
[[ "$WAIT" =~ ^[0-9]{1,6}$ ]] || { echo "heavy-run: --wait must be whole seconds (0-999999)" >&2; exit 22; }
[[ "$SIDEMAX" =~ ^[1-9][0-9]{0,5}$ ]] || { echo "heavy-run: --side-max must be whole seconds (1-999999)" >&2; exit 22; }
WAIT=$((10#$WAIT))
[ "$DIRSET" = 0 ] || [ -n "$HOST" ] || { echo "heavy-run: --dir goes with --host" >&2; exit 22; }
[ "$PROBE" = 0 ] || [ -z "$HOST" ] || { echo "heavy-run: --probe asks this host; it does not go with --host" >&2; exit 22; }
[ "$PROBE" = 0 ] || { [ -z "$DETACH" ] && [ "$ATTACHED" = 0 ]; } || { echo "heavy-run: --probe runs nothing; it takes no --detach or --attached" >&2; exit 22; }
[ -z "$DETACH" ] || [ "$ATTACHED" = 0 ] || { echo "heavy-run: --detach and --attached are opposites" >&2; exit 22; }

# the same run again, for the unit or under the cap: its own options, never --detach, always --attached
again() { AGAIN=(--wait "$WAIT" --who "$WHO" --attached); [ -z "$HOST" ] || AGAIN+=(--host "$HOST"); [ "$DIRSET" = 0 ] || AGAIN+=(--dir "$DIR")
  if [ ${#SIDES[@]} -gt 0 ]; then AGAIN+=(--side-max "$SIDEMAX"); for s in "${SIDES[@]}"; do AGAIN+=(--side "$s"); done; fi; }   # the sides go with it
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
  run="$run && exec bash $(q "$SELF")$att --wait $WAIT --who $(q "$WHO")"
  if [ ${#SIDES[@]} -gt 0 ]; then   # only with sides: a job without them still runs on a copy older than --side
    run="$run --side-max $SIDEMAX"
    for s in "${SIDES[@]}"; do run="$run --side $(q "$s")"; done   # the sides run on the host, beside CMD there
  fi
  run="$run --"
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
trap 'sides_stop; grep -qF -- "$tok" "$HOLDER" 2>/dev/null && rm -f -- "$HOLDER"; rm -f -- "$HOLDER.$$" "$QDIR/$ME"' EXIT

# side processes (--side): one process group, stopped when CMD ends; 0 of its processes may survive
SPG="" SWD=""
pgstate() {  # "<pgrp> <state>" of pid $1, read without a fork (fields 5 and 3 of /proc/PID/stat)
  local s st g; read -r s 2>/dev/null < "/proc/$1/stat" || return 1
  s=${s##*) }; read -r st _ g _ <<<"$s"; printf '%s %s' "$g" "$st"
}
members() {  # live (non-zombie) processes in process group $1; no fork per process
  local d s st g c=0
  for d in /proc/[0-9]*; do
    read -r s 2>/dev/null < "$d/stat" || continue
    s=${s##*) }; read -r st _ g _ <<<"$s"
    [ "$g" = "$1" ] && [ "$st" != Z ] && c=$((c + 1))
  done
  printf '%s' "$c"
}
sides_ours() {   # 0 when $1 is the side leader THIS run launched, $2 its watchdog (xreview 476 r2 1): a number above 1,
  # not this wrapper, live, leading its own group AND session, its argv "bash -c <script> heavy-run-sides <this pid>
  # <this start time>" (so a reused pid or another process is refused), and $2 in its group. Nothing is signalled as a
  # group unless this holds.
  local p=$1 w=$2 s st g sid a
  [[ "$p" =~ ^[1-9][0-9]{0,9}$ ]] && [[ "$w" =~ ^[1-9][0-9]{0,9}$ ]] && [ "$p" -gt 1 ] && [ "$p" != "$$" ] || return 1
  read -r s 2>/dev/null < "/proc/$p/stat" || return 1
  s=${s##*) }; read -r st _ g sid _ <<<"$s"
  [ "$st" != Z ] && [ "$g" = "$p" ] && [ "$sid" = "$p" ] || return 1
  mapfile -d '' -t a 2>/dev/null < "/proc/$p/cmdline" || return 1
  [ "${a[3]:-}" = heavy-run-sides ] && [ "${a[4]:-}" = "$$" ] && [ "${a[5]:-}" = "$HS" ] || return 1
  read -r g _ <<<"$(pgstate "$w")"; [ "$g" = "$p" ]
}
sides_held() {   # 0 while group $1 still holds this launch's leader or watchdog: in the group, not a zombie, argv tied to
  # this run. A group with a live member keeps its number, so only then is "-$1" ours to signal (xreview 476 r3 3).
  local q g st a
  for q in "$1" "$SWD"; do
    read -r g st <<<"$(pgstate "$q")"; [ "$g" = "$1" ] && [ "$st" != Z ] || continue
    mapfile -d '' -t a 2>/dev/null < "/proc/$q/cmdline" || continue
    [ "${a[3]:-}" = heavy-run-sides ] && [ "${a[4]:-}" = "$$" ] && [ "${a[5]:-}" = "$HS" ] && return 0
  done
  return 1
}
sides_stop() {   # TERM the group; KILL it once only the watchdog is left (it ignores TERM, so it guards the whole
  # cleanup: xreview 476 r2 2) or after 2 s; then check that none survives. Each signal goes to the group's number only
  # while sides_held ties it to this launch: once --side-max (or anything) has ended the leader and the watchdog, that
  # number may be any new group's, so nothing is sent. Left open: the watchdog ending the group in the instant between
  # the check and the signal, and the kernel handing the number to a new group within that instant.
  local g=$SPG w=$SWD i n wg wst; [ -n "$g" ] || return 0; SPG=""
  sides_held "$g" || { echo "heavy-run: side group $g already ended (--side-max, or its leader and watchdog are gone); not signalled" >&2; return 0; }
  kill -TERM -- "-$g" 2>/dev/null
  for i in $(seq 20); do
    n=$(members "$g"); [ "$n" = 0 ] && break
    if [ "$n" = 1 ]; then read -r wg wst <<<"$(pgstate "$w")"; [ "$wg" = "$g" ] && [ "$wst" != Z ] && break; fi
    sleep 0.1
  done
  # KILL only while still tied (the watchdog may have ended the group meanwhile); never a wait on the leader: unbounded
  # if it never dies. The count after it is a report only (a zombie is not counted).
  ! sides_held "$g" || kill -KILL -- "-$g" 2>/dev/null
  for i in $(seq 50); do n=$(members "$g"); [ "$n" = 0 ] && return 0; sleep 0.1; done
  echo "heavy-run: $n side process(es) of group $g survive the group KILL" >&2; return 1
}
if [ ${#SIDES[@]} -gt 0 ]; then
  HS=$(pstart $$) || { echo "heavy-run: cannot read this run's start time for the side watchdog; CMD not run" >&2; exit 70; }
  # The group leader checks that it leads a group and a session of its own, starts the watchdog (it ignores TERM; it
  # KILLs the group when this wrapper is gone or SIDEMAX runs out), waits until the watchdog ignores TERM, says "<its pid> <the watchdog's pid>" on fd 3, a
  # pipe only this launch holds (no file: xreview 476 r2 1), closes it, and only then starts each side. Not a leader:
  # it starts nothing, since a watchdog's `kill -KILL 0` would then land in the caller's group. setsid forks when its
  # caller leads a group, so $! is not always the leader: the pid comes from the pipe and is checked by sides_ours.
  exec {SO}>&1
  exec {HP}< <(exec setsid bash -c "$(declare -f pstart)"'
    hr=$1 hs=$2 max=$3; shift 3
    read -r s < "/proc/$$/stat" || exit 70; s=${s##*) }; read -r _ _ g sid _ <<<"$s"
    [ "$g" = "$$" ] && [ "$sid" = "$$" ] || exit 70
    { trap "" TERM; end=$((SECONDS + max)); while [ $SECONDS -lt $end ] && [ "$(pstart "$hr")" = "$hs" ]; do sleep 1; done; kill -KILL 0; } 3>&- &
    w=$! i=0   # report only once the watchdog ignores TERM (its SigIgn bit 15, 16384): xreview 476 r3 2
    until m=""; while read -r k v; do [ "$k" = SigIgn: ] && m=$v; done 2>/dev/null < "/proc/$w/status"
      [ -n "$m" ] && [ $((16#$m & 16384)) -ne 0 ]; do i=$((i + 1)); [ $i -lt 100 ] || exit 70; sleep 0.05; done
    echo "$$ $w" >&3 || exit 70
    exec 3>&-
    for c; do bash -c "$c" & done
    wait' heavy-run-sides "$$" "$HS" "$SIDEMAX" "${SIDES[@]}" 3>&1 1>&"$SO" {SO}>&- 9>&-)
  exec {SO}>&-
  p="" w=""; read -r -t 5 p w _ <&"$HP"; exec {HP}<&-
  if ! sides_ours "$p" "$w"; then   # no leader of its own group and session said so, or it died at once: no CMD
    # No pid is signalled here (xreview 476 r3 1): $! may already be reaped and reused. A leader that is no leader
    # exits before it starts anything; one that reports late meets a closed pipe and exits before any side; and a
    # watchdog it started KILLs its own group within a second of this wrapper being gone.
    echo "heavy-run: the side processes did not get a process group of their own; CMD not run" >&2; exit 70
  fi
  SPG=$p SWD=$w
  echo "heavy-run: ${#SIDES[@]} side(s) in process group $SPG; stopped when CMD ends, at most ${SIDEMAX}s" >&2
fi
# The job starts with SIGHUP and SIGINT at their default (friction 36a929a, Sen 16:3x 2026-12-17): a gate launched
# detached (nohup … &, or setsid … & from a script) hands this wrapper both ignored, bash cannot reset an ignore it
# inherits (trap - does nothing there), and a suite that tests its own signal handling then fails for the launch, not
# the code (#488, #490). env --default-signal resets both in the job (GNU coreutils 9.0+, uutils); an env without it
# is said, and the job runs with what it inherited. "--" keeps a dash-led CMD the job's, never env's option.
# Either way fd 9 is closed for the job: a process the job leaves behind must not hold the host.
if env --default-signal=HUP,INT true 2>/dev/null; then
  env --default-signal=HUP,INT -- "$@" 9>&-
else
  echo "heavy-run: this env has no --default-signal; the job keeps the signal dispositions it inherited" >&2
  "$@" 9>&-
fi
rc=$?
sides_stop || { echo "heavy-run: CMD's own status was $rc" >&2; rc=70; }
exit "$rc"
