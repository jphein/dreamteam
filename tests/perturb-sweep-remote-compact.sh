#!/usr/bin/env bash
# By hand, not under run.sh: one mutant per rule of sweep-remote-compact.sh's --busy read (Flow 93b17b4f), each run
# against tests/test-sweep-remote-compact.sh on a copy of the tree. Every mutant must turn the suite red; a mutant whose
# text is not found exactly once is NOT APPLIED and tests nothing (said, and counted apart).
set -uo pipefail
export PYTHONDONTWRITEBYTECODE=1 PYTHONPYCACHEPREFIX=/dev/null/pyc
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
W="$(mktemp -d "${XDG_RUNTIME_DIR:-$HOME/.cache}/perturb-src.XXXXXX")" || exit 2
trap 'rm -rf -- "${W:?}"' EXIT
mkdir -p "$W/scripts/lib" "$W/tests"
cp "$ROOT/scripts/lib/pane_plain.py" "$W/scripts/lib/"; cp "$ROOT/tests/test-sweep-remote-compact.sh" "$W/tests/"
red=0; green=0; na=0
mutant() {   # mutant <name> <old> <new>
  python3 -I - "$ROOT/scripts/sweep-remote-compact.sh" "$W/scripts/sweep-remote-compact.sh" "$2" "$3" <<'P' || { echo "NOT APPLIED: $1"; na=$((na+1)); return; }
import sys
src, dst, old, new = sys.argv[1:5]
s = open(src).read()
if s.count(old) != 1: sys.exit(1)
open(dst, "w").write(s.replace(old, new))
P
  if bash "$W/tests/test-sweep-remote-compact.sh" > "$W/out" 2>&1; then echo "STILL GREEN: $1"; green=$((green+1))
  else echo "red ($(tail -1 "$W/out")): $1"; red=$((red+1)); fi
}
mutant "the exit code and stderr are dropped" \
  'held="busy state unread: pane_plain.py --busy exit $brc${berr:+: $berr}"' 'held=busy'
mutant "a screen printed as the answer is not told apart" \
  '0:*) held="busy state unread: pane_plain.py --busy printed $(printf '"'"'%s'"'"' "$turn" | wc -w) words, not one answer" ;;' '0:*) held=busy ;;'
mutant "an empty answer is not told apart" \
  '0:) held="busy state unread: pane_plain.py --busy printed nothing" ;;' '0:) held=busy ;;'
mutant "the stderr file is kept" \
  '    rm -f -- "$ef"' '    :'
mutant "hostile stderr keeps its control bytes" \
  "tr -cd '[:print:]' | sed" "sed"
mutant "a failed reader that printed idle is taken as idle" \
  '    0:idle) case "$box" in' '    *:idle) case "$box" in'
mutant "a NUL in the answer is dropped, not shown (618 r1 #1)" \
  'turn=$(printf '"'"'%s'"'"' "$raw" | python3 -I "$PLAIN" --busy 2>"$ef" | tr '"'"'\000'"'"' '"'"'\001'"'"'); brc=$?' 'turn=$(printf '"'"'%s'"'"' "$raw" | python3 -I "$PLAIN" --busy 2>"$ef"); brc=$?'
mutant "no EXIT trap (618 r1 #2)" \
  "trap 'rm -f -- \"\${ef:-}\"' EXIT" ":"
mutant "no sweep of an ended pass's stderr files (618 r1 #2)" \
  "find \"\$ST\" -maxdepth 1 -type f -name 'busy-err.*' -mmin +15 -delete 2>/dev/null" ":"
mutant "the sweep of ended passes' files takes fresh ones too" \
  "-name 'busy-err.*' -mmin +15 -delete" "-name 'busy-err.*' -delete"
mutant "the no-temp-file fallback does not say its stderr was lost (618 r1 #3)" \
  'berr="its stderr not kept: no temp file in $ST"' 'berr=""'
echo "---"; echo "$red red, $green still green, $na not applied"
[ "$green" = 0 ] && [ "$na" = 0 ]
