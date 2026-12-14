#!/usr/bin/env bash
# dreamteam - tests/perturb-sen-watch-check-fail.sh: one mutant per rule of check-fail-dedupe.py (by hand, not under run.sh).
# Each mutant is a python string replace on a COPY of the repo files; a mutant whose pattern is not found is NOT APPLIED
# and FAILS the runner (it tests nothing); a mutant must turn tests/test-sen-watch-check-fail.sh red.
# Run:  bash tests/perturb-sen-watch-check-fail.sh > log 2>&1; read the log: every mutant line must say RED.
set -uo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
r=$(mktemp -d) || exit 1
trap 'rm -rf "${r:?}"' EXIT
bad=0
mutant() {   # mutant <name> <old> <new> [<old2> <new2>]
  local name=$1 old=$2 new=$3 old2=${4:-} new2=${5:-} w="$r/$1"
  mkdir -p "$w/scripts/lib" "$w/tests"
  cp "$ROOT/scripts/sen-watch.sh" "$w/scripts/"
  cp "$ROOT"/scripts/lib/check-fail-dedupe.py "$ROOT"/scripts/lib/check-fail-follow.sh "$w/scripts/lib/"
  cp "$ROOT/tests/test-sen-watch-check-fail.sh" "$w/tests/"
  if ! OLD="$old" NEW="$new" OLD2="$old2" NEW2="$new2" python3 -I - "$w/scripts/lib/check-fail-dedupe.py" <<'PY'
import os, sys
p = sys.argv[1]; s = open(p).read(); o = os.environ['OLD']; n = os.environ['NEW']
if o not in s: sys.exit(1)
s = s.replace(o, n, 1)
o2 = os.environ['OLD2']
if o2:
    if o2 not in s: sys.exit(1)
    s = s.replace(o2, os.environ['NEW2'], 1)
open(p, 'w').write(s)
PY
  then echo "NOT APPLIED: $name"; bad=1; return; fi
  if bash "$w/tests/test-sen-watch-check-fail.sh" > "$w/log" 2>&1; then
    echo "SURVIVED: $name (suite stayed green)"; bad=1
  else
    echo "RED: $name ($(grep -c '^FAIL' "$w/log") failing checks: $(grep '^FAIL' "$w/log" | head -2 | cut -c1-70 | tr '\n' ';'))"
  fi
}
mutant always-print        "        if state.get(name) == cur:
            continue" "        if False:
            continue"
mutant never-print         "        if status == 'fail':" "        if False:"
mutant dedupe-ignores-detail "        if state.get(name) == cur:" "        if state.get(name, '')[:4] == cur[:4]:"
mutant ok-does-not-reset   "        state[name] = cur
        save(path, state)" "        if status == 'fail':
            state[name] = cur
            save(path, state)"
mutant state-not-persisted "        save(path, state)
        if status" "        if status"
mutant unknown-status-printed "parts[1] not in ('ok', 'warn', 'fail')" "parts[1] not in ('ok', 'warn', 'fail', 'unknown')" "        if status == 'fail':" "        if status not in ('ok', 'warn'):"
mutant corrupt-state-crashes "        print('check-fail-dedupe: state file corrupt; treated as empty', file=sys.stderr)
        return {}" "        raise"
mutant name-suffix-dropped "    return parts[0], parts[1], parts[2]" "    return parts[0].replace('-serialhub', ''), parts[1], parts[2]"
mutant control-chars-printed "        if CTRL.search(line):
            continue" "        pass"
echo "bad=$bad"; exit "$bad"
