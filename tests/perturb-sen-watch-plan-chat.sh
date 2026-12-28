#!/usr/bin/env bash
# dreamteam - tests/perturb-sen-watch-plan-chat.sh: one mutant per rule of the plan-chat restart loop (by hand, not run.sh).
# The loop runs under die-with-parent.py (Sen 12-18 13:5x); #473's holder mutants P8-P26 went with the holder.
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
  mkdir -p "$w/scripts/lib"; cp "$ROOT/scripts/lib/die-with-parent.py" "$w/scripts/lib/"
  cp "$ROOT/tests/test-sen-watch-plan-chat.sh" "$w/tests/"
  if ! OLD="$old" NEW="$new" python3 -I -B - "$w/scripts/sen-watch.sh" <<'PY'
import os, sys
p = sys.argv[1]; s = open(p).read(); o = os.environ['OLD']
if o not in s: sys.exit(1)
open(p, 'w').write(s.replace(o, os.environ['NEW'], 1))
PY
  then echo "NOT APPLIED: $name"; bad=1; return; fi
  local rc nf
  timeout -k 5 150 bash "$w/tests/test-sen-watch-plan-chat.sh" > "$w/log" 2>&1; rc=$?
  nf=$(grep -c '^FAIL' "$w/log")
  # RED only for an assertion failure: the suite's own exit 1 with at least one FAIL line (xreview #499 r1 #6). A
  # timeout (124/137), another status or no FAIL line is BROKEN: the mutant was not shown caught.
  if [ "$rc" -eq 0 ]; then echo "SURVIVED: $name (suite stayed green)"; bad=1
  elif [ "$rc" -ne 1 ] || [ "$nf" -eq 0 ]; then echo "BROKEN: $name (rc $rc, $nf FAIL lines: not an assertion failure)"; bad=1
  else
    echo "RED: $name ($nf failing: $(grep '^FAIL' "$w/log" | head -2 | cut -c1-70 | tr '\n' ';'))"
  fi
  reap "$w"
}
export PYTHONDONTWRITEBYTECODE=1 PYTHONPYCACHEPREFIX=/dev/null/pyc
# Control: the unmutated copy must pass in this runner, or no RED below means anything. It runs with ONLY set too, and
# a failed baseline stops the runner before any mutant (xreview #499 r2 #3).
b="$r/baseline"; mkdir -p "$b/scripts/lib" "$b/tests"
cp "$ROOT/scripts/sen-watch.sh" "$b/scripts/"; cp "$ROOT/scripts/lib/die-with-parent.py" "$b/scripts/lib/"; cp "$ROOT/tests/test-sen-watch-plan-chat.sh" "$b/tests/"
if timeout -k 5 150 bash "$b/tests/test-sen-watch-plan-chat.sh" > "$b/log" 2>&1; then echo "BASELINE: the unmutated copy passes"; reap "$b"
else echo "BASELINE FAILED: the unmutated copy is red ($(grep -c '^FAIL' "$b/log") FAIL lines); no mutant was run"; reap "$b"; exit 1; fi
mutant "P1 the one-shot child is back" 'DIE_WITH_PARENT_PPID=$$ python3 -I "$DWP" -- bash -c plan_chat_loop &' 'DIE_WITH_PARENT_PPID=$$ python3 -I "$DWP" -- bash -c "\"\$0\" watch 2>&1 | grep --line-buffered -v '"'"'^plan-chat watch: listening'"'"' | lineout '"'"'[plan-chat] '"'"'" "$HOME/.local/bin/plan-chat" &'
mutant "P2 no restart: the loop ends after the first exit" '    wait "$!"; rc=$?
' '    wait "$!"; rc=$?; break
'
mutant "P3 no backoff: the delay stays at the minimum" '    delay=$(( delay * 2 )); [ "$delay" -le "$max" ] || delay=$max' '    :'
mutant "P4 every exit is said" '    if [ "$streak" -eq 1 ] || [ $(( $(date +%s) - said )) -ge "$repeat" ]; then' '    if :; then'
mutant "P5 the lock-held line repeats in a streak" '    printf '"'"'%s mode %s\n'"'"' "$tok" "$(( streak > 0 ))"' '    printf '"'"'%s mode %s\n'"'"' "$tok" 0'
mutant "P6 the loop runs outside the wrapper" 'DIE_WITH_PARENT_PPID=$$ python3 -I "$DWP" -- bash -c plan_chat_loop &' '( plan_chat_loop ) &'
mutant "P7 a healthy run keeps the streak and the delay" '    if [ "$dur" -ge "$healthy" ]; then delay=$min; streak=0; fi' '    :'
mutant "P8 the timings are not checked" '  case "$1" in '"''"'|0*|*[!0-9]*) echo "$4"; return ;; esac' '  case "$1" in '"''"') echo "$4"; return ;; esac'
mutant "P9 the exit status is not the child's" '    wait "$!"; rc=$?' '    wait "$!"; rc=0'
mutant "P10 the range is not checked" '  if [ "${#1}" -le 6 ] && [ "$1" -ge "$2" ] && [ "$1" -le "$3" ]; then echo "$1"; else echo "$4"; fi' '  echo "$1"'
mutant "P11 the loop signals its run on TERM" 'plan_chat_loop() {
  local' 'plan_chat_loop() {
  trap '"'"'kill 0'"'"' TERM
  local'
mutant "P12 the listening line is not dropped" "      'plan-chat watch: listening'*) continue ;;" "      'nothing-matches-this'*) continue ;;"
mutant "P13 the loop waits for the whole output pipe" '    "$pc" watch 2>&1 &
    wait "$!"; rc=$?' '    "$pc" watch 2>&1 | cat
    rc=${PIPESTATUS[0]}'
mutant "P14 the loop function is not exported" 'export -f pc_int plan_chat_loop' 'export -f pc_int'
mutant "P15 the default plan-chat path is wrong" 'local pc=${PLAN_CHAT:-$HOME/.local/bin/plan-chat}' 'local pc=${PLAN_CHAT:-$HOME/bin/plan-chat}'
mutant "P16 every run gets an output process of its own (r2 #1)" '    "$pc" watch 2>&1 &' '    "$pc" watch > >(cat) 2>&1 &'
mutant "P17 the watch-ended line bypasses the run's output path (r2 #2)" '      printf '"'"'%s say %s\n'"'"' "$tok" "watch ended (exit $rc after ${dur}s); restarting it in ${delay}s, then backing off to ${max}s until it holds"' '      printf '"'"'[plan-chat] %s\n'"'"' "watch ended (exit $rc after ${dur}s); restarting it in ${delay}s, then backing off to ${max}s until it holds" >&2'
mutant "P18 a signal exit is said as the bare signal number" '    wait "$!"; rc=$?
    dur=' '    wait "$!"; rc=$(( $? & 127 ))
    dur='
mutant "P19 a run's unterminated last line is dropped" '        [ -z "${line%%"$tok "*}" ] || printf '"'"'%s\n'"'"' "${line%%"$tok "*}"' '        :'
mutant "P20 the repeat time is not read (a streak is said once, ever)" '[ $(( $(date +%s) - said )) -ge "$repeat" ]' '[ $(( $(date +%s) - said )) -ge 999999 ]'
mutant "P21 PLAN_CHAT_REPEAT is not checked" 'repeat=$(pc_int "${PLAN_CHAT_REPEAT:-}" 1 86400 3600)' 'repeat=${PLAN_CHAT_REPEAT:-3600}'
[ "$bad" -eq 0 ] && echo "ALL MUTANTS RED" || { echo "SOME MUTANTS NOT RED"; exit 1; }
