#!/usr/bin/env bash
# perturb-heavy-run-lead-host.sh: by hand, under heavy-run --small on a lane host. Each mutant (mutants-heavy-run-lead-host.py)
# is applied to a COPY of scripts/heavy-run.sh, and tests/test-heavy-run-lead-host.sh (NOMUT_SCRIPT = the copy) must go
# red. NOT APPLIED, BUILD ERROR and SURVIVED fail the run. Exit 0 only on ALL KILLED.
set -uo pipefail
export PYTHONDONTWRITEBYTECODE=1
R="$(cd "$(dirname "$0")/.." && pwd)"; TAB="$R/tests/mutants-heavy-run-lead-host.py"; SUITE="$R/tests/test-heavy-run-lead-host.sh"
W=$(mktemp -d "${TMPDIR:-/var/tmp}/hrlh-table.XXXXXX") || exit 1; trap 'rm -rf "${W:?}"' EXIT
cp -r "$R/scripts" "$W/scripts" || exit 1   # a copy keeps its neighbours (lane-tmp-run.sh, lib/, the meter)
bash "$SUITE" > "$W/base.log" 2>&1 || { echo "FAIL: the unmutated script is not green"; tail -3 "$W/base.log"; exit 1; }
NOMUT_SCRIPT="$W/scripts/heavy-run.sh" bash "$SUITE" > "$W/base.log" 2>&1 || { echo "FAIL: an unmutated copy is not green"; grep '^FAIL' "$W/base.log" | head -3; exit 1; }
mapfile -t ROWS < <(python3 -I "$TAB" list); killed=0; surv=0; bad=0; m="$W/scripts/heavy-run.sh"
for i in "${!ROWS[@]}"; do
  name=${ROWS[$i]}
  python3 -I "$TAB" apply "$i" "$R/scripts/heavy-run.sh" "$m" > "$W/a.log" 2>&1 || { echo "NOT APPLIED: $name ($(cat "$W/a.log"))"; bad=$((bad+1)); continue; }
  bash -n "$m" 2>/dev/null || { echo "BUILD ERROR: $name"; bad=$((bad+1)); continue; }
  if NOMUT_SCRIPT="$m" timeout -k 5 600 bash "$SUITE" > "$W/o.log" 2>&1; then surv=$((surv+1)); echo "SURVIVED: $name"
  else killed=$((killed+1)); echo "killed:   $name ($(grep -c '^FAIL' "$W/o.log") red: $(grep -m1 '^FAIL' "$W/o.log" | cut -c1-90))"; fi
done
echo "---"; echo "mutants: ${#ROWS[@]}, killed: $killed, survived: $surv, not applied or build error: $bad"
[ "$surv" = 0 ] && [ "$bad" = 0 ] && [ "$killed" = "${#ROWS[@]}" ] && echo "ALL KILLED" || { echo "PERTURB FAIL"; exit 1; }
