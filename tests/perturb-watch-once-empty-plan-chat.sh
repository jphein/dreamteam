#!/usr/bin/env bash
# perturb-watch-once-empty-plan-chat.sh: by hand. Each mutant (mutants-watch-once-empty-plan-chat.py) is applied to a COPY of scripts/watch-once.sh,
# placed in a tree of its own, and tests/test-watch-once-empty-plan-chat.sh (WO_ROOT = that tree) must go red. NOT APPLIED, BUILD ERROR and
# SURVIVED fail the run. Exit 0 only on ALL KILLED.
set -uo pipefail
export PYTHONDONTWRITEBYTECODE=1 PYTHONPYCACHEPREFIX=/dev/null/pyc
R="$(cd "$(dirname "$0")/.." && pwd)"; TAB="$R/tests/mutants-watch-once-empty-plan-chat.py"; SUITE="$R/tests/test-watch-once-empty-plan-chat.sh"
W=$(mktemp -d "${TMPDIR:-/var/tmp}/wo-emptypc-perturb.XXXXXX") || exit 1; trap 'rm -rf "${W:?}"' EXIT
bash "$SUITE" > "$W/base.log" 2>&1 || { echo "FAIL: the unmutated tree is not green"; exit 1; }
mapfile -t NAMES < <(python3 -I "$TAB" list); killed=0; surv=0; bad=0
for i in "${!NAMES[@]}"; do
  d="$W/m$i"; mkdir -p "$d/scripts/lib"; cp "$R/scripts/lib/die-with-parent.py" "$d/scripts/lib/"
  if ! python3 -I "$TAB" apply "$i" "$R/scripts/watch-once.sh" "$d/scripts/watch-once.sh" > "$W/a.log" 2>&1; then echo "NOT APPLIED: ${NAMES[$i]} ($(cat "$W/a.log"))"; bad=$((bad+1)); continue; fi
  bash -n "$d/scripts/watch-once.sh" 2>/dev/null || { echo "BUILD ERROR: ${NAMES[$i]}"; bad=$((bad+1)); continue; }
  if WO_ROOT="$d" bash "$SUITE" > "$W/o.log" 2>&1; then surv=$((surv+1)); echo "SURVIVED: ${NAMES[$i]}"
  else killed=$((killed+1)); echo "killed:   ${NAMES[$i]} ($(grep -c '^FAIL' "$W/o.log") red)"; fi
done
echo "---"; echo "mutants: ${#NAMES[@]}, killed: $killed, survived: $surv, not applied or build error: $bad"
[ "$surv" = 0 ] && [ "$bad" = 0 ] && [ "$killed" = "${#NAMES[@]}" ] && echo "ALL KILLED" || { echo "PERTURB FAIL"; exit 1; }
