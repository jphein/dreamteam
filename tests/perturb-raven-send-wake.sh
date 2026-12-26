#!/usr/bin/env bash
# perturb-raven-send-wake.sh: by hand. Each mutant (mutants-raven-send-wake.py) is applied to a COPY of scripts/raven-send.sh and
# tests/test-raven-send-wake.sh (RSW_UNDER_TEST = that copy) must go red. NOT APPLIED, BUILD ERROR and SURVIVED fail the run. Exit 0
# only on ALL KILLED. Run on serialhub under heavy-run --small.
set -uo pipefail
export PYTHONDONTWRITEBYTECODE=1 PYTHONPYCACHEPREFIX=/dev/null/pyc
R="$(cd "$(dirname "$0")/.." && pwd)"; TAB="$R/tests/mutants-raven-send-wake.py"; SUITE="$R/tests/test-raven-send-wake.sh"; SRC="$R/scripts/raven-send.sh"
W=$(mktemp -d "${TMPDIR:-/var/tmp}/rsw-perturb.XXXXXX") || exit 1; trap 'rm -rf "${W:?}"' EXIT
RSW_UNDER_TEST="$SRC" bash "$SUITE" > "$W/base.log" 2>&1 || { echo "FAIL: the unmutated script is not green"; tail -3 "$W/base.log"; exit 1; }
mapfile -t NAMES < <(python3 -I "$TAB" list); killed=0; surv=0; bad=0
for i in "${!NAMES[@]}"; do
  m="$W/m$i.sh"
  if ! python3 -I "$TAB" apply "$i" "$SRC" "$m" > "$W/a.log" 2>&1; then echo "NOT APPLIED: ${NAMES[$i]} ($(cat "$W/a.log"))"; bad=$((bad+1)); continue; fi
  bash -n "$m" 2>/dev/null || { echo "BUILD ERROR: ${NAMES[$i]}"; bad=$((bad+1)); continue; }
  if RSW_UNDER_TEST="$m" timeout -k 5 300 bash "$SUITE" > "$W/o.log" 2>&1; then surv=$((surv+1)); echo "SURVIVED: ${NAMES[$i]}"
  else killed=$((killed+1)); echo "killed:   ${NAMES[$i]} ($(grep -c '^FAIL' "$W/o.log") red)"; fi
done
echo "---"; echo "mutants: ${#NAMES[@]}, killed: $killed, survived: $surv, not applied or build error: $bad"
[ "$surv" = 0 ] && [ "$bad" = 0 ] && [ "$killed" = "${#NAMES[@]}" ] && echo "ALL KILLED" || { echo "PERTURB FAIL"; exit 1; }
