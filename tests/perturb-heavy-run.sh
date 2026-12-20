#!/usr/bin/env bash
# One mutant per rule of scripts/heavy-run.sh; tests/test-heavy-run.sh must go red for each. By hand, not under run.sh,
# and NOT through heavy-run: it is a small script's test, not a heavy job, and the tests use their own private lock.
# Each test run is bounded by MUTANT_TIMEOUT (default 120 s); a hang there counts as RED (killed).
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
TMO=${MUTANT_TIMEOUT:-300}   # ~60 s since section 17 (detach and cap); 105 s with sections 18-19 (--priority, and
# --bulk: nine more 2-3 s holders) under the idle I/O class, so 300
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
mutant "no lock at all"            'then flock -n 9 && got=1'                    'then got=1'
mutant "never waits"               'else flock -w "$step" 9 && got=1; fi'         'else break; fi'
mutant "wait ignores its bound"    'deadline=$((SECONDS + WAIT))'                 'deadline=$((SECONDS + WAIT * 5))'
mutant "fail-open after an error"  '[ "$have" = 1 ] ||'                           'true ||'
mutant "busy --wait 0 waits"       'if [ "$WAIT" -eq 0 ]; then'                   'if false; then'
mutant "holder file left behind"   'grep -qF -- "$tok" "$HOLDER" 2>/dev/null && rm -f -- "$HOLDER"; ' ''
mutant "holder not written"        "printf ${Q}%s\\n${Q} \"\$line\" > \"\$HOLDER.\$\$\" && mv -f -- \"\$HOLDER.\$\$\" \"\$HOLDER\"" ':'
mutant "no cleaning"               "| LC_ALL=C tr -c ${Q}[:print:]${Q} ${Q}?${Q} |"   '|'
mutant "symlink lock followed"     'if [ -L "$LOCK" ] || { [ -e "$LOCK" ] && [ ! -f "$LOCK" ]; }; then' 'if false; then'
mutant "job inherits the lock"     'env --default-signal=HUP,INT -- "$@" 9>&-'     'env --default-signal=HUP,INT -- "$@"'
mutant "status not CMD's"          'env --default-signal=HUP,INT -- "$@" 9>&-'     'env --default-signal=HUP,INT -- "$@" 9>&-; exit 0'
mutant "inherited ignores kept"    'env --default-signal=HUP,INT -- "$@" 9>&-'     '"$@" 9>&-'
mutant "only HUP reset"            'env --default-signal=HUP,INT -- "$@" 9>&-'     'env --default-signal=HUP -- "$@" 9>&-'
mutant "old env fallback silent"   'echo "heavy-run: this env has no --default-signal; the job keeps the signal dispositions it inherited" >&2' ':'
mutant "old env drops the job"     $'  "$@" 9>&-\nfi'                              $'  :\nfi'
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
# one ticket form per class since --priority and --bulk, so one mutant each
mutant "ticket without start time" 'else ME="0$ns.$$.$(pstart $$ || echo 0)"; fi' 'else ME="0$ns.$$.0"; fi'
mutant "priority ticket without start time" 'ME="00${ns:0:18}.$$.$(pstart $$ || echo 0)"' 'ME="00${ns:0:18}.$$.0"'
mutant "bulk ticket without start time" 'ME="10${ns:0:18}.$$.$(pstart $$ || echo 0)"' 'ME="10${ns:0:18}.$$.0"'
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
mutant "remote wait dropped"       '--wait $WAIT --who'                            '--wait 0 --who'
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
mutant "priority ticket named as normal" 'if [ "$PRIOSET" = 1 ]; then ME="00${ns' 'if false; then ME="00${ns'
mutant "priority one slot dropped"  'echo "heavy-run: the priority slot is taken: $(clean "$(head -c 300 -- "$f" 2>/dev/null | head -n 1)" 300); CMD not run" >&2; exit 75' ':'
mutant "priority without the lead"  'if [ "$is_lead" = 0 ] && ! [[' 'if false && ! [['
mutant "priority leads not read"    'for l in "${LEADS[@]}"; do [ "$l" = "$WHO" ] && is_lead=1; done' ':'
mutant "priority not logged"        '2>/dev/null >> "$PLOG"; then'                 '2>/dev/null > /dev/null; then'
mutant "priority not in holder"     '[ "$PRIOSET" = 0 ] || line="$line priority=' 'true || line="$line priority='
mutant "priority not sent remote"   '[ "$PRIOSET" = 0 ] || run="$run --priority $(q "$PRIO")"' ':'
mutant "priority reason unchecked"  '{ [ -n "$PRIO" ] && [ "${#PRIO}" -le 200 ] && ! [[ "$PRIO" =~ [[:cntrl:]] ]]; } \' '{ true; } \'
mutant "bulk ticket sorts as normal"  'elif [ -n "$CLASS" ]; then ME="10${ns:0:18}' 'elif [ -n "$CLASS" ]; then ME="0${ns:0:18}0'
mutant "bulk auto-class dropped"     'case "$b" in perturb-*|*mutant*|mut-*) CLASS="bulk(auto)"; break ;; esac' ':'
mutant "--normal ignored"            'elif [ "$PRIOSET" = 0 ] && [ "$NORMAL" = 0 ] && [ "$PROBE" = 0 ]; then' 'elif [ "$PRIOSET" = 0 ] && [ "$PROBE" = 0 ]; then'
mutant "auto-class case-sensitive"   'b=${a##*/}; b=${b,,}' 'b=${a##*/}'
mutant "bulk with priority allowed"  '[ "$BULK" = 0 ] || [ "$PRIOSET" = 0 ] || { echo' 'true || { echo'
mutant "class not in holder"         '[ -z "$CLASS" ] || line="$line class=$CLASS"' ':'
mutant "bulk not sent remote"        '[ "$BULK" = 0 ] || run="$run --bulk"' ':'
mutant "--normal not sent remote"    '[ "$NORMAL" = 0 ] || run="$run --normal"' ':'
mutant "re-run drops --bulk"         '[ "$BULK" = 0 ] || AGAIN+=(--bulk)' ':'
mutant "re-run drops --normal"       '[ "$NORMAL" = 0 ] || AGAIN+=(--normal); }' '}'
mutant "re-run drops --priority"     '[ "$PRIOSET" = 0 ] || AGAIN+=(--priority "$PRIO");' ':;'
# xreview r1 on #526: one mutant per fix
mutant "r1: no second look after the flock" 'if [ "$got" = 1 ]; then n=$(ahead); [ "$n" = 0 ] && { have=1; break; }; flock -u 9; fi' 'if [ "$got" = 1 ]; then have=1; break; fi'
mutant "r1: slot mutex dropped"      'flock -w 10 8 || {'                            'true || {'
mutant "r1: slot by arrival only"    $'    if alive "${BASH_REMATCH[1]}" "${BASH_REMATCH[2]}"; then\n      echo "heavy-run: the priority slot is taken' $'    [[ "$b" < "$ME" ]] || continue\n    if alive "${BASH_REMATCH[1]}" "${BASH_REMATCH[2]}"; then\n      echo "heavy-run: the priority slot is taken'
mutant "r1: slot mutex kept"         'flock -u 8; exec 8>&-'                         ':'
mutant "r1: ticket clock by arithmetic" 'else ME="0$ns.$$'                          'else ME="$(printf %020d "$((10#$ns))").$$'
mutant "r1: clock range unchecked"   '[[ "$ns" =~ ^[1-9][0-9]{18}$ ]] || {'          'true || {'
mutant "r1: unlogged priority run"   '[ -z "$perr" ] || {'                           'true || {'
mutant "r1: failed append unnoticed" 'perr="could not be written"; fi'               'perr=""; fi'
mutant "r1: leads globbed"           'for l in "${LEADS[@]}"; do'                    'for l in $leads; do'
echo "$n mutants, problems=$problems"
[ $problems -eq 0 ]
