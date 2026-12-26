#!/usr/bin/env bash
# One mutant per rule of heavy-run.sh's TREE SWEEP (both caps); tests/test-heavy-run-cap-tree.sh must go red for each.
# By hand, not under run.sh, and on a copy of the tree (the script is edited in place, restored after each mutant).
# Each test run is bounded by MUTANT_TIMEOUT (default 120 s); a hang there counts as RED (killed). Each mutant must
# apply exactly once (else it tests nothing and the runner fails); the script's sha256 is checked after every mutant.
# ONLY=<regex> runs a few.
set -uo pipefail
R="$(cd "$(dirname "$0")/.." && pwd)"; S="$R/scripts/heavy-run.sh"; T="$R/tests/test-heavy-run-cap-tree.sh"
orig=$(mktemp "${XDG_RUNTIME_DIR:-$HOME/.cache}/hctree-orig.XXXXXX") || exit 1
cp -p -- "$S" "$orig"; h0=$(sha256sum < "$S")
PT=$(mktemp -d "${XDG_RUNTIME_DIR:-$HOME/.cache}/hctree-runs.XXXXXX") || exit 1
trap 'cp -p -- "$orig" "$S"; rm -f -- "$orig"; rm -rf -- "$PT"' EXIT
TMO=${MUTANT_TIMEOUT:-120}
runtest() {   # 0 green, 1 red, 124 killed at the bound
  local rc
  mkdir -p -- "$PT/x"
  XDG_RUNTIME_DIR="$PT/x" timeout -k 5 "$TMO" bash "$T" > /dev/null 2>&1; rc=$?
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
mutant "hold cap: no sweep"         '  capsweep "hold cap"'                            '  :'
mutant "small cap: no sweep"        '  capsweep "--small cap"'                         '  :'
mutant "job not tagged"             'JOB=(env -- "$TAGV=1" "${JOB[@]}")'               ':'
mutant "escapee unnamed"            '[ "$cn" = 0 ] || echo "heavy-run: $cap: $cn process(es)' '[ "$cn" = 0 ] || true "heavy-run: $cap: $cn process(es)'
mutant "no KILL"                    'capsig KILL'                                      'capsig TERM'
mutant "KILL unsaid"                '[ "$cn" = 0 ] || echo "heavy-run: $cap: KILL'     '[ "$cn" = 0 ] || true "heavy-run: $cap: KILL'
mutant "survivor unsaid"            '[ "$cn" = 0 ] || echo "heavy-run: $cap: still running' '[ "$cn" = 0 ] || true "heavy-run: $cap: still running'
mutant "grace ignored"              'GRACE=${HEAVY_RUN_CAP_GRACE:-30}'                 'GRACE=${HEAVY_RUN_CAP_GRACE_X:-30}'
mutant "grace default not 30"       'GRACE=${HEAVY_RUN_CAP_GRACE:-30}'                 'GRACE=${HEAVY_RUN_CAP_GRACE:-300}'
mutant "sweeps a finished job"      $'  capsweep "hold cap"\nfi'                       $'fi\ncapsweep "hold cap"'
mutant "small cap named as hold"    'capsweep "--small cap"'                           'capsweep "hold cap"'
mutant "same-group child named"     '  capwait 10   # a process'                       '  capwait 0   # a process'
echo "$n mutants, problems=$problems"
[ $problems -eq 0 ]
