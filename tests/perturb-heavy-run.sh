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
# because a killed test never reaches its EXIT trap. For the same reason, and because a --side mutant can disable the
# very stop it is about, any process still naming the temp dir in its command line is KILLed after each run.
# The bound is 210 s: the unmutated test took 89 s on a loaded serialhub on 2026-12-19 with the --side sections
# (bound 90 then), and section 17 (detach and cap) adds about 60 s.
TMO=${MUTANT_TIMEOUT:-210}
sweep() {   # one tr per process; this script's own command line never names $PT
  local d c
  for d in /proc/[0-9]*; do
    c=$(tr '\0' ' ' 2>/dev/null < "$d/cmdline") || continue
    [[ $c == *"$PT/"* ]] && kill -KILL "${d#/proc/}" 2>/dev/null
  done
  return 0
}
runtest() {   # 0 green, 1 red, 124 killed at the bound
  local rc
  mkdir -p -- "$PT/x"
  XDG_RUNTIME_DIR="$PT/x" timeout -k 5 "$TMO" bash "$T" > /dev/null 2>&1; rc=$?
  sweep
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
mutant "ticket without start time" '.$$.$(pstart $$ || echo 0)"'                  '.$$.0"'
mutant "symlink queue followed"    'if [ -L "$QDIR" ] || { [ -e "$QDIR" ] && [ ! -d "$QDIR" ]; }; then' 'if false; then'
mutant "no ticket written"         ': > "$QDIR/$ME" ||'                           'true ||'
mutant "probe ignores the queue"   '[ "$n" = 0 ] || { echo "heavy-run: busy: $(says "$n")" ; exit 75; }' ':'
mutant "probe ignores the lock"    'flock -n 9 || { echo "heavy-run: busy: $(holder)"; exit 75; }' ':'
mutant "PROBE from the environment" 'WAIT=2700; PROBE=0;'                         'WAIT=2700;'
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
# --side (TOOLING-FRICTION 2026-12-16 08:28)
mutant "sides in the caller's group" 'setsid bash -c "$(declare -f pstart)"'      'bash -c "$(declare -f pstart)"'
mutant "no KILL for the group"     'kill -KILL -- "-$g" 2>/dev/null'              ':'
mutant "watchdog ignores the wrapper" '[ "$(pstart "$hr")" = "$hs" ]; do sleep 1' 'true; do sleep 1'
mutant "side-max ignored"          'end=$((SECONDS + max))'                       'end=$((SECONDS + max * 100))'
mutant "sides keep the lock fd"    '{SO}>&- 9>&-)'                                '{SO}>&-)'
mutant "status lost with sides"    'exit "$rc"'                                   'exit 0'
mutant "side-max unchecked"        '[[ "$SIDEMAX" =~ ^[1-9][0-9]{0,5}$ ]]'        '[[ "$SIDEMAX" =~ ^[0-9]+$ ]]'
mutant "probe takes sides"         '[ $# -eq 0 ] && [ ${#SIDES[@]} -eq 0 ] || usage' '[ $# -eq 0 ] || usage'
mutant "remote sides dropped"      'for s in "${SIDES[@]}"; do run="$run --side $(q "$s")"; done' ':'
mutant "remote side-max dropped"   'run="$run --side-max $SIDEMAX"'               ':'
mutant "old copy gets side options" 'if [ ${#SIDES[@]} -gt 0 ]; then   # only with sides' 'if true; then   # only with sides'
mutant "TERM skipped"              'kill -TERM -- "-$g" 2>/dev/null'              ':'
mutant "leader not checked"        '[ "$g" = "$$" ] && [ "$sid" = "$$" ] || exit 70' 'true || exit 70'
mutant "group from \$!"            'SPG=$p'                                       'SPG=$!'
# xreview 476 r2: the pid comes over a pipe and is tied to this launch; the watchdog guards the cleanup; no HF
mutant "argv not tied to the launch" '[ "${a[3]:-}" = heavy-run-sides ] && [ "${a[4]:-}" = "$$" ] && [ "${a[5]:-}" = "$HS" ] || return 1' ':'
mutant "watchdog takes TERM"       'trap "" TERM; end='                            'end='
mutant "HF back in the trap"       'rm -f -- "$HOLDER.$$" "$QDIR/$ME"'"$Q"' EXIT'  'rm -f -- "$HOLDER.$$" "$QDIR/$ME" ${HF:+"$HF" "$HF.tmp"}'"$Q"' EXIT'
# xreview 476 r3: a group is signalled only while this launch holds it; the leader reports after the watchdog's ignore
mutant "ended group signalled"     'sides_held "$g" || { echo'                     'true || { echo'
mutant "report before the ignore"  '[ $((16#$m & 16384)) -ne 0 ]; do'              'true; do'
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
# the merge of --side with --detach: the run again (unit or cap) keeps its sides and their bound
mutant "detach drops sides"        'for s in "${SIDES[@]}"; do AGAIN+=(--side "$s"); done' ':'
mutant "detach drops side-max"     'AGAIN+=(--side-max "$SIDEMAX");'               ':;'
echo "$n mutants, problems=$problems"
[ $problems -eq 0 ]
