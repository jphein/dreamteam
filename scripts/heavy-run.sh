#!/usr/bin/env bash
# heavy-run.sh: run one heavy job (a full test suite, a mutant run, a build) on this host only when no other lane's
# heavy job is running (Sen 2026-12-15 00:24). Two full suites at once on serialhub turned a timing test red
# (realmwatch #653 run 1, 905 s under double load; it passed 5/5 alone); a per-lane lock queued only that lane's own runs.
#
#   heavy-run.sh [--wait SECS] [--who NAME] -- CMD [ARG...]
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
# Exit: CMD's status · 75 not acquired in time · 22 usage (also a lock path that is a symlink or not a regular file,
# a queue path that is a symlink or not a directory, or a clock outside 2001-09-09..2286-11-20 UTC) · 74 a priority run
# whose log line could not be written (CMD not run).
# Env: HEAVY_RUN_LOCK, HEAVY_RUN_POLL (seconds per flock wait, default 60), HEAVY_RUN_QPOLL (seconds between queue
# checks while others are ahead, default 2).
#
#   heavy-run.sh --priority WHY [...] -- CMD [ARG...]
#
# --priority (the lead's order, friction 014bfcb; 2026-12-19: a lane's long rerun held a host while three gates waited)
# takes the NEXT slot: the run still waits for the current holder, then goes ahead of every normal waiter. It never
# preempts. ONE slot: while a priority run waits, a second --priority is 75 at once, naming the first (who, why), and
# its CMD never runs. Whose call: the lead's own names (HEAVY_RUN_LEADS, else config.json .flow.leads) give any reason;
# anyone else must quote the lead's word with its time, `lead HH:MM: "<the words>"`, or it is 22 before any ticket is
# taken. WHY is one line of 1-200 printable characters. This is a convention with a log, not an authorization boundary
# (--who is self-declared): the holder line carries priority=WHY, and each run that takes the slot appends one line to
# LOCK.priority.log (time, who, host, why, command); a log that cannot be written is 74 and CMD does not run. The slot is
# reserved under a short mutex (LOCK.slot). The order holds at the lock as well: a run that wins the flock looks at the
# queue again and gives the lock back if a run now sorts ahead of it. Known limits: a steady stream of priority runs can
# keep a normal waiter from ever running (its --wait bounds the wait: 75); an older copy of this script does not look
# again after its flock, so it can still take the lock ahead of a priority run. --host passes it to the chosen host.
# Scope (the lead, 2026-12-19): the slot is for a GATE, a suite and its own perturbations; a perturbation run expected to take over 60 min goes --bulk on another lane host, never --priority.
#
#   heavy-run.sh --bulk | --normal [...] -- CMD [ARG...]
#
# --bulk (the lead 12:5x, 2026-12-19: gates waited behind mutation jobs on every lane host, one for 90 minutes) marks a
# run as bulk: mutation and perturbation loops, long reruns. A bulk run waits behind every normal and priority waiter,
# among bulk runs by arrival; a running job is never preempted. Auto-class: with neither --bulk nor --priority, a run
# whose CMD has a word whose basename matches perturb-*, *mutant* or mut-* (any case) is bulk, class=bulk(auto);
# --normal turns that off. --bulk with --priority or --normal, or with --probe, is 22. The holder line, the ticket and
# the waiting line name the class. Known limit: no starvation guard: a bulk run waits as long as normal runs keep
# arriving (its --wait still bounds it: 75, CMD not run). --host passes --bulk and --normal to the chosen host, and --detach and the session cap to their re-run (as --priority);
# --host auto still counts a bulk ticket as a whole one.
#
#   heavy-run.sh --host auto|HOST [--dir DIR] [--wait SECS] [--who NAME] -- CMD [ARG...]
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
set -uo pipefail

usage() { echo "usage: heavy-run.sh [--detach LOG | --attached] [--host auto|HOST [--dir DIR]] [--wait SECS] [--who NAME] [--priority WHY | --bulk | --normal] -- CMD [ARG...]  |  heavy-run.sh --probe" >&2; exit 22; }
clean() { printf '%s' "$1" | LC_ALL=C tr -c '[:print:]' '?' | head -c "${2:-200}"; }   # printf: a here-string adds a newline

WAIT=2700; PROBE=0   # never from the environment
WHO="${AGENT_MAIL_FROM:-${ASK_WHO:-${USER:-$(id -un)}}}"
HOST=""; DIR=""; DIRSET=0; DETACH=""; ATTACHED=0; PRIO=""; PRIOSET=0; BULK=0; NORMAL=0
while [ $# -gt 0 ]; do
  case "$1" in
    --wait) [ $# -ge 2 ] || usage; WAIT=$2; shift 2 ;;
    --priority) [ $# -ge 2 ] || usage; PRIO=$2; PRIOSET=1; shift 2 ;;
    --bulk) BULK=1; shift ;;
    --normal) NORMAL=1; shift ;;
    --who)  [ $# -ge 2 ] || usage; WHO=$2; shift 2 ;;
    --probe) PROBE=1; shift ;;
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
[ "$DIRSET" = 0 ] || [ -n "$HOST" ] || { echo "heavy-run: --dir goes with --host" >&2; exit 22; }
[ "$PROBE" = 0 ] || [ -z "$HOST" ] || { echo "heavy-run: --probe asks this host; it does not go with --host" >&2; exit 22; }
if [ "$BULK" = 1 ] || [ "$NORMAL" = 1 ]; then   # one class per run (see the header)
  [ "$PROBE" = 0 ] || usage
  [ "$BULK" = 0 ] || [ "$PRIOSET" = 0 ] || { echo "heavy-run: --bulk and --priority are opposite classes; give one" >&2; exit 22; }
  [ "$BULK" = 0 ] || [ "$NORMAL" = 0 ] || { echo "heavy-run: --bulk and --normal are opposite classes; give one" >&2; exit 22; }
fi
if [ "$PRIOSET" = 1 ]; then   # the lead's next slot (see the header): a one-line reason, and the lead's own word
  [ "$PROBE" = 0 ] || usage
  { [ -n "$PRIO" ] && [ "${#PRIO}" -le 200 ] && ! [[ "$PRIO" =~ [[:cntrl:]] ]]; } \
    || { echo "heavy-run: --priority needs a one-line reason (1-200 printable characters)" >&2; exit 22; }
  if [ -n "${HEAVY_RUN_LEADS+x}" ]; then leads=$HEAVY_RUN_LEADS
  else leads=$(jq -r '.flow.leads[]? // empty' "$(dirname -- "$(readlink -f -- "$0")")/../config.json" 2>/dev/null | tr '\n' ' '); fi
  read -r -a LEADS <<< "$leads"   # a list of names: split on blanks, never globbed (HEAVY_RUN_LEADS='*' is no wildcard)
  is_lead=0; for l in "${LEADS[@]}"; do [ "$l" = "$WHO" ] && is_lead=1; done
  if [ "$is_lead" = 0 ] && ! [[ "$PRIO" =~ ^lead\ [0-9]{1,2}:[0-9][0-9x]:\ \".+\"$ ]]; then
    echo "heavy-run: --priority is the lead's: a lane's reason must quote the lead's word with its time, as: lead HH:MM: \"<the words>\"" >&2; exit 22
  fi
fi
[ "$PROBE" = 0 ] || { [ -z "$DETACH" ] && [ "$ATTACHED" = 0 ]; } || { echo "heavy-run: --probe runs nothing; it takes no --detach or --attached" >&2; exit 22; }
[ -z "$DETACH" ] || [ "$ATTACHED" = 0 ] || { echo "heavy-run: --detach and --attached are opposites" >&2; exit 22; }

# the same run again, for the unit or under the cap: its own options, never --detach, always --attached
again() { AGAIN=(--wait "$WAIT" --who "$WHO" --attached); [ -z "$HOST" ] || AGAIN+=(--host "$HOST"); [ "$DIRSET" = 0 ] || AGAIN+=(--dir "$DIR")
  [ "$PRIOSET" = 0 ] || AGAIN+=(--priority "$PRIO"); [ "$BULK" = 0 ] || AGAIN+=(--bulk)
  [ "$NORMAL" = 0 ] || AGAIN+=(--normal); }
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
  [ "$PRIOSET" = 0 ] || run="$run --priority $(q "$PRIO")"
  [ "$BULK" = 0 ] || run="$run --bulk"
  [ "$NORMAL" = 0 ] || run="$run --normal"
  run="$run --"
  for a in "$@"; do run="$run $(q "$a")"; done
  if [ "$pick" = "$ME" ]; then exec bash -c "$run"; fi
  exec "$SSH" -o BatchMode=yes -o ConnectTimeout=8 "$pick" "$run"
fi
CLASS=""   # empty: normal (or priority) · bulk · bulk(auto)
if [ "$BULK" = 1 ]; then CLASS=bulk
elif [ "$PRIOSET" = 0 ] && [ "$NORMAL" = 0 ] && [ "$PROBE" = 0 ]; then
  for a in "$@"; do
    b=${a##*/}; b=${b,,}
    case "$b" in perturb-*|*mutant*|mut-*) CLASS="bulk(auto)"; break ;; esac
  done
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
# The priority slot is reserved under a mutex (LOCK.slot, fd 8; xreview r1 #526 F2): the clock read, the ticket written and
# the check for another priority run happen as one step, so two runs can never both see the slot free (one stopped
# between its clock read and its ticket used to be admitted beside a later one). Held for milliseconds; 10 s is a bound.
if [ "$PRIOSET" = 1 ]; then
  SLOT="$LOCK.slot"
  if [ -L "$SLOT" ] || { [ -e "$SLOT" ] && [ ! -f "$SLOT" ]; }; then echo "heavy-run: $SLOT is not a regular file; refusing to lock through it" >&2; exit 22; fi
  exec 8>>"$SLOT" || { echo "heavy-run: cannot open $SLOT" >&2; exit 22; }
  flock -w 10 8 || { echo "heavy-run: the priority slot has been held for reservation over 10 s; CMD not run" >&2; exit 75; }
fi
# Tickets are built from the clock's digits as a string, never by arithmetic (r1 F3: bash's 64-bit arithmetic overflows
# epoch ns in 2262). The supported range is a 19-digit ns clock, 2001-09-09 to 2286-11-20 UTC; outside it: 22.
# A normal ticket is "0" and the arrival in ns (19 digits). A priority ticket is "00" and its first 18 digits (tenths of a
# microsecond): the same 20-digit pattern, so an older copy waiting in the queue reads it as a live run ahead and yields
# too, and it sorts before every normal ticket, among priorities by arrival. A bulk ticket is "10" and the same 18 digits:
# the same pattern again, sorting after every normal and priority ticket, among bulk tickets by arrival.
ns=$(date +%s%N); [[ "$ns" =~ ^[0-9]{19}$ ]] || ns="$(date +%s)000000000"
[[ "$ns" =~ ^[1-9][0-9]{18}$ ]] || { echo "heavy-run: the clock reads outside the tickets' range (2001-09-09 to 2286-11-20 UTC); CMD not run" >&2; exit 22; }
if [ "$PRIOSET" = 1 ]; then ME="00${ns:0:18}.$$.$(pstart $$ || echo 0)"
elif [ -n "$CLASS" ]; then ME="10${ns:0:18}.$$.$(pstart $$ || echo 0)"
else ME="0$ns.$$.$(pstart $$ || echo 0)"; fi
trap 'rm -f -- "$QDIR/$ME"' EXIT
if [ "$PRIOSET" = 1 ]; then
  printf 'who=%s why=%s\n' "$(clean "$WHO" 64)" "$(clean "$PRIO" 200)" > "$QDIR/$ME" || { echo "heavy-run: cannot write a ticket in $QDIR" >&2; exit 22; }
  # ONE slot: any other live priority ticket was written before ours (the mutex), whatever its name sorts as (a clock
  # stepped back), so this one is not taken. Dead or stale ones are removed on the way, as in ahead().
  for f in "$QDIR"/00*; do
    b=${f##*/}; [ "$b" != "$ME" ] || continue
    [[ "$b" =~ ^[0-9]{20}\.([0-9]{1,9})\.([0-9]{1,20})$ ]] || continue
    if alive "${BASH_REMATCH[1]}" "${BASH_REMATCH[2]}"; then
      echo "heavy-run: the priority slot is taken: $(clean "$(head -c 300 -- "$f" 2>/dev/null | head -n 1)" 300); CMD not run" >&2; exit 75
    else rm -f -- "$f"; fi
  done
  flock -u 8; exec 8>&-   # reserved: the mutex is free again, and CMD never sees fd 8
elif [ -n "$CLASS" ]; then
  printf 'who=%s class=%s\n' "$(clean "$WHO" 64)" "$CLASS" > "$QDIR/$ME" || { echo "heavy-run: cannot write a ticket in $QDIR" >&2; exit 22; }
else
  : > "$QDIR/$ME" || { echo "heavy-run: cannot write a ticket in $QDIR" >&2; exit 22; }
fi
QPOLL=${HEAVY_RUN_QPOLL:-2}
[[ "$QPOLL" =~ ^[1-9][0-9]{0,3}$ ]] || QPOLL=2

have=0   # set ONLY by a flock that succeeded: any other way out of the loop below (an error included) never runs CMD
deadline=$((SECONDS + WAIT)); said=0
while :; do
  n=$(ahead)
  if [ "$n" = 0 ]; then   # first in line: only now may we try the lock
    step=$((deadline - SECONDS)); [ $step -gt "$POLL" ] && step=$POLL
    got=0
    if [ "$said" = 0 ] || [ $step -le 0 ]; then flock -n 9 && got=1
    else flock -w "$step" 9 && got=1; fi
    # won: look at the queue again (r1 F1). A priority or earlier ticket may have arrived while this run sat in flock(1)
    # (up to POLL seconds); then give the lock back and keep waiting, so the order holds at the lock too.
    if [ "$got" = 1 ]; then n=$(ahead); [ "$n" = 0 ] && { have=1; break; }; flock -u 9; fi
  fi
  if [ "$said" = 0 ]; then
    last=$(says "$n")
    if [ "$WAIT" -eq 0 ]; then echo "heavy-run: busy: $last; not waiting (--wait 0)" >&2; exit 75; fi
    echo "heavy-run: waiting up to ${WAIT}s (one heavy job per host${CLASS:+, class=$CLASS}): $last" >&2; said=1
  else
    now=$(says "$n"); [ "$now" != "$last" ] && { echo "heavy-run: still waiting: $now" >&2; last=$now; }
  fi
  [ $SECONDS -lt $deadline ] || break
  if [ "$n" != 0 ]; then s=$((deadline - SECONDS)); [ $s -gt "$QPOLL" ] && s=$QPOLL; sleep "$s"; fi
done
rm -f -- "$QDIR/$ME"   # holding, or giving up: either way we are out of the line
[ "$have" = 1 ] || { echo "heavy-run: not acquired in ${WAIT}s; held by: $(says "$(ahead)"); CMD not run" >&2; exit 75; }

# a priority run is logged before it runs, or it does not run (r1 F6): 74, CMD not run, the lock given back by the exit
if [ "$PRIOSET" = 1 ]; then   # who jumped the line and why, one line per run that took the slot (LOCK.priority.log)
  PLOG="$LOCK.priority.log"; perr=""
  if [ -L "$PLOG" ] || { [ -e "$PLOG" ] && [ ! -f "$PLOG" ]; }; then perr="is not a regular file"
  elif ! printf '%s who=%s host=%s why=%s cmd=%s\n' "$(date +%Y-%m-%dT%H:%M:%S%z)" "$(clean "$WHO" 64)" \
         "$(clean "$(hostname -s 2>/dev/null || hostname)" 64)" "$(clean "$PRIO" 200)" "$(clean "$*" 200)" 2>/dev/null >> "$PLOG"; then
    perr="could not be written"; fi
  [ -z "$perr" ] || { echo "heavy-run: the priority log $PLOG $perr; a priority run is never run unlogged; CMD not run" >&2; exit 74; }
fi
# ours: say so in the holder file (written whole, then renamed), and take it away only while it is still ours
tok="pid=$$ start=$(date +%Y-%m-%dT%H:%M:%S%z)"
line="who=$(clean "$WHO" 64) host=$(clean "$(hostname -s 2>/dev/null || hostname)" 64) $tok cwd=$(clean "$PWD" 160) cmd=$(clean "$*" 200)"
[ "$PRIOSET" = 0 ] || line="$line priority=$(clean "$PRIO" 200)"
[ -z "$CLASS" ] || line="$line class=$CLASS"
printf '%s\n' "$line" > "$HOLDER.$$" && mv -f -- "$HOLDER.$$" "$HOLDER"
trap 'grep -qF -- "$tok" "$HOLDER" 2>/dev/null && rm -f -- "$HOLDER"; rm -f -- "$HOLDER.$$" "$QDIR/$ME"' EXIT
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
