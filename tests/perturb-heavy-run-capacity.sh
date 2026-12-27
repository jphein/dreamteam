#!/usr/bin/env bash
# One mutant per gate-capacity rule of scripts/heavy-run.sh (slots, hold cap, perturb bar); tests/test-heavy-run-capacity.sh
# must go red for each. The rest of the script: tests/perturb-heavy-run.sh. By hand, not under run.sh,
# and NOT through heavy-run: it is a small script's test, not a heavy job, and the tests use their own private lock.
# Each test run is bounded by MUTANT_TIMEOUT (default 60 s); a hang there counts as RED (killed).
# Each mutant must apply exactly once (else it tests nothing and the runner fails); the script is restored and its
# sha256 checked after every mutant. ONLY=<regex> runs a few.
set -uo pipefail
R="$(cd "$(dirname "$0")/.." && pwd)"; S="$R/scripts/heavy-run.sh"; T="$R/tests/test-heavy-run-capacity.sh"
orig=$(mktemp "${XDG_RUNTIME_DIR:-$HOME/.cache}/hcap-orig.XXXXXX") || exit 1
cp -p -- "$S" "$orig"; h0=$(sha256sum < "$S")
PT=$(mktemp -d "${XDG_RUNTIME_DIR:-$HOME/.cache}/hcap-runs.XXXXXX") || exit 1
trap 'cp -p -- "$orig" "$S"; rm -f -- "$orig"; rm -rf -- "$PT"' EXIT
# Every test run gets a hard bound (Sen 2026-12-15: a mutant that hangs the test counts as killed, never as hung).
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
    124) echo "$name: RED (hung; killed at ${TMO}s)" ;;
    *) echo "$name: RED" ;;
  esac
  cp -p -- "$orig" "$S"
  [ "$(sha256sum < "$S")" = "$h0" ] || { echo "$name: RESTORE FAILED"; exit 1; }
}
mutant "slots ignored"             'if [ "$SLOTS" -gt 1 ]; then   # one of N slots'  'if false; then   # one of N slots'
mutant "host table not read"       '[ "${e%%=*}" != "$MES" ] || SLOTS=${e#*=}'      ':'
mutant "slots env ignored"         'if [ -n "${HEAVY_RUN_SLOTS:-}" ]; then SLOTS=$HEAVY_RUN_SLOTS'  'if false; then SLOTS=$HEAVY_RUN_SLOTS'
mutant "default table changed"     'serialhub=2 gpu0=4 gpu1=4}'                    'serialhub=2 gpu0=2 gpu1=4}'
mutant "any slot count accepted"   '[[ "$SLOTS" =~ ^[1-8]$ ]] ||'                   'true ||'
mutant "order across slots lost"   '[ "$(nfree)" -gt "$1" ] || return 1'            ':'
mutant "slot lock kept off fd 9"   'exec 9>&"$fd" {fd}>&-; SLOT=$k'                 'SLOT=$k'
mutant "probe counts no slots"     '[ "$f" -gt "$n" ] || { echo "heavy-run: busy: $(says "$n")"; exit 75; }' ':'
mutant "symlinked slot followed"   'if [ -L "$sl" ] || { [ -e "$sl" ] && [ ! -f "$sl" ]; }; then echo' 'if false; then echo'
mutant "one holder named"          'out="${out:+$out; }$(clean "$h" 600)"'          'out="$(clean "$h" 600)"'
mutant "holder: no slot"           'slot=$SLOT/$SLOTS$capw'                         '$capw'
mutant "holder: no until"          'capw=" until=$(date -d "+$HOLDMAX seconds" +%H:%M)"' 'capw=""'
mutant "no hold cap"               '[ "$HOLDMAX" = 0 ] || JOB=(timeout -k 30 "$HOLDMAX" "${JOB[@]}")' ':'
mutant "cap default not 3600"      'HOLDDEF=3600;'                                  'HOLDDEF=36000;'
mutant "cap on a small job"        'if [ "$CLASS" = heavy ]; then
  HOLDDEF=3600;'                                                                    'if true; then
  HOLDDEF=3600;'
mutant "cap unsaid"                'echo "heavy-run: stopped at the hold cap'      'true "heavy-run: stopped at the hold cap'
mutant "cap kills one process"     'JOB=(timeout -k 30 "$HOLDMAX"'                 'JOB=(timeout --foreground -k 30 "$HOLDMAX"'
mutant "TERM not passed on"        "trap 'stop=1; kill -TERM -- \"-\$jp\" 2>/dev/null || kill -TERM \"\$jp\" 2>/dev/null' TERM INT HUP" ':'
mutant "perturb bar gone"          'if [ "$ongate" = 1 ] && perturbish "$@"; then'  'if false; then'
mutant "bar: by name only"         'script=$(jobscript "$@") || return 1
  # the whole file is read'                                                         'return 1
  # the whole file is read'
mutant "bar: comments count"       "grep -vE '^[[:space:]]*#' -- \"\$script\" 2>/dev/null | grep -ciE" "cat -- \"\$script\" 2>/dev/null | grep -ciE"
mutant "bar: whole path"           '[[ "${a##*/}" =~'                               '[[ "$a" =~'
mutant "bar: auto not a gate"      'if [ "$HOST" = auto ]; then ongate=1'          'if [ "$HOST" = auto ]; then ongate=0'
mutant "bar: everywhere"           'local a script hits
  for a in "$@"; do
    [[ "${a##*/}" =~'                                                               'local a script hits; return 0
  for a in "$@"; do
    [[ "${a##*/}" =~'
mutant "floor: none"               'underfloor() { [ "$CLASS" != heavy ] && [ "$FLOOR" != 0 ] && [ "$(memavail)" -lt "$FLOOR" ]; }' 'underfloor() { false; }'
mutant "floor: default lower"      'FLOOR=${HEAVY_RUN_MEM_FLOOR_MB:-6144}'          'FLOOR=${HEAVY_RUN_MEM_FLOOR_MB:-1024}'
mutant "floor: never gives up"     'before_dl || { echo "heavy-run: MemAvailable stayed' 'true || { echo "heavy-run: MemAvailable stayed'
# a `break` here is no mutant: it falls to the generic "not acquired" 75, CMD not run (after the same said line); the status is the rule
mutant "floor: give-up not 75"     'for ${WAIT}s (now $(memavail) MB); CMD not run" >&2; jobrec 75 $((SECONDS - t_in)) 0 "$@"; exit 75; }' 'for ${WAIT}s (now $(memavail) MB); CMD not run" >&2; jobrec 75 $((SECONDS - t_in)) 0 "$@"; exit 0; }'
mutant "floor: unreadable is free" 'printf '"'"'%s'"'"' "$(( ${kb:-0} / 1024 ))"'       'printf '"'"'%s'"'"' "$(( ${kb:-99999999} / 1024 ))"'
mutant "floor: probe ignores it"   '[ "$(memavail)" -lt "$FLOOR" ]; then echo "heavy-run: busy: MemAvailable' 'false; then echo "heavy-run: busy: MemAvailable'
mutant "floor: on heavy jobs too"  'underfloor() { [ "$CLASS" != heavy ] && [ "$FLOOR" != 0 ]' 'underfloor() { [ "$FLOOR" != 0 ]'
mutant "small: slots from env"     'SLOTS=1; SLOT=1   # the gate-capacity slots (see the header); slot 1 is LOCK on fd 9
if [ "$CLASS" = heavy ]; then'                                                     'SLOTS=1; SLOT=1   # the gate-capacity slots (see the header); slot 1 is LOCK on fd 9
if true; then'
echo "$n mutants, problems=$problems"
[ $problems -eq 0 ]
