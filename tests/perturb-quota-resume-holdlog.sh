#!/usr/bin/env bash
# By hand, not under run.sh: one mutation per rule of quota_resume.py's hold lines (Flow 3b0933ff), applied to a COPY of
# the tracked tree; each must turn tests/test-quota-resume.sh red. A mutation whose text is not found prints NOT APPLIED.
set -uo pipefail
# a .py mutant must never run a previous break's bytecode (tests/test-perturb-bytecode.sh)
export PYTHONDONTWRITEBYTECODE=1 PYTHONPYCACHEPREFIX=/dev/null/pyc
R="$(cd "$(dirname "$0")/.." && pwd)"
T=$(mktemp -d "${XDG_RUNTIME_DIR:-$HOME/.cache}/perturb-qrhl.XXXXXX") || exit 2
trap 'rm -rf -- "$T"' EXIT
mkdir -p "$T/r" && git -C "$R" ls-files -z | (cd "$R" && tar --null -T - -cf -) | tar -x -C "$T/r" || { echo "cannot copy the tree"; exit 2; }
cp "$R/scripts/quota_resume.py" "$T/orig.py"
timeout 600 bash "$T/r/tests/test-quota-resume.sh" >/dev/null 2>&1 || { echo "control: the suite is red on the unmutated script"; exit 2; }
echo "control: the suite is green on the unmutated script"
red=0; notred=0; na=0
m() {
  cp "$T/orig.py" "$T/r/scripts/quota_resume.py"
  OLD="$2" NEW="$3" python3 -I - "$T/r/scripts/quota_resume.py" <<'P'
import os, sys
p = sys.argv[1]; t = open(p, encoding="utf-8").read(); o = os.environ["OLD"]
if t.count(o) != 1: sys.exit(3)
open(p, "w", encoding="utf-8").write(t.replace(o, os.environ["NEW"]))
P
  if [ $? -ne 0 ]; then echo "$1: NOT APPLIED"; na=$((na+1)); return; fi
  if timeout 600 bash "$T/r/tests/test-quota-resume.sh" >/dev/null 2>&1; then echo "$1: STILL GREEN"; notred=$((notred+1)); else echo "$1: red"; red=$((red+1)); fi
}
m "no line when a hold starts"            '            if new_hold:   # ONE line' '            if False:   # ONE line'
m "a line on every run of a hold"          '            if new_hold:   # ONE line' '            if True:   # ONE line'
m "the error's words are lost"             'return " ".join((m.group(1) if m else "API Error").split())[:80]' 'return "API Error"'
m "serves is not the proxy's answer"       '{wall_words(collapsed)}; serves={serves_now};' '{wall_words(collapsed)}; serves=False;'
m "no closing line"                        '        if (k not in seen_now and isinstance(v, dict) and v.get("wall") is True' '        if (False and isinstance(v, dict) and v.get("wall") is True'
m "a closing line for a hold it resumed"   'v.get("wall") is True and v.get("done") is False' 'v.get("wall") is True and v.get("done") in (False, True)'
m "a closing line while the wall stands"   '        if (k not in seen_now and isinstance(v, dict)' '        if (isinstance(v, dict)'
echo "perturb-quota-resume-holdlog: $red red, $notred still green, $na not applied"
[ "$notred" -eq 0 ] && [ "$na" -eq 0 ]
