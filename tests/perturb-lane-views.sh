#!/usr/bin/env bash
# dreamteam - tests/perturb-lane-views.sh: one mutant per rule of scripts/lane-views.sh (by hand, not run.sh).
# Each mutant is a python string replace on a COPY of the script; a mutant whose pattern is not found exactly once is
# NOT APPLIED and FAILS the runner (it tests nothing); a mutant must turn tests/test-lane-views.sh red.
# Run:  bash tests/perturb-lane-views.sh > log 2>&1; every mutant line must say RED. ONLY=<regex> runs a subset.
set -uo pipefail
export PYTHONDONTWRITEBYTECODE=1 PYTHONPYCACHEPREFIX=/dev/null/pyc
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
r=$(mktemp -d) || exit 1
trap 'rm -rf "${r:?}"' EXIT
bad=0
mutant() {   # mutant <name> <old> <new>
  local name=$1 old=$2 new=$3 w="$r/$1"
  [[ -z "${ONLY:-}" || $name =~ $ONLY ]] || return 0
  mkdir -p "$w/scripts" "$w/tests"
  cp "$ROOT/scripts/lane-views.sh" "$w/scripts/"
  cp "$ROOT/tests/test-lane-views.sh" "$w/tests/"
  if ! OLD="$old" NEW="$new" python3 -I - "$w/scripts/lane-views.sh" <<'PY'
import os, sys
p = sys.argv[1]; s = open(p).read(); o = os.environ['OLD']
if s.count(o) != 1: sys.exit(1)
open(p, 'w').write(s.replace(o, os.environ['NEW'], 1))
PY
  then echo "NOT APPLIED: $name"; bad=1; return; fi
  if bash "$w/tests/test-lane-views.sh" > "$w/log" 2>&1; then
    echo "SURVIVED: $name (suite stayed green)"; bad=1
  else
    echo "RED: $name ($(grep -c '^FAIL' "$w/log") failing: $(grep '^FAIL' "$w/log" | head -2 | cut -c1-70 | tr '\n' ';'))"
  fi
}
bash "$ROOT/tests/test-lane-views.sh" > "$r/base.log" 2>&1 || { echo "FAIL: baseline not green"; tail -3 "$r/base.log"; exit 1; }
echo "baseline: $(tail -1 "$r/base.log")"

mutant "probe without ControlMaster=no" '-o ConnectTimeout=10 -o ControlMaster=no -o ControlPath=none "$h" "$probe"' '-o ConnectTimeout=10 "$h" "$probe"'
mutant "probe without BatchMode" '"$SSH" -o BatchMode=yes -o ConnectTimeout=10' '"$SSH" -o ConnectTimeout=10'
mutant "window ssh without ControlMaster=no" 'cmd=(ssh -t -o ControlMaster=no -o ControlPath=none "$h"' 'cmd=(ssh -t "$h"'
mutant "the view is a grouped session again (r2 finding 1)" 'tmux attach-session -t =$name")' 'tmux new-session -A -s view-$name -t =$name")'
mutant "already-open read from a view session (r2)" 'list-clients -t "=$name"' 'list-clients -t "=view-$name"'
mutant "the probe without pipefail (r2 finding 4)" "probe='set -o pipefail" "probe=':"
mutant "TERM not from the probe" '"TERM=$term tmux' '"TERM=xterm-ghostty tmux'
mutant "a viewed lane opens again" 'if [ "$viewed" = yes ]; then' 'if false; then'
mutant "a parked lane opens" 'if [ "$parked" = yes ]; then' 'if false; then'
mutant "a stopped lane opens" 'if [ "$alive" = no ]; then' 'if false; then'
mutant "no just-opened mark" '    : > "$mark"' '    :'
mutant "the mark holds forever" '-lt "$HOLD" ]; then' '-lt 999999 ]; then'
mutant "--dry-run opens windows" 'if [ "$dry" = 1 ]; then echo "$v: would open' 'if false; then echo "$v: would open'
mutant "names not checked" 'if ! [[ "$name" =~ $RX_NAME ]] || ' 'if '
mutant "TERM not checked" '! [[ "$term" =~ $RX_TERM ]] || ' ''
mutant "an unreachable host is not exit 3" 'no registry there)"; rc=3; continue' 'no registry there)"; continue'
mutant "the window is not detached" '"${SETSID[@]}" "$TERMINAL"' '"$TERMINAL"'
mutant "an unlisted named lane passes" '[ "$found" = 1 ] || {' 'true || {'
mutant "named lanes not filtered" '    wanted "$name" || continue' '    :'
mutant "no --host accepted" '[ "${#hosts[@]}" -gt 0 ] || usage' 'true'
[ "$bad" = 0 ] && echo "perturb-lane-views: all red" || echo "perturb-lane-views: NOT all red"
exit "$bad"
