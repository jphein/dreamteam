#!/bin/bash
# By hand, not under run.sh: one mutant per rule of the wide-kill guard's early-reader fix (Flow 1a2948f9).
# Each mutant must turn tests/test-wide-kill.sh red; a mutant whose text is not found exactly once is NOT APPLIED
# and tests nothing (said, and counted apart).
set -uo pipefail
export PYTHONDONTWRITEBYTECODE=1 PYTHONPYCACHEPREFIX=/dev/null/pyc
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
W="$(mktemp -d -p "${TMPDIR:-$HOME/.cache}" perturb-wk.XXXXXX)" || exit 1
trap 'rm -rf -- "$W"' EXIT
red=0; green=0; na=0
mutate() { # name, from, to
  cp -a "$ROOT/." "$W/" 2>/dev/null
  python3 -I - "$W/scripts/wide-kill-guard.sh" "$2" "$3" <<'P' || { echo "NOT APPLIED: $1"; na=$((na+1)); return; }
import sys
p, a, b = sys.argv[1:4]
s = open(p).read()
if s.count(a) != 1:
    sys.exit(1)
open(p, "w").write(s.replace(a, b))
P
  out=$(bash "$W/tests/test-wide-kill.sh" 2>&1 | tail -n 1)
  case "$out" in *", 0 failed"*) echo "STILL GREEN: $1"; green=$((green+1)) ;; *) echo "red ($out): $1"; red=$((red+1)) ;; esac
}
# baseline: the unchanged tree must be green, or no mutant below means anything
cp -a "$ROOT/." "$W/" 2>/dev/null
base=$(bash "$W/tests/test-wide-kill.sh" 2>&1 | tail -n 1)
case "$base" in *", 0 failed"*) echo "baseline green: $base" ;; *) echo "BASELINE RED: $base"; exit 2 ;; esac
mutate "the pre-filter is a pipe again (fails open under pipefail)" \
  "grep -Eq '(pkill|killall|pgrep|pidof|(^|[^[:alnum:]_.-])ps[[:space:]])' <<<\"\$CMD\"
[ \"\$?\" -eq 1 ] && exit 0" \
  "printf '%s' \"\$CMD\" | grep -Eq '(pkill|killall|pgrep|pidof|(^|[^[:alnum:]_.-])ps[[:space:]])' || exit 0"
mutate "the pre-filter leaves on a grep error too (r1: || exit 0)" \
  "[ \"\$?\" -eq 1 ] && exit 0" \
  "[ \"\$?\" -ne 0 ] && exit 0"
mutate "the judge's printf keeps its stderr" \
  "printf '%s' \"\$CMD\" 2>/dev/null | python3" \
  "printf '%s' \"\$CMD\" | python3"
mutate "the jq printf keeps its stderr" \
  "printf '%s' \"\$INPUT\" 2>/dev/null | jq" \
  "printf '%s' \"\$INPUT\" | jq"
echo "---"
echo "$red red, $green still green, $na not applied"
[ "$green" -eq 0 ] && [ "$na" -eq 0 ]
