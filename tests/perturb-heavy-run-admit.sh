#!/usr/bin/env bash
# One mutant per rule of the ADMISSION CAP in scripts/heavy-run.sh (the settle record, the deadline, the meter's
# bound), of the --host knob forwarding, of the queue (FIFO per class, the queue lock, the bounded holder reader, the
# frozen exception and its confinement, what a waiter costs), and of the payload meter scripts/heavy-run-meter.sh.
# tests/test-heavy-run-meter.sh, then tests/test-heavy-run-admit.sh run for every mutant (the admit suite only when the
# meter suite is green). By hand, not under run.sh, and NOT through heavy-run: two small suites on their own temp dirs
# and stubs (run it under ionice/nice on a shared host).
# A mutant is RED only when the check it targets fails (xreview r1 of #681, item 7): each mutant names its intended
# check as an ERE over the suites' "FAIL: " lines; a red run whose failures miss it is NOT AS INTENDED, a problem, and
# so is a run killed at the bound (MUTANT_TIMEOUT, default 240 s) unless the intended pattern is KILLED.
# Each mutant must apply exactly once (else it tests nothing and the runner fails); both scripts are restored and their
# sha256 checked after every mutant. ONLY=<regex> runs a few. Every run's output is kept: MUTANT_LOGS=<dir> (default
# a new dir under ${XDG_STATE_HOME:-~/.local/state}/dreamteam/perturb-heavy-run-admit), control.log then NNN-<name>.log.
set -uo pipefail
R="$(cd "$(dirname "$0")/.." && pwd)"; S="$R/scripts/heavy-run.sh"; MS="$R/scripts/heavy-run-meter.sh"
TA="$R/tests/test-heavy-run-admit.sh"; TM="$R/tests/test-heavy-run-meter.sh"
orig=$(mktemp "${XDG_RUNTIME_DIR:-$HOME/.cache}/perturb-hr-admit.XXXXXX") || exit 1
origm=$(mktemp "${XDG_RUNTIME_DIR:-$HOME/.cache}/perturb-hr-meter.XXXXXX") || exit 1
cp -p -- "$S" "$orig"; cp -p -- "$MS" "$origm"; h0=$(sha256sum < "$S"); hm0=$(sha256sum < "$MS")
PT=$(mktemp -d "${XDG_RUNTIME_DIR:-$HOME/.cache}/perturb-hr-admit.d.XXXXXX") || exit 1
trap 'cp -p -- "$orig" "$S"; cp -p -- "$origm" "$MS"; rm -f -- "$orig" "$origm"; rm -rf -- "$PT"' EXIT
LOGS=${MUTANT_LOGS:-${XDG_STATE_HOME:-$HOME/.local/state}/dreamteam/perturb-heavy-run-admit/$(date +%Y%m%d-%H%M%S)}
mkdir -p -- "$LOGS" || exit 1
echo "logs: $LOGS"
TMO=${MUTANT_TIMEOUT:-240}
runtest() {   # runtest LOG: 0 green, 1 red, 124 killed at the bound; both suites' output goes to LOG
  local rc t
  : > "$1"
  for t in "$TM" "$TA"; do
    mkdir -p -- "$PT/x"
    TMPDIR="$PT/x" XDG_RUNTIME_DIR="$PT/x" timeout -k 5 "$TMO" env -u CLAUDECODE bash "$t" >> "$1" 2>&1; rc=$?
    rm -rf -- "$PT/x"
    case $rc in 0) ;; 124|137) echo "KILLED at ${TMO}s: $t" >> "$1"; return 124 ;; *) return 1 ;; esac
  done
  return 0
}
t0=$SECONDS; runtest "$LOGS/control.log"; rc=$?
[ $rc -eq 0 ] || { echo "CONTROL: the unmutated suites are not green (rc $rc) within ${TMO}s ($LOGS/control.log)"; exit 1; }
echo "control: unmutated suites green in $((SECONDS - t0))s (bound ${TMO}s each)"
problems=0; n=0
mutant() {   # file (S or MS), name, old text, new text (each must occur exactly once), intended check (ERE on FAIL lines)
  local f=$1 name=$2 want=$5 log hit
  [ -n "${ONLY:-}" ] && ! [[ "$name" =~ $ONLY ]] && return
  n=$((n + 1)); log="$LOGS/$(printf '%03d' "$n")-${name//[^A-Za-z0-9._-]/_}.log"
  if ! OLD=$3 NEW=$4 python3 -c '
import os, sys
p = sys.argv[1]; s = open(p).read(); o, w = os.environ["OLD"], os.environ["NEW"]
if s.count(o) != 1: sys.exit(3)
open(p, "w").write(s.replace(o, w))' "$f"; then
    echo "$name: NOT APPLIED"; problems=$((problems + 1)); return
  fi
  runtest "$log"; rc=$?
  hit=$(grep -E -m 1 -e "^FAIL: ($want)" "$log")
  case $rc in
    0) echo "$name: NOT RED ($log)"; problems=$((problems + 1)) ;;
    124) if [ "$want" = KILLED ]; then echo "$name: RED (killed at ${TMO}s, as intended)"
         elif [ -n "$hit" ]; then echo "$name: RED (intended: ${hit:0:150}; then killed at ${TMO}s)"
         else echo "$name: KILLED, NOT AS INTENDED ($log)"; problems=$((problems + 1)); fi ;;
    *) if [ -n "$hit" ]; then echo "$name: RED (intended: ${hit:0:150})"
       else echo "$name: RED BUT NOT AS INTENDED (wanted /$want/; first: $(grep -m 1 '^FAIL: ' "$log" | cut -c1-150)) ($log)"; problems=$((problems + 1)); fi ;;
  esac
  cp -p -- "$orig" "$S"; cp -p -- "$origm" "$MS"
  [ "$(sha256sum < "$S")" = "$h0" ] && [ "$(sha256sum < "$MS")" = "$hm0" ] || { echo "$name: RESTORE FAILED"; exit 1; }
}
# heavy-run.sh: the admission check
mutant "$S" "no admission"              '  admit; ar=$?' '  ar=0' 'over load: rc|over-load line'
mutant "$S" "load limit ignored"        "if awk -v l=\"\$l\" -v m=\"\$lim\" 'BEGIN { exit !(m > 0 && l >= m) }'; then over=1; fi" ':' 'over load: rc|over-load line'
mutant "$S" "payload limit ignored"     'if [ "$AMAXPAY" != 0 ] && [ "$p" -ge "$AMAXPAY" ]; then over=1; fi' ':' 'over payload: rc|payload line'
mutant "$S" "payload off by one"        '[ "$p" -ge "$AMAXPAY" ]; then over=1; fi' '[ "$p" -gt "$AMAXPAY" ]; then over=1; fi' 'over payload: rc|payload line'
mutant "$S" "load default 3 x nproc"    'printf "%.1f", 1.5 * n' 'printf "%.1f", 3 * n' 'over load: rc|over-load line'
mutant "$S" "payload default 7"         'AMAXPAY=${HEAVY_RUN_MAX_PAYLOAD:-6}' 'AMAXPAY=${HEAVY_RUN_MAX_PAYLOAD:-7}' "defaults: '"
mutant "$S" "settle default 0"          'ASETTLE=${HEAVY_RUN_ADMIT_SETTLE:-15}' 'ASETTLE=${HEAVY_RUN_ADMIT_SETTLE:-0}' "defaults: '"
mutant "$S" "unreadable meter is under" 'over=1; reading="the meter cannot read' 'over=0; reading="the meter cannot read' 'meter fail: rc|no meter: rc'
mutant "$S" "poll floor gone"           '[ "$APOLL" -ge 30 ] || APOLL=30' ':' 'poll floor: '
mutant "$S" "wait 0 waits"              '[ "$WAIT" -gt 0 ] || { echo "heavy-run: admission: ${MYID' 'true || { echo "heavy-run: admission: ${MYID' '--wait 0: rc'
# Without the deadline check before the nap, the no-time-left check before the next reading (item 2) still stops the
# late run, so this mutant changes only how the expiry is said ("no time left for a reading", not "over the cap to the
# deadline"): its intended check is the expiry line, not "late reading ran".
mutant "$S" "no deadline after a wait"  'before_dl || { echo "heavy-run: admission: ${MYID:-this host} over the cap to the' 'true || { echo "heavy-run: admission: ${MYID:-this host} over the cap to the' 'expiry line: '
mutant "$S" "expiry not 75"             '[ "$ar" = 0 ] || { exec {AFD}>&-; jobrec 75 $((SECONDS - t_in)) 0 "$@"; exit 75; }' '[ "$ar" = 0 ] || { exec {AFD}>&-; jobrec 75 $((SECONDS - t_in)) 0 "$@"; exit 0; }' 'expiry: rc'
mutant "$S" "admission lock not taken"  'if ! flock -n "$AFD"; then   # another start' 'if false; then   # another start' 'settle-slow-launch: the second job started'
mutant "$S" "job keeps the lock"          'env --default-signal=HUP,INT,PIPE -- "${JOB[@]}" 9>&- {AFD}>&- <&0 &' 'env --default-signal=HUP,INT,PIPE -- "${JOB[@]}" 9>&- <&0 &' 'job got the admission lock'
mutant "$S" "admission lock on fd 8"    '  exec {AFD}>>"$ALOCK" ||' '  AFD=8; exec 8>>"$ALOCK" ||' 'caller fd 8 lost'
mutant "$S" "heavy class only"          'if [ "$ADMIT" = 1 ]; then
  tok=' 'if [ "$ADMIT" = 1 ] && [ "$CLASS" = heavy ]; then
  tok=' '--small: rc|--long: rc'
mutant "$S" "both 0 still meters"       'if [ "$AMAXPAY" != 0 ] || [ -z "$AMAXLOAD" ] || awk' 'if true || [ -z "$AMAXLOAD" ] || awk' 'off: rc'
mutant "$S" "holder: no admitting"      ' admitting cwd=%s' ' cwd=%s' 'admitting line'
mutant "$S" "admit lock link followed"  'if [ -L "$f" ] || { [ -e "$f" ] && [ ! -f "$f" ]; }; then
      echo "heavy-run: $(clean "$f" 160) is not a regular file; refusing to use it' 'if false; then
      echo "heavy-run: $(clean "$f" 160) is not a regular file; refusing to use it' 'admit lock link'
mutant "$S" "bad MAX_LOAD accepted"     '[ -z "$AMAXLOAD" ] || [[ "$AMAXLOAD" =~' 'true || [[ "$AMAXLOAD" =~' 'HEAVY_RUN_MAX_LOAD=[^:]*: rc'
mutant "$S" "bad MAX_PAYLOAD accepted"  '[[ "$AMAXPAY" =~ ^[0-9]{1,3}$ ]] ||' 'true ||' 'HEAVY_RUN_MAX_PAYLOAD=[^:]*: rc'
mutant "$S" "bad ADMIT_POLL accepted"   '[[ "$APOLL" =~ ^[0-9]{1,5}$ ]] ||' 'true ||' 'HEAVY_RUN_ADMIT_POLL=abc: rc'
mutant "$S" "bad ADMIT_SETTLE accepted" '[[ "$ASETTLE" =~ ^(0|[1-9][0-9]{1,2})$ ]] ||' 'true ||' 'HEAVY_RUN_ADMIT_SETTLE=x: rc'
mutant "$S" "bad MAX_HOLD accepted"     'if [ "$CLASS" = heavy ] && ! [[ "${HEAVY_RUN_MAX_HOLD:-3600}"' 'if false && ! [[ "${HEAVY_RUN_MAX_HOLD:-3600}"' 'HEAVY_RUN_MAX_HOLD=[^:]*: rc|--host bad hold'
mutant "$S" "--host forwards nothing"   '[ -z "${!v:-}" ] || run="$run && export $v=$(q "${!v}")"' ':' '--host forward: rc|run string'
mutant "$S" "--host forwards hold only" 'for v in HEAVY_RUN_MAX_HOLD HEAVY_RUN_MAX_LOAD HEAVY_RUN_MAX_PAYLOAD HEAVY_RUN_PARALLEL; do' 'for v in HEAVY_RUN_MAX_HOLD; do' '--host forward: rc|run string'
mutant "$S" "--host leaves the parallel cap" 'HEAVY_RUN_MAX_PAYLOAD HEAVY_RUN_PARALLEL; do' 'HEAVY_RUN_MAX_PAYLOAD; do' '--host parallel: rc'
# heavy-run.sh: the settle record (round 1 of #681, item 1)
mutant "$S" "settle 1-9 accepted"       '[[ "$ASETTLE" =~ ^(0|[1-9][0-9]{1,2})$ ]]' '[[ "$ASETTLE" =~ ^[0-9]{1,3}$ ]]' 'HEAVY_RUN_ADMIT_SETTLE=(1|9|05): rc'
mutant "$S" "settle record not read"    '        recread
' '        REC=""
' 'settle wait: rc'
mutant "$S" "record not written at admission" '[ "$ASETTLE" = 0 ] || recwrite || { flock -u "$AFD";' 'true || { flock -u "$AFD";' 'record outlives wrapper'
mutant "$S" "record not rewritten after the launch" '[ "$ASETTLE" = 0 ] || recwrite || echo' 'true || echo' 'settle-slow-launch: the second job started'
mutant "$S" "admission lock let go before the launch" 'CMD not run" >&2; return 1; }
        return 0' 'CMD not run" >&2; return 1; }
        flock -u "$AFD"; return 0' 'settle-slow-launch: the second job started'
mutant "$S" "signal trap set after the record write" "$(printf '%s\n' "trap 'stop=1; kill -TERM -- \"-\$jp\" 2>/dev/null || kill -TERM \"\$jp\" 2>/dev/null' TERM INT HUP" 'if [ "$ADMIT" = 1 ]; then' '  [ "$ASETTLE" = 0 ] || recwrite || echo "heavy-run: admission: cannot write the settle record $(clean "$AREC" 160) after the launch; the window runs from the admission" >&2' 'fi')" "$(printf '%s\n' 'if [ "$ADMIT" = 1 ]; then' '  [ "$ASETTLE" = 0 ] || recwrite' 'fi' "trap 'stop=1; kill -TERM -- \"-\$jp\" 2>/dev/null || kill -TERM \"\$jp\" 2>/dev/null' TERM INT HUP")" 'settle-launch-signal'
mutant "$S" "a waited-out record waits again" '            settled=$REC
' '            :
' 'future record: rc'
mutant "$S" "future record not clamped" '[ "$s" -le $((ASETTLE * 1000000)) ] || s=$((ASETTLE * 1000000))   # from the future' ':   # from the future' 'future record: rc'
mutant "$S" "settle --wait 0 waits"     '[ "$WAIT" -gt 0 ] || { echo "heavy-run: admission: the last start on this host' 'true || { echo "heavy-run: admission: the last start on this host' 'settle --wait 0: rc'
# heavy-run.sh: the deadline after a reading and the meter's bound (item 2)
mutant "$S" "no deadline check after a reading" '        if ! { [ "$WAIT" = 0 ] && [ "$reads" = 1 ]; } && ! before_dl; then' '        if false; then' 'slow meter ran late: rc'
mutant "$S" "meter not bounded by the time left" '[ "$s" -ge 20000000 ] || mt=$(us_s "$s")' ':' 'meter bound: rc'
mutant "$S" "--wait 0 first reading bounded" 'if [ "$WAIT" -gt 0 ] || [ "$reads" -gt 0 ]; then' 'if true; then' '--wait 0 slow meter: rc'
# heavy-run.sh: FIFO per class (the ticket queue; these pins pass on main, so red comes from the mutants), the memory-floor
# exception, submitted= on the holder line, and --queue never capped under CLAUDECODE
mutant "$S" "ticket order ignored"      'if [[ "$b" < "$ME" ]] || { [ -n "$mk" ] && [ "$b" = "$mk" ]; }; then older+=(1); else older+=(0); fi' 'older+=(0)' 'small jumped the queue|two-slot jump'
mutant "$S" "one queue for every class" 'QDIR="$LOCK.queue"' 'QDIR="${HEAVY_RUN_LOCK:-$HOME/.cache/heavy-job.lock}.queue"' 'small ticket blocked (heavy|long)|heavy ticket blocked small'
mutant "$S" "mem waiter counts ahead"   'if [ "${l:0:4}" = "mem " ]; then k=$((k + 1));' 'if false; then k=$((k + 1));' 'mem waiter blocked'
mutant "$S" "holder: no submitted"      'class=$CLASS${SHW} $tok submitted=$SUBMITTED slot=' 'class=$CLASS${SHW} $tok slot=' 'holder line has no submitted=|submitted vs start'
mutant "$S" "--queue capped"            '[ "$QUEUE" = 0 ] && [ "$NEXTSET" = 0 ] && [ "$ATTACHED" = 0 ] && [ -n "${CLAUDECODE:-}" ]' '[ "$NEXTSET" = 0 ] && [ "$ATTACHED" = 0 ] && [ -n "${CLAUDECODE:-}" ]' '--queue capped|--queue --json capped'
# heavy-run.sh: the queue lock and the bounded holder reader (item 6). The look's own hold on the queue lock has no
# mutant: once tickets are named and written under it, a look counts every older ticket, so dropping the look's hold
# changes no outcome the suites can see (an equivalent mutant; the lock stays as defence in depth).
mutant "$S" "ticket written outside the queue lock" 'flock -w 10 "$QFD" || { echo "heavy-run: the queue lock' 'true || { echo "heavy-run: the queue lock' 'take-atomic'
mutant "$S" "holder read without the bounded reader" '    h=${HOLDL[$((k - 1))]:-}
    [ -n "$h" ] || continue' '    f=$LOCK; [ "$k" = 1 ] || f="$LOCK.$k"; h=""; { IFS= read -r -n 600 h < "$f.holder"; } 2>/dev/null
    [ -n "$h" ] || continue' 'holder-fifo'
# heavy-run.sh: what a waiter costs (item nine)
mutant "$S" "per-ticket python restored" 'mapfile -t lines < <(qread "${#hp[@]}" "${hp[@]}" "${tk[@]}")' 'mapfile -t lines < <(qread "${#hp[@]}" "${hp[@]}"); for ((j = 0; j < ${#tk[@]}; j += 3)); do mapfile -t -O "${#lines[@]}" lines < <(qread 0 "${tk[@]:$j:3}"); done' '16 python3 per look'
mutant "$S" "qpoll floor gone"          '[ "$QPOLL" -ge "$QMIN" ] || QPOLL=$QMIN' ':' '16 QPOLL=2 naps'
mutant "$S" "qpoll floor default 1"     'QMIN=${HEAVY_RUN_QPOLL_MIN:-30}' 'QMIN=${HEAVY_RUN_QPOLL_MIN:-1}' '16 QPOLL=2 naps'
mutant "$S" "qpoll default 2"           'QPOLL=${HEAVY_RUN_QPOLL:-30}' 'QPOLL=${HEAVY_RUN_QPOLL:-2}' '16 QPOLL default naps'
mutant "$S" "queue dir not made 0700"   'chmod 700 -- "$QDIR" 2>/dev/null ||' 'true ||' 'queue dir mode'
# heavy-run.sh: the frozen exception, its confinement and the waiter's identity (item 4)
mutant "$S" "frozen ignored"            'elif [ "${older[$i]}" = 1 ] && ! frozen "$c"; then' 'elif [ "${older[$i]}" = 1 ]; then' 'frozen ticket blocked|two slots frozen|probe with frozen head'
mutant "$S" "freeze above ignored"      '    [ -n "$cg" ] || break
    cg=${cg%/*}' '    break' 'parent freeze ignored'
mutant "$S" "root freeze not read"      '    [ -n "$cg" ] || break
    cg=${cg%/*}' '    cg=${cg%/*}
    [ -n "$cg" ] || break' 'root freeze ignored'
mutant "$S" "dotdot path followed"      '  [[ "$cg" =~ (^|/)\.\.?(/|$) ]] && return 1
' '' 'frozen-confined-dotdot'
mutant "$S" "relative path followed"    '  [[ "$cg" == /* ]] || return 1
' '' 'frozen-confined-relative'
mutant "$S" "waiter identity not checked" 'if s1 is None or (st != b"0" and s1 != st):' 'if s1 is None:' 'pid reuse frozen'
# heavy-run-meter.sh: what counts as a working payload
mutant "$MS" "meter: sleep counts"            'sleep|flock|heavy-run.sh|heavy-run-meter.sh) return 0 ;;' 'flock|heavy-run.sh|heavy-run-meter.sh) return 0 ;;' 'waiter-only: '
mutant "$MS" "meter: flock counts"            'sleep|flock|heavy-run.sh|heavy-run-meter.sh) return 0 ;;' 'sleep|heavy-run.sh|heavy-run-meter.sh) return 0 ;;' 'waiter-only: '
mutant "$MS" "meter: heavy-run.sh program"    'sleep|flock|heavy-run.sh|heavy-run-meter.sh) return 0 ;;' 'sleep|flock|heavy-run-meter.sh) return 0 ;;' 'waiter-only: '
mutant "$MS" "meter: script operand counts"   'case "${s##*/}" in heavy-run.sh|heavy-run-meter.sh) return 0 ;; esac' ':' 'waiter-only: |fresh helper: '
mutant "$MS" "meter: substring basename"      'case "${s##*/}" in heavy-run.sh|heavy-run-meter.sh) return 0 ;; esac' 'case "$s" in *heavy-run.sh|*heavy-run-meter.sh) return 0 ;; esac' 'test-heavy-run.sh: '
mutant "$MS" "meter: wrapper counts"          "[ \"\${A[1]:-}\" = -c ] && [[ \"\${A[2]:-}\" == *'heavy-run: unit '* ]] && return 0" ':' 'waiter-only: '
mutant "$MS" "meter: --host ssh counts"       'ssh) sshrun && return 0 ;;' 'ssh) ;;' '--host ssh: |ssh bash heavy-run: '
mutant "$MS" "meter: age ignored"             '-ge "$MINAGE_CS" ] && return 0' '-ge 0 ] && return 0' 'fresh helper: '
mutant "$MS" "meter: age 11 s"                'MINAGE_CS=1000' 'MINAGE_CS=1100' "10 s: '"
mutant "$MS" "meter: child cgroups ignored"   'for f in "$1"/cgroup.procs "$1"/**/cgroup.procs; do' 'for f in "$1"/cgroup.procs; do' 'child cgroup: '
mutant "$MS" "meter: systemctl failure = 0"   '|| cant "systemctl --user list-units"' '|| true' 'systemctl fail: rc'
mutant "$MS" "meter: second load field"       'read -r load _ <' 'read -r _ load _ <' 'no units: rc'
mutant "$MS" "meter: nproc unchecked"         '[[ "$np" =~ ^[1-9][0-9]{0,4}$ ]] || cant "nproc"' ':' 'nproc (0|junk): rc'
mutant "$MS" "meter: any unit name"           '[[ "$u" =~ ^heavy-run-[A-Za-z0-9_.@:-]+\.service$ ]] && units+=("$u")' 'units+=("$u")' 'gone units: rc'
mutant "$MS" "meter: clock unchecked"         'read -r up _ < "$PROC/uptime" 2>/dev/null || cant "the clock ($PROC/uptime)"' 'read -r up _ < "$PROC/uptime" 2>/dev/null; up=${up:-1000.00}' 'clock: rc'
# heavy-run-meter.sh: unknown is not idle (item 3), and the ssh exclusion is the remote command's (item 5)
mutant "$MS" "meter: show failure is idle"    '|| cant "systemctl --user show $u"' '|| cg=""' 'show fail: rc'
mutant "$MS" "meter: read error after the open is idle" 'pids=$(cat -- "$f" 2>/dev/null)' 'pids=$(while read -r x; do echo "$x"; done < "$f" 2>/dev/null; true)' 'read after check: rc'
mutant "$MS" "meter: unreadable cmdline is idle" '|| { [ ! -e "$PROC/$pid" ] || cant "$PROC/$pid/cmdline"; continue; }' '|| continue' 'cmdline unreadable: rc'
mutant "$MS" "meter: unreadable stat is idle" '|| { [ ! -e "$PROC/$pid" ] || cant "$PROC/$pid/stat"; continue; }' '|| continue' 'stat unreadable: rc'
mutant "$MS" "meter: a gone pid is unknown"   '{ [ ! -e "$PROC/$pid" ] || cant "$PROC/$pid/cmdline"; continue; }' '{ cant "$PROC/$pid/cmdline"; }' 'vanished pid: rc'
mutant "$MS" "meter: any ssh mention excluded" 'ssh) sshrun && return 0 ;;' 'ssh) for s in "${A[@]:1}"; do [[ "$s" != *heavy-run.sh* ]] || return 0; done ;;' 'ssh option mention|ssh cat mention'
mutant "$MS" "meter: any command word excluded" '[[ "$c" =~ $re ]]' '[[ "$c" == *heavy-run.sh* ]]' 'ssh cat mention'
mutant "$MS" "meter: option values not skipped" '      -[BbcDEeFIiJLlmOoPpQRSWw]) i=$((i + 2)) ;;' '      -[BbcDEeFIiJLlmOoPpQRSWw]) i=$((i + 1)) ;;' 'ssh -i value'
# the lead's next mark reaches a run that holds the slot over the cap (2026-12-30)
mutant "$S" "mark: a waiting mark is ignored"  '! mark_waits || return 2' ':' 'mark-admit: order '
mutant "$S" "mark: a set-aside mark counts"    '[ "$AHEAD" -gt 0 ] && [ "$(nfree)" = 0 ]' '[ "$(nfree)" = 0 ]' 'mark-admit: a mark on a ticket set aside'
mutant "$S" "mark: the slot is kept"           'rm -f -- "$HOLDER"; flock -u 9; flock -u "$QFD"; have=0' 'rm -f -- "$HOLDER"; flock -u "$QFD"; have=0' 'mark-admit: order '
mutant "$S" "mark: the holder file stays"      'mark next; marked=next; rm -f -- "$HOLDER"; flock -u 9' 'mark next; marked=next; flock -u 9' 'mark-admit hand-over holder: '
mutant "$S" "mark: its ticket is not set aside" 'mark next; marked=next; rm -f -- "$HOLDER"' 'marked=next; rm -f -- "$HOLDER"' 'mark-admit hand-over ticket: '
mutant "$S" "mark: letting go is not said"     '(over the admission cap): the slot is let go to it$(nextsays)' '(over the admission cap)' 'mark-admit said: '
echo "$n mutants, problems=$problems (logs: $LOGS)"
[ $problems -eq 0 ]
