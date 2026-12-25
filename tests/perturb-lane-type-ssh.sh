#!/usr/bin/env bash
# dreamteam — tests/perturb-lane-type-ssh.sh: one mutant per --host rule of scripts/lane-type.sh, each run through
# tests/test-lane-type-ssh.sh (LANE_TYPE_UNDER_TEST) on a COPY; every mutant must turn the suite red. A mutant whose pattern
# is not found exactly once is NOT APPLIED and fails the runner. The unmutated copy runs first and must be green.
# By hand, not under run.sh (the suite is all stubs: about a second a run).
#   bash tests/perturb-lane-type-ssh.sh       every line must say RED; exit 0 only then.   ONLY='^M(1|4) ' runs a subset.
set -uo pipefail
here="$(cd "$(dirname "$0")/.." && pwd)"
work=$(mktemp -d "${TMPDIR:-/var/tmp}/perturb-lanetypessh.XXXXXX"); trap 'rm -rf "$work"' EXIT
T="$here/tests/test-lane-type-ssh.sh"; bad=0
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
mutant "S1 ssh reads the caller's stdin (no < /dev/null)" '"bash -c $(printf %q "$inner")" < /dev/null > "$out"' '"bash -c $(printf %q "$inner")" > "$out"'
mutant "S2 no timeout around ssh" 'timeout -k 5 "$tmo" ssh -o BatchMode=yes' 'ssh -o BatchMode=yes'
mutant "S3 the text interpolated into the remote shell" 'for v in "${args[@]}"; do inner+=" $(printf %q "$v")"; done' 'for v in "${args[@]}"; do inner+=" $v"; done'
mutant "S4 exit 0 without a verdict line" 'if [ "$rc" = 0 ] && grep -Eq "$verdict_re" "$out"; then' 'if [ "$rc" = 0 ]; then'
mutant "S5 an ssh failure exits 0" '    255) echo "lane-type: $sess@$REMOTE: NOT submitted: ssh failed' '    255) exit 0 ;;
    99) echo "lane-type: $sess@$REMOTE: NOT submitted: ssh failed'
mutant "S6 the remote 22 and 3 collapsed to 3" 'v=$rc; rm -f "$out" "$err"; exit "$v"' 'v=3; rm -f "$out" "$err"; exit "$v"'
mutant "S7 the env knobs not forwarded" '    inner+="$n=$(printf %q "${!n}") "' '    :'
mutant "S8 the host not validated" '[[ "$REMOTE" =~ ^[A-Za-z0-9][A-Za-z0-9._@-]{0,127}$ ]] ||' 'true ||'
mutant "S9 a hung ssh not reported" '    124|137) echo' '    124|137) exit 0 ;;
    98) echo'
mutant "S10 the local copy typed instead (ssh skipped)" '[ -n "$REMOTE" ] && do_remote' ': "$REMOTE"'
mutant "S11 the remote verdict from stderr taken as sent" 'verdict_re="^lane-type: .*: (submitted|exited): "' 'verdict_re="submitted|NOT submitted"'
mutant "S12 --exit not forwarded as --exit" 'elif [ "$exitmode" = 1 ]; then args=(--exit "$sess")' 'elif [ "$exitmode" = 1 ]; then args=("$sess" "$text")'
mutant "S13 a non-numeric ssh timeout accepted" '[[ "$tmo" =~ ^[0-9]+$ ]] && [ "$tmo" -gt 0 ] ||' 'true ||'
# a stand-in that says nothing and exits 0
printf '#!/bin/bash\nexit 0\n' > "$work/stub.sh"
if LANE_TYPE_UNDER_TEST="$work/stub.sh" bash "$T" > "$work/stub.log" 2>&1; then echo "GREEN (not caught): a do-nothing stand-in"; bad=1
else echo "RED: a do-nothing stand-in ($(tail -1 "$work/stub.log"))"; fi
echo "bad=$bad"; exit "$bad"
