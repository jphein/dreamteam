#!/bin/bash
# By hand, not under run.sh: one mutant per rule of tests/test-grep-first-match.sh (Flow 1bc19222, Flow 76d7fdfa). Each
# must turn the lint red; a mutant whose text is not found exactly once is NOT APPLIED and tests nothing (said, and
# counted apart). The tree (tests/ and scripts/) is copied, so a mutant may put a real line back in either.
set -uo pipefail
export PYTHONDONTWRITEBYTECODE=1 PYTHONPYCACHEPREFIX=/dev/null/pyc
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
W="$(mktemp -d -p "${TMPDIR:-$HOME/.cache}" perturb-gfm.XXXXXX)" || exit 1
trap 'rm -rf -- "$W"' EXIT
red=0; green=0; na=0
fresh() { rm -rf -- "${W:?}/t"; mkdir -p "$W/t"; cp -a "$ROOT/tests" "$ROOT/scripts" "$W/t/"; }
mutate() { # name, file under the root, from, to
  fresh
  python3 -I - "$W/t/$2" "$3" "$4" <<'P' || { echo "NOT APPLIED: $1"; na=$((na+1)); return; }
import sys
p, a, b = sys.argv[1:4]
s = open(p).read()
if s.count(a) != 1:
    sys.exit(1)
open(p, "w").write(s.replace(a, b))
P
  out=$(bash "$W/t/tests/test-grep-first-match.sh" 2>&1 | tail -n 1)
  case "$out" in *", 0 failed"*) echo "STILL GREEN: $1"; green=$((green+1)) ;; *) echo "red ($out): $1"; red=$((red+1)) ;; esac
}
fresh
base=$(bash "$W/t/tests/test-grep-first-match.sh" 2>&1 | tail -n 1)
case "$base" in *", 0 failed"*) echo "baseline green: $base" ;; *) echo "BASELINE RED: $base"; exit 2 ;; esac
G=tests/test-grep-first-match.sh
mutate "pgrep counts as grep"              "$G" 'SHAPE = re.compile(r"(?<![\w-])grep\b' 'SHAPE = re.compile(r"grep\b'
mutate "comments are not skipped"          "$G" '    m = COMMENT.search(unquoted(line))' '    m = None'
mutate "a marker needs no reason"          "$G" 'MARK = re.compile(r"# grep-head-ok: \S")' 'MARK = re.compile(r"# grep-head-ok:")'
mutate "continuations are not joined"      "$G" 'if not com and odd_backslashes(code):' 'if False:'
mutate "a pipe at the end does not carry"  "$G" '            elif CARRY.search(code):' '            elif False:'
mutate "|& at the end does not carry"      "$G" 'CARRY = re.compile(r"(?:\|&?|&&)\s*$")' 'CARRY = re.compile(r"(?:\||&&)\s*$")'
mutate "a comment's backslash carries"     "$G" '            continue      # a blank or comment line:' '            i += lines[i - 1].endswith(chr(92)); continue  #'
mutate "a marker in quoted text counts"    "$G" '        if any(MARK.search(c) for c in comments):' '        if MARK.search(lines[start - 1]) or any(MARK.search(c) for c in comments):'
mutate "\$# starts a comment"              "$G" 'COMMENT = re.compile(r"(?:^|(?<=[\s;|&()]))#")' 'COMMENT = re.compile(r"#")'
mutate "a quoted # starts a comment"       "$G" '    m = COMMENT.search(unquoted(line))' '    m = COMMENT.search(line)'
mutate "symlinks in scripts/ not followed" "$G" 'find -L "$r/scripts"' 'find "$r/scripts"'
mutate "symlinks in tests/ not followed"   "$G" 'find -L "$r/tests"' 'find "$r/tests"'
mutate "a failed lint is a pass"           "$G" 'out=$(python3 -I "$lint" "${A[@]}") || return 4' 'out=$(python3 -I "$lint" "${A[@]}")'
mutate "a failed listing is a pass"        "$G" '| sort) || return 3' '| sort)'
mutate "head -12 counts as head -1"        "$G" '-(n\s*)?1(?![0-9])")' '-(n\s*)?1")'
mutate "|& is not a pipe into head"        "$G" '\|&?\s*head' '\|\s*head'
mutate "head -n1 (no space) is missed"     "$G" '-(n\s*)?1(?![0-9])")' '-(n )?1(?![0-9])")'
mutate "a grep bounded by -m1 is excused"  "$G" '        if SHAPE.search(code):' '        if SHAPE.search(code) and not re.search(r"grep -m1\b", code):'
mutate "one real line back in tests/"      tests/test-prune-nights.sh '"$T/gh.calls" | sed -n 1p)' '"$T/gh.calls" | head -n 1)'   # grep-head-ok: a mutant's to-text
mutate "one real line back in scripts/"    scripts/friction-row.sh '"$W/rows" | sed -n 1p || true)' '"$W/rows" | head -1 || true)'   # grep-head-ok: a mutant's to-text
echo "---"
echo "$red red, $green still green, $na not applied"
[ "$green" -eq 0 ] && [ "$na" -eq 0 ]
