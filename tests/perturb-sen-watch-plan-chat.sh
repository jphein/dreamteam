#!/usr/bin/env bash
# dreamteam - tests/perturb-sen-watch-plan-chat.sh: one mutant per rule of the plan-chat restart loop (by hand, not run.sh).
# Each mutant is a python string replace on a COPY of sen-watch.sh and the suite; a mutant whose pattern is not found
# is NOT APPLIED and FAILS the runner (it tests nothing); a mutant must turn tests/test-sen-watch-plan-chat.sh red.
# After each one, processes whose command line names the mutant's copy are ended.
# Run:  bash tests/perturb-sen-watch-plan-chat.sh > log 2>&1; read the log: every mutant line must say RED.
set -uo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
r=$(mktemp -d) || exit 1
trap 'rm -rf "${r:?}"' EXIT
bad=0
reap() {   # end every process group whose leader's command line names this mutant's copy
  local g me; me=$(ps -o pgid= -p $$ | tr -d ' ')
  for g in $(ps -eo pgid=,args= | awk -v p="$1/" 'index($0, p) { print $1 }' | sort -u); do
    [ "$g" = "$me" ] || kill -KILL -- "-$g" 2>/dev/null
  done
}
mutant() {   # mutant <name> <old> <new>   (in scripts/sen-watch.sh)
  local name=$1 old=$2 new=$3 w="$r/$1"
  [[ -z "${ONLY:-}" || $name =~ $ONLY ]] || return 0
  mkdir -p "$w/scripts" "$w/tests"
  cp "$ROOT/scripts/sen-watch.sh" "$w/scripts/"
  cp "$ROOT/tests/test-sen-watch-plan-chat.sh" "$w/tests/"
  if ! OLD="$old" NEW="$new" python3 -I - "$w/scripts/sen-watch.sh" <<'PY'
import os, sys
p = sys.argv[1]; s = open(p).read(); o = os.environ['OLD']
if o not in s: sys.exit(1)
open(p, 'w').write(s.replace(o, os.environ['NEW'], 1))
PY
  then echo "NOT APPLIED: $name"; bad=1; return; fi
  if timeout -k 5 120 bash "$w/tests/test-sen-watch-plan-chat.sh" > "$w/log" 2>&1; then
    echo "SURVIVED: $name (suite stayed green)"; bad=1
  else
    echo "RED: $name ($(grep -c '^FAIL' "$w/log") failing: $(grep '^FAIL' "$w/log" | head -2 | cut -c1-70 | tr '\n' ';'))"
  fi
  reap "$w"
}
mutant "P1 the one-shot child is back" '( plan_chat_loop ) &' '( "$PLAN_CHAT" watch 2>&1 | grep --line-buffered -v '"'"'^plan-chat watch: listening'"'"' | lineout '"'"'[plan-chat] '"'"' ) &'
mutant "P2 no restart: the loop ends after the first exit" '    pc_done && break
' '    break
'
mutant "P3 no backoff: the delay stays at the minimum" '    delay=$(( delay * 2 )); [ "$delay" -le "$max" ] || delay=$max' '    :'
mutant "P4 every exit is said" '    if [ "$streak" -eq 1 ] || [ $(( $(date +%s) - said )) -ge 3600 ]; then' '    if true; then'
mutant "P5 the lock-held line repeats within a streak" '    [ "$streak" -eq 0 ] || skip="$skip|^plan-chat watch: another watch is already running"' '    :'
mutant "P6 the loop ignores its parent" '  while ! pc_done; do' '  while true; do'
mutant "P7 a healthy run does not start a new streak" '    if [ "$dur" -ge "$healthy" ]; then delay=$min; streak=0; fi' '    :'
mutant "P8 a running child is not supervised" '      pc_done && break' '      :'
mutant "P9 a TERM to the loop leaves its child" "  trap 'pc_term=1' TERM HUP" '  :'
mutant "P20 a HUP to the loop leaves its run" "  trap 'pc_term=1' TERM HUP" "  trap 'pc_term=1' TERM"
mutant "P10 no KILL after TERM" '  ! pc_job_running "$cpid" || kill -KILL "$cpid" 2>/dev/null; kill -KILL -- "$g" 2>/dev/null' '  :'
mutant "P11 the backoff ignores the parent" '    for ((i = 0; i < delay; i++)); do pc_done && break 2; sleep 1; done' '    sleep "$delay"'
mutant "P12 the timings are not checked" '  min=$(pc_int "${PLAN_CHAT_BACKOFF_MIN:-}" 1 3600 5); max=$(pc_int "${PLAN_CHAT_BACKOFF_MAX:-}" 1 3600 300)' '  min=${PLAN_CHAT_BACKOFF_MIN:-5}; max=${PLAN_CHAT_BACKOFF_MAX:-300}'
mutant "P13 the exit status is not the child's" '    wait "$cpid" 2>/dev/null; rc=$?; cpid=""' '    wait "$cpid" 2>/dev/null; rc=0; cpid=""'
mutant "P14 a leading zero is accepted" "  case \"\$1\" in ''|0*|*[!0-9]*) echo \"\$4\"; return ;; esac" "  case \"\$1\" in ''|*[!0-9]*) echo \"\$4\"; return ;; esac"
mutant "P15 a zombie parent counts as alive" '  [ -n "${pc_term:-}" ] || ! pc_alive "$parent"' '  [ -n "${pc_term:-}" ] || ! kill -0 "$parent" 2>/dev/null'
mutant "P16 the stop reaches the run's pid, not its group" '  local g="-$cpid" i' '  local g="$cpid" i'
mutant "P17 the run is supervised by its group only (none before setsid)" '    while pc_run_alive "$cpid"; do' '    while pc_group_alive "$cpid"; do'
mutant "P18 the watch-ended line is not bounded" "        | timeout -k 1 5 bash -c 'lineout \"\$0\"' '[plan-chat] '" "        | lineout '[plan-chat] '"
# P19 (the stop waiting on the group only) retired at r5: the stop now always ends with KILL, which P10 pins.
mutant "P21 a stopping loop lets go of a run a killed probe called gone" '    pc_done && pc_stop   # r5' '    :   # r5'
mutant "P22 the KILL reaches a pid that is not the loop's job" '  ! pc_job_running "$cpid" || kill -KILL "$cpid" 2>/dev/null;' '  kill -KILL "$cpid" 2>/dev/null;'
mutant "P23 the TERM reaches a pid that is not the loop's job" '  ! pc_job_running "$cpid" || kill -TERM "$cpid" 2>/dev/null;' '  kill -TERM "$cpid" 2>/dev/null;'
mutant "P24 the KILL goes to the group before the pid" '  ! pc_job_running "$cpid" || kill -KILL "$cpid" 2>/dev/null; kill -KILL -- "$g" 2>/dev/null' '  kill -KILL -- "$g" 2>/dev/null; ! pc_job_running "$cpid" || kill -KILL "$cpid" 2>/dev/null'
mutant "P25 an unreadable job table reads as not running" '  { [ -n "${pcj:-}" ] && jobs -rp > "$pcj"; } 2>/dev/null || return 0' '  { [ -n "${pcj:-}" ] && jobs -rp > "$pcj"; } 2>/dev/null || return 1'
[ "$bad" -eq 0 ] && echo "ALL MUTANTS RED" || { echo "SOME MUTANTS NOT RED"; exit 1; }
