#!/usr/bin/env bash
# One mutant per rule of the ADMISSION CAP in scripts/heavy-run.sh, of the --host knob forwarding, and of the payload
# meter scripts/heavy-run-meter.sh; tests/test-heavy-run-admit.sh or tests/test-heavy-run-meter.sh must go red for each
# (both run for every mutant). By hand, not under run.sh, and NOT through heavy-run: two small suites on their own
# temp dirs and stubs (run it under ionice/nice on a shared host).
# Each test run is bounded by MUTANT_TIMEOUT (default 180 s); a hang there counts as RED (killed).
# Each mutant must apply exactly once (else it tests nothing and the runner fails); both scripts are restored and their
# sha256 checked after every mutant. ONLY=<regex> runs a few.
set -uo pipefail
R="$(cd "$(dirname "$0")/.." && pwd)"; S="$R/scripts/heavy-run.sh"; MS="$R/scripts/heavy-run-meter.sh"
TA="$R/tests/test-heavy-run-admit.sh"; TM="$R/tests/test-heavy-run-meter.sh"
orig=$(mktemp "${XDG_RUNTIME_DIR:-$HOME/.cache}/perturb-hr-admit.XXXXXX") || exit 1
origm=$(mktemp "${XDG_RUNTIME_DIR:-$HOME/.cache}/perturb-hr-meter.XXXXXX") || exit 1
cp -p -- "$S" "$orig"; cp -p -- "$MS" "$origm"; h0=$(sha256sum < "$S"); hm0=$(sha256sum < "$MS")
PT=$(mktemp -d "${XDG_RUNTIME_DIR:-$HOME/.cache}/perturb-hr-admit.d.XXXXXX") || exit 1
trap 'cp -p -- "$orig" "$S"; cp -p -- "$origm" "$MS"; rm -f -- "$orig" "$origm"; rm -rf -- "$PT"' EXIT
TMO=${MUTANT_TIMEOUT:-180}
runtest() {   # 0 green, 1 red, 124 killed at the bound
  local rc t
  for t in "$TM" "$TA"; do
    mkdir -p -- "$PT/x"
    TMPDIR="$PT/x" XDG_RUNTIME_DIR="$PT/x" timeout -k 5 "$TMO" env -u CLAUDECODE bash "$t" > /dev/null 2>&1; rc=$?
    rm -rf -- "$PT/x"
    case $rc in 0) ;; 124|137) return 124 ;; *) return 1 ;; esac
  done
  return 0
}
t0=$SECONDS; runtest; rc=$?
[ $rc -eq 0 ] || { echo "CONTROL: the unmutated suites are not green (rc $rc) within ${TMO}s"; exit 1; }
echo "control: unmutated suites green in $((SECONDS - t0))s (bound ${TMO}s each)"
problems=0; n=0
mutant() {   # file (S or MS), name, old text, new text (each must occur exactly once)
  local f=$1 name=$2
  [ -n "${ONLY:-}" ] && ! [[ "$name" =~ $ONLY ]] && return
  n=$((n + 1))
  if ! OLD=$3 NEW=$4 python3 -c '
import os, sys
p = sys.argv[1]; s = open(p).read(); o, w = os.environ["OLD"], os.environ["NEW"]
if s.count(o) != 1: sys.exit(3)
open(p, "w").write(s.replace(o, w))' "$f"; then
    echo "$name: NOT APPLIED"; problems=$((problems + 1)); return
  fi
  runtest; case $? in
    0) echo "$name: NOT RED"; problems=$((problems + 1)) ;;
    124) echo "$name: RED (hung; killed at ${TMO}s)" ;;
    *) echo "$name: RED" ;;
  esac
  cp -p -- "$orig" "$S"; cp -p -- "$origm" "$MS"
  [ "$(sha256sum < "$S")" = "$h0" ] && [ "$(sha256sum < "$MS")" = "$hm0" ] || { echo "$name: RESTORE FAILED"; exit 1; }
}
# heavy-run.sh: the admission check
mutant "$S" "no admission"              'admit || { exec 8>&-; jobrec 75' 'true || { exec 8>&-; jobrec 75'
mutant "$S" "load limit ignored"        "if awk -v l=\"\$l\" -v m=\"\$lim\" 'BEGIN { exit !(m > 0 && l >= m) }'; then over=1; fi" ':'
mutant "$S" "payload limit ignored"     'if [ "$AMAXPAY" != 0 ] && [ "$p" -ge "$AMAXPAY" ]; then over=1; fi' ':'
mutant "$S" "payload off by one"        '[ "$p" -ge "$AMAXPAY" ]; then over=1; fi' '[ "$p" -gt "$AMAXPAY" ]; then over=1; fi'
mutant "$S" "load default 3 x nproc"    'printf "%.1f", 1.5 * n' 'printf "%.1f", 3 * n'
mutant "$S" "payload default 7"         'AMAXPAY=${HEAVY_RUN_MAX_PAYLOAD:-6}' 'AMAXPAY=${HEAVY_RUN_MAX_PAYLOAD:-7}'
mutant "$S" "settle default 0"          'ASETTLE=${HEAVY_RUN_ADMIT_SETTLE:-15}' 'ASETTLE=${HEAVY_RUN_ADMIT_SETTLE:-0}'
mutant "$S" "unreadable meter is under" 'over=1; reading="the meter cannot read' 'over=0; reading="the meter cannot read'
mutant "$S" "poll floor gone"           '[ "$APOLL" -ge 30 ] || APOLL=30' ':'
mutant "$S" "wait 0 waits"              '[ "$WAIT" -gt 0 ] || { echo "heavy-run: admission:' 'true || { echo "heavy-run: admission:'
mutant "$S" "no deadline after a wait"  'before_dl || { echo "heavy-run: admission: ${MYID:-this host} over the cap to the' 'true || { echo "heavy-run: admission: ${MYID:-this host} over the cap to the'
mutant "$S" "expiry not 75"             'admit || { exec 8>&-; jobrec 75 $((SECONDS - t_in)) 0 "$@"; exit 75; }' 'admit || { exec 8>&-; jobrec 75 $((SECONDS - t_in)) 0 "$@"; exit 0; }'
mutant "$S" "admission lock not taken"  'if ! flock -n 8; then   # another start' 'if false; then   # another start'
mutant "$S" "no settle"                 'if [ "$ASETTLE" != 0 ]; then sleep "$ASETTLE"' 'if false; then sleep "$ASETTLE"'
mutant "$S" "job keeps fd 8"            '  exec 8>&-
fi
held_at=$SECONDS' 'fi
held_at=$SECONDS'
mutant "$S" "heavy class only"          'if [ "$ADMIT" = 1 ]; then
  tok=' 'if [ "$ADMIT" = 1 ] && [ "$CLASS" = heavy ]; then
  tok='
mutant "$S" "both 0 still meters"       'if [ "$AMAXPAY" != 0 ] || [ -z "$AMAXLOAD" ] || awk' 'if true || [ -z "$AMAXLOAD" ] || awk'
mutant "$S" "holder: no admitting"      ' admitting cwd=%s' ' cwd=%s'
mutant "$S" "admit lock link followed"  'if [ -L "$ALOCK" ] ||' 'if false && [ -L "$ALOCK" ] ||'
mutant "$S" "bad MAX_LOAD accepted"     '[ -z "$AMAXLOAD" ] || [[ "$AMAXLOAD" =~' 'true || [[ "$AMAXLOAD" =~'
mutant "$S" "bad MAX_PAYLOAD accepted"  '[[ "$AMAXPAY" =~ ^[0-9]{1,3}$ ]] ||' 'true ||'
mutant "$S" "bad ADMIT_POLL accepted"   '[[ "$APOLL" =~ ^[0-9]{1,5}$ ]] ||' 'true ||'
mutant "$S" "bad ADMIT_SETTLE accepted" '[[ "$ASETTLE" =~ ^[0-9]{1,3}$ ]] ||' 'true ||'
mutant "$S" "bad MAX_HOLD accepted"     'if [ "$CLASS" = heavy ] && ! [[ "${HEAVY_RUN_MAX_HOLD:-3600}"' 'if false && ! [[ "${HEAVY_RUN_MAX_HOLD:-3600}"'
mutant "$S" "--host forwards nothing"   '[ -z "${!v:-}" ] || run="$run && export $v=$(q "${!v}")"' ':'
mutant "$S" "--host forwards hold only" 'for v in HEAVY_RUN_MAX_HOLD HEAVY_RUN_MAX_LOAD HEAVY_RUN_MAX_PAYLOAD; do' 'for v in HEAVY_RUN_MAX_HOLD; do'
# heavy-run.sh: FIFO per class (the ticket queue; these pins pass on main, so red comes from the mutants), the memory-floor
# exception, submitted= on the holder line, and --queue never capped under CLAUDECODE
mutant "$S" "ticket order ignored"      'if [[ "$b" < "$ME" ]]; then older+=(1); else older+=(0); fi' 'older+=(0)'
mutant "$S" "one queue for every class" 'QDIR="$LOCK.queue"' 'QDIR="${HEAVY_RUN_LOCK:-$HOME/.cache/heavy-job.lock}.queue"'
mutant "$S" "mem waiter counts ahead"   'if [ "${l:0:4}" = "mem " ]; then k=$((k + 1));' 'if false; then k=$((k + 1));'
mutant "$S" "holder: no submitted"      'class=$CLASS $tok submitted=$SUBMITTED slot=' 'class=$CLASS $tok slot='
mutant "$S" "--queue capped"            '[ "$QUEUE" = 0 ] && [ "$ATTACHED" = 0 ] && [ -n "${CLAUDECODE:-}" ]' '[ "$ATTACHED" = 0 ] && [ -n "${CLAUDECODE:-}" ]'
# heavy-run.sh: what a waiter costs (item nine) and the frozen exception (Sen 05:44)
mutant "$S" "per-ticket python restored" 'mapfile -t lines < <(ticketheads "${paths[@]}")' 'lines=(); for f in "${paths[@]}"; do lines+=("$(ticketheads "$f")"); done'
mutant "$S" "qpoll floor gone"          '[ "$QPOLL" -ge "$QMIN" ] || QPOLL=$QMIN' ':'
mutant "$S" "qpoll floor default 1"     'QMIN=${HEAVY_RUN_QPOLL_MIN:-30}' 'QMIN=${HEAVY_RUN_QPOLL_MIN:-1}'
mutant "$S" "qpoll default 2"           'QPOLL=${HEAVY_RUN_QPOLL:-30}' 'QPOLL=${HEAVY_RUN_QPOLL:-2}'
mutant "$S" "queue dir not made 0700"   'chmod 700 -- "$QDIR" 2>/dev/null ||' 'true ||'
mutant "$S" "frozen ignored"            'elif [ "${older[$i]}" = 1 ] && ! frozen "${pids[$i]}"; then' 'elif [ "${older[$i]}" = 1 ]; then'
mutant "$S" "freeze above ignored"      '    cg=${cg%/*}
  done' '    cg=/
  done'
# heavy-run-meter.sh: what counts as a working payload
mutant "$MS" "meter: sleep counts"            'sleep|flock|heavy-run.sh|heavy-run-meter.sh) return 0 ;;' 'flock|heavy-run.sh|heavy-run-meter.sh) return 0 ;;'
mutant "$MS" "meter: flock counts"            'sleep|flock|heavy-run.sh|heavy-run-meter.sh) return 0 ;;' 'sleep|heavy-run.sh|heavy-run-meter.sh) return 0 ;;'
mutant "$MS" "meter: heavy-run.sh program"    'sleep|flock|heavy-run.sh|heavy-run-meter.sh) return 0 ;;' 'sleep|flock|heavy-run-meter.sh) return 0 ;;'
mutant "$MS" "meter: script operand counts"   'case "${s##*/}" in heavy-run.sh|heavy-run-meter.sh) return 0 ;; esac' ':'
mutant "$MS" "meter: substring basename"      'case "${s##*/}" in heavy-run.sh|heavy-run-meter.sh) return 0 ;; esac' 'case "$s" in *heavy-run.sh|*heavy-run-meter.sh) return 0 ;; esac'
mutant "$MS" "meter: wrapper counts"          "[ \"\${A[1]:-}\" = -c ] && [[ \"\${A[2]:-}\" == *'heavy-run: unit '* ]] && return 0" ':'
mutant "$MS" "meter: --host ssh counts"       'ssh) for s in "${A[@]:1}"; do [[ "$s" != *heavy-run.sh* ]] || return 0; done ;;' 'ssh) ;;'
mutant "$MS" "meter: age ignored"             '-ge "$MINAGE_CS" ] && return 0' '-ge 0 ] && return 0'
mutant "$MS" "meter: age 11 s"                'MINAGE_CS=1000' 'MINAGE_CS=1100'
mutant "$MS" "meter: child cgroups ignored"   'for f in "$1"/cgroup.procs "$1"/**/cgroup.procs; do' 'for f in "$1"/cgroup.procs; do'
mutant "$MS" "meter: systemctl failure = 0"   '|| cant "systemctl --user list-units"' '|| true'
mutant "$MS" "meter: second load field"       'read -r load _ <' 'read -r _ load _ <'
mutant "$MS" "meter: nproc unchecked"         '[[ "$np" =~ ^[1-9][0-9]{0,4}$ ]] || cant "nproc"' ':'
mutant "$MS" "meter: any unit name"           '[[ "$u" =~ ^heavy-run-[A-Za-z0-9_.@:-]+\.service$ ]] && units+=("$u")' 'units+=("$u")'
mutant "$MS" "meter: clock unchecked"         'read -r up _ < "$PROC/uptime" 2>/dev/null || cant "the clock ($PROC/uptime)"' 'read -r up _ < "$PROC/uptime" 2>/dev/null; up=${up:-1000.00}'
echo "$n mutants, problems=$problems"
[ $problems -eq 0 ]
