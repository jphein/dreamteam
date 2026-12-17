#!/usr/bin/env bash
# dreamteam - tests/perturb-lead-launch-model.sh: one mutant per rule of the lead's model at relaunch (lead-launch.sh 4c).
# By hand, not under run.sh. Each mutant is a python string replace on a COPY of the repo's scripts/, tests/ and docs/;
# a mutant whose pattern is not found is NOT APPLIED and FAILS the runner (it tests nothing); a mutant must turn
# tests/test-lead-watchdog.sh red.
# Run:  bash tests/perturb-lead-launch-model.sh > log 2>&1; read the log: every mutant line must say RED.
#       ONLY='^M(1|4) ' runs a subset.
set -u
here=$(cd "$(dirname "$0")/.." && pwd)
work=$(mktemp -d "${TMPDIR:-/var/tmp}/perturb-leadmodel.XXXXXX")
trap 'rm -rf "$work"' EXIT
bad=0

mutant() {  # <name> <file relative to the repo> <old> <new>
    local name=$1 rel=$2 old=$3 new=$4 m="$work/m" out rc
    [[ -z "${ONLY:-}" || $name =~ $ONLY ]] || return 0
    rm -rf "$m"; mkdir -p "$m"; cp -a "$here/scripts" "$here/tests" "$here/docs" "$m/"
    if ! python3 -I - "$m/$rel" "$old" "$new" <<'PY'
import sys
p, old, new = sys.argv[1:4]
s = open(p).read()
if s.count(old) != 1:
    sys.exit(1)
open(p, "w").write(s.replace(old, new))
PY
    then
        echo "NOT APPLIED: $name"; bad=1; return
    fi
    out=$(bash "$m/tests/test-lead-watchdog.sh" 2>&1); rc=$?
    if [ "$rc" -ne 0 ] && grep -q '^FAIL' <<<"$out"; then
        echo "RED: $name ($(grep -c '^FAIL' <<<"$out") failing: $(grep '^FAIL' <<<"$out" | cut -c6-70 | tr '\n' ';'))"
    else
        echo "SURVIVED: $name (rc=$rc)"; bad=1
    fi
}

L=scripts/lead-launch.sh
mutant "M1 the fleet default in place of the lead's" $L 'MODEL="${LEAD_MODEL:-}"' 'MODEL="${LEAD_MODEL:-claude-opus-5-5}"'
mutant "M2 an inherited LEAD_MODEL is used" $L $'    unset LEAD_MODEL ' $'    : LEAD_MODEL '
mutant "M3 a LEAD_MODEL not in a plain form is passed" $L 'if [ -n "$MODEL" ] && [[ ! "$MODEL"' 'if false && [[ ! "$MODEL"'
mutant "M4 the default is not MODEL-POLICY's Sen row" $L 'LEAD_MODEL_DEFAULT=claude-mythos-5-1 ' 'LEAD_MODEL_DEFAULT=claude-opus-5-5 '
mutant "M5 --model only when LEAD_MODEL is set" $L 'bypassPermissions --model "$MODEL" "$BRIEF"' 'bypassPermissions ${LEAD_MODEL:+--model "$LEAD_MODEL"} "$BRIEF"'
mutant "M6 the default is never applied" $L $'    MODEL="${MODEL:-$LEAD_MODEL_DEFAULT}"\n' ''
mutant "M7 settings.json .model read again" $L 'MODEL="${LEAD_MODEL:-}"' 'MODEL="${LEAD_MODEL:-$(python3 -I -c '"'"'import json,sys; print(json.load(open(sys.argv[1])).get("model",""))'"'"' "${LEAD_LAUNCH_SETTINGS:-$HOME/.claude/settings.json}" 2>/dev/null)}"'
[ "$bad" = 0 ] && echo "ALL MUTANTS RED" || echo "SOME MUTANTS NOT RED"
exit "$bad"
