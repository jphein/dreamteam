#!/usr/bin/env bash
# dreamteam — tests/perturb-lane-type.sh: one mutant per rule of scripts/lane-type.sh, each run through
# tests/test-lane-type.sh (LANE_TYPE_UNDER_TEST) on a COPY; every mutant must turn the suite red. A mutant whose pattern
# is not found exactly once is NOT APPLIED and fails the runner. The unmutated copy runs first and must be green.
# By hand, not under run.sh (the suite is all stubs: about a second a run).
#   bash tests/perturb-lane-type.sh       every line must say RED; exit 0 only then.   ONLY='^M(1|4) ' runs a subset.
set -uo pipefail
here="$(cd "$(dirname "$0")/.." && pwd)"
work=$(mktemp -d "${TMPDIR:-/var/tmp}/perturb-lanetype.XXXXXX"); trap 'rm -rf "$work"' EXIT
T="$here/tests/test-lane-type.sh"; bad=0
cp "$here/scripts/lane-type.sh" "$work/base.sh"
LANE_TYPE_UNDER_TEST="$work/base.sh" bash "$T" > "$work/base.log" 2>&1 || { echo "BASELINE NOT GREEN:"; grep '^FAIL' "$work/base.log" | head -5; exit 1; }
echo "baseline: $(tail -1 "$work/base.log")"
mutant() {   # <name> <old> <new>
  local name=$1 m="$work/m.sh"
  [[ -z "${ONLY:-}" || $name =~ $ONLY ]] || return 0
  cp "$here/scripts/lane-type.sh" "$m"
  python3 -I - "$m" "$2" "$3" <<'PY' || { echo "NOT APPLIED: $name"; bad=1; return; }
import sys
p, old, new = sys.argv[1:4]
s = open(p).read()
if s.count(old) != 1: sys.exit(1)
open(p, "w").write(s.replace(old, new))
PY
  if LANE_TYPE_UNDER_TEST="$m" bash "$T" > "$work/m.log" 2>&1; then echo "GREEN (not caught): $name"; bad=1
  else echo "RED: $name ($(grep -c '^FAIL' "$work/m.log") failing: $(grep -m1 '^FAIL' "$work/m.log" | cut -c1-90))"; fi
}
mutant "M1 no second Enter" 'if [ "$RESULT" = stuck ]; then                         # 4.' 'if false; then                         # 4.'
mutant "M2 no pause before Enter" 'sleep "$PAUSE"' ': "$PAUSE"'
mutant "M3 no C-u" 'tm send-keys -t "$pane" C-u ||' 'true ||'
mutant "M4 the box's own line counted as a prompt line" '  if [ "$(state)" = typed ] && typed | grep -Fq -- "$probe"; then n=$((n - 1)); fi' '  :'
mutant "M5 an empty box alone is taken as submitted" $'        fi\n        RESULT=open ;;' $'        fi\n        RESULT=ok; return ;;'
mutant "M6 a third Enter" $'  look "$WAIT"\nfi\n# 5.' $'  look "$WAIT"\n  [ "$RESULT" = stuck ] && { tm send-keys -t "$pane" Enter; look "$WAIT"; }\nfi\n# 5.'
mutant "M7 --compact takes a running turn for compaction" '[ "$(compacting)" -gt "$cbase" ] && { RESULT=ok; return; }' 'printf "%s\n" "$CAP" | grep -qi "esc to interrupt" && { RESULT=ok; return; }'
mutant "M8 our text still in the box taken as submitted" 'if printf '"'"'%s'"'"' "$BOX" | grep -Fq -- "$probe"; then RESULT=stuck; else RESULT=open; fi' 'RESULT=ok; return'
mutant "M9 a failed Enter ignored" '|| fail "typed, NOT submitted: tmux could not send Enter (step: Enter 1)"' '|| true'
mutant "M10 the pane not resolved once (the session name as target)" 'tm send-keys -t "$pane" -l -- "$text"' 'tm send-keys -t "=$sess:" -l -- "$text"'
mutant "M11 a control character let through" 'case "$text" in *[[:cntrl:]]*)' 'case "$text" in NEVER)'
mutant "M12 --compact confirmation wait back to LANE_TYPE_WAIT" 'CWAIT="${LANE_TYPE_COMPACT_WAIT:-25}"' 'CWAIT="${LANE_TYPE_WAIT:-8}"'
mutant "M13 --compact sends Enter again while it waits for 'Compacting'" '[ "$more" != 0.0 ] && look "$more"' '[ "$more" != 0.0 ] && { tm send-keys -t "$pane" Enter; look "$more"; }'
# a stand-in that types nothing and says nothing (the "red before the script existed" run)
printf '#!/bin/bash\nexit 0\n' > "$work/stub.sh"
if LANE_TYPE_UNDER_TEST="$work/stub.sh" bash "$T" > "$work/stub.log" 2>&1; then echo "GREEN (not caught): a do-nothing stand-in"; bad=1
else echo "RED: a do-nothing stand-in ($(tail -1 "$work/stub.log"))"; fi
echo "bad=$bad"; exit "$bad"
