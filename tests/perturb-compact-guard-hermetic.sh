#!/usr/bin/env bash
# By hand, not under run.sh: one mutation per rule of tests/test-compact-guard-hermetic.sh, each applied to a COPY of
# the repo; each must turn that suite red. The rules: each suite that runs compact-guard.sh gives the HANDOFF rotation
# a fixture host, a temp registry and a temp log (one mutant per suite drops that line), and a suite that runs
# compact-guard.sh is never left out of the check (one mutant adds an unchecked one), and each such suite clears the
# seams a caller may have set (one mutant per suite drops that line; xreview #556 r1 item 7). A mutation whose text is not
# found exactly once, or that does not parse, prints NOT APPLIED and fails the harness. The unmutated copy runs first
# and must be green (the control). Python: PYTHONDONTWRITEBYTECODE=1, a fresh PYTHONPYCACHEPREFIX, -B (friction row 537).
set -uo pipefail
R="$(cd "$(dirname "$0")/.." && pwd)"
T=$(mktemp -d "${XDG_RUNTIME_DIR:-$HOME/.cache}/perturb-cgh.XXXXXX") || exit 2
trap 'rm -rf -- "$T"' EXIT
export PYTHONDONTWRITEBYTECODE=1
red=0; notred=0; na=0; n=0
SEAM='export DREAMTEAM_HOST=dreamteam-test DREAMTEAM_LANE_REGISTRY="$TMP/lane-registry" DREAMTEAM_HANDOFF_ROTATE_LOG="$TMP/handoff-rotation.log"
'
CLEAR='export DREAMTEAM_LANE_REGISTRY_LOG="$TMP/lane-registry.log"; unset DREAMTEAM_CONFIG DREAMTEAM_HANDOFF_ROTATE_PAUSE DREAMTEAM_HANDOFF_ROTATE_PAUSE_COMMIT DREAMTEAM_HANDOFF_ROTATE_TRACE
'
copy() { rm -rf -- "$T/src"; mkdir -p "$T/src" && tar -C "$R" --exclude=./.git -cf - . | tar -C "$T/src" -xf -; }
suite() {   # suite [suites…]: the hermetic check on the copy, narrowed to the named suites
  n=$((n + 1))
  # the copy's own wrapper (the same file unless a mutant changes it), so a rule of the wrapper itself can be mutated
  HERMETIC_SRC="$T/src" HERMETIC_SUITES="$*" PYTHONPYCACHEPREFIX="$T/pyc-$n" timeout 600 bash "$T/src/tests/test-compact-guard-hermetic.sh" >"$T/out" 2>&1
}
m() {   # m <label> <file under tests/> <old> <new> <suites to run…>
  local label="$1" file="$2" old="$3" new="$4"; shift 4
  copy
  OLD="$old" NEW="$new" python3 -I -B - "$T/src/tests/$file" <<'P'
import os, sys
p = sys.argv[1]
t = open(p, encoding="utf-8").read() if os.path.exists(p) else ""
o = os.environ["OLD"]
if o and t.count(o) != 1: sys.exit(3)
open(p, "w", encoding="utf-8").write(t.replace(o, os.environ["NEW"]) if o else t + os.environ["NEW"])
P
  if [ $? -ne 0 ]; then echo "$label: NOT APPLIED"; na=$((na+1)); return; fi
  bash -n "$T/src/tests/$file" 2>/dev/null || { echo "$label: NOT APPLIED (does not parse)"; na=$((na+1)); return; }
  if suite "$@"; then echo "$label: STILL GREEN"; notred=$((notred+1)); else echo "$label: red ($(grep -c '^FAIL' "$T/out") checks)"; red=$((red+1)); fi
}
copy
if suite; then echo "control (no mutation): green"; else echo "control (no mutation): RED, harness void"; grep '^FAIL' "$T/out"; exit 1; fi

m "test-compact-log: no rotation seams" test-compact-log.sh "$SEAM" '' test-compact-log
m "test-lifecycle: no rotation seams"   test-lifecycle.sh   "$SEAM" '' test-lifecycle
m "test-palace: no rotation seams"      test-palace.sh      "$SEAM" '' test-palace
# xreview #556 r1 item 7: each suite clears the seams a caller may have set (one mutant per suite drops that line)
m "test-compact-log: inherited seams kept" test-compact-log.sh "$CLEAR" '' test-compact-log
m "test-lifecycle: inherited seams kept"   test-lifecycle.sh   "$CLEAR" '' test-lifecycle
m "test-palace: inherited seams kept"      test-palace.sh      "$CLEAR" '' test-palace
m "test-handoff-rotate: inherited seams kept" test-handoff-rotate.sh 'unset DREAMTEAM_HANDOFF_ROTATE_PAUSE DREAMTEAM_HANDOFF_ROTATE_PAUSE_COMMIT DREAMTEAM_HANDOFF_ROTATE_TRACE
' '' test-handoff-rotate
m "a new compact-guard suite not checked" test-zz-new-cg.sh '' '#!/usr/bin/env bash
# runs scripts/compact-guard.sh
exit 0
' test-handoff-rotate
# xreview #556 r2 item 5: the wrapper clears the script overrides a caller may have left set
m "wrapper keeps HANDOFF_ROTATE_PY and COMPACT_GUARD_SH" test-compact-guard-hermetic.sh '      -u HANDOFF_ROTATE_PY -u COMPACT_GUARD_SH ' '      ' test-handoff-rotate
echo "perturb compact-guard-hermetic: $red red, $notred still green, $na not applied (of $((red + notred + na)))"
[ "$notred" = 0 ] && [ "$na" = 0 ]
