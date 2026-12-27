#!/usr/bin/env bash
# perturb-heavy-run-mutant-tree.sh: by hand, under heavy-run --small. Each mutant (mutants-heavy-run-mutant-tree.py) is applied to a COPY of
# scripts/heavy-run.sh and tests/test-heavy-run-mutant-tree.sh (MUTANT_TREE_SCRIPT = that copy) must go red. NOT APPLIED, BUILD ERROR and
# SURVIVED fail the run. Exit 0 only on ALL KILLED. (about 30 s a mutant.) Each copy sits in its own scripts/ beside lane-tmp-run.sh and lib/, as the job wrapper needs.
set -uo pipefail
export PYTHONDONTWRITEBYTECODE=1 PYTHONPYCACHEPREFIX=/dev/null/pyc
R="$(cd "$(dirname "$0")/.." && pwd)"; TAB="$R/tests/mutants-heavy-run-mutant-tree.py"; SUITE="$R/tests/test-heavy-run-mutant-tree.sh"; SRC="$R/scripts/heavy-run.sh"
W=$(mktemp -d "${TMPDIR:-/var/tmp}/hrmt-perturb.XXXXXX") || exit 1; trap 'rm -rf "${W:?}"' EXIT
MUTANT_TREE_SCRIPT="$SRC" bash "$SUITE" > "$W/base.log" 2>&1 || { echo "FAIL: the unmutated script is not green"; tail -3 "$W/base.log"; exit 1; }
mapfile -t NAMES < <(python3 -I "$TAB" list); killed=0; surv=0; bad=0
for i in "${!NAMES[@]}"; do
  m="$W/s$i/scripts/heavy-run.sh"; mkdir -p "$W/s$i/scripts"; cp -r "$R/scripts/lib" "$R/scripts/lane-tmp-run.sh" "$W/s$i/scripts/"   # beside its helpers: lane-tmp-run.sh decides TMPDIR
  if ! python3 -I "$TAB" apply "$i" "$SRC" "$m" > "$W/a.log" 2>&1; then echo "NOT APPLIED: ${NAMES[$i]} ($(cat "$W/a.log"))"; bad=$((bad+1)); continue; fi
  bash -n "$m" 2>/dev/null || { echo "BUILD ERROR: ${NAMES[$i]}"; bad=$((bad+1)); continue; }
  if MUTANT_TREE_SCRIPT="$m" timeout -k 5 900 bash "$SUITE" > "$W/o.log" 2>&1; then surv=$((surv+1)); echo "SURVIVED: ${NAMES[$i]}"
  else killed=$((killed+1)); echo "killed:   ${NAMES[$i]} ($(grep -c '^FAIL' "$W/o.log") red)"; fi
done
echo "---"; echo "mutants: ${#NAMES[@]}, killed: $killed, survived: $surv, not applied or build error: $bad"
[ "$surv" = 0 ] && [ "$bad" = 0 ] && [ "$killed" = "${#NAMES[@]}" ] && echo "ALL KILLED" || { echo "PERTURB FAIL"; exit 1; }
