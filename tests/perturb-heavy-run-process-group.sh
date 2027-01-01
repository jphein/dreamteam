#!/usr/bin/env bash
# One mutant per rule of heavy-run.sh --side (side processes in one process group); tests/test-heavy-run-process-group.sh
# must go red for each. By hand, not under run.sh, and NOT through heavy-run.
# Each test run is bounded by MUTANT_TIMEOUT (default 120 s); a hang there counts as RED (killed).
# Each mutant must apply exactly once (else it tests nothing and the runner fails); the script is restored and its
# sha256 checked after every mutant. ONLY=<regex> runs a few.
set -uo pipefail
R="$(cd "$(dirname "$0")/.." && pwd)"; S="$R/scripts/heavy-run.sh"; T="$R/tests/test-heavy-run-process-group.sh"
orig=$(mktemp "${XDG_RUNTIME_DIR:-$HOME/.cache}/perturb-heavy-run-pgrp.XXXXXX") || exit 1
cp -p -- "$S" "$orig"; h0=$(sha256sum < "$S")
PT=$(mktemp -d "${XDG_RUNTIME_DIR:-$HOME/.cache}/perturb-heavy-run-pgrp.d.XXXXXX") || exit 1
trap 'cp -p -- "$orig" "$S"; rm -f -- "$orig"; rm -rf -- "$PT"' EXIT
TMO=${MUTANT_TIMEOUT:-120}
runtest() {   # 0 green, 1 red, 124 killed at the bound
  local rc
  mkdir -p -- "$PT/x"
  TMPDIR="$PT/x" XDG_RUNTIME_DIR="$PT/x" timeout -k 5 "$TMO" bash "$T" > /dev/null 2>&1 & local tp=$!
  wait "$tp"; rc=$?
  # timeout leads its own process group: what a mutant leaked into it (no setsid) ends here
  kill -KILL -- "-$tp" 2>/dev/null
  rm -rf -- "$PT/x"
  case $rc in 0) return 0 ;; 124|137) return 124 ;; *) return 1 ;; esac
}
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
mutant "no setsid (the caller's group)"   'setsid "${dsig[@]}" bash -c '"'"     '"${dsig[@]}" bash -c '"'"
mutant "TERM to the leader only"          'kill -TERM -- "-$SPG" 2>/dev/null'       'kill -TERM "$SPG" 2>/dev/null'
mutant "KILL to the leader only"          '        kill -KILL -- "-$SPG" 2>/dev/null'  '        kill -KILL "$SPG" 2>/dev/null'
mutant "count sees no member"             '[ "$PS_PG" = "$1" ] && [ "$PS_ST" != Z ] && n=$((n + 1))' '[ "$PS_PG" = "$1" ] && false && n=$((n + 1))'
mutant "watchdog ignores the owner"       '[ "$o" = 0 ] && continue'                'continue'
mutant "watchdog ignores --max"           '[ "$max" = 0 ] || [ $((SECONDS - t0)) -lt "$max" ] || break' ':'
mutant "a reused leader pid is ours"      'if side_stat "$SPG"; then [ "$PS_T" = "$SST" ]; return; fi' 'if side_stat "$SPG"; then return 0; fi'
mutant "any zombie is our leader"         'then [ "$PS_T" = "$SST" ]; return; fi'   'then [ "$PS_T" = "$SST" ] || [ "$PS_ST" = Z ]; return; fi'
mutant "a member older than the record is ours" '[ "$PS_T" -ge "$SST" ] || return 1' ':'
mutant "a member past --max is ours"      '[ "$SMAX" = 0 ] || [ "$PS_T" -le $((SST + (SMAX + 60) * hz)) ] || return 1' ':'
mutant "a record is overwritten"          '[ ! -e "$rec" ] && [ ! -L "$rec" ] || {' 'true || {'
mutant "the group holds the caller's stdout" '< /dev/null >> "$log" 2>&1 9>&- &'   '< /dev/null 9>&- &'
mutant "the record stays after a clean stop" 'if [ "$n" = 0 ]; then rm -f -- "$rec"; echo' 'if [ "$n" = 0 ]; then echo'
echo "mutants: $n, problems: $problems"
[ "$problems" -eq 0 ] && echo "ALL MUTANTS RED" || echo "SOME MUTANTS NOT RED"
[ "$problems" -eq 0 ]
