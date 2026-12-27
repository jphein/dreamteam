#!/usr/bin/env bash
# perturb-heavy-run-shard.sh: by hand, under heavy-run --small. Each mutant (mutants-heavy-run-shard.py) is applied to a COPY
# of scripts/heavy-run.sh or scripts/lib/heavy-run-shard.sh, and tests/test-heavy-run-shard.sh (SHARD_SCRIPT / SHARD_LIB
# = the copy) must go red. NOT APPLIED, BUILD ERROR and SURVIVED fail the run. Exit 0 only on ALL KILLED. (~5 s a mutant.)
set -uo pipefail
export PYTHONDONTWRITEBYTECODE=1 PYTHONPYCACHEPREFIX=/dev/null/pyc
R="$(cd "$(dirname "$0")/.." && pwd)"; TAB="$R/tests/mutants-heavy-run-shard.py"; SUITE="$R/tests/test-heavy-run-shard.sh"
HR="$R/scripts/heavy-run.sh"; LIB="$R/scripts/lib/heavy-run-shard.sh"
W=$(mktemp -d "${TMPDIR:-/var/tmp}/hrsh-perturb.XXXXXX") || exit 1; trap 'rm -rf "${W:?}"' EXIT
bash "$SUITE" > "$W/base.log" 2>&1 || { echo "FAIL: the unmutated script is not green"; tail -3 "$W/base.log"; exit 1; }
mapfile -t ROWS < <(python3 -I "$TAB" list); killed=0; surv=0; bad=0
for i in "${!ROWS[@]}"; do
  read -r name file <<< "${ROWS[$i]}"
  if [ "$file" = lib ]; then src=$LIB; m="$W/m$i-lib.sh"; else src=$HR; m="$W/m$i-hr.sh"; fi
  if ! python3 -I "$TAB" apply "$i" "$src" "$m" > "$W/a.log" 2>&1; then echo "NOT APPLIED: $name ($(cat "$W/a.log"))"; bad=$((bad+1)); continue; fi
  bash -n "$m" 2>/dev/null || { echo "BUILD ERROR: $name"; bad=$((bad+1)); continue; }
  if [ "$file" = lib ]; then envs=(SHARD_LIB="$m"); else envs=(SHARD_SCRIPT="$m"); fi
  if env "${envs[@]}" timeout -k 5 900 bash "$SUITE" > "$W/o.log" 2>&1; then surv=$((surv+1)); echo "SURVIVED: $name"
  else killed=$((killed+1)); echo "killed:   $name ($(grep -c '^FAIL' "$W/o.log") red)"; fi
done
echo "---"; echo "mutants: ${#ROWS[@]}, killed: $killed, survived: $surv, not applied or build error: $bad"
[ "$surv" = 0 ] && [ "$bad" = 0 ] && [ "$killed" = "${#ROWS[@]}" ] && echo "ALL KILLED" || { echo "PERTURB FAIL"; exit 1; }
