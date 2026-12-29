#!/usr/bin/env bash
# perturb-heavy-run-small-slots.sh: by hand, never on a gate host. Each mutant (mutants-heavy-run-small-slots.py) goes into its own
# fresh copy of scripts/ and tests/, and section 18s of tests/test-heavy-run.sh (with the harness head and the stubs it uses) must
# go red there. NOT APPLIED, BUILD ERROR and SURVIVED fail the run. Exit 0 only on ALL KILLED.
# JOBS (default 4) mutants run at once, about 40 s each; ONLY=<regex> runs a few.
set -uo pipefail
export PYTHONDONTWRITEBYTECODE=1
R="$(cd "$(dirname "$0")/.." && pwd)"; TAB="$R/tests/mutants-heavy-run-small-slots.py"; SUITE="$R/tests/test-heavy-run.sh"
W=$(mktemp -d "${TMPDIR:-/var/tmp}/hrss-perturb.XXXXXX") || exit 1; trap 'rm -rf "${W:?}"' EXIT
{ awk '/^# 1\. free lock/{exit} {print}' "$SUITE"; awk '/^# 18\. --small/{f=1} /^# 18a\./{f=0} f' "$SUITE"
  awk '/^# 18s\./{f=1} /^# 18h\./{f=0} f' "$SUITE"; tail -n 2 "$SUITE"; } > "$W/section.sh"
copy() { mkdir -p "$1/tests" && cp -r -- "$R/scripts" "$1/scripts" && find "$1" -name __pycache__ -prune -exec rm -rf {} + ; cp -- "$W/section.sh" "$1/tests/section.sh"; }
run() { timeout -k 5 300 bash "$1/tests/section.sh" > "$1/o.log" 2>&1 < /dev/null; }   # a hang is red
copy "$W/base"; run "$W/base" && [ "$(grep -c '^PASS' "$W/base/o.log")" -ge 25 ] || { echo "FAIL: the unmutated script is not green"; grep '^FAIL' "$W/base/o.log"; tail -n 2 "$W/base/o.log"; exit 1; }
one() {   # index name
  local d="$W/m$1" r
  copy "$d"
  if ! python3 -I "$TAB" apply "$1" "$R/scripts/heavy-run.sh" "$d/scripts/heavy-run.sh" > "$d/a.log" 2>&1; then r="NOT APPLIED: $2 ($(cat "$d/a.log"))"
  elif ! bash -n "$d/scripts/heavy-run.sh" 2>/dev/null; then r="BUILD ERROR: $2"
  elif run "$d"; then r="SURVIVED: $2"
  else r="killed:   $2 ($(grep -c '^FAIL' "$d/o.log") red: $(grep -m 1 '^FAIL' "$d/o.log" | cut -c7-90))"; fi
  printf '%s\n' "$r" > "$W/r$1"; rm -rf -- "${d:?}"
}
mapfile -t NAMES < <(python3 -I "$TAB" list); n=0
for i in "${!NAMES[@]}"; do
  [[ "${NAMES[$i]}" =~ ${ONLY:-.} ]] || continue
  n=$((n + 1)); while [ "$(jobs -rp | wc -l)" -ge "${JOBS:-4}" ]; do wait -n; done
  one "$i" "${NAMES[$i]}" &
done
wait
for i in "${!NAMES[@]}"; do cat "$W/r$i" 2>/dev/null; done | tee "$W/all"
k=$(grep -c '^killed' "$W/all"); echo "---"; echo "mutants: $n, killed: $k, not killed: $((n - k))"
[ "$n" -gt 0 ] && [ "$k" = "$n" ] && echo "ALL KILLED" || { echo "PERTURB FAIL"; exit 1; }
