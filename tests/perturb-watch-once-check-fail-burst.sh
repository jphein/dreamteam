#!/usr/bin/env bash
# dreamteam - tests/perturb-watch-once-check-fail-burst.sh: one mutant per rule of "fails that arrive together" (by hand, not
# run.sh). Each is a string replace on a COPY of scripts/; one that does not apply exactly once, or whose run gives no count,
# fails the runner; each must turn tests/test-watch-once-check-fail-burst.sh red. JOBS at a time (default 4).
set -uo pipefail
export PYTHONDONTWRITEBYTECODE=1 PYTHONPYCACHEPREFIX=/dev/null/pyc
ROOT="$(cd "$(dirname "$0")/.." && pwd)"; JOBS=${JOBS:-4}; T=tests/test-watch-once-check-fail-burst.sh
r=$(mktemp -d) || exit 1
trap 'rm -rf "${r:?}"' EXIT
WO=scripts/watch-once.sh; SW=scripts/sen-watch.sh
tree() { mkdir -p "$1/scripts" "$1/tests"; cp "$ROOT/$WO" "$ROOT/$SW" "$1/scripts/"; cp -r "$ROOT/scripts/lib" "$1/scripts/"; cp "$ROOT/$T" "$1/tests/"; }
run() {   # run <dir> <name> <file> <old> <new>
  local w=$1; tree "$w"
  OLD="$4" NEW="$5" python3 -I -c 'import os, sys
p = sys.argv[1]; s = open(p).read(); o = os.environ["OLD"]
if s.count(o) != 1: sys.exit(1)
open(p, "w").write(s.replace(o, os.environ["NEW"]))' "$w/$3" || { echo "NOT APPLIED: $2"; return; }
  timeout -k 5 240 bash "$w/$T" > "$w/log" 2>&1
  if ! grep -q ' passed, ' "$w/log"; then echo "NO RESULT: $2"
  elif grep -q '^FAIL' "$w/log"; then echo "RED: $2 ($(grep -c '^FAIL' "$w/log"): $(grep -m1 '^FAIL' "$w/log" | cut -c7-110))"
  else echo "SURVIVED: $2"; fi; }
k=0
mutant() { k=$((k + 1)); run "$r/m$k" "$@" > "$r/r$(printf %02d "$k")" & [ $((k % JOBS)) = 0 ] && wait; return 0; }
tree "$r/base"; bash "$r/base/$T" > "$r/base/log" 2>&1 || { echo "FAIL: the unmutated copy is not green"; grep '^FAIL' "$r/base/log"; exit 1; }
mutant stops-at-the-first-line $WO '  [ "$said" = 1 ] || { said=1; drain_end=' '  [ "$said" = 1 ] || { said=1; break; drain_end='
mutant the-watch-is-not-ended  $WO '; kill -TERM "$wpid" 2>/dev/null; }
done' '; }
done'
mutant the-drain-has-no-end    $WO '[ "$left" -gt 0 ] && IFS= read -r -t "$left" line' 'IFS= read -r line'
mutant every-line-is-drained   $WO '  [ "$said" = 0 ] || case "$line" in "[check-fail] "*|"[sent] "*|"[squire] "*|"[plan-chat] "*) ;; *) continue ;; esac
' ''
mutant only-a-fail-is-followed $WO '  [ "$said" = 0 ] || case "$line" in "[check-fail] "*|"[sent] "*|"[squire] "*|"[plan-chat] "*) ;; *) continue ;; esac
' '  [ "$said" = 0 ] || { [[ $first == "[check-fail] "* ]] && case "$line" in "[check-fail] "*|"[sent] "*|"[squire] "*|"[plan-chat] "*) ;; *) continue ;; esac; } || continue; first=${first:-$line}
'
mutant sent-is-dropped $WO '|"[sent] "*' ''
mutant squire-is-dropped $WO '|"[squire] "*' ''
mutant plan-chat-is-dropped $WO '|"[plan-chat] "*' ''
mutant the-last-writer-dies    $SW '{ trap "" TERM; lineout ""; }' 'lineout ""'
mutant plan-chat-reader-dies   $SW "trap '' TERM; held=0" 'held=0'
mutant plan-chat-writer-dies   $SW "{ trap '' TERM; lineout '[plan-chat] '; }" "lineout '[plan-chat] '"
wait; cat "$r"/r[0-9]*; echo "$k mutants"
[ "$(cat "$r"/r[0-9]* | grep -c '^RED: ')" = "$k" ] && echo "ALL RED" || { echo "PERTURB FAIL"; exit 1; }
