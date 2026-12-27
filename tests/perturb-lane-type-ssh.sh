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
mutant "S1 ssh reads the caller's stdin (no < /dev/null)" '"bash -c $(sq "$inner")" < /dev/null > "$out"' '"bash -c $(sq "$inner")" > "$out"'
mutant "S2 no timeout around ssh" 'timeout -k 5 "$tmo" ssh -o BatchMode=yes' 'ssh -o BatchMode=yes'
mutant "S3 the text interpolated into the remote shell" 'for v in "${args[@]}"; do inner+=" $(sq "$v")"; done' 'for v in "${args[@]}"; do inner+=" $v"; done'
mutant "S4 exit 0 without a verdict line" 'if [ "$rc" = 0 ] && verdict_ok "$out" "$want"; then' 'if [ "$rc" = 0 ]; then'
mutant "S5 an ssh failure exits 0" '    255) echo "lane-type: $sess@$REMOTE: NOT submitted: ssh failed' '    255) exit 0 ;;
    99) echo "lane-type: $sess@$REMOTE: NOT submitted: ssh failed'
mutant "S6 the remote 22 and 3 collapsed to 3" 'v=$rc; rm -f "$out" "$err"; exit "$v"' 'v=3; rm -f "$out" "$err"; exit "$v"'
mutant "S7a PAUSE not forwarded" 'for v in PAUSE WAIT STEP COMPACT_WAIT EXIT_WAIT EXIT_SETTLE; do' 'for v in WAIT STEP COMPACT_WAIT EXIT_WAIT EXIT_SETTLE; do'
mutant "S7b WAIT not forwarded" 'for v in PAUSE WAIT STEP COMPACT_WAIT EXIT_WAIT EXIT_SETTLE; do' 'for v in PAUSE STEP COMPACT_WAIT EXIT_WAIT EXIT_SETTLE; do'
mutant "S7c STEP not forwarded" 'for v in PAUSE WAIT STEP COMPACT_WAIT EXIT_WAIT EXIT_SETTLE; do' 'for v in PAUSE WAIT COMPACT_WAIT EXIT_WAIT EXIT_SETTLE; do'
mutant "S7d COMPACT_WAIT not forwarded" 'for v in PAUSE WAIT STEP COMPACT_WAIT EXIT_WAIT EXIT_SETTLE; do' 'for v in PAUSE WAIT STEP EXIT_WAIT EXIT_SETTLE; do'
mutant "S7e EXIT_WAIT not forwarded" 'for v in PAUSE WAIT STEP COMPACT_WAIT EXIT_WAIT EXIT_SETTLE; do' 'for v in PAUSE WAIT STEP COMPACT_WAIT EXIT_SETTLE; do'
mutant "S7f EXIT_SETTLE not forwarded" 'for v in PAUSE WAIT STEP COMPACT_WAIT EXIT_WAIT EXIT_SETTLE; do' 'for v in PAUSE WAIT STEP COMPACT_WAIT EXIT_WAIT; do'
mutant "S8 the host not validated" '[[ "$REMOTE" =~ ^[A-Za-z0-9][A-Za-z0-9._@-]{0,127}$ ]] ||' 'true ||'
mutant "S9 a hung ssh not reported" '    124|137) echo' '    124|137) exit 0 ;;
    98) echo'
mutant "S10 the local copy typed instead (ssh skipped)" '[ -n "$REMOTE" ] && do_remote' ': "$REMOTE"'
mutant "S11 the remote's stderr read for the verdict" '  done < "$1"' '  done < <(cat "$1" "$err")'
mutant "S12 --exit not forwarded as --exit" 'elif [ "$exitmode" = 1 ]; then args=(--exit "$sess")' 'elif [ "$exitmode" = 1 ]; then args=("$sess" "$text")'
mutant "S13 a non-numeric ssh timeout accepted" '[[ "$tmo" =~ ^[0-9]+$ ]] && [ "$tmo" -gt 0 ] ||' 'true ||'
mutant "S14 the verdict not bound to the session" '    [[ "$l" == "lane-type: $sess "* ]] || continue' '    [[ "$l" == "lane-type: "* ]] || continue; l="lane-type: $sess ${l#lane-type: * }"'
mutant "S15 the verdict not bound to the operation" 'rest re="^\(%[0-9]+\): $2: "' 'rest re="^\(%[0-9]+\): (submitted|exited): "'
mutant "S16 an unterminated verdict line accepted" '  while IFS= read -r l; do ' '  while IFS= read -r l || [ -n "$l" ]; do '
mutant "S17 a verdict accepted despite a nonzero remote status" 'if [ "$rc" = 0 ] && verdict_ok "$out" "$want"; then' 'if verdict_ok "$out" "$want"; then'
mutant "S18 the session name not validated" '[[ "$sess" =~ ^[A-Za-z0-9][A-Za-z0-9._-]{0,63}$ ]] ||' 'true ||'
mutant "S19 a control character let through" 'case "$text" in *[[:cntrl:]]*)' 'case "$text" in NEVER)'
mutant "S20 no connect timeout" ' -o ConnectTimeout=10 ' ' '
mutant "S21 no kill-after grace" 'timeout -k 5 "$tmo" ssh' 'timeout "$tmo" ssh'
mutant "S22 an odd remote status or a missing script exits 0" '    *)   echo "lane-type: $sess@$REMOTE: NOT submitted: the remote run exited' '    *) exit 0 ;;
    97) echo "lane-type: $sess@$REMOTE: NOT submitted: the remote run exited'
mutant "S23 exit 0 with no verdict line exits 0" "so the order counts as not sent: \$(head -c 300 \"\$out\" \"\$err\" | tr '\\n' ' ')\" >&2; rm -f \"\$out\" \"\$err\"; exit 3 ;;" "so the order counts as not sent: \$(head -c 300 \"\$out\" \"\$err\" | tr '\\n' ' ')\" >&2; rm -f \"\$out\" \"\$err\"; exit 0 ;;"
mutant "S24 the loose glob restored" '    [[ "$rest" =~ $re ]] && return 0' '    [[ "$l" == "lane-type: $sess (%"[0-9]*"): $2: "* ]] && return 0'
mutant "S25 the verdict regex not anchored at its start" 'rest re="^\(%[0-9]+\): $2: "' 'rest re="\(%[0-9]+\): $2: "'
mutant "S26 an empty pane id accepted" 'rest re="^\(%[0-9]+\): $2: "' 'rest re="^\(%[0-9]*\): $2: "'
mutant "S27 the pane id not closed by a parenthesis (killed by unclosed: its only defect is the missing paren)" 'rest re="^\(%[0-9]+\): $2: "' 'rest re="^\(%[0-9]+.*: $2: "'
mutant "S28 the session name as a regex (a dot is a wildcard)" '    [[ "$l" == "lane-type: $sess "* ]] || continue     # the session as a LITERAL prefix (no glob, no regex: dots in a name are dots)' '    [[ "$l" =~ ^lane-type:\ $sess\  ]] || continue; l="lane-type: $sess ${l#lane-type: * }"'
mutant "S29 the NUL count comparison removed (killed by nulpane, nulsess, nultext)" '  [ "$nb_all" = "$nb_kept" ] || return 1' '  :'
mutant "S30 the NUL check ignores the exit status of both counts" '  nb_all=$(wc -c < "$1") || return 1
  nb_kept=$(tr -d '"'"'\000'"'"' < "$1" | wc -c) || return 1' '  nb_all=$(wc -c < "$1")
  nb_kept=$(tr -d '"'"'\000'"'"' < "$1" | wc -c)'
mutant "S30b drops ONLY the exit status of the tr pipeline (the first count keeps its check; killed by trfail: wcnum still dies at the first count)" '  nb_kept=$(tr -d '"'"'\000'"'"' < "$1" | wc -c) || return 1' '  nb_kept=$(tr -d '"'"'\000'"'"' < "$1" | wc -c)'
mutant "S30c the first count not matched or captured (killed by wcpad: padded digits against raw)" '  [[ "$nb_all" =~ $nre ]] || return 1; nb_all=${BASH_REMATCH[1]}' '  :'
mutant "S31 only the first count's digits captured (the second compared raw)" '  [[ "$nb_kept" =~ $nre ]] || return 1; nb_kept=${BASH_REMATCH[1]}' '  :'
mutant "S32 the raw count strings compared (no digits captured; killed by wcasym)" '  [[ "$nb_all" =~ $nre ]] || return 1; nb_all=${BASH_REMATCH[1]}
  [[ "$nb_kept" =~ $nre ]] || return 1; nb_kept=${BASH_REMATCH[1]}' '  [[ "$nb_all" =~ $nre ]] || return 1
  [[ "$nb_kept" =~ $nre ]] || return 1'
mutant "S33 a padded count refused (the old strict digits-only match)" 'nre='"'"'^[[:space:]]*([0-9]+)[[:space:]]*$'"'" 'nre='"'"'^([0-9]+)$'"'"
# a stand-in that says nothing and exits 0
printf '#!/bin/bash\nexit 0\n' > "$work/stub.sh"
if LANE_TYPE_UNDER_TEST="$work/stub.sh" bash "$T" > "$work/stub.log" 2>&1; then echo "GREEN (not caught): a do-nothing stand-in"; bad=1
else echo "RED: a do-nothing stand-in ($(tail -1 "$work/stub.log"))"; fi
echo "bad=$bad"; exit "$bad"
