#!/usr/bin/env bash
# One mutant per rule of the free-space preflight in scripts/heavy-run.sh; tests/test-heavy-run-disk.sh must go red for each. By hand, not under run.sh,
# and NOT through heavy-run: a small suite on its own temp dirs.
# Each mutant run is bounded by 3 x the timed control, at least 300 s (tests/lib/perturb-control.sh; MUTANT_TIMEOUT fixes it); a hang there counts as RED (killed).
# Each mutant must apply exactly once (else it tests nothing and the runner fails); the script is restored and its
# sha256 checked after every mutant. ONLY=<regex> runs a few.
set -uo pipefail
R="$(cd "$(dirname "$0")/.." && pwd)"; S="$R/scripts/heavy-run.sh"; T="$R/tests/test-heavy-run-disk.sh"
orig=$(mktemp "${XDG_RUNTIME_DIR:-$HOME/.cache}/perturb-heavy-run-disk.XXXXXX") || exit 1
cp -p -- "$S" "$orig"; h0=$(sha256sum < "$S")
PT=$(mktemp -d "${XDG_RUNTIME_DIR:-$HOME/.cache}/perturb-heavy-run-disk.d.XXXXXX") || exit 1
trap 'cp -p -- "$orig" "$S"; rm -f -- "$orig"; rm -rf -- "$PT"' EXIT
# Every test run gets a hard bound (Sen 2026-12-15: a mutant that hangs the test counts as killed, never as hung).
# timeout signals the whole process group; the test's own temp dir lives under $PT, which is emptied after each run
# because a killed test never reaches its EXIT trap.
. "$R/tests/lib/perturb-control.sh"; TMO=$(perturb_control_tmo)   # the control's bound; the mutants' comes from its time
runtest() {   # 0 green, 1 red, 124 killed at the bound
  local rc
  mkdir -p -- "$PT/x"
  TMPDIR="$PT/x" XDG_RUNTIME_DIR="$PT/x" timeout -k 5 "$TMO" bash "$T" > /dev/null 2>&1; rc=$?
  rm -rf -- "$PT/x"
  case $rc in 0) return 0 ;; 124|137) return 124 ;; *) return 1 ;; esac
}
# positive control: the unmutated script passes, inside the same bound, or no RED below means anything
t0=$SECONDS; runtest; rc=$?
perturb_control_done "$rc" "$((SECONDS - t0))" "the unmutated test" || exit $?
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
mutant "no preflight at all"            'if [ "$NEXTSET" = 0 ] && [ "$MINFREE" -gt 0 ]; then' 'if false; then'
mutant "default floor 0"                'MINFREE=${HEAVY_RUN_MIN_FREE_GB:-10}'            'MINFREE=${HEAVY_RUN_MIN_FREE_GB:-0}'
mutant "env ignored"                    'MINFREE=${HEAVY_RUN_MIN_FREE_GB:-10}'            'MINFREE=10'
mutant "flag ignored"                   '[ "$MINFREESET" = 1 ] || MINFREE=${HEAVY_RUN_MIN_FREE_GB:-10}' 'MINFREE=${HEAVY_RUN_MIN_FREE_GB:-10}'
mutant "bad value accepted"             '[[ "$MINFREE" =~ ^[0-9]{1,5}$ ]] || { echo'     '[[ "$MINFREE" =~ ^-?[0-9]{1,5}$ ]] || [[ "$MINFREE" =~ [a-z] ]] || { echo'
mutant "overlay ignored"                'MINFREE=$((10#$ov)); fi'                          ':; fi'
mutant "overlay may lower"              '[ "$((10#$ov))" -gt "$MINFREE" ]'                'true'
mutant "unknown is plenty"              $'  if ! [[ "$fkb" =~ ^[0-9]{1,15}$ ]]; then\n    if [ "$PROBE" = 1 ]' $'  if false; then\n    if [ "$PROBE" = 1 ]'
mutant "under the floor runs"           'if [ "$fkb" -lt "$((MINFREE * 1048576))" ]; then' 'if false; then'
mutant "floor off by GB/GiB"            'if [ "$fkb" -lt "$((MINFREE * 1048576))" ]; then' 'if [ "$fkb" -lt "$((MINFREE * 1000))" ]; then'
mutant "wrong directory asked"          'fkb=$(timeout -k 2 10 "${HEAVY_RUN_DF:-df}" -Pk -- "$PWD"' 'fkb=$(timeout -k 2 10 "${HEAVY_RUN_DF:-df}" -Pk -- /'
mutant "probe says free when low"       'under the $MINFREE GB floor"; exit 5; fi'          'under the $MINFREE GB floor"; exit 0; fi'
mutant "auto picks a low host"          '      5) seen+=("$h low on disk") ;;'             '      5) seen+=("$h low on disk"); [ -n "$busy" ] || busy=$h ;;'
mutant "line names no host"             'not started: ${MYID:-this host} has $fgb GB free' 'not started: has $fgb GB free'
mutant "the long class skips it"        'if [ "$NEXTSET" = 0 ] && [ "$MINFREE" -gt 0 ]; then' 'if [ "$NEXTSET" = 0 ] && [ "$MINFREE" -gt 0 ] && [ "$CLASS" != long ]; then'
echo "mutants: $n, problems: $problems"
[ "$problems" -eq 0 ] && echo "ALL MUTANTS RED" || echo "SOME MUTANTS NOT RED"
[ "$problems" -eq 0 ]
