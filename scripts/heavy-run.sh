#!/usr/bin/env bash
# heavy-run.sh: run one heavy job (a full test suite, a mutant run, a build) on this host only when no other lane's
# heavy job is running (Sen 2026-12-15 00:24). Two full suites at once on serialhub turned a timing test red
# (realmwatch #653 run 1, 905 s under double load; it passed 5/5 alone); a per-lane lock queued only that lane's own runs.
#
#   heavy-run.sh [--wait SECS] [--who NAME] -- CMD [ARG...]
#
# One flock on one path per host (HEAVY_RUN_LOCK, default ~/.cache/heavy-job.lock). Free: CMD runs at once. Held:
# it says who holds it (lane, host, pid, start time, working dir, command), waits up to SECS (default 2700 = 45 min;
# 0 = do not wait), and says again whenever the holder changes. Not acquired in time: exit 75, CMD never ran.
# Otherwise the exit status is CMD's own.
#
# Only this wrapper holds the lock; CMD runs with fd 9 closed. A job that leaves a process behind (a test suite's
# stray `sleep infinity`, measured on serialhub 2026-12-15: it held the host for 45+ min after its suite ended) can
# never keep the host locked. The trade-off: if this wrapper itself is killed, the lock frees while CMD may still run.
# The holder file (LOCK.holder) is for people to read, never trusted for a decision: the flock alone decides.
# NAME: --who, else AGENT_MAIL_FROM, else ASK_WHO, else the login user.
# Exit: CMD's status · 75 not acquired in time · 22 usage (also a lock path that is a symlink or not a regular file).
set -uo pipefail

usage() { echo "usage: heavy-run.sh [--wait SECS] [--who NAME] -- CMD [ARG...]" >&2; exit 22; }
clean() { printf '%s' "$1" | LC_ALL=C tr -c '[:print:]' '?' | head -c "${2:-200}"; }   # printf: a here-string adds a newline

WAIT=2700
WHO="${AGENT_MAIL_FROM:-${ASK_WHO:-${USER:-$(id -un)}}}"
while [ $# -gt 0 ]; do
  case "$1" in
    --wait) [ $# -ge 2 ] || usage; WAIT=$2; shift 2 ;;
    --who)  [ $# -ge 2 ] || usage; WHO=$2; shift 2 ;;
    --) shift; break ;;
    *) usage ;;
  esac
done
[ $# -ge 1 ] || usage
[[ "$WAIT" =~ ^[0-9]{1,6}$ ]] || { echo "heavy-run: --wait must be whole seconds (0-999999)" >&2; exit 22; }
WAIT=$((10#$WAIT))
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

have=0   # set ONLY by a flock that succeeded: any other way out of the block below (an error included) never runs CMD
if flock -n 9; then
  have=1
else
  last=$(holder)
  if [ "$WAIT" -eq 0 ]; then echo "heavy-run: busy: $last; not waiting (--wait 0)" >&2; exit 75; fi
  echo "heavy-run: waiting up to ${WAIT}s (one heavy job per host): $last" >&2
  deadline=$((SECONDS + WAIT))
  while [ $SECONDS -lt $deadline ]; do
    step=$((deadline - SECONDS)); [ $step -gt "$POLL" ] && step=$POLL
    if flock -w "$step" 9; then have=1; break; fi
    now=$(holder); [ "$now" != "$last" ] && { echo "heavy-run: still waiting: $now" >&2; last=$now; }
  done
fi
[ "$have" = 1 ] || { echo "heavy-run: not acquired in ${WAIT}s; held by: $(holder); CMD not run" >&2; exit 75; }

# ours: say so in the holder file (written whole, then renamed), and take it away only while it is still ours
tok="pid=$$ start=$(date +%Y-%m-%dT%H:%M:%S%z)"
line="who=$(clean "$WHO" 64) host=$(clean "$(hostname -s 2>/dev/null || hostname)" 64) $tok cwd=$(clean "$PWD" 160) cmd=$(clean "$*" 200)"
printf '%s\n' "$line" > "$HOLDER.$$" && mv -f -- "$HOLDER.$$" "$HOLDER"
trap 'grep -qF -- "$tok" "$HOLDER" 2>/dev/null && rm -f -- "$HOLDER"; rm -f -- "$HOLDER.$$"' EXIT
"$@" 9>&-   # never the lock: a process the job leaves behind must not hold the host
