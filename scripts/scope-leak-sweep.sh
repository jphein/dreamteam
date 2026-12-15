#!/usr/bin/env bash
# scope-leak-sweep.sh: find (and with --stop, stop) dreamteam-*.scope units that a test run left behind.
#
#   scope-leak-sweep.sh [--stop] [--min-age SECS]
#
# A test leak (friction cce39c2): scope-attach.sh's `systemd-run --scope … sleep infinity`, reached from a test, leaves
# a dreamteam-<dir>.scope whose only process is that sleep, long after its suite ended. 19 were swept on serialhub and
# familiar on 2026-12-15, the oldest 13.8 days old.
#
# Each user scope named dreamteam-*.scope is judged, right now, and called LEAK only if all three hold (Sen 02:47):
#   (a) it holds exactly one process, and that process is `sleep infinity`;
#   (b) that process is older than SECS (default 7200 = 2 h);
#   (c) no OTHER process on this host has its working dir inside that process's working dir (so a gate or a lane
#       still working in the clone is never touched). A " (deleted)" cwd counts as its path; a cwd of / or $HOME
#       is too wide to judge and is kept.
# Everything else is KEEP, with the reason. Default: list only. --stop: stop each LEAK, judging it again just before.
# LEAK means "an anchor nothing uses", whatever made it: a test's, or a finished lane's anchor that cleanup-marker did
# not stop (the first live run, 2026-12-15, found two of those on familiar and one on serialhub beside 19 test leaks).
# Either is safe to stop: scope-attach.sh starts a new anchor on the next spawn when the scope is not active.
# A lane's anchor while the lane works (processes in its dir) fails (c) and is kept.
# Exit: 0 · 1 a stop failed · 22 usage. Seams for tests: SCOPE_SWEEP_PROC (/proc), SCOPE_SWEEP_CGROUP
# (/sys/fs/cgroup), SCOPE_SWEEP_HZ (getconf CLK_TCK); systemctl from PATH.
set -uo pipefail

usage() { echo "usage: scope-leak-sweep.sh [--stop] [--min-age SECS]" >&2; exit 22; }
STOP=0; MIN=7200
while [ $# -gt 0 ]; do
  case "$1" in
    --stop) STOP=1; shift ;;
    --min-age) [ $# -ge 2 ] || usage; MIN=$2; shift 2 ;;
    *) usage ;;
  esac
done
[[ "$MIN" =~ ^[0-9]{1,8}$ ]] || usage
MIN=$((10#$MIN))
PROC=${SCOPE_SWEEP_PROC:-/proc}; CG=${SCOPE_SWEEP_CGROUP:-/sys/fs/cgroup}
HZ=${SCOPE_SWEEP_HZ:-$(getconf CLK_TCK 2>/dev/null || echo 100)}
[[ "$HZ" =~ ^[1-9][0-9]{0,5}$ ]] || HZ=100
clean() { printf '%s' "$1" | LC_ALL=C tr -c '[:print:]' '?' | head -c 200; }

age_of() {   # seconds since pid $1 started, from its stat (field 22) and uptime; empty if unreadable
  local st rest up
  st=$(cat "$PROC/$1/stat" 2>/dev/null) || return
  rest=${st##*) }
  # shellcheck disable=SC2206
  local f=($rest)
  [[ "${f[19]:-}" =~ ^[0-9]+$ ]] || return
  up=$(cut -d' ' -f1 "$PROC/uptime" 2>/dev/null) || return
  awk -v u="$up" -v s="${f[19]}" -v hz="$HZ" 'BEGIN { a = u - s / hz; if (a < 0) a = 0; printf "%d", a }'
}

judge() {   # prints "LEAK pid age cwd" or "KEEP <reason>" for scope $1
  local u=$1 cg f pids p cmd age c q qp qc others=""
  cg=$(systemctl --user show -p ControlGroup --value "$u" 2>/dev/null)
  f="$CG$cg/cgroup.procs"
  [ -n "$cg" ] && [ -r "$f" ] || { echo "KEEP no cgroup"; return; }
  mapfile -t pids < "$f"
  [ "${#pids[@]}" -eq 1 ] || { echo "KEEP (a) ${#pids[@]} processes"; return; }
  p=${pids[0]}
  [[ "$p" =~ ^[0-9]+$ ]] || { echo "KEEP (a) unreadable pid"; return; }
  cmd=$(tr '\0' ' ' < "$PROC/$p/cmdline" 2>/dev/null)
  case "$cmd" in "sleep infinity "|"/usr/bin/sleep infinity "|"/bin/sleep infinity ") ;;
    *) echo "KEEP (a) not a lone sleep infinity: $(clean "$cmd")"; return ;; esac
  age=$(age_of "$p")
  [ -n "$age" ] || { echo "KEEP (b) age unreadable"; return; }
  [ "$age" -gt "$MIN" ] || { echo "KEEP (b) ${age}s old, not over ${MIN}s"; return; }
  c=$(readlink "$PROC/$p/cwd" 2>/dev/null); c=${c% (deleted)}
  case "$c" in ""|/|"$HOME"|"$HOME/") echo "KEEP (c) cwd '$(clean "$c")' too wide to judge"; return ;; esac
  for q in "$PROC"/[0-9]*; do
    qp=${q##*/}; [ "$qp" = "$p" ] && continue
    qc=$(readlink "$q/cwd" 2>/dev/null) || continue; qc=${qc% (deleted)}
    case "$qc" in "$c"|"$c"/*) others="$others $qp" ;; esac
  done
  [ -z "$others" ] || { echo "KEEP (c) other processes in $(clean "$c"):$others"; return; }
  echo "LEAK $p $age $c"
}

rc=0; n=0; leaks=0
while read -r u; do
  case "$u" in dreamteam-*.scope) ;; *) continue ;; esac
  n=$((n + 1))
  v=$(judge "$u")
  case "$v" in
    LEAK*)
      read -r _ p age c <<<"$v"
      leaks=$((leaks + 1))
      if [ $STOP -eq 0 ]; then echo "LEAK $(clean "$u") pid=$p age=${age}s cwd=$(clean "$c")"; continue; fi
      v2=$(judge "$u")   # again, just before the stop
      case "$v2" in LEAK*) ;; *) echo "KEEP $(clean "$u"): changed before the stop: ${v2#KEEP }"; continue ;; esac
      if systemctl --user stop "$u" 2>/dev/null; then echo "STOPPED $(clean "$u") pid=$p age=${age}s cwd=$(clean "$c")"
      else echo "FAILED $(clean "$u"): stop refused"; rc=1; fi ;;
    *) echo "KEEP $(clean "$u"): ${v#KEEP }" ;;
  esac
done < <(systemctl --user list-units --type=scope --all --no-legend --plain 'dreamteam-*.scope' 2>/dev/null | awk '{print $1}')
echo "scope-leak-sweep: $n dreamteam scope(s), $leaks leak(s)$([ $STOP -eq 1 ] && echo ", stop mode" || echo ", list only")"
exit $rc
