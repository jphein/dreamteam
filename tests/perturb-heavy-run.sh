#!/usr/bin/env bash
# One mutant per rule of scripts/heavy-run.sh; tests/test-heavy-run.sh must go red for each. By hand, not under run.sh,
# and NOT through heavy-run: it is a small script's test, not a heavy job, and the tests use their own private lock.
# Each test run is bounded by MUTANT_TIMEOUT (default 60 s); a hang there counts as RED (killed).
# Each mutant must apply exactly once (else it tests nothing and the runner fails); the script is restored and its
# sha256 checked after every mutant. ONLY=<regex> runs a few; ONLY_FILE=<file> runs the mutants named in it, one exact
# name per line. MUTANT_LOGS=<dir> keeps each run's output there (control.log, then NNN-<name>.log), to re-read every
# line that is not RED; without it the output is dropped, as before.
set -uo pipefail
R="$(cd "$(dirname "$0")/.." && pwd)"; S="$R/scripts/heavy-run.sh"; T="$R/tests/test-heavy-run.sh"
orig=$(mktemp "${XDG_RUNTIME_DIR:-$HOME/.cache}/perturb-heavy-run.XXXXXX") || exit 1
cp -p -- "$S" "$orig"; h0=$(sha256sum < "$S")
PT=$(mktemp -d "${XDG_RUNTIME_DIR:-$HOME/.cache}/perturb-heavy-run.d.XXXXXX") || exit 1
trap 'cp -p -- "$orig" "$S"; rm -f -- "$orig"; rm -rf -- "$PT"' EXIT
# Every test run gets a hard bound (Sen 2026-12-15: a mutant that hangs the test counts as killed, never as hung).
# timeout signals the whole process group; the test's own temp dir lives under $PT, which is emptied after each run
# because a killed test never reaches its EXIT trap.
TMO=${MUTANT_TIMEOUT:-150}   # the suite takes ~60 s since section 17 (detach and cap)
LOGS=${MUTANT_LOGS:-}; [ -z "$LOGS" ] || mkdir -p -- "$LOGS" || exit 1
runtest() {   # runtest [LOGNAME]: 0 green, 1 red, 124 killed at the bound
  local rc out=/dev/null
  [ -z "$LOGS" ] || out="$LOGS/${1:-run}.log"
  mkdir -p -- "$PT/x"
  XDG_RUNTIME_DIR="$PT/x" timeout -k 5 "$TMO" bash "$T" > "$out" 2>&1; rc=$?
  rm -rf -- "$PT/x"
  case $rc in 0) return 0 ;; 124|137) return 124 ;; *) return 1 ;; esac
}
# positive control: the unmutated script passes, inside the same bound, or no RED below means anything
t0=$SECONDS; runtest control; rc=$?
[ $rc -eq 0 ] || { echo "CONTROL: the unmutated test is not green (rc $rc) within ${TMO}s"; exit 1; }
echo "control: unmutated test green in $((SECONDS - t0))s (bound ${TMO}s)"
problems=0; n=0
mutant() {   # name, old text, new text (each must occur exactly once)
  local name=$1
  [ -n "${ONLY:-}" ] && ! [[ "$name" =~ $ONLY ]] && return
  [ -n "${ONLY_FILE:-}" ] && ! grep -qxF -- "$name" "$ONLY_FILE" && return
  n=$((n + 1))
  if ! OLD=$2 NEW=$3 python3 -c '
import os, sys
p = sys.argv[1]; s = open(p).read(); o, w = os.environ["OLD"], os.environ["NEW"]
if s.count(o) != 1: sys.exit(3)
open(p, "w").write(s.replace(o, w))' "$S"; then
    echo "$name: NOT APPLIED"; problems=$((problems + 1)); return
  fi
  runtest "$(printf '%03d' "$n")-${name//[^A-Za-z0-9._-]/_}"; case $? in
    0) echo "$name: NOT RED"; problems=$((problems + 1)) ;;
    124) echo "$name: RED (hung; killed at ${TMO}s)" ;;
    *) echo "$name: RED" ;;
  esac
  cp -p -- "$orig" "$S"
  [ "$(sha256sum < "$S")" = "$h0" ] || { echo "$name: RESTORE FAILED"; exit 1; }
}
Q="'"
mutant "no lock at all"            'flock -n 9 && { rm -f -- "$QDIR/$ME"; flock -u "$QFD"; have=1; break; }' 'true && { rm -f -- "$QDIR/$ME"; flock -u "$QFD"; have=1; break; }'
mutant "never waits"               'flock -u "$QFD"; flock -w "$step" 9 && { rm -f -- "$QDIR/$ME"; have=1; break; }; fi' 'flock -u "$QFD"; break; fi'
mutant "wait ignores its bound"    'dl_us=$(( $(now_us) + WAIT * 1000000 ))'      'dl_us=$(( $(now_us) + WAIT * 5000000 ))'
mutant "fail-open after an error"  '[ "$have" = 1 ] || { scan;'                   'true || { scan;'
mutant "busy --wait 0 waits"       'if [ "$WAIT" -eq 0 ]; then'                   'if false; then'
mutant "holder file left behind"   $'"$HOLDER"\ntrap \'grep -qF -- "$tok" "$HOLDER" 2>/dev/null && rm -f -- "$HOLDER"; ' $'"$HOLDER"\ntrap \''
mutant "holder not written"        "printf ${Q}%s\\n${Q} \"\$line\" > \"\$HOLDER.\$\$\" && mv -f -- \"\$HOLDER.\$\$\" \"\$HOLDER\"" ':'
mutant "no cleaning"               'c=${c//[![:print:]]/?}; printf'                 'printf'
mutant "symlink lock followed"     'if [ -L "$LOCK" ] || { [ -e "$LOCK" ] && [ ! -f "$LOCK" ]; }; then' 'if false; then'
mutant "job inherits the lock"     'env --default-signal=HUP,INT,PIPE -- "${JOB[@]}" 9>&-'     'env --default-signal=HUP,INT,PIPE -- "${JOB[@]}"'
mutant "status not CMD's"          '"${CMD_IN[@]}"
exit "$r"'                                       '"${CMD_IN[@]}"
exit 0'
mutant "inherited ignores kept"    'env --default-signal=HUP,INT,PIPE -- "${JOB[@]}" 9>&-'     '"${JOB[@]}" 9>&-'
mutant "only HUP reset"            'env --default-signal=HUP,INT,PIPE -- "${JOB[@]}" 9>&-'     'env --default-signal=HUP -- "${JOB[@]}" 9>&-'
mutant "PIPE not reset"            'env --default-signal=HUP,INT,PIPE -- "${JOB[@]}" 9>&-'     'env --default-signal=HUP,INT -- "${JOB[@]}" 9>&-'
mutant "old env fallback silent"   'echo "heavy-run: this env has no --default-signal; the job keeps the signal dispositions it inherited" >&2' ':'
mutant "old env drops the job"     $'  HEAVY_RUN_JOB_IDS=$JOBIDS "${JOB[@]}" 9>&- {AFD}>&- <&0 &\nfi'  $'  : &\nfi'
mutant "octal wait"                'WAIT=$((10#$WAIT))'                           'WAIT=$((WAIT))'
mutant "who ignores env"           'WHO="${AGENT_MAIL_FROM:-${ASK_WHO:-${USER:-$(id -un)}}}"' 'WHO="${USER:-$(id -un)}"'
mutant "stale note missing"        'h="$h (pid $pid gone: a stale holder file; the lock is held by something else)"' ':'
mutant "no-holder note vague"      'an older heavy-run, or a raw flock on the lock' 'unknown'
mutant "usage accepts no command"  '[ $# -ge 1 ] || usage'                        ':'
mutant "default path elsewhere"    'LOCK=${HEAVY_RUN_LOCK:-$HOME/.cache/heavy-job.lock}' 'LOCK=${HEAVY_RUN_LOCK:-$HOME/heavy-job.lock}'
mutant "no queue: any run tries"   'if [ "$n" = 0 ]; then   # first in line'      'if true; then   # first in line'
mutant "newest first"              'if [[ "$b" < "$ME" ]] || {'        'if [[ "$b" > "$ME" ]] || {'
mutant "pid alone (reuse)"         '[ "$2" = 0 ] || [ "$s" = "$2" ]; }'            'true; }'
mutant "dead tickets block"        'if alive "$p" "$st"; then
      tk+=' 'if true; then
      tk+='
mutant "stale tickets kept"        'elif [[ "$b" < "$ME" ]]; then rm -f -- "$f"; fi' 'fi'
mutant "holder stays queued"       'rm -f -- "$QDIR/$ME"   # holding'              ':   # holding'
mutant "ticket without start time" '.$$.$(pstart $$ || echo 0)"'                  '.$$.0"'
mutant "symlink queue followed"    'if [ -L "$QDIR" ] || { [ -e "$QDIR" ] && [ ! -d "$QDIR" ]; }; then' 'if false; then'
mutant "no ticket written"         $'printf \'%s\\n\' "$TLINE" > "$QDIR/$ME" \\\n  ||' $'true \\\n  ||'
mutant "probe ignores the queue"   '[ "$n" = 0 ] || { echo "heavy-run: busy: $(says "$n")" ; exit 75; }' ':'
mutant "probe ignores the lock"    'flock -n 9 || { echo "heavy-run: busy: $(holder)$MEMW"; exit 75; }' ':'
mutant "PROBE from the environment" 'WAIT=2700; PROBE=0; QUEUE=0;'                 'WAIT=2700; QUEUE=0;'
mutant "auto takes a busy host"    '75) seen+=("$h busy"); [ -n "$busy" ] || busy=$h ;;' '75) seen+=("$h busy"); pick=$h; break ;;'
mutant "probe skipped remote"      'bash $(q "$SELF") --probe >/dev/null 2>&1"' 'true"'
mutant "old copy counted free"     '22) seen+=("$h refuses --probe' '22) pick=$h; break; seen+=("$h refuses --probe'
mutant "--probe with --host"       '[ "$PROBE" = 0 ] || [ -z "$HOST" ] ||'          'true ||'
mutant "unreachable counted free"  '*) seen+=("$h unreachable (rc $r)") ;;'       '*) seen+=("$h free"); pick=$h; break ;;'
mutant "no host runs anyway"       '[ -n "$pick" ] || { echo "heavy-run: no host can run it' 'true || { echo "heavy-run: no host can run it'
mutant "args not quoted"           'for a in "$@"; do run="$run $(q "$a")"; done' 'run="$run $*"'
mutant "this host over ssh"        'if islocal "$pick"; then exec bash -c "$run"; fi' ':'
mutant "remote wait dropped"       '--wait $WAIT --who'                            '--wait 0 --who'
mutant "remote DIR ignored"        'run="cd -- $(q "$DIR") && export'              'run="cd -- / && export'
mutant "no mise PATH remote"       'export PATH=\"\$HOME/.local/bin:\$HOME/.local/share/mise/shims:\$PATH\"' 'export PATH=\"\$PATH\"'
mutant "probe ignores DIR"         'cd -- $(q "$DIR") 2>/dev/null || exit 3;'     'true;'
mutant "probe ignores script"      '[ -f $(q "$SELF") ] || exit 4;'               'true;'
mutant "bad host name accepted"    'then okname "$(lc "$HOST")" || { echo'         'then true || { echo'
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
mutant "probe capped"              'if [ "$PROBE" = 0 ] && [ "$QUEUE" = 0 ] && [ "$NEXTSET" = 0 ] && [ "$ATTACHED" = 0 ] && [ -n' 'if [ "$QUEUE" = 0 ] && [ "$NEXTSET" = 0 ] && [ "$ATTACHED" = 0 ] && [ -n'
mutant "queue capped"              'if [ "$PROBE" = 0 ] && [ "$QUEUE" = 0 ] && [ "$NEXTSET" = 0 ] && [ "$ATTACHED" = 0 ] && [ -n' 'if [ "$PROBE" = 0 ] && [ "$NEXTSET" = 0 ] && [ "$ATTACHED" = 0 ] && [ -n'   # friction 214a367
mutant "next capped"               'if [ "$PROBE" = 0 ] && [ "$QUEUE" = 0 ] && [ "$NEXTSET" = 0 ] && [ "$ATTACHED" = 0 ] && [ -n' 'if [ "$PROBE" = 0 ] && [ "$QUEUE" = 0 ] && [ "$ATTACHED" = 0 ] && [ -n'
mutant "this host recapped"        'att=""; ! islocal "$pick" || att=" --attached"' 'att=""'
mutant "detach status line lost"   'echo "heavy-run: exit $r at'                  'echo "heavy-run: ran at'
mutant "detach env leaks"          'envs=(-E "PATH=$PATH"); for v in ${!HEAVY_RUN_@}; do' 'envs=(); for v in $(compgen -e); do'
mutant "detach keeps ~/.claude"    'case $e in "$HOME/.claude"|"$HOME/.claude/"*) ;; *)' 'case $e in *)'
mutant "detach keeps ~/.claude itself" 'case $e in "$HOME/.claude"|"$HOME/.claude/"*) ;;' 'case $e in "$HOME/.claude/"*) ;;'
mutant "detach drops ~/.claude-other" 'case $e in "$HOME/.claude"|"$HOME/.claude/"*) ;;' 'case $e in "$HOME/.claude"*) ;;'
mutant "detach drops any .claude"  'case $e in "$HOME/.claude"|"$HOME/.claude/"*) ;;' 'case $e in "$HOME/.claude"|*/.claude/*) ;;'
mutant "detach stops at the first" 'case $e in "$HOME/.claude"|"$HOME/.claude/"*) ;;' 'case $e in "$HOME/.claude"|"$HOME/.claude/"*) PATH=$left; PATH=${PATH%:}; left="" ;;'
mutant "detach drops HEAVY_RUN_"   'for v in ${!HEAVY_RUN_@}; do envs+='           'for v in ; do envs+='
mutant "relative log allowed"      'case $DETACH in /*) ;; *)'                    'case $DETACH in *) ;; /*)'
mutant "dir-less log allowed"      '[ -d "$(dirname -- "$DETACH")" ] ||'          'true ||'
mutant "detach with attached"      '[ -z "$DETACH" ] || [ "$ATTACHED" = 0 ] ||'   'true ||'
mutant "probe with detach"         '[ "$PROBE" = 0 ] || { [ -z "$DETACH" ] && [ "$ATTACHED" = 0 ] && [ ${#ARTS[@]} = 0 ]; } ||' 'true ||'
mutant "unit start failure is 0"   '[ "$r" = 0 ] || { echo "heavy-run: systemd-run could not start' 'true || { echo "heavy-run: systemd-run could not start'
mutant "not a user unit"           '--user --collect --quiet'                      '--collect --quiet'
# --small (Flow bf75f578): this host only, never a gate host, under ionice -c3 nice -n 15, on its own lock; the class named
mutant "small: ionice dropped"     '[ "$CLASS" = heavy ] || set -- ionice -c3 nice -n 15 -- "$@"' ':'
mutant "small: nice dropped"       'set -- ionice -c3 nice -n 15 -- "$@"'         'set -- ionice -c3 -- "$@"'
mutant "small: io class not idle"  'set -- ionice -c3 nice'                        'set -- ionice -c2 nice'
mutant "small: the heavy lock"     'LOCK=${HEAVY_RUN_SMALL_LOCK:-$HOME/.cache/heavy-small.lock}' 'LOCK=${HEAVY_RUN_LOCK:-$HOME/.cache/heavy-job.lock}'
mutant "small: default heavy path" 'then LOCK=${HEAVY_RUN_SMALL_LOCK:-$HOME/.cache/heavy-small.lock}' 'then LOCK=${HEAVY_RUN_SMALL_LOCK:-$HOME/.cache/heavy-job.lock}'
mutant "small: gate refusal gone"  '[ "$(ident "$g")" != "$SHORT" ] ||'           'true ||'
mutant "small: gate name not short" '[ "$(ident "$g")" != "$SHORT" ]'             '[ "$g" != "$SHORT" ]'
mutant "small: no name, no refusal" '[ -n "$MYID" ] || { echo'                     'true || { echo'
mutant "small: --host allowed"     '[ -z "$HOST" ] || [ "$NEXTSET" = 1 ] || { echo "heavy-run: --$CLASS runs on this host' 'true || { echo "heavy-run: --$CLASS runs on this host'
mutant "small: unit or cap drops it" '[ "$CLASS" = heavy ] || AGAIN+=("--$CLASS")' ':'
mutant "small: probe line"         'echo "heavy-run: free (class $CLASS)$MEMW"' 'echo "heavy-run: free$MEMW"'
mutant "class: holder word wrong"  'class=$CLASS${SHW} $tok submitted='           'class=heavy${SHW} $tok submitted='
mutant "class: pick word wrong"    '"$SHORT" 64)), class $CLASS" >&2'             '"$SHORT" 64)), class heavy" >&2'
mutant "class: unit word wrong"    'heavy-run "$unit.service" "$CLASS"'            'heavy-run "$unit.service" heavy'
mutant "class: host pick unnamed"  '($said), class $CLASS"'                        '($said)"'
mutant "class: waiting line heavy" '(one $CLASS job per host)'                     '(one heavy job per host)'
# lane hosts (2026-12-21): a gate host on HEAVY_RUN_LANE_HOSTS runs --small; gate-only hosts refuse; the heavy bar stays
mutant "lane: list not read"       'for l in "${LL[@]}"; do [ "$(ident "$l")" != "$SHORT" ] || onlane=1; done' ':'
mutant "lane: every gate exempt"   'SHORT=$MYID; onlane=0'                        'SHORT=$MYID; onlane=1'
mutant "lane: name not short"      '[ "$(ident "$l")" != "$SHORT" ]'              '[ "$l" != "$SHORT" ]'
mutant "lane: default changed"     'LANES=${HEAVY_RUN_LANE_HOSTS-serialhub}'      'LANES=${HEAVY_RUN_LANE_HOSTS-serialhub gpu0}'
mutant "lane: empty is default"    'LANES=${HEAVY_RUN_LANE_HOSTS-serialhub}'      'LANES=${HEAVY_RUN_LANE_HOSTS:-serialhub}'
mutant "lane: lifts the heavy bar" 'for g in "${GL[@]}"; do [ "$(ident "$g")" != "$tgt" ] || ongate=1; done; fi' 'for g in "${GL[@]}"; do [ "$(ident "$g")" != "$tgt" ] || ongate=1; done; for l in "${LL[@]}"; do [ "$(ident "$l")" != "$tgt" ] || ongate=0; done; fi'
mutant "lane: refusal unsaid"      'is in HEAVY_RUN_HOSTS and not in HEAVY_RUN_LANE_HOSTS;' 'is in HEAVY_RUN_HOSTS;'
# host lists (HOST LISTS in the header): one reader for all three uses; separators, case, no entry silently dropped
mutant "lists: newline ends a list" "tr ',;\\t\\r\\n' '     ')"                 "tr ',;\\t\\r' '    ')"
mutant "lists: comma not a separator" "tr ',;\\t\\r\\n' '     ')"               "tr ';\\t\\r\\n' '    ')"
mutant "lists: entry case kept"    't=$(printf '"'"'%s'"'"' "$2" | LC_ALL=C tr '"'"'A-Z'"'"' '"'"'a-z'"'"'); t=' 't=$2; t='
mutant "lists: bad entry dropped"  $'exit 22; }\n    HL+=("$e")'                   $'continue; }\n    HL+=("$e")'
mutant "ident: case kept"          'ident() { local n; n=$(lc "$1");'               'ident() { local n; n=$1;'
mutant "bar: host as written"      '[ -z "$HOST" ] || tgt=$(ident "$HOST")'         '[ -z "$HOST" ] || tgt=$HOST'
mutant "small: gates own reader"   'hostlist HEAVY_RUN_HOSTS "$GATES"; GL=("${HL[@]}")' 'read -r -a GL <<< "$GATES"'
mutant "lane: own reader"          'hostlist HEAVY_RUN_LANE_HOSTS "$LANES"; LL=("${HL[@]}")' 'read -r -a LL <<< "$LANES"'
mutant "bar: own reader"           'for g in "${GL[@]}"; do [ "$(ident "$g")" != "$tgt" ]' 'for g in $GATES; do [ "$(ident "$g")" != "$tgt" ]'
mutant "auto: own reader"          'then HOSTS=("${GL[@]}");'                       'then read -r -a HOSTS <<< "$GATES";'
mutant "auto: this host by case"   'if islocal "$h"; then bash -c "$probe"' 'if [ "$h" = "$MYID" ]; then bash -c "$probe"'
# round 2 (2026-12-21): both lists read once, before any class goes its way; a host name label by label; one identity
# for this host; a heavy run with no host name is 22
mutant "lists: a probe skips them"  'hostlist HEAVY_RUN_HOSTS "$GATES"; GL=("${HL[@]}")' '[ "$PROBE" = 1 ] || { hostlist HEAVY_RUN_HOSTS "$GATES"; GL=("${HL[@]}"); }'
mutant "lists: heavy skips lanes"  'hostlist HEAVY_RUN_LANE_HOSTS "$LANES"; LL=("${HL[@]}")' '[ "$CLASS" = heavy ] || { hostlist HEAVY_RUN_LANE_HOSTS "$LANES"; LL=("${HL[@]}"); }'
mutant "name: whole-name rule"     '[ -n "$n" ] && [ "${#n}" -le 253 ] && [[ "$n" =~ $re ]]' '[[ "$1" =~ ^[a-z0-9][a-z0-9.-]{0,62}$ ]]'
mutant "name: edge hyphen"         "re='^[a-z0-9]([a-z0-9-]{0,61}[a-z0-9])?(\\.[a-z0-9]([a-z0-9-]{0,61}[a-z0-9])?)*\$'" "re='^[a-z0-9][a-z0-9-]{0,62}(\\.[a-z0-9][a-z0-9-]{0,62})*\$'"
mutant "name: empty label"         "re='^[a-z0-9]([a-z0-9-]{0,61}[a-z0-9])?(\\.[a-z0-9]" "re='^[a-z0-9]([a-z0-9-]{0,61}[a-z0-9])?(\\.+[a-z0-9]"
mutant "name: label over 63"       "re='^[a-z0-9]([a-z0-9-]{0,61}[a-z0-9])?(\\." "re='^[a-z0-9]([a-z0-9-]{0,62}[a-z0-9])?(\\."
mutant "name: no length cap"       '[ "${#n}" -le 253 ]'                            'true'
mutant "name: no root dot"         'local n=${1%.} re='                             'local n=$1 re='
mutant "name: two root dots"       'local n=${1%.} re='                             'local n=${1%.}; n=${n%.}; local re='
mutant "ident: not short"          'printf '"'"'%s'"'"' "${n%%.*}"; }'                'printf '"'"'%s'"'"' "$n"; }'
mutant "run: this host as written" 'if islocal "$pick"; then exec' 'if [ "$pick" = "$MYID" ]; then exec'
mutant "heavy: no name, no refusal" '[ "$PROBE" = 0 ] || [ "$CLASS" != heavy ]; then' '[ "$CLASS" != heavy ]; then'
mutant "probe: no name refused"    '[ "$PROBE" = 0 ] || [ "$CLASS" != heavy ]; then' 'true; then'
# round 3 (2026-12-21): this host's name counts only from a hostname call that succeeded and only when all of it is a
# host name; routing keeps the domain (its own name, or its bare short name), the gate class stays the short name
mutant "name: call status ignored" 'MYNAME=$(hostname -s 2>/dev/null) || MYNAME=$(hostname 2>/dev/null) || { MYNAME=""; return 1; }' 'MYNAME=$(hostname -s 2>/dev/null || hostname 2>/dev/null)'
mutant "name: fallback status ignored" '|| MYNAME=$(hostname 2>/dev/null) || { MYNAME=""; return 1; }' '|| MYNAME=$(hostname 2>/dev/null) || true'
mutant "name: no fallback"         'MYNAME=$(hostname -s 2>/dev/null) || MYNAME=$(hostname 2>/dev/null) ||' 'MYNAME=$(hostname -s 2>/dev/null) ||'
mutant "name: read, not checked"   'okname "$(lc "$MYNAME")" || { MYNAME=""; return 1; }' '[ -n "$MYNAME" ] || { MYNAME=""; return 1; }'
mutant "route: domain dropped"     '{ [ "$n" = "$MYFULL" ] || [ "$n" = "$MYID" ]; }' '[ "${n%%.*}" = "$MYID" ]'
mutant "route: case kept"          'local n; n=$(lc "$1"); n=${n%.}'                 'local n=$1; n=${n%.}'
mutant "route: root dot kept"      'local n; n=$(lc "$1"); n=${n%.}'                 'local n; n=$(lc "$1")'
mutant "route: short name not here" '|| [ "$n" = "$MYID" ]; }'                       '; }'
mutant "route: own name not here"  '{ [ "$n" = "$MYFULL" ] ||'                       '{ false ||'
# job record (Flow 4c8b80bf)
mutant "record: none after a run"  'jobrec "$r" "$w_in" $((SECONDS - t_run)) "${CMD_IN[@]}"' ':'
mutant "record: none on a give-up"  'held by: $(says "$AHEAD"); CMD not run" >&2; jobrec 75 $((SECONDS - t_in)) 0 "$@"; exit 75; }' 'held by: $(says "$AHEAD"); CMD not run" >&2; exit 75; }'
mutant "record: none on --wait 0"   'jobrec 75 $((SECONDS - t_in)) 0 "$@"; exit 75; fi' 'exit 75; fi'
mutant "record: queue not at entry" '[ -n "$q_in" ] || { q_in=$n; h_in=$(holder_who); }' 'q_in=$n; h_in=$(holder_who)'
mutant "record: holder unnamed"     'h_in=$(holder_who); }' 'h_in=-; }'
mutant "record: wait not counted"   't_run=$SECONDS; w_in=$((t_run - t_in))' 't_run=$SECONDS; w_in=0'
mutant "record: follows a symlink"  'if [ -L "$JOBLOG" ] || { [ -e "$JOBLOG" ]' 'if false || { [ -e "$JOBLOG" ]'
mutant "record: cmd after ionice"   'jobrec "$r" "$w_in" $((SECONDS - t_run)) "${CMD_IN[@]}"' 'jobrec "$r" "$w_in" $((SECONDS - t_run)) "$@"'
mutant "record: raw who"            'who=$(clean "$WHO" 64) class=$CLASS${SHW} queue=' 'who=$WHO class=$CLASS${SHW} queue='
mutant "record: write failure kills" '2>/dev/null || echo "heavy-run: cannot write $(clean "$JOBLOG" 160); job not recorded" >&2' '2>/dev/null || exit 70'
mutant "record: none on a memory give-up" '(now $(memavail) MB); CMD not run" >&2; jobrec 75 $((SECONDS - t_in)) 0 "$@"; exit 75; }' '(now $(memavail) MB); CMD not run" >&2; exit 75; }'
mutant "record: slot 1 holder only" '  local k h p w' '  local k h p w SLOTS=1'   # the loop line has 6 sites: shadow SLOTS inside holder_who
mutant "record: default path"       '${HEAVY_RUN_JOBLOG:-$HOME/.local/state/heavy-run/jobs.log}' '${HEAVY_RUN_JOBLOG:-$HOME/.cache/jobs.log}'
# MUTANT-OK GATE HOSTS (Flow 654c8f86; r2: host-owned, narrow-only, never over ssh)
mutant "mutant-ok: list ignored"    'for m in "${FL[@]}"; do [ "$(ident "$m")" != "$tgt" ] || mok=1; done; fi' 'for m in "${FL[@]}"; do [ "$(ident "$m")" != "$tgt" ] || mok=0; done; fi'
mutant "mutant-ok: any gate host"   'for m in "${FL[@]}"; do [ "$(ident "$m")" != "$tgt" ] || mok=1; done' 'for m in "${FL[@]}"; do mok=1; done'
mutant "mutant-ok: auto lifts too"  'if [ "$HOST" != auto ]; then for m in' 'if true; then tgt=${tgt:-$MYID}; for m in'
mutant "mutant-ok: raw names"       'for m in "${FL[@]}"; do [ "$(ident "$m")" != "$tgt" ]' 'for m in "${FL[@]}"; do [ "$m" != "$tgt" ]'
mutant "mutant-ok: no host list"    'mutokfile; hostlist "$MUTOK_FILE" "$MF"; FL=("${HL[@]}")' 'mutokfile; read -r -a FL <<< "$MF"'
mutant "mutant-ok: over ssh"        'HEAVY_RUN_MAX_PAYLOAD; do   # never the mutant-ok set' 'HEAVY_RUN_MAX_PAYLOAD HEAVY_RUN_MUTANT_HOSTS; do   # never the mutant-ok set'
mutant "mutant-ok: env widens"      'if [ "$HOST" != auto ]; then for m in "${FL[@]}"; do' 'if [ "$HOST" != auto ]; then for m in "${FL[@]}" "${NL[@]}"; do'
mutant "mutant-ok: narrow ignored"  '[ "$mok" = 1 ] && [ -n "${HEAVY_RUN_MUTANT_HOSTS+set}" ]' '[ "$mok" = 1 ] && false'
mutant "mutant-ok: any owner"       '[ "${m% *}" = "$MUTOK_OWNER" ] ||' 'true ||'
mutant "mutant-ok: others may write" '[ $(( 8#${m#* } & 8#022 )) -eq 0 ] ||' 'true ||'
mutant "mutant-ok: lead host listed" '[ "$(ident "$MUTOK_NEVER")" != "$tgt" ] ||' 'true ||'
mutant "mutant-ok: file from env"   'MUTOK_FILE=/etc/heavy-run/mutant-ok-hosts' 'MUTOK_FILE=${HEAVY_RUN_MUTOK_FILE:-/etc/heavy-run/mutant-ok-hosts}'
mutant "mutant-ok: owner from env"  'MUTOK_OWNER=0' 'MUTOK_OWNER=${HEAVY_RUN_MUTOK_OWNER:-0}'
mutant "mutant-ok: any file kind"   'if [ -L "$MUTOK_FILE" ] || [ ! -f "$MUTOK_FILE" ]; then' 'if false; then'
mutant "mutant-ok: bad entry stops all" 'e=$( (hostlist "$MUTOK_FILE" "$MF") 2>&1 >/dev/null ) ||' 'true ||'
echo "$n mutants, problems=$problems"
[ $problems -eq 0 ]
