#!/usr/bin/env bash
# One mutant per rule of scripts/heavy-run.sh; tests/test-heavy-run.sh must go red for each. By hand, not under run.sh,
# and NOT through heavy-run: it is a small script's test, not a heavy job, and the tests use their own private lock.
# Each test run is bounded by MUTANT_TIMEOUT (default 60 s). A run killed at the bound is a TIMEOUT: a problem line,
# never a pass and never RED, unless TIMEOUT_CAUGHT below names the mutant with the reason its hang is the failure the
# test exists to catch; then it is RED and the line gives that reason.
# Each mutant must apply exactly once (else it tests nothing and the runner fails); the script is restored and its
# sha256 checked after every mutant. ONLY=<regex> runs a few.
set -uo pipefail
R="$(cd "$(dirname "$0")/.." && pwd)"; S="$R/scripts/heavy-run.sh"; T="$R/tests/test-heavy-run.sh"
orig=$(mktemp "${XDG_RUNTIME_DIR:-$HOME/.cache}/perturb-heavy-run.XXXXXX") || exit 1
cp -p -- "$S" "$orig"; h0=$(sha256sum < "$S")
PT=$(mktemp -d "${XDG_RUNTIME_DIR:-$HOME/.cache}/perturb-heavy-run.d.XXXXXX") || exit 1
trap 'cp -p -- "$orig" "$S"; rm -f -- "$orig"; rm -rf -- "$PT"' EXIT
# Every test run gets a hard bound: a mutant that hangs the test is a TIMEOUT, or RED with its reason (above).
# timeout signals the whole process group; the test's own temp dir lives under $PT, which is emptied after each run
# because a killed test never reaches its EXIT trap.
TMO=${MUTANT_TIMEOUT:-150}   # the suite takes ~60 s since section 17 (detach and cap)
runtest() {   # 0 green, 1 red, 124 killed at the bound
  local rc
  mkdir -p -- "$PT/x"
  XDG_RUNTIME_DIR="$PT/x" timeout -k 5 "$TMO" bash "$T" > /dev/null 2>&1; rc=$?
  rm -rf -- "$PT/x"
  case $rc in 0) return 0 ;; 124|137) return 124 ;; *) return 1 ;; esac
}
# positive control: the unmutated script passes, inside the same bound, or no RED below means anything
t0=$SECONDS; runtest; rc=$?
[ $rc -eq 0 ] || { echo "CONTROL: the unmutated test is not green (rc $rc) within ${TMO}s"; exit 1; }
echo "control: unmutated test green in $((SECONDS - t0))s (bound ${TMO}s)"
problems=0; n=0
mutant() {   # name, old text, new text (each must occur exactly once)
  local name=$1
  [ -n "${ONLY:-}" ] && ! [[ "$name" =~ $ONLY ]] && return
  n=$((n + 1))
  if ! OLD=$2 NEW=$3 python3 -c '
import os, sys
p = sys.argv[1]; s = open(p).read(); o, w = os.environ["OLD"], os.environ["NEW"]
if s.count(o) != 1: sys.exit(3)
open(p, "w").write(s.replace(o, w))' "$S"; then
    echo "$name: NOT APPLIED"; problems=$((problems + 1)); return
  fi
  runtest; case $? in
    0) echo "$name: NOT RED"; problems=$((problems + 1)) ;;
    124) if [ -n "${TIMEOUT_CAUGHT[$name]:-}" ]; then echo "$name: RED (timeout counts as caught: ${TIMEOUT_CAUGHT[$name]})"
         else echo "$name: TIMEOUT (killed at ${TMO}s)"; problems=$((problems + 1)); fi ;;
    *) echo "$name: RED" ;;
  esac
  cp -p -- "$orig" "$S"
  [ "$(sha256sum < "$S")" = "$h0" ] || { echo "$name: RESTORE FAILED"; exit 1; }
}
# The opt-in: a mutant whose hang is the failure the test exists to catch, each with why (read from a probe of the
# mutated run: what was waiting, on what, when the bound hit). Any other hang is a TIMEOUT.
declare -A TIMEOUT_CAUGHT=(
  ["timeout never fires"]="the mutant moves the limit to 999999 s, so heavy-run never stops the job in 18r2 that loops forever and waits on it without end; that is the failure the test exists to catch"
  ["no own process group"]="the job runs in the process group of the caller, so the kill at the limit (sent to a group of its own that the job never got) reaches nothing and heavy-run waits without end on the job in 18r2 that loops forever"
  ["stop not passed on"]="the wrapper ignores TERM, INT and HUP and its clock inherits the ignore, so the wrapper cannot stop its own clock and even a job of true waits out the whole 7200 s limit: the first test never returns"
  ["clock holds the output"]="the clock is a bare sleep that never signals the wrapper, so the limit never fires and heavy-run waits without end on the job in 18r2 that loops forever"
  ["dead tickets block"]="a dead ticket counts as live, so every run waits its whole --wait behind tickets whose processes are gone; the test has printed six FAILs (dead-pid ticket blocked: rc 75) before the bound"
)
Q="'"
mutant "no lock at all"            'flock -n 9 && { have=1; break; }'             'true && { have=1; break; }'
mutant "never waits"               'else flock -w "$step" 9 && { have=1; break; }; fi' 'else break; fi'
mutant "wait ignores its bound"    'deadline=$((SECONDS + WAIT))'                 'deadline=$((SECONDS + WAIT * 5))'
mutant "fail-open after an error"  '[ "$have" = 1 ] ||'                           'true ||'
mutant "busy --wait 0 waits"       'if [ "$WAIT" -eq 0 ]; then'                   'if false; then'
mutant "holder file left behind"   'grep -qF -- "$tok" "$HOLDER" 2>/dev/null && rm -f -- "$HOLDER"; ' ''
mutant "holder not written"        "printf ${Q}%s\\n${Q} \"\$line\" > \"\$HOLDER.\$\$\" && mv -f -- \"\$HOLDER.\$\$\" \"\$HOLDER\"" ':'
mutant "no cleaning"               "| LC_ALL=C tr -c ${Q}[:print:]${Q} ${Q}?${Q} |"   '|'
mutant "symlink lock followed"     'if [ -L "$LOCK" ] || { [ -e "$LOCK" ] && [ ! -f "$LOCK" ]; }; then' 'if false; then'
mutant "job inherits the lock"     'else "${JOB[@]}" "$@" 9>&- & fi'              'else "${JOB[@]}" "$@" & fi'
mutant "no-limit job keeps the lock" '"${JOB[@]}" "$@" 9>&-; finish $?; fi'       '"${JOB[@]}" "$@"; finish $?; fi'
mutant "status not CMD's"          'wait "$spid" 2>/dev/null; finish "$rc"; fi'   'wait "$spid" 2>/dev/null; finish 0; fi'
mutant "inherited ignores kept"    'JOB=(env --default-signal=HUP,INT --)'        'JOB=()'
# the step timeout: a hang is a result, never a held host
mutant "timeout never fires"       'clock "$TIMEOUT" "$$" < /dev/null'            'clock 999999 "$$" < /dev/null'
mutant "TIMEOUT not 124"           'never a pass)" >&2
exit 124'                                                                          'never a pass)" >&2
exit 0'
mutant "kill spares the group"     'kill -KILL -- -"$pid" 2>/dev/null   #'        'kill -KILL -- "$pid" 2>/dev/null   #'
mutant "no own process group"      'set -m
if [ -t 0 ]'                                                                       'set +m
if [ -t 0 ]'
mutant "stop not passed on"        "trap 'fwd TERM' TERM; trap 'fwd INT' INT; trap 'fwd HUP' HUP" "trap '' TERM INT HUP"
mutant "bad --timeout accepted"    '[[ "$TIMEOUT" =~ ^[0-9]{1,6}$ ]] ||'          'true ||'
mutant "HEAVY_RUN_TIMEOUT ignored" 'TIMEOUT=${HEAVY_RUN_TIMEOUT:-7200}'         'TIMEOUT=7200'
mutant "--host drops --timeout"    '--wait $WAIT --timeout $TIMEOUT --who'        '--wait $WAIT --who'
# review round 1 (dreamteam#520)
mutant "job status read twice"     'woke=""; wait "$pid"; rc=$?'                  'woke=""; wait "$pid"; wait "$pid"; rc=$?'
mutant "a wake ends supervision"   '  [ -n "$woke" ] || break'                    '  break'
mutant "group not drained"         'do left=1; nap 0.2; done'                     'do left=1; break; done'
mutant "stop before launch runs"   '[ -z "$pending" ] || notrun "$pending"'       ':'
mutant "a job's 75 passed through" 'if [ "$1" -eq 75 ]; then'                     'if false; then'
mutant "no-limit 75 passed through" '"${JOB[@]}" "$@" 9>&-; finish $?; fi'        '"${JOB[@]}" "$@" 9>&-; exit $?; fi'
mutant "stops sent as TERM"        'then kill -s "$1" -- -"$pid"'                 'then kill -s TERM -- -"$pid"'
mutant "old host copy not refused" 'grep -qx timeout ||'                          'true ||'
mutant "--host drops the env limit" '--wait $WAIT --timeout $TIMEOUT --who'       '--wait $WAIT$([ -n "${HEAVY_RUN_TIMEOUT:-}" ] || echo " --timeout $TIMEOUT") --who'
mutant "re-run drops the limit"    'AGAIN=(--wait "$WAIT" --timeout "$TIMEOUT" --who'   'AGAIN=(--wait "$WAIT" --who'
mutant "clock holds the output"    'clock "$TIMEOUT" "$$" < /dev/null > /dev/null 2>&1 9>&- & spid=$!' 'sleep "$TIMEOUT" 9>&- & spid=$!'
mutant "only HUP reset"            'JOB=(env --default-signal=HUP,INT --)'        'JOB=(env --default-signal=HUP --)'
mutant "old env fallback silent"   'echo "heavy-run: this env has no --default-signal; the job keeps the signal dispositions it inherited" >&2' ':'
mutant "old env drops the job"     $'  JOB=()\nfi'                                $'  JOB=(:)\nfi'
mutant "octal wait"                'WAIT=$((10#$WAIT))'                           'WAIT=$((WAIT))'
mutant "who ignores env"           'WHO="${AGENT_MAIL_FROM:-${ASK_WHO:-${USER:-$(id -un)}}}"' 'WHO="${USER:-$(id -un)}"'
mutant "stale note missing"        'h="$h (pid $pid gone: a stale holder file; the lock is held by something else)"' ':'
mutant "no-holder note vague"      'an older heavy-run, or a raw flock on the lock' 'unknown'
mutant "usage accepts no command"  '[ $# -ge 1 ] || usage'                        ':'
mutant "default path elsewhere"    'LOCK=${HEAVY_RUN_LOCK:-$HOME/.cache/heavy-job.lock}' 'LOCK=${HEAVY_RUN_LOCK:-$HOME/heavy-job.lock}'
mutant "no queue: any run tries"   'if [ "$n" = 0 ]; then   # first in line'      'if true; then   # first in line'
mutant "newest first"              '[[ "$b" < "$ME" ]] || continue'                '[[ "$b" > "$ME" ]] || continue'
mutant "pid alone (reuse)"         '[ "$2" = 0 ] || [ "$s" = "$2" ]; }'            'true; }'
mutant "dead tickets block"        'if alive "${BASH_REMATCH[1]}" "${BASH_REMATCH[2]}"; then c=$((c + 1)); else rm -f -- "$f"; fi' 'c=$((c + 1))'
mutant "stale tickets kept"        'c=$((c + 1)); else rm -f -- "$f"; fi'         'c=$((c + 1)); fi'
mutant "holder stays queued"       'rm -f -- "$QDIR/$ME"   # holding'              ':   # holding'
mutant "ticket without start time" '.$$.$(pstart $$ || echo 0)"'                  '.$$.0"'
mutant "symlink queue followed"    'if [ -L "$QDIR" ] || { [ -e "$QDIR" ] && [ ! -d "$QDIR" ]; }; then' 'if false; then'
mutant "no ticket written"         ': > "$QDIR/$ME" ||'                           'true ||'
mutant "probe ignores the queue"   '[ "$n" = 0 ] || { echo "heavy-run: busy: $(says "$n")" ; exit 75; }' ':'
mutant "probe ignores the lock"    'flock -n 9 || { echo "heavy-run: busy: $(holder)"; exit 75; }' ':'
mutant "PROBE from the environment" 'WAIT=2700; PROBE=0   #'                       'WAIT=2700   #'
mutant "auto takes a busy host"    '75) seen+=("$h busy"); [ -n "$busy" ] || busy=$h ;;' '75) seen+=("$h busy"); pick=$h; break ;;'
mutant "probe skipped remote"      'bash $(q "$SELF") --probe >/dev/null 2>&1"' 'true"'
mutant "old copy counted free"     '22) seen+=("$h refuses --probe' '22) pick=$h; break; seen+=("$h refuses --probe'
mutant "--probe with --host"       '[ "$PROBE" = 0 ] || [ -z "$HOST" ] ||'          'true ||'
mutant "unreachable counted free"  '*) seen+=("$h unreachable (rc $r)") ;;'       '*) seen+=("$h free"); pick=$h; break ;;'
mutant "no host runs anyway"       '[ -n "$pick" ] || { echo "heavy-run: no host can run it' 'true || { echo "heavy-run: no host can run it'
mutant "args not quoted"           'for a in "$@"; do run="$run $(q "$a")"; done' 'run="$run $*"'
mutant "this host over ssh"        'if [ "$pick" = "$ME" ]; then exec bash -c "$run"; fi' ':'
mutant "remote wait dropped"       '--wait $WAIT --timeout $TIMEOUT --who'      '--wait 0 --timeout $TIMEOUT --who'
mutant "remote DIR ignored"        'run="cd -- $(q "$DIR") && export'              'run="cd -- / && export'
mutant "no mise PATH remote"       'export PATH=\"\$HOME/.local/bin:\$HOME/.local/share/mise/shims:\$PATH\"' 'export PATH=\"\$PATH\"'
mutant "probe ignores DIR"         'cd -- $(q "$DIR") 2>/dev/null || exit 3;'     'true;'
mutant "probe ignores script"      '[ -f $(q "$SELF") ] || exit 4;'               'true;'
mutant "bad host name accepted"    'okname "$h" || { echo'                         'true || { echo'
mutant "--dir alone accepted"      '[ "$DIRSET" = 0 ] || [ -n "$HOST" ] ||'       'true ||'
# detached, or capped (friction ffbb05b, 2026-12-19). No mutant makes the cap ignore --attached AND drop the
# HEAVY_RUN_CAPPED guard at once: that run caps itself again and again, each in a new process group the bound cannot reach.
mutant "cap ignored"               '[ "$ATTACHED" = 0 ] && [ -n "${CLAUDECODE:-}" ]' '[ "$ATTACHED" = 0 ] && false'
mutant "--attached ignored"        '--attached) ATTACHED=1; shift ;;'             '--attached) shift ;;'
mutant "capped run capped again"   ' && [ -z "${HEAVY_RUN_CAPPED:-}" ]; then'      '; then'
mutant "cap default not 60"        '|| MAX=60'                                     '|| MAX=600'
mutant "stop is not 124"           'run it again with --detach LOG" >&2; exit 124 ;;' 'run it again with --detach LOG" >&2; exit 0 ;;'
mutant "status lost under cap"     '-- "$@"; r=$?
  case $r in'                                                                       '-- "$@"; r=0
  case $r in'
mutant "probe capped"              'if [ "$PROBE" = 0 ] && [ "$ATTACHED" = 0 ] && [ -n' 'if [ "$ATTACHED" = 0 ] && [ -n'
mutant "this host recapped"        'att=""; [ "$pick" != "$ME" ] || att=" --attached"' 'att=""'
mutant "detach status line lost"   'bash "$@"; echo "heavy-run: exit $? at'       'bash "$@"; echo "heavy-run: ran at'
mutant "detach env leaks"          'envs=(-E "PATH=$PATH"); for v in ${!HEAVY_RUN_@}; do' 'envs=(); for v in $(compgen -e); do'
mutant "detach drops HEAVY_RUN_"   'for v in ${!HEAVY_RUN_@}; do envs+='           'for v in ; do envs+='
mutant "relative log allowed"      'case $DETACH in /*) ;; *)'                    'case $DETACH in *) ;; /*)'
mutant "dir-less log allowed"      '[ -d "$(dirname -- "$DETACH")" ] ||'          'true ||'
mutant "detach with attached"      '[ -z "$DETACH" ] || [ "$ATTACHED" = 0 ] ||'   'true ||'
mutant "probe with detach"         '[ "$PROBE" = 0 ] || { [ -z "$DETACH" ] && [ "$ATTACHED" = 0 ]; } ||' 'true ||'
mutant "unit start failure is 0"   '[ "$r" = 0 ] || { echo "heavy-run: systemd-run could not start' 'true || { echo "heavy-run: systemd-run could not start'
mutant "not a user unit"           '--user --collect --quiet'                      '--collect --quiet'
echo "$n mutants, problems=$problems"
[ $problems -eq 0 ]
