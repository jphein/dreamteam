#!/usr/bin/env bash
# perturb-watch-orphans.sh (by hand, not under run.sh): one mutation per rule of sen-watch.sh's TERM path (Flow
# 8876a395), each applied to a COPY of the tree, then test-watch-orphans.sh's slow-follower cases (k8, k9) run against
# that copy through WO_ROOT. A mutant must turn the cases red; one that is not applied tests nothing.
set -uo pipefail
HERE="$(cd "$(dirname "$0")/.." && pwd)"
W=$(mktemp -d "${TMPDIR:-/tmp}/pwo.XXXXXX"); trap 'rm -rf "$W"' EXIT
n=0; problems=0
run_cases() { WO_ROOT="$1" WO_ONLY='^k[89]$' bash "$HERE/tests/test-watch-orphans.sh" > "$W/out" 2>&1; }
run_cases "$HERE" || { echo "control: the unmutated cases are not green"; tail -n 5 "$W/out"; exit 1; }
echo "control: k8 and k9 green on the unmutated tree"
mutant() {   # name, then pairs of old text / new text (each old text must occur exactly once in scripts/sen-watch.sh)
  local name=$1 t="$W/tree-$n"; shift
  n=$((n + 1))
  mkdir -p "$t"; cp -a "$HERE/scripts" "$t/"
  if ! python3 -I - "$t/scripts/sen-watch.sh" "$@" <<'PY'
import sys
p, pairs = sys.argv[1], sys.argv[2:]
s = open(p).read()
for a, b in zip(pairs[0::2], pairs[1::2]):
    if s.count(a) != 1: sys.exit(1)
    s = s.replace(a, b)
open(p, "w").write(s)
PY
  then echo "$name: NOT APPLIED"; problems=$((problems + 1)); return; fi
  if run_cases "$t"; then echo "$name: STILL GREEN"; problems=$((problems + 1)); else echo "$name: RED"; fi
}
mutant "the watches are not told by pid" \
  '  [ -z "${PC_PID:-}" ] || { kill -TERM "$PC_PID" 2>/dev/null; PC_PID=; }
  [ -z "${AM_PID:-}" ] || { kill -TERM "$AM_PID" 2>/dev/null; AM_PID=; }
' ''
G='  if [ "$(ps -o pgid= -p $$ 2>/dev/null | tr -d '"' '"')" = "$$" ]; then trap '"'' TERM"'; kill -TERM -- "-$$" 2>/dev/null; fi'
mutant "the group is told after the follower (the old order)" \
  "$G"$'\n  [ -n "${CF_PID:-}" ] || return 0' $'  [ -n "${CF_PID:-}" ] || return 0' \
  $'  CF_PID=\n}' $'  CF_PID=\n'"$G"$'\n}'
mutant "the group is never told" \
  'then trap '"'' TERM"'; kill -TERM -- "-$$" 2>/dev/null; fi' 'then :; fi'
echo "mutants: $n, problems: $problems"
[ "$problems" -eq 0 ] && echo "ALL MUTANTS RED" || echo "SOME MUTANTS NOT RED"
[ "$problems" -eq 0 ]
