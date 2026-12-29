#!/usr/bin/env bash
# Every mutant of every tests/perturb-heavy-run*.sh still applies: its old text is in the script exactly once (friction
# 2026-12-26 06:03). A mutant that no longer applies tests nothing, and the runners are run by hand, so nobody saw it for
# days. This runs no mutant: it takes each runner's own `mutant` calls with a stub that records them, and counts.
# Runners with a table (tests/mutants-heavy-run-*.py) are asked to apply each entry to a copy.
set -uo pipefail
export PYTHONDONTWRITEBYTECODE=1
R="$(cd "$(dirname "$0")/.." && pwd)"; DIR=${ANCHORS_TESTS:-$R/tests}
S="$R/scripts/heavy-run.sh"; MS="$R/scripts/heavy-run-meter.sh"
pass=0; fail=0
ok()  { echo "PASS: $*"; pass=$((pass + 1)); }
bad() { echo "FAIL: $*"; fail=$((fail + 1)); }
W=$(mktemp -d "${XDG_RUNTIME_DIR:-$HOME/.cache}/test-heavy-run-anchors.XXXXXX") || { echo "FAIL: mktemp"; exit 1; }
trap '[ "$BASHPID" != "$$" ] || rm -rf -- "$W"' EXIT
cat > "$W/count.py" <<'PY'
import sys
rec = open(sys.argv[1], encoding="utf-8", errors="surrogateescape").read().split("\0")[:-1]
text = {}
for f, name, old, new in zip(rec[0::4], rec[1::4], rec[2::4], rec[3::4]):
    s = text.setdefault(f, open(f, encoding="utf-8", errors="surrogateescape").read())
    n = s.count(old) if old else 0
    if n != 1:
        print(f"{name}: old text found {n} times in {f.rsplit('/', 1)[1]}")
    elif s.replace(old, new) == s:
        print(f"{name}: changes nothing")
print(len(rec) // 4)
PY
nr=0
for f in "$DIR"/perturb-heavy-run*.sh; do
  b=$(basename "$f" .sh); nr=$((nr + 1))
  tab=$DIR/mutants-${b#perturb-}.py
  if [ -f "$tab" ]; then
    n=$(python3 -I "$tab" list | grep -c .); out=""
    for ((i = 0; i < n; i++)); do
      python3 -I "$tab" apply "$i" "$S" "$W/copy" > "$W/said" 2>&1 || out+="entry $i: not applied $(head -c 160 "$W/said")"$'\n'
    done
  else
    # the runner's calls: everything after its mutant() function, run with the stub; its closing summary lines do no harm
    awk '/^mutant\(\)/ {m = 1} m && /^}/ {m = 0; p = 1; next} p' "$f" > "$W/calls"
    : > "$W/rec"
    ( cd "$W" && T=/dev/null; n=0; problems=0
      mutant() { local t=$S; case $1 in "$S"|"$MS") t=$1; shift ;; esac; printf '%s\0' "$t" "$1" "$2" "$3" >> "$W/rec"; }
      . "$W/calls" ) > /dev/null 2>&1
    out=$(python3 -I "$W/count.py" "$W/rec"); n=${out##*$'\n'}; out=${out%"$n"}
    want=$(grep -cE '^mutant ' "$W/calls")
    [ "$n" = "$want" ] || out+="$want calls in the file, $n read"$'\n'
  fi
  if [ "${n:-0}" -gt 0 ] && [ -z "$out" ]; then ok "$b: all $n mutants apply"
  else bad "$b: $n mutants;"; [ -z "$out" ] || sed '/^$/d; s/^/  /' <<<"$out"; fi
done
[ "$nr" -ge 8 ] && ok "$nr runners looked at" || bad "only $nr runners found"
echo "heavy-run anchors: $pass passed, $fail failed"; [ "$fail" = 0 ]
