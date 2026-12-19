#!/usr/bin/env bash
# One mutant per rule of scripts/heavy-run.sh; tests/test-heavy-run.sh must go red for each. By hand, not under run.sh,
# and NOT through heavy-run: it is a small script's test, not a heavy job, and the tests use their own private lock.
# Each test run is bounded by MUTANT_TIMEOUT (default 60 s); a hang there counts as RED (killed).
# Each mutant must apply exactly once (else it tests nothing and the runner fails); the script is restored and its
# sha256 checked after every mutant. ONLY=<regex> runs a few.
set -uo pipefail
R="$(cd "$(dirname "$0")/.." && pwd)"; S="$R/scripts/heavy-run.sh"; T="$R/tests/test-heavy-run.sh"
orig=$(mktemp "${XDG_RUNTIME_DIR:-$HOME/.cache}/perturb-heavy-run.XXXXXX") || exit 1
cp -p -- "$S" "$orig"; h0=$(sha256sum < "$S")
PT=$(mktemp -d "${XDG_RUNTIME_DIR:-$HOME/.cache}/perturb-heavy-run.d.XXXXXX") || exit 1
trap 'cp -p -- "$orig" "$S"; rm -f -- "$orig"; rm -rf -- "$PT"' EXIT
# Every test run gets a hard bound (Sen 2026-12-15: a mutant that hangs the test counts as killed, never as hung).
# timeout signals the whole process group; the test's own temp dir lives under $PT, which is emptied after each run
# because a killed test never reaches its EXIT trap.
TMO=${MUTANT_TIMEOUT:-60}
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
    124) echo "$name: RED (hung; killed at ${TMO}s)" ;;
    *) echo "$name: RED" ;;
  esac
  cp -p -- "$orig" "$S"
  [ "$(sha256sum < "$S")" = "$h0" ] || { echo "$name: RESTORE FAILED"; exit 1; }
}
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
mutant "no-limit job keeps the lock" '"${JOB[@]}" "$@" 9>&-; exit $?; fi'         '"${JOB[@]}" "$@"; exit $?; fi'
mutant "status not CMD's"          'kill "$spid" 2>/dev/null; wait "$spid" 2>/dev/null; exit "$rc"; fi' 'kill "$spid" 2>/dev/null; wait "$spid" 2>/dev/null; exit 0; fi'
mutant "inherited ignores kept"    'JOB=(env --default-signal=HUP,INT --)'        'JOB=()'
# the step timeout (Flow 140dd8ea): a hang is a result, never a held host
mutant "timeout never fires"       'clock "$TIMEOUT" "$$" < /dev/null'            'clock 999999 "$$" < /dev/null'
mutant "TIMEOUT not 124"           'named as one)" >&2
exit 124'                                                                          'named as one)" >&2
exit 0'
mutant "kill spares the group"     'kill -KILL -- -"$pid" 2>/dev/null   #'        'kill -KILL -- "$pid" 2>/dev/null   #'
mutant "no own process group"      'set -m
if [ -t 0 ]'                                                                       'set +m
if [ -t 0 ]'
mutant "stop not passed on"        "trap 'kill -TERM -- -\"\$pid\" 2>/dev/null' TERM INT HUP" "trap '' TERM INT HUP"
mutant "bad --timeout accepted"    '[[ "$TIMEOUT" =~ ^[0-9]{1,6}$ ]] ||'          'true ||'
mutant "HEAVY_RUN_TIMEOUT ignored" 'TIMEOUT=${HEAVY_RUN_TIMEOUT:-7200}; TIMEOUTSET=0' 'TIMEOUT=7200; TIMEOUTSET=0'
mutant "--host drops --timeout"    'tmo=" --timeout $TIMEOUT"'                    'tmo=""'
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
mutant "remote wait dropped"       '--wait $WAIT$tmo --who'                        '--wait 0$tmo --who'
mutant "remote DIR ignored"        'run="cd -- $(q "$DIR") && export'              'run="cd -- / && export'
mutant "no mise PATH remote"       'export PATH=\"\$HOME/.local/bin:\$HOME/.local/share/mise/shims:\$PATH\"' 'export PATH=\"\$PATH\"'
mutant "probe ignores DIR"         'cd -- $(q "$DIR") 2>/dev/null || exit 3;'     'true;'
mutant "probe ignores script"      '[ -f $(q "$SELF") ] || exit 4;'               'true;'
mutant "bad host name accepted"    'okname "$h" || { echo'                         'true || { echo'
mutant "--dir alone accepted"      '[ "$DIRSET" = 0 ] || [ -n "$HOST" ] ||'       'true ||'
echo "$n mutants, problems=$problems"
[ $problems -eq 0 ]
