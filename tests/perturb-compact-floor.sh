#!/usr/bin/env bash
# By hand, not under run.sh: one mutant per rule of lib/compact-floor.sh and its wiring in sweep-remote-compact.sh
# (Flow fead7c7a), each run against tests/test-compact-floor.sh on a copy of the tree. Every mutant must turn the suite
# red; a mutant whose text is not found exactly once is NOT APPLIED and tests nothing (said, and counted apart).
set -uo pipefail
export PYTHONDONTWRITEBYTECODE=1 PYTHONPYCACHEPREFIX=/dev/null/pyc
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
W="$(mktemp -d "${XDG_RUNTIME_DIR:-$HOME/.cache}/perturb-cf.XXXXXX")" || exit 2
trap 'rm -rf -- "${W:?}"' EXIT
mkdir -p "$W/scripts/lib" "$W/tests"
cp "$ROOT/scripts/lib/pane_plain.py" "$W/scripts/lib/"; cp "$ROOT/tests/test-compact-floor.sh" "$W/tests/"
red=0; green=0; na=0
mutant() {   # mutant <file under scripts/> <name> <old> <new>
  cp "$ROOT/scripts/sweep-remote-compact.sh" "$W/scripts/"; cp "$ROOT/scripts/lib/compact-floor.sh" "$W/scripts/lib/"
  python3 -I - "$W/scripts/$1" "$3" "$4" <<'P' || { echo "NOT APPLIED: $2"; na=$((na+1)); return; }
import sys
dst, old, new = sys.argv[1:4]
s = open(dst).read()
if s.count(old) != 1: sys.exit(1)
open(dst, "w").write(s.replace(old, new))
P
  if bash "$W/tests/test-compact-floor.sh" > "$W/out" 2>&1; then echo "STILL GREEN: $2"; green=$((green+1))
  else echo "red ($(tail -1 "$W/out")): $2"; red=$((red+1)); fi
}
L=lib/compact-floor.sh; S=sweep-remote-compact.sh
mutant $S "the floor is never checked" '    if [ "$used" -lt "$arm" ]; then' '    if false; then'
mutant $S "no reading is noted" '  [ -n "$used" ] && cf_note_read "$ST" "$name" "$used"' '  :'
mutant $S "no send is noted" '  cf_note_send "$ST" "$name" "$used"' '  :'
mutant $L "no working room" 'CF_ROOM="${CF_ROOM:-300000}"' 'CF_ROOM="${CF_ROOM:-0}"'
mutant $L "no cap" '[ "$a" -le "$cap" ] || a=$cap' ':'
mutant $L "a small window takes the floor rule" ' || [ "$3" -lt $(( 2 * CF_ROOM )) ]' ''
mutant $L "a later reading raises the floor (the lowest is not checked)" ' && [ "$3" -lt "$low" ]' ''
mutant $L "a reading long after the send sets the floor" '  if [ $(( now - t )) -gt "$CF_WINDOW_S" ]; then' '  if false; then'
mutant $L "a garbled floor is trusted" '  [[ "$f" =~ ^[1-9][0-9]*$ ]] && printf' '  printf'
mutant $L "a leading-zero floor is trusted" '  [[ "$f" =~ ^[1-9][0-9]*$ ]] && printf' '  [[ "$f" =~ ^[0-9]+$ ]] && printf'
mutant $L "a 0 or tiny reading sets the floor (r1 C1)" '  [ "$3" -ge "$CF_MIN_FLOOR" ] && ' '  '
mutant $L "a small dip sets the floor (no 5 % drop)" ' && [ "$3" -le $(( sent * (100 - CF_DROP_PCT) / 100 )) ]' ''
mutant $L "an undelivered send keeps its await (r1 C2)" '  case "$3" in 0|5) ;; *) rm -f -- "$1/await-floor-$2" ;; esac' '  :'
mutant $L "exit 5 drops the await" '  case "$3" in 0|5) ;;' '  case "$3" in 0) ;;'
mutant $S "the send's exit is not noted" '  cf_note_sent "$ST" "$name" "$rc"' '  :'
mutant $L "M is not read as millions" '         if (u == "k") n *= 1000; else if (u == "M") n *= 1000000' '         if (u == "k") n *= 1000'
echo "---"; echo "$red red, $green still green, $na not applied"
[ "$green" = 0 ] && [ "$na" = 0 ]
