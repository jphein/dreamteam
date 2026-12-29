#!/usr/bin/env bash
# One mutant per rule of the toolchain PATH and the compiler preflight in scripts/heavy-run.sh, the 127 fix and --expect-artifact;
# tests/test-heavy-run-toolchain.sh must go red for each. By hand, not under run.sh,
# and NOT through heavy-run: a small suite on its own temp dirs.
# Each mutant run is bounded by 3 x the timed control, at least 300 s (tests/lib/perturb-control.sh; MUTANT_TIMEOUT fixes it); a hang there counts as RED (killed).
# Each mutant must apply exactly once (else it tests nothing and the runner fails); the script is restored and its
# sha256 checked after every mutant. ONLY=<regex> runs a few.
set -uo pipefail
R="$(cd "$(dirname "$0")/.." && pwd)"; S="$R/scripts/heavy-run.sh"; T="$R/tests/test-heavy-run-toolchain.sh"
orig=$(mktemp "${XDG_RUNTIME_DIR:-$HOME/.cache}/perturb-heavy-run-toolchain.XXXXXX") || exit 1
cp -p -- "$S" "$orig"; h0=$(sha256sum < "$S")
PT=$(mktemp -d "${XDG_RUNTIME_DIR:-$HOME/.cache}/perturb-heavy-run-toolchain.d.XXXXXX") || exit 1
trap 'cp -p -- "$orig" "$S"; rm -f -- "$orig"; rm -rf -- "$PT"' EXIT
# Every test run gets a hard bound (a mutant that hangs the test counts as killed, never as hung).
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
mutant "toolchain dirs never added"     'PATH="${PATH:+$PATH:}$d"'                         ':'
mutant "toolchain dirs put first"       'PATH="${PATH:+$PATH:}$d"'                         'PATH="$d${PATH:+:$PATH}"'
mutant "HEAVY_RUN_TOOLPATH ignored"     'TP=${HEAVY_RUN_TOOLPATH-$HOME/.local/bin'         'TP=${NO_SUCH_VAR-$HOME/.local/bin'
mutant "no compiler preflight"          'grep -qE -- "$re" <<< "$jobtext" || continue'     'continue'
mutant "go not asked"                   'for c in cargo rustc go; do'                      'for c in cargo rustc; do'
mutant "job scripts not read"           'if [ -f "$a" ] && [ -r "$a" ]; then head'          'if false; then head'
mutant "comments read as runs"          "grep -avE '^[[:space:]]*#'"                       'cat'
mutant "missing compiler runs anyway"   'CMD not run" >&2; exit 69; }'                      'CMD not run" >&2; true; }'
mutant "a job's 127 becomes 0"          '[ "$w" = 127 ] && [ "$reaped" = 1 ] || r=$w'      '[ "$w" = 127 ] || r=$w'
mutant "artifacts never checked"       'if [ "$r" = 0 ]; then   # --expect-artifact'      'if false; then   # --expect-artifact'
mutant "an empty artifact passes"       'elif [ ! -s "$a" ]; then echo'                     'elif false; then echo'
mutant "artifact check overrides a fail" 'if [ "$r" = 0 ]; then   # --expect-artifact'      'if true; then   # --expect-artifact'
mutant "detach drops the artifacts"     'do AGAIN+=(--expect-artifact "$a"); done'         'do :; done'
mutant "--host drops the artifacts"     'do run="$run --expect-artifact $(q "$a")"; done'  'do :; done'
mutant "mise shim resolve check skipped" 'if [ "$shim" = 1 ]; then'                         'if false; then'
echo "mutants: $n, problems: $problems"
[ "$problems" -eq 0 ] && echo "ALL MUTANTS RED" || echo "SOME MUTANTS NOT RED"
[ "$problems" -eq 0 ]
