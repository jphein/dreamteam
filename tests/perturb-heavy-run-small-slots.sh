#!/usr/bin/env bash
# One mutant per small-slots rule of scripts/heavy-run.sh; tests/test-heavy-run-small-slots.sh must go red for each. By hand, not
# under run.sh; on a gate host only inside a heavy-run --small ticket (tests/mutant-preamble.sh). Takes no arguments.
# Each test run is bounded by MUTANT_TIMEOUT (default 150 s); a hang there counts as RED (killed).
# Each mutant must apply exactly once (else it tests nothing and the runner fails); the script is restored and its
# sha256 checked after every mutant. ONLY=<regex> runs a few.
. "$(dirname "$0")/mutant-preamble.sh" "$@" || exit 2
set -uo pipefail
R="$(cd "$(dirname "$0")/.." && pwd)"; S="$R/scripts/heavy-run.sh"; T="$R/tests/test-heavy-run-small-slots.sh"
orig=$(mktemp "${XDG_RUNTIME_DIR:-$HOME/.cache}/hss-orig.XXXXXX") || exit 1
cp -p -- "$S" "$orig"; h0=$(sha256sum < "$S")
PT=$(mktemp -d "${XDG_RUNTIME_DIR:-$HOME/.cache}/hss-runs.XXXXXX") || exit 1
trap 'cp -p -- "$orig" "$S"; rm -f -- "$orig"; rm -rf -- "$PT"' EXIT
TMO=${MUTANT_TIMEOUT:-150}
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
mutant "small: overlay not read"        'SLOTS=$SS'                                  'SLOTS=1'
mutant "small: absent is 2"             '[ -n "$SS" ] || SS=1'                       '[ -n "$SS" ] || SS=2'
mutant "small: any value accepted"      '[[ "$SS" =~ ^[1-8]$ ]] ||'                  'true ||'
mutant "small: a string counts"         'if type == "number" then tostring else'    'if true then tostring else'
mutant "small: HEAVY_RUN_CONFIG read"   '"$HR_ROOT/config.json" 2>/dev/null); then'  '"${HEAVY_RUN_CONFIG:-$HR_ROOT/config.json}" 2>/dev/null); then'
mutant "small: DREAMTEAM_HOST read"     'mj=$(env -u DREAMTEAM_HOST python3'         'mj=$(env python3'
mutant "small: the hook raises"         '[ "$HEAVY_RUN_SMALL_SLOTS" -lt "$SLOTS" ]'  'true'
mutant "small: the hook never lowers"   'then SLOTS=$HEAVY_RUN_SMALL_SLOTS; fi'      'then :; fi'
mutant "small: heavy table for small"   'elif [ "$CLASS" = small ]; then   # SMALL SLOTS' 'elif false; then   # SMALL SLOTS'
echo "$n mutants, problems=$problems"
[ $problems -eq 0 ]
