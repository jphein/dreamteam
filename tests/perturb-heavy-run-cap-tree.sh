#!/usr/bin/env bash
# One mutant per rule of heavy-run.sh's JOB'S SCOPE (both caps); tests/test-heavy-run-cap-tree.sh (stubs) followed by
# tests/probe-heavy-run-cap-tree.sh (real scopes) must go red for each. A probe that SKIPs (no user scope) counts as red
# for the control, so the runner stops there rather than calling every mutant red.
# Inside a throwaway unit only (the suite makes real scopes and units), never under run.sh; on a copy of the tree (the script is edited in place, restored after each mutant).
# Each test run is bounded by MUTANT_TIMEOUT (default 120 s); a hang there counts as RED (killed). Each mutant must
# apply exactly once (else it tests nothing and the runner fails); the script's sha256 is checked after every mutant.
# ONLY=<regex> runs a few.
set -uo pipefail
R="$(cd "$(dirname "$0")/.." && pwd)"; S="$R/scripts/heavy-run.sh"; T="$R/tests/test-heavy-run-cap-tree.sh"; P="$R/tests/probe-heavy-run-cap-tree.sh"
orig=$(mktemp "${XDG_RUNTIME_DIR:-$HOME/.cache}/hctree-orig.XXXXXX") || exit 1
cp -p -- "$S" "$orig"; h0=$(sha256sum < "$S")
PT=$(mktemp -d "${XDG_RUNTIME_DIR:-$HOME/.cache}/hctree-runs.XXXXXX") || exit 1
trap 'strays; cp -p -- "$orig" "$S"; rm -f -- "$orig"; rm -rf -- "$PT"' EXIT
TMO=${MUTANT_TIMEOUT:-120}
# A mutant can leave the suite's job running in its scope (no KILL, an unbound nested scope), and a run killed at the
# bound never reaches the suite's own EXIT trap: stop every heavy-run job scope whose command names this run's dir.
strays() {
  local u
  for u in $(systemctl --user list-units 'heavy-run-job-*' --all --no-legend --plain 2>/dev/null | awk '{print $1}'); do
    [[ "$(systemctl --user show -p Description --value -- "$u" 2>/dev/null)" == *"$PT/"* ]] || continue
    systemctl --user kill --signal=KILL -- "$u" 2>/dev/null && echo "stray scope stopped: $u" >&2
  done
}
runtest() {   # 0 green, 1 red, 124 killed at the bound
  local rc
  mkdir -p -- "$PT/x"
  TMPDIR="$PT/x" timeout -k 5 "$TMO" bash -c 'bash "$1" || exit 1; out=$(bash "$2"); r=$?; printf "%s\n" "$out"; case $out in *"SKIP: "*) exit 9 ;; esac; exit $r' x "$T" "$P" > "$PT/last.log" 2>&1; rc=$?
  strays
  rm -rf -- "$PT/x"
  case $rc in 0) return 0 ;; 124|137) return 124 ;; *) return 1 ;; esac
}
t0=$SECONDS; runtest; rc=$?
[ $rc -eq 0 ] || { echo "CONTROL: the unmutated test is not green (rc $rc) within ${TMO}s:"; grep -E '^(FAIL|SKIP)' "$PT/last.log" | cut -c1-200; exit 1; }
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
mutant "trap stops no scope"         '; [ -z "$SCOPE" ] || uctl --user kill --signal=TERM -- "$SCOPE" 2>/dev/null'"'"' TERM INT HUP'   "' TERM INT HUP"
mutant "nested scope not bound"     'if [ -n "$ucg" ] && [ "$ucg" = "$selfcg" ]; then'   'if false; then'
mutant "hold cap: no stop"          '  capstop "hold cap"'                             '  :'
mutant "small cap: no stop"         '  capstop "--small cap"'                          '  :'
mutant "job not in its scope"       'JOB=("${SBASE[@]}" --unit="$SCOPE" -- "${UNSET[@]}" "${JOB[@]}")' ':'
mutant "no scope: runs anyway"      'jobrec 75 "$w_in" 0 "${CMD_IN[@]}"; exit 75'     ':'
mutant "escapee unnamed"            'echo "heavy-run: $cap: $cn process(es)'          'true "heavy-run: $cap: $cn process(es)'
mutant "no KILL"                    '--signal=KILL'                                    '--signal=TERM'
mutant "KILL unsaid"                'echo "heavy-run: $cap: KILL to'                   'true "heavy-run: $cap: KILL to'
mutant "survivor unsaid"            'echo "heavy-run: $cap: still running'             'true "heavy-run: $cap: still running'
mutant "grace ignored"              'GRACE=${HEAVY_RUN_CAP_GRACE:-30}'                 'GRACE=${HEAVY_RUN_CAP_GRACE_X:-30}'
mutant "grace default not 30"       'GRACE=${HEAVY_RUN_CAP_GRACE:-30}'                 'GRACE=${HEAVY_RUN_CAP_GRACE:-300}'
mutant "stops a finished job"       $'  capstop "hold cap"\nfi'                        $'fi\ncapstop "hold cap"'
mutant "small cap named as hold"    'capstop "--small cap"'                            'capstop "hold cap"'
mutant "in-unit marker passed on"   'unset HEAVY_RUN_IN_UNIT'                          ':'
mutant "in-unit marker trusted"     '[[ "$(cat /proc/self/cgroup 2>/dev/null)" == */"$INUNIT" ]]' 'true'
mutant "detach sets no marker"      '; envs+=(-E "HEAVY_RUN_IN_UNIT=$unit.service")'  ''
# review round 1
mutant "argv expanded by the scope"  ' --expand-environment=no "${SPROPS[@]}")'      ' "${SPROPS[@]}")'
mutant "unreadable list: nothing sent" 'out=$(cgprocs) || unread=1'                  'out=$(cgprocs) || true'
mutant "child cgroups not read"     'find "$d" -name cgroup.procs -exec cat -- {} + 2>/dev/null'   'cat -- "$d/cgroup.procs" 2>/dev/null'
mutant "arguments named"            'c=$(cat "/proc/$p/comm" 2>/dev/null)'             'c=$({ tr '"'"'\0'"'"' '"'"' '"'"' < "/proc/$p/cmdline"; } 2>/dev/null)'
mutant "signal: no KILL after TERM" '[ "$sigd" = 0 ] || capstop "signal"'             ':'
mutant "any caller unit binds"      'if [ -n "$ucg" ] && [ "$ucg" = "$selfcg" ]; then'   'if :; then'
mutant "no slice inherit"           'SPROPS=(--slice-inherit --property='              'SPROPS=(--property='
mutant "no memory cap carried"      '[[ "$umh" =~ ^[0-9]+$ ]] && SPROPS+=(--property="MemoryHigh=$umh")'   ':'
mutant "infinity carried as a cap"  '[[ "$umm" =~ ^[0-9]+$ ]] && SPROPS+=(--property="MemoryMax=$umm")'   '[ -n "$umm" ] && SPROPS+=(--property="MemoryMax=$umm")'
mutant "no runtime dir default"     'if [ -d "$xrd" ] && [ -O "$xrd" ]; then UENV='   'if false; then UENV='
mutant "the job gets the runtime dir" '-- "${UNSET[@]}" "${JOB[@]}")'                 '-- "${JOB[@]}")'
mutant "refusal gives no cause"     'failed: $(clean "$(printf '"'"'%s'"'"' "$perr" | head -n 3 | tr '"'"'\n'"'"' '"'"' '"'"')" 240))'   'failed)'
echo "$n mutants, problems=$problems"
[ $problems -eq 0 ]
