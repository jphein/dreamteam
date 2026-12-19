#!/usr/bin/env bash
# A normal-only copy of scripts/heavy-run.sh for tests/test-heavy-run.sh section 18 (an older copy still waiting in
# a queue): main at bbac54d with its comment lines removed and its default host list blanked; the code is otherwise
# unchanged. Never run it outside the test.
set -uo pipefail

usage() { echo "usage: heavy-run.sh [--host auto|HOST [--dir DIR]] [--wait SECS] [--who NAME] -- CMD [ARG...]  |  heavy-run.sh --probe" >&2; exit 22; }
clean() { printf '%s' "$1" | LC_ALL=C tr -c '[:print:]' '?' | head -c "${2:-200}"; }   # printf: a here-string adds a newline

WAIT=2700; PROBE=0   # never from the environment
WHO="${AGENT_MAIL_FROM:-${ASK_WHO:-${USER:-$(id -un)}}}"
HOST=""; DIR=""; DIRSET=0
while [ $# -gt 0 ]; do
  case "$1" in
    --wait) [ $# -ge 2 ] || usage; WAIT=$2; shift 2 ;;
    --who)  [ $# -ge 2 ] || usage; WHO=$2; shift 2 ;;
    --probe) PROBE=1; shift ;;
    --host) [ $# -ge 2 ] || usage; HOST=$2; shift 2 ;;
    --dir)  [ $# -ge 2 ] || usage; DIR=$2; DIRSET=1; shift 2 ;;
    --) shift; break ;;
    *) usage ;;
  esac
done
if [ "${PROBE:-0}" = 1 ]; then [ $# -eq 0 ] || usage; else [ $# -ge 1 ] || usage; fi
[[ "$WAIT" =~ ^[0-9]{1,6}$ ]] || { echo "heavy-run: --wait must be whole seconds (0-999999)" >&2; exit 22; }
WAIT=$((10#$WAIT))
[ "$DIRSET" = 0 ] || [ -n "$HOST" ] || { echo "heavy-run: --dir goes with --host" >&2; exit 22; }
[ "$PROBE" = 0 ] || [ -z "$HOST" ] || { echo "heavy-run: --probe asks this host; it does not go with --host" >&2; exit 22; }

if [ -n "$HOST" ]; then   # run on a lane host (see the header); this host's lock is never touched here
  okname() { [[ "$1" =~ ^[A-Za-z0-9][A-Za-z0-9.-]{0,62}$ ]]; }
  if [ "$HOST" = auto ]; then read -r -a HOSTS <<< "${HEAVY_RUN_HOSTS-}"; else HOSTS=("$HOST"); fi
  [ "${#HOSTS[@]}" -ge 1 ] || { echo "heavy-run: HEAVY_RUN_HOSTS is empty" >&2; exit 22; }
  for h in "${HOSTS[@]}"; do okname "$h" || { echo "heavy-run: not a host name: $(clean "$h" 64)" >&2; exit 22; }; done
  [ -n "$DIR" ] || DIR=$PWD
  SELF=${HEAVY_RUN_REMOTE_SCRIPT:-$(readlink -f -- "$0")}
  ME=$(hostname -s 2>/dev/null || hostname)
  SSH=${HEAVY_RUN_SSH:-ssh}
  q() { printf '%q' "$1"; }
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
  run="$run && exec bash $(q "$SELF") --wait $WAIT --who $(q "$WHO") --"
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

tok="pid=$$ start=$(date +%Y-%m-%dT%H:%M:%S%z)"
line="who=$(clean "$WHO" 64) host=$(clean "$(hostname -s 2>/dev/null || hostname)" 64) $tok cwd=$(clean "$PWD" 160) cmd=$(clean "$*" 200)"
printf '%s\n' "$line" > "$HOLDER.$$" && mv -f -- "$HOLDER.$$" "$HOLDER"
trap 'grep -qF -- "$tok" "$HOLDER" 2>/dev/null && rm -f -- "$HOLDER"; rm -f -- "$HOLDER.$$" "$QDIR/$ME"' EXIT
if env --default-signal=HUP,INT true 2>/dev/null; then
  env --default-signal=HUP,INT -- "$@" 9>&-
else
  echo "heavy-run: this env has no --default-signal; the job keeps the signal dispositions it inherited" >&2
  "$@" 9>&-
fi
