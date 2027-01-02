#!/usr/bin/env bash
# perturb-heavy-run-lane-cap.sh: by hand, under heavy-run --small. Each mutant (mutants-heavy-run-lane-cap.py) is applied to a COPY of
# scripts/heavy-run.sh and tests/test-heavy-run-lane-cap.sh (LANE_CAP_SCRIPT = that copy) must go red. NOT APPLIED, BUILD ERROR and
# SURVIVED fail the run. Exit 0 only on ALL KILLED. (~2 min a mutant: the suite waits on real heavy-run waits.) ONLY=<regex> runs just
# the mutants whose names match (the whole table is longer than one --small ticket); the count then covers those only.
set -uo pipefail
export PYTHONDONTWRITEBYTECODE=1 PYTHONPYCACHEPREFIX=/dev/null/pyc
R="$(cd "$(dirname "$0")/.." && pwd)"; TAB="$R/tests/mutants-heavy-run-lane-cap.py"; SUITE="$R/tests/test-heavy-run-lane-cap.sh"; SRC="$R/scripts/heavy-run.sh"
W=$(mktemp -d "${TMPDIR:-/var/tmp}/hrlc-perturb.XXXXXX") || exit 1; trap 'rm -rf "${W:?}"' EXIT
LANE_CAP_SCRIPT="$SRC" bash "$SUITE" > "$W/base.log" 2>&1 || { echo "FAIL: the unmutated script is not green"; tail -3 "$W/base.log"; exit 1; }
mapfile -t NAMES < <(python3 -I "$TAB" list); killed=0; surv=0; bad=0; ran=0
for i in "${!NAMES[@]}"; do
  [ -z "${ONLY:-}" ] || [[ "${NAMES[$i]}" =~ $ONLY ]] || continue
  ran=$((ran+1)); m="$W/m$i.sh"
  if ! python3 -I "$TAB" apply "$i" "$SRC" "$m" > "$W/a.log" 2>&1; then echo "NOT APPLIED: ${NAMES[$i]} ($(cat "$W/a.log"))"; bad=$((bad+1)); continue; fi
  bash -n "$m" 2>/dev/null || { echo "BUILD ERROR: ${NAMES[$i]}"; bad=$((bad+1)); continue; }
  if LANE_CAP_SCRIPT="$m" timeout -k 5 900 bash "$SUITE" > "$W/o.log" 2>&1; then surv=$((surv+1)); echo "SURVIVED: ${NAMES[$i]}"
  else killed=$((killed+1)); echo "killed:   ${NAMES[$i]} ($(grep -c '^FAIL' "$W/o.log") red)"; fi
done
echo "---"; echo "mutants: $ran of ${#NAMES[@]}${ONLY:+ (ONLY=$ONLY)}, killed: $killed, survived: $surv, not applied or build error: $bad"
[ "$ran" -gt 0 ] && [ "$surv" = 0 ] && [ "$bad" = 0 ] && [ "$killed" = "$ran" ] && echo "ALL KILLED" || { echo "PERTURB FAIL"; exit 1; }
