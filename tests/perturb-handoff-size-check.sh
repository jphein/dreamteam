#!/usr/bin/env bash
# By hand, not under run.sh: one mutation per rule of CHECK handoff-size (scripts/handoff-size-check.sh and the
# measurer `measure` in scripts/lib/handoff_rotate.py), each applied to a COPY of the repo; each must turn
# tests/test-handoff-size-check.sh red. A mutation whose text is not found exactly once, or that does not parse,
# prints NOT APPLIED and fails the harness. The unmutated copy runs first and must be green (the control).
# Python: PYTHONDONTWRITEBYTECODE=1, a fresh PYTHONPYCACHEPREFIX per run, -B everywhere (friction row 537).
set -uo pipefail
R="$(cd "$(dirname "$0")/.." && pwd)"
T=$(mktemp -d "${XDG_RUNTIME_DIR:-$HOME/.cache}/perturb-hsize.XXXXXX") || exit 2
trap 'rm -rf -- "$T"' EXIT
# test-perturb-bytecode.sh wants this exact line; each run still gets its own fresh prefix
export PYTHONDONTWRITEBYTECODE=1 PYTHONPYCACHEPREFIX=/dev/null/pyc
red=0; notred=0; na=0; n=0
copy() {   # a fresh copy of what the suite reads
  rm -rf -- "$T/r"; mkdir -p "$T/r/docs"
  cp -r "$R/scripts" "$R/tests" "$R/systemd" "$T/r/" && cp "$R/config.json" "$T/r/" && cp "$R/docs/CHECKS.md" "$T/r/docs/"
}
suite() {
  n=$((n + 1))
  PYTHONPYCACHEPREFIX="$T/pyc-$n" CLAUDE_PLUGIN_ROOT="$T/r" timeout 120 nice -n 10 bash "$T/r/tests/test-handoff-size-check.sh" >"$T/out" 2>&1
}
m() {   # m <label> <file under scripts/> <old> <new>
  copy
  OLD="$3" NEW="$4" python3 -I -B - "$T/r/scripts/$2" <<'P'
import os, sys
p = sys.argv[1]; t = open(p, encoding="utf-8").read(); o = os.environ["OLD"]
if t.count(o) != 1: sys.exit(3)
open(p, "w", encoding="utf-8").write(t.replace(o, os.environ["NEW"]))
P
  if [ $? -ne 0 ]; then echo "$1: NOT APPLIED"; na=$((na+1)); return; fi
  case "$2" in
    *.py) python3 -I -B -c 'import ast, sys; ast.parse(open(sys.argv[1], encoding="utf-8").read())' "$T/r/scripts/$2" 2>/dev/null ;;
    *) bash -n "$T/r/scripts/$2" 2>/dev/null ;;
  esac || { echo "$1: NOT APPLIED (does not parse)"; na=$((na+1)); return; }
  if suite; then echo "$1: STILL GREEN"; notred=$((notred+1)); else echo "$1: red ($(grep -c '^FAIL' "$T/out") checks)"; red=$((red+1)); fi
}
copy
if suite; then echo "control (no mutation): green"; else echo "control (no mutation): RED, harness void"; tail -n 5 "$T/out"; exit 1; fi

S=handoff-size-check.sh
m "at the limit warns"            $S '  if [ "$bytes" -gt "$LIMIT" ]; then' '  if [ "$bytes" -ge "$LIMIT" ]; then'
m "limit not from the config"     $S 'LIMIT=$((10#$LIMIT_KB * 1000))' 'LIMIT=150000'
m "1 KB is 1024 bytes"            $S 'LIMIT=$((10#$LIMIT_KB * 1000))' 'LIMIT=$((10#$LIMIT_KB * 1024))'
m "a broken file is measured"     $S '  if [ "$state" != ok ] || ! [[ "$bytes" =~ ^[0-9]+$ ]]; then' '  if false; then'
m "warn wins over fail"           $S 'if [ -n "$broken" ]; then' 'if [ -n "$broken" ] && [ -z "$over" ]; then'
m "fail drops the over list"      $S '  check_line "$NAME" fail "$broken${over:+; over the ${LIMIT_KB} KB limit: $over}" "$OWNER"; exit $?' '  check_line "$NAME" fail "$broken" "$OWNER"; exit $?'
m "nothing listed is ok"          $S 'if [ "$n" = 0 ]; then' 'if false; then'
m "a config error is not named"   $S 'if [ "$rc" != 0 ]; then' 'if false; then'
m "no note when it cannot rotate" $S '[ "$top" = resume ] || note=' 'true || note='
m "largest not tracked"           $S '  if [ "$bytes" -gt "$big" ]; then big=$bytes; bigname="$lane $b ${kb} KB"; fi' ':'
m "name not per host"             $S 'NAME=$(check_name handoff-size)' 'NAME=handoff-size'
m "bad argument accepted"         $S '  *) echo "usage: handoff-size-check.sh [--json]" >&2; exit 22 ;;' '  *) ;;'
m "--json ignored"                $S '  1:--json) CHECK_LINE_JSON=1 ;;' '  1:--json) ;;'
m "publish failure hidden"        $S 'check_line "$NAME" ok "$n HANDOFF$s, largest $bigname, limit ${LIMIT_KB} KB" "$OWNER"
exit $?' 'check_line "$NAME" ok "$n HANDOFF$s, largest $bigname, limit ${LIMIT_KB} KB" "$OWNER"
exit 0'
P=lib/handoff_rotate.py
m "measure follows symlinks"      $P '                fd = os.open(p, os.O_RDONLY | os.O_NOFOLLOW |' '                fd = os.open(p, os.O_RDONLY |'
m "measure: a directory is a file" $P '                    if not stat.S_ISREG(st.st_mode):
                        state = "not-a-file"' '                    if False:
                        state = "not-a-file"'
m "measure: missing reads as 0"   $P '            except FileNotFoundError:
                state = "missing"' '            except FileNotFoundError:
                pass'
m "measure: top never checked"    $P '                        top = "none" if split(data)[2] else "resume"' '                        top = "resume"'
m "warnKB default not 150"        $P 'DEFAULT_KB = 150' 'DEFAULT_KB = 100'
m "warnKB type not checked"       $P '        if type(v) is not int or not 0 < v <= 10_000_000:' '        if False:'
# xreview #556 r1 item 6: the CHECK takes the whole range the config takes
m "an 8-digit limit refused"      $S '[[ "$LIMIT_KB" =~ ^[0-9]{1,8}$ ]]' '[[ "$LIMIT_KB" =~ ^[0-9]{1,7}$ ]]'
echo "perturb handoff-size: $red red, $notred still green, $na not applied (of $((red + notred + na)))"
[ "$notred" = 0 ] && [ "$na" = 0 ]
