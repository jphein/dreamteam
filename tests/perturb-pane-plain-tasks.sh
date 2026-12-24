#!/usr/bin/env bash
# perturb-pane-plain-tasks.sh: by hand, under heavy-run --small. Each mutant of scripts/lib/pane_plain.py (mutants-pane-plain-tasks.py)
# must turn tests/test-pane-plain.sh red. NOT APPLIED, BUILD ERROR and SURVIVED fail the run. Exit 0 only on ALL KILLED.
set -uo pipefail
export PYTHONDONTWRITEBYTECODE=1 PYTHONPYCACHEPREFIX=/dev/null/pyc
R="$(cd "$(dirname "$0")/.." && pwd)"; TAB="$R/tests/mutants-pane-plain-tasks.py"; SUITE="$R/tests/test-pane-plain.sh"
W=$(mktemp -d "${TMPDIR:-/var/tmp}/pp-perturb.XXXXXX") || exit 1; trap 'rm -rf "${W:?}"' EXIT
PANE_PLAIN="$R/scripts/lib/pane_plain.py" bash "$SUITE" > "$W/base.log" 2>&1 || { echo "FAIL: the unmutated parser is not green"; exit 1; }
mapfile -t NAMES < <(python3 -I "$TAB" list); killed=0; surv=0; bad=0
for i in "${!NAMES[@]}"; do
  d="$W/m$i.py"
  if ! python3 -I "$TAB" apply "$i" "$R/scripts/lib/pane_plain.py" "$d" > "$W/a.log" 2>&1; then echo "NOT APPLIED: ${NAMES[$i]} ($(cat "$W/a.log"))"; bad=$((bad+1)); continue; fi
  python3 -I -m py_compile "$d" 2>/dev/null || { echo "BUILD ERROR: ${NAMES[$i]}"; bad=$((bad+1)); continue; }
  if PANE_PLAIN="$d" bash "$SUITE" > "$W/o.log" 2>&1; then surv=$((surv+1)); echo "SURVIVED: ${NAMES[$i]}"
  else killed=$((killed+1)); echo "killed:   ${NAMES[$i]} ($(grep -c '  FAIL' "$W/o.log") red)"; fi
done
echo "---"; echo "mutants: ${#NAMES[@]}, killed: $killed, survived: $surv, not applied or build error: $bad"
[ "$surv" = 0 ] && [ "$bad" = 0 ] && [ "$killed" = "${#NAMES[@]}" ] && echo "ALL KILLED" || { echo "PERTURB FAIL"; exit 1; }
