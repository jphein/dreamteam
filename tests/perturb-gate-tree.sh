#!/usr/bin/env bash
# dreamteam — tests/perturb-gate-tree.sh: one mutant per rule of scripts/gate-tree.sh, each run through
# tests/test-gate-tree.sh (GATE_TREE_UNDER_TEST) on a COPY; every mutant must turn the suite red. A mutant whose pattern
# is not found exactly once is NOT APPLIED and fails the runner. The unmutated copy runs first and must be green.
# By hand, not under run.sh (a suite run is a few seconds of local git work).
#   bash tests/perturb-gate-tree.sh     every line must say RED; exit 0 only then.   ONLY='^M(1|4) ' runs a subset.
set -uo pipefail
here="$(cd "$(dirname "$0")/.." && pwd)"
BASE="${GATE_TREE_TEST_BASE:-$HOME/.cache/gate-tree-tests}"; mkdir -p "$BASE"
work=$(mktemp -d "$BASE/perturb-gate-tree.XXXXXX"); trap 'rm -rf "$work"' EXIT
export PYTHONDONTWRITEBYTECODE=1 PYTHONPYCACHEPREFIX="$work/pycache"
T="$here/tests/test-gate-tree.sh"; S="$here/scripts/gate-tree.sh"; bad=0; red=0; total=0
cp "$S" "$work/base.sh"
GATE_TREE_UNDER_TEST="$work/base.sh" bash "$T" > "$work/base.log" 2>&1 || { echo "BASELINE NOT GREEN:"; grep '^FAIL' "$work/base.log" | head -5; exit 1; }
echo "baseline: $(tail -1 "$work/base.log")"
mutant() {   # <name> <old> <new>
  local name=$1 m="$work/m.sh"
  [[ -z "${ONLY:-}" || $name =~ $ONLY ]] || return 0
  total=$((total+1))
  cp "$S" "$m"
  python3 -B -I - "$m" "$2" "$3" <<'PY' || { echo "NOT APPLIED: $name"; bad=1; return; }
import sys
p, old, new = sys.argv[1:4]
s = open(p).read()
if s.count(old) != 1: sys.exit(1)
open(p, "w").write(s.replace(old, new))
PY
  if ! bash -n "$m" 2>/dev/null; then echo "BROKEN (does not parse): $name"; bad=1; return; fi
  if GATE_TREE_UNDER_TEST="$m" bash "$T" > "$work/m.log" 2>&1; then echo "SURVIVED: $name"; bad=1
  else red=$((red+1)); echo "RED: $name ($(grep -c '^FAIL' "$work/m.log") failing: $(grep -m1 '^FAIL' "$work/m.log" | cut -c1-90))"; fi
}
mutant "M1 no HEAD verify" '[ "$head" = "$sha" ] || fail 1' 'true || fail 1'
mutant "M2 git archive instead of fetch + checkout" \
  'out=$(g checkout -q --detach "$sha" 2>&1) || fail 1' \
  'out=$(git -C "$src" archive "$sha" | tar -x -C "$dest" 2>&1) || fail 1'
mutant "M3 a short sha accepted" '[[ $sha =~ ^[0-9a-f]{40}$ ]]' '[[ $sha =~ ^[0-9a-f]{7,40}$ ]]'
mutant "M4 upper-case hex accepted" '[[ $sha =~ ^[0-9a-f]{40}$ ]]' '[[ $sha =~ ^[0-9a-fA-F]{40}$ ]]'
mutant "M5 an existing DEST deleted, not refused" \
  'if [ -e "$dest" ] || [ -L "$dest" ]; then refuse "DEST exists; it is never reused or deleted: $dest"; fi' \
  'rm -rf -- "$dest"'
mutant "M6 a refusal deletes DEST" 'refuse() { echo "gate-tree: $1" >&2; exit 2; }' \
  'refuse() { [ -n "${dest:-}" ] && rm -rf -- "$dest"; echo "gate-tree: $1" >&2; exit 2; }'
mutant "M7 no cleanup on failure" 'if [ "${made:-0}" = 1 ]; then rm -rf -- "$dest"; made=0; fi' ':'
mutant "M8 the parent of DEST created" '[ -d "$parent" ] || refuse "the parent of DEST does not exist: $parent"' 'mkdir -p -- "$parent"'
mutant "M9 no fallback after a refused by-id fetch" \
  "out=\$(g fetch -q --no-tags -- \"\$src\" '+refs/*:refs/gate-tree/src/*' 2>&1) || fail 1 \"fetch from SRC failed" \
  'fail 1 "no fallback" || fail 1 "fetch from SRC failed'
mutant "M10 a bundle fetched by id with --depth (no refs path)" 'if [ "$kind" = bundle ]; then' 'if false; then'
mutant "M11 an unreadable SRC dir not refused" \
  'src=$(cd -- "$src" 2>/dev/null && pwd -P) || refuse "SRC is not readable: ${pos[0]}"' \
  'src=$(cd -- "$src" 2>/dev/null && pwd -P) || src=${pos[0]}'
mutant "M12 any file taken as a bundle" '"# v2 git bundle"|"# v3 git bundle") ;; *) refuse' '*) ;; NEVER) refuse'
mutant "M13 a dash SRC not refused" '  -*) refuse "SRC must not start with a dash" ;;' ''
mutant "M14 every transport allowed (ext:: runs a command)" '-c protocol.allow=never' '-c protocol.allow=always'
mutant "M15 the caller's hooks run" '-c core.hooksPath=/dev/null ' ''
mutant "M16 stdout DEST not made absolute" 'dest="$parent/$name"' ': "$parent/$name"'
mutant "M17 a conflict exits 1, not 3" '[ -n "$files" ] && fail 3' '[ -n "$files" ] && fail 1'
mutant "M18 a conflict skipped (merge failure ignored)" 'if ! out=$(g merge -q --no-ff' 'if false && out=$(g merge -q --no-ff'
mutant "M19 DEST kept on a conflict" '[ -n "$files" ] && fail 3' '[ -n "$files" ] && made=0 && fail 3'
mutant "M20 a wrong base printed" '"GATE-TREE head=$sha base=$base tree=' '"GATE-TREE head=$sha base=$sha tree='
mutant "M21 tree= prints the commit, not the tree" "tree=\$(g rev-parse 'HEAD^{tree}' 2>/dev/null)" 'tree=$(g rev-parse HEAD 2>/dev/null)'
mutant "M22 depth 1 kept in --merge mode" 'depth=(--depth 1); [ "$have_merge" = 1 ] && depth=()' 'depth=(--depth 1)'
mutant "M23 a fast-forward allowed" 'g merge -q --no-ff' 'g merge -q --ff'
mutant "M24 a branch not in SRC exits 1, not 2" 'fail 2 "branch $branch is not in SRC' 'fail 1 "branch $branch is not in SRC'
mutant "M25 a leading + allowed in BRANCH" "case \"\$branch\" in ''|-*|+*)" "case \"\$branch\" in ''|-*)"
mutant "M26 no check-ref-format on BRANCH" 'git check-ref-format --branch "$branch" >/dev/null 2>&1 ||' 'true ||'
mutant "M27 no merged=no path (head already holds the branch)" 'if g merge-base --is-ancestor "$base" HEAD 2>/dev/null; then' 'if false; then'
mutant "M28 --merge given twice accepted" '      [ "$have_merge" = 0 ] || refuse "--merge given twice"' ''
mutant "M29 the GATE-TREE line printed without --merge" \
  $'if [ "$have_merge" = 0 ]; then\n  printf \'%s\\n\' "$dest"; exit 0\nfi' \
  $'if [ "$have_merge" = 0 ]; then\n  printf \'%s\\n\' "$dest" "GATE-TREE head=$sha"; exit 0\nfi'
mutant "M30 SHA fetched at depth 1 under --merge (the branch full)" \
  'elif ! out=$(g fetch -q --no-tags "${depth[@]}" -- "$src" "$sha" 2>&1); then' \
  'elif ! out=$(g fetch -q --no-tags --depth 1 -- "$src" "$sha" 2>&1); then'
# a stand-in that does nothing (the "red before the script existed" run)
total=$((total+1))
printf '#!/bin/bash\nexit 0\n' > "$work/stub.sh"
if GATE_TREE_UNDER_TEST="$work/stub.sh" bash "$T" > "$work/stub.log" 2>&1; then echo "SURVIVED: a do-nothing stand-in"; bad=1
else red=$((red+1)); echo "RED: a do-nothing stand-in ($(tail -1 "$work/stub.log"))"; fi
echo "mutants: $red red of $total; bad=$bad"; exit "$bad"
