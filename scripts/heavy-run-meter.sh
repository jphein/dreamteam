#!/usr/bin/env bash
# heavy-run-meter.sh: how loaded is this host for one more heavy job? (Flow ad0149a0, 2026-12-25: three gate hosts reached
# a 1-min load of 33-69 because heavy-run admitted jobs by its own slot count alone, blind to every job started another
# way and to the other classes' units.) Host-agnostic; heavy-run.sh's admission check reads it before every start.
#
#   heavy-run-meter.sh            one line: payload=N load=L nproc=P
#   heavy-run-meter.sh --json     {"payload":N,"load":L,"nproc":P,"units":[{"unit":"...","payload":true|false}, ...]}
#
# load is the first field of /proc/loadavg (the 1-min load), nproc the CPUs this process may use (nproc).
# payload is the number of heavy-run units with a WORKING payload. A unit is every active user service named
# heavy-run-*.service (systemctl --user list-units); it is WORKING when its cgroup (ControlGroup, and every cgroup below
# it) holds a process that has run at least 10 s and is none of heavy-run's own waiting processes:
#   - heavy-run.sh itself (its program, or a shell's script operand, is heavy-run.sh; its subshells share that command
#     line) and this meter;
#   - the unit's wrapper, the `bash -c 'echo "heavy-run: unit ...'` line --detach starts;
#   - sleep (heavy-run's queue and admission naps) and flock (its lock wait, flock -w: up to a minute on a one-slot host).
#     A job's own sleep or flock is never alone: the job's other processes are in the same cgroup and count.
# The 10 s is the rule proven on a loaded host (2026-12-25): a CPU-time rule counted waiters as working, because a
# waiter's helpers (ps, grep, date, python3 reading a ticket) burn CPU; they live milliseconds to seconds, a payload has
# run 10 s. Age is read from /proc: uptime less the process's start time (field 22 of /proc/PID/stat, in clock ticks).
#   - the ssh of a --host run (an ssh whose REMOTE COMMAND runs heavy-run.sh: `bash .../heavy-run.sh` or `exec bash
#     .../heavy-run.sh`, as --host sends it): its job runs, and is metered, on the far host. Any other ssh a job
#     starts counts, one that only mentions heavy-run.sh (in an option, a file name, an argument) too.
# A HEURISTIC FOR A COOPERATING FLEET (xreview r1 of #681, item 5): the meter reads command lines, which a process sets
# itself, so a payload that names itself sleep, flock or heavy-run.sh is not seen, and an idle old process is counted.
# It is a count of how the fleet's own jobs look, never a security boundary. Admission does not depend on it seeing a
# NEW payload: the settle record (heavy-run.sh, ADMISSION CAP) keeps the next start out for the settle window anyway.
# Not counted: a heavy job that runs outside a heavy-run unit (an attached run, plain ssh); the load sees it.
#
# Exit: 0 read · 3 cannot read (systemctl list-units or a unit's show failed, no load, no nproc, a cgroup, cmdline or stat
# that is still there but cannot be read; one line on stderr says what; nothing on stdout) · 22 usage. A unit that went
# away between the list and the look (an empty ControlGroup, no cgroup dir) and a process that exited are not payload.
# Seams (tests): HEAVY_RUN_SYSTEMCTL (the systemctl command), HEAVY_RUN_CGROOT (default /sys/fs/cgroup), HEAVY_RUN_PROC
# (default /proc: its PID/cmdline, PID/stat and uptime, the clock), HEAVY_RUN_LOADAVG (default /proc/loadavg),
# HEAVY_RUN_NPROC (a number; default nproc), HEAVY_RUN_CLK_TCK (default getconf CLK_TCK).
set -uo pipefail
shopt -s nullglob globstar
JSON=0
case "${1:-}" in
  '') ;;
  --json) JSON=1; [ $# -eq 1 ] || { echo "usage: heavy-run-meter.sh [--json]" >&2; exit 22; } ;;
  *) echo "usage: heavy-run-meter.sh [--json]" >&2; exit 22 ;;
esac
SYSTEMCTL=${HEAVY_RUN_SYSTEMCTL:-systemctl}
CGROOT=${HEAVY_RUN_CGROOT:-/sys/fs/cgroup}
PROC=${HEAVY_RUN_PROC:-/proc}
MINAGE_CS=1000   # 10 s, in hundredths
cant() { echo "heavy-run-meter: cannot read: $*" >&2; exit 3; }
# a login-less shell (ssh, a unit) may lack the user bus address; the user manager's runtime dir is the usual one
[ -n "${XDG_RUNTIME_DIR:-}" ] || { [ ! -d "/run/user/$(id -u)" ] || export XDG_RUNTIME_DIR="/run/user/$(id -u)"; }

read -r load _ < "${HEAVY_RUN_LOADAVG:-/proc/loadavg}" 2>/dev/null || cant "the load (${HEAVY_RUN_LOADAVG:-/proc/loadavg})"
[[ "$load" =~ ^[0-9]{1,6}(\.[0-9]{1,3})?$ ]] || cant "the load is not a number"
np=${HEAVY_RUN_NPROC:-$(nproc 2>/dev/null)}
[[ "$np" =~ ^[1-9][0-9]{0,4}$ ]] || cant "nproc"
tck=${HEAVY_RUN_CLK_TCK:-$(getconf CLK_TCK 2>/dev/null)}
[[ "$tck" =~ ^[1-9][0-9]{0,5}$ ]] || cant "CLK_TCK"
read -r up _ < "$PROC/uptime" 2>/dev/null || cant "the clock ($PROC/uptime)"
[[ "$up" =~ ^([0-9]{1,12})\.([0-9]{2})$ ]] || cant "the clock is not a number"
up_cs=$((10#${BASH_REMATCH[1]} * 100 + 10#${BASH_REMATCH[2]}))

list=$("$SYSTEMCTL" --user list-units --type=service --state=active --no-legend --plain 'heavy-run-*' 2>/dev/null) \
  || cant "systemctl --user list-units"
units=()
while read -r u _; do
  [[ "$u" =~ ^heavy-run-[A-Za-z0-9_.@:-]+\.service$ ]] && units+=("$u")
done <<< "$list"

# sshrun: the ssh in A runs heavy-run.sh as its REMOTE COMMAND (the words after the destination, joined as ssh joins
# them): `bash .../heavy-run.sh` or `exec bash .../heavy-run.sh` at a command start, as heavy-run --host sends it. A
# mention anywhere else (an option's value such as -o ProxyCommand=..., a file name, an argument) is not enough.
sshrun() {
  local i=1 n=${#A[@]} c re='(^|[;&|[:space:]])(exec[[:space:]]+)?bash[[:space:]]+([^[:space:]]*/)?heavy-run\.sh([[:space:]]|$)'
  while [ "$i" -lt "$n" ]; do   # options: those that take a value skip it (ssh(1)); -- ends them
    case "${A[$i]}" in
      --) i=$((i + 1)); break ;;
      -[BbcDEeFIiJLlmOoPpQRSWw]) i=$((i + 2)) ;;
      -*) i=$((i + 1)) ;;
      *) break ;;
    esac
  done
  [ "$((i + 1))" -lt "$n" ] || return 1   # no destination, or no command after it
  c="${A[*]:$((i + 1))}"
  [[ "$c" =~ $re ]]
}
waiter() {   # the argv in A: one of heavy-run's own waiting processes (see the header)?
  local b0=${A[0]##*/} i s
  case "$b0" in
    sleep|flock|heavy-run.sh|heavy-run-meter.sh) return 0 ;;
    ssh) sshrun && return 0 ;;   # a --host run's ssh: its job is the far host's
    bash|sh|dash)
      [ "${A[1]:-}" = -c ] && [[ "${A[2]:-}" == *'heavy-run: unit '* ]] && return 0
      for ((i = 1; i < ${#A[@]}; i++)); do   # the script operand: the first word that is no option
        s=${A[$i]}; case "$s" in -*) continue ;; esac
        case "${s##*/}" in heavy-run.sh|heavy-run-meter.sh) return 0 ;; esac
        break
      done ;;
  esac
  return 1
}
# working <cgroup dir>: does it (or one below it) hold a payload process? An object that is GONE (a cgroup removed, a
# process that exited during the look) is not payload; one that is still there but cannot be read is unknown, and
# unknown is cant (exit 3: heavy-run counts it as over), never idle (xreview r1 of #681, item 3). cat, not read, reads
# cgroup.procs: read gives the same status for an error after the open as for the end of the file.
working() {
  local f pid pids st f22 A
  for f in "$1"/cgroup.procs "$1"/**/cgroup.procs; do
    pids=$(cat -- "$f" 2>/dev/null) || { [ ! -d "${f%/*}" ] || cant "$f"; continue; }   # its cgroup gone: not payload
    for pid in $pids; do
      [[ "$pid" =~ ^[0-9]{1,9}$ ]] || cant "$f (not a pid list)"
      { mapfile -d '' -t A < "$PROC/$pid/cmdline"; } 2>/dev/null || { [ ! -e "$PROC/$pid" ] || cant "$PROC/$pid/cmdline"; continue; }
      [ "${#A[@]}" -gt 0 ] || continue                                    # a zombie or a kernel thread
      waiter && continue
      st=$(cat -- "$PROC/$pid/stat" 2>/dev/null) || { [ ! -e "$PROC/$pid" ] || cant "$PROC/$pid/stat"; continue; }
      st=${st##*) }; read -r -a f22 <<< "$st"
      [[ "${f22[19]:-}" =~ ^[0-9]{1,20}$ ]] || cant "$PROC/$pid/stat (no start time)"
      [ $((up_cs - 10#${f22[19]} * 100 / tck)) -ge "$MINAGE_CS" ] && return 0
    done
  done
  return 1
}
payload=0; out=()
for u in "${units[@]}"; do
  cg=$("$SYSTEMCTL" --user show -p ControlGroup --value "$u" 2>/dev/null) || cant "systemctl --user show $u"   # unknown, never idle; an empty value: the unit is gone
  w=false
  if [ -n "$cg" ] && [ -d "$CGROOT$cg" ] && working "$CGROOT$cg"; then w=true; payload=$((payload + 1)); fi
  out+=("$u" "$w")
done
if [ "$JSON" = 1 ]; then
  printf '{"payload":%d,"load":%s,"nproc":%d,"units":[' "$payload" "$load" "$np"
  for ((i = 0; i < ${#out[@]}; i += 2)); do
    [ "$i" = 0 ] || printf ','
    printf '{"unit":"%s","payload":%s}' "${out[$i]}" "${out[$((i + 1))]}"   # the name matched [A-Za-z0-9_.@:-] above
  done
  printf ']}\n'
else
  printf 'payload=%d load=%s nproc=%d\n' "$payload" "$load" "$np"
fi
