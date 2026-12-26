#!/usr/bin/env bash
# dreamteam - tests/perturb-lead-launch-model.sh: one mutant per rule of the lead's model at relaunch (lead-launch.sh 4c).
# By hand, not under run.sh. Each mutant is a python string replace on a COPY of the whole working tree (every file
# git lists, tracked or not ignored); a mutant whose pattern is not found is NOT APPLIED and FAILS the runner (it tests
# nothing); a mutant must turn tests/test-lead-watchdog.sh red. The UNMUTATED copy runs first and must be green, else the
# runner stops: a red that is there without the mutant would make every mutant look killed (xreview #480 r1).
# Run:  bash tests/perturb-lead-launch-model.sh > log 2>&1; read the log: every mutant line must say RED.
#       ONLY='^M(1|4) ' runs a subset.
set -u
here=$(cd "$(dirname "$0")/.." && pwd)
work=$(mktemp -d "${TMPDIR:-/var/tmp}/perturb-leadmodel.XXXXXX")
trap 'rm -rf "$work"' EXIT
bad=0

copy() {  # a fresh copy of the working tree at $1
    rm -rf "$1"; mkdir -p "$1"
    ( cd "$here" && git ls-files -z -co --exclude-standard | tar --null -T - -cf - ) | tar -xf - -C "$1"
}
copy "$work/base"
if ! base=$(bash "$work/base/tests/test-lead-watchdog.sh" 2>&1); then
    echo "BASELINE NOT GREEN: the unmutated copy fails; no mutant can be judged:"; grep '^FAIL' <<<"$base" | head -5
    exit 1
fi
echo "baseline: $(tail -1 <<<"$base")"

mutant() {  # <name> <file relative to the repo> <old> <new>
    local name=$1 rel=$2 old=$3 new=$4 m="$work/m" out rc
    [[ -z "${ONLY:-}" || $name =~ $ONLY ]] || return 0
    copy "$m"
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
mutant "M4 the default is not MODEL-POLICY's Sen row" $L 'readonly LEAD_MODEL_DEFAULT=claude-mythos-5-1' 'readonly LEAD_MODEL_DEFAULT=claude-opus-5-5'
mutant "M5 --model only when LEAD_MODEL is set" $L 'bypassPermissions --model "$MODEL" "$BRIEF"' 'bypassPermissions ${LEAD_MODEL:+--model "$LEAD_MODEL"} "$BRIEF"'
mutant "M6 the default is never applied" $L $'    MODEL="${MODEL:-$LEAD_MODEL_DEFAULT}"\n' ''
mutant "M7 settings.json .model read again" $L 'MODEL="${LEAD_MODEL:-}"' 'MODEL="${LEAD_MODEL:-$(python3 -I -c '"'"'import json,sys; print(json.load(open(sys.argv[1])).get("model",""))'"'"' "${LEAD_LAUNCH_SETTINGS:-$HOME/.claude/settings.json}" 2>/dev/null)}"'
mutant "M8 settings.json read, its value dropped" $L 'MODEL="${LEAD_MODEL:-}"' '_s=$(cat "${LEAD_LAUNCH_SETTINGS:-$HOME/.claude/settings.json}" 2>/dev/null); MODEL="${LEAD_MODEL:-}"'
mutant "M9 no stderr line for a value not in a plain form" $L $'        echo "lead-launch: LEAD_MODEL from $ENVF is not in a plain form; using $LEAD_MODEL_DEFAULT" >&2\n' ''
mutant "M10 the default is not readonly (the env file can move it)" $L 'readonly LEAD_MODEL_DEFAULT=claude-mythos-5-1' 'LEAD_MODEL_DEFAULT=claude-mythos-5-1'
mutant "M11 the plain form one character longer" $L '^[a-z0-9][a-z0-9.-]{0,63}$' '^[a-z0-9][a-z0-9.-]{0,64}$'
mutant "M12 --fresh resumes the recorded id instead of a new one (Flow row d3158a29)" $L 'claude --session-id "$NEWSID" --permission' 'claude --resume "$LR_SID" --permission'
[ "$bad" = 0 ] && echo "ALL MUTANTS RED" || echo "SOME MUTANTS NOT RED"
exit "$bad"
