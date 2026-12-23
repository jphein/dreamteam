#!/bin/bash
# By hand, not under run.sh: one mutant per rule of tests/test-grep-first-match.sh (Flow 1bc19222). Each must turn the
# lint red; a mutant whose text is not found exactly once is NOT APPLIED and tests nothing (said, and counted apart).
set -uo pipefail
export PYTHONDONTWRITEBYTECODE=1 PYTHONPYCACHEPREFIX=/dev/null/pyc
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
W="$(mktemp -d -p "${TMPDIR:-$HOME/.cache}" perturb-gfm.XXXXXX)" || exit 1
trap 'rm -rf -- "$W"' EXIT
red=0; green=0; na=0
fresh() { rm -rf -- "${W:?}/t"; mkdir -p "$W/t"; cp -a "$ROOT/tests" "$W/t/"; }
mutate() { # name, file under tests/, from, to
  fresh
  python3 -I - "$W/t/tests/$2" "$3" "$4" <<'P' || { echo "NOT APPLIED: $1"; na=$((na+1)); return; }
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
G=test-grep-first-match.sh
mutate "a grep with -m1 is not exempt" "$G" "grep -qvP -- '^grep\\b[^|]*\\s(-m\\s*[0-9]|-[a-zA-Z]*m[0-9]|--max-count)'" "grep -qvP -- '^NEVER'"
mutate "pgrep counts as grep" "$G" "SHAPE='(?<![\\w-])grep" "SHAPE='grep"
mutate "comments are not skipped" "$G" 'in \#*) continue ;; esac' 'in \#NEVER*) continue ;; esac'
mutate "a grep-head-ok marker needs no reason" "$G" '*"# grep-head-ok: "?*) continue' '*"# grep-head-ok:"*) continue'
mutate "a grep with a \$( ) argument is missed" "$G" "grep\\b([^|;&]*)" "grep\\b([^|;&()]*)"
mutate "one real grep|head line comes back" test-self-audit.sh 'grep -m1 FAIL "$H/out")' 'grep FAIL "$H/out" | head -1)'
echo "---"
echo "$red red, $green still green, $na not applied"
[ "$green" -eq 0 ] && [ "$na" -eq 0 ]
