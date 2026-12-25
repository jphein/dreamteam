#!/usr/bin/env bash
# By hand, not under run.sh: one mutation per rule of quota_resume.py's state dir (Flow 6b75702e), applied to a COPY of
# the tracked tree; each must turn tests/test-quota-resume.sh red. A mutation whose text is not found prints NOT APPLIED.
set -uo pipefail
# a .py mutant must never run a previous break's bytecode (tests/test-perturb-bytecode.sh)
export PYTHONDONTWRITEBYTECODE=1 PYTHONPYCACHEPREFIX=/dev/null/pyc
R="$(cd "$(dirname "$0")/.." && pwd)"
T=$(mktemp -d "${XDG_RUNTIME_DIR:-$HOME/.cache}/perturb-qrsd.XXXXXX") || exit 2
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
m "the default is beside the script again" 'os.environ.get("QUOTA_RESUME_STATE_DIR") or os.path.join(' 'os.environ.get("QUOTA_RESUME_STATE_DIR") or HERE or os.path.join('
m "XDG_STATE_HOME is not read"             'os.environ.get("XDG_STATE_HOME") or os.path.join(os.path.expanduser' 'os.path.join(os.path.expanduser'
m "the log stays beside the script"        'LOG = os.path.join(SDIR,' 'LOG = os.path.join(HERE,'
m "the dir is not the owner's alone"       'mode=0o700' 'mode=0o755'
m "a dry run makes the dir"                'OLD_STATE = os.path.join(HERE, f"quota_resume_state.{HOST}.json")' 'OLD_STATE = os.path.join(HERE, f"quota_resume_state.{HOST}.json"); os.makedirs(SDIR, exist_ok=True)'
m "the old state is not carried over"      'STATE if os.path.exists(STATE) or STATE == OLD_STATE else OLD_STATE' 'STATE'
m "the old state is not removed"           '            os.unlink(OLD_STATE)' '            pass'
m "every host's old state is removed"      '            os.unlink(OLD_STATE)' '            [os.unlink(p) for p in __import__("glob").glob(os.path.join(HERE, "quota_resume_state.*.json"))]'
echo "perturb-quota-resume-statedir: $red red, $notred still green, $na not applied"
[ "$notred" -eq 0 ] && [ "$na" -eq 0 ]
