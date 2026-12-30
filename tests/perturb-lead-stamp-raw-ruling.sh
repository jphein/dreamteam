#!/usr/bin/env bash
# dreamteam - tests/perturb-lead-stamp-raw-ruling.sh: one mutant per rule of a ruling on xreview's raw block (scripts/lead-stamp,
# Flow a10cc09a), by hand, not run.sh. Each is a string replace on a COPY of scripts/; one that does not apply exactly once, or
# whose run gives no count, fails the runner; each must turn the suite red in a check of that section. Only the suite's part up to
# the end of the ruling section runs (the rest holds long waits and does not touch these rules). JOBS at a time (default 4).
set -uo pipefail
export PYTHONDONTWRITEBYTECODE=1
ROOT="$(cd "$(dirname "$0")/.." && pwd)"; JOBS=${JOBS:-4}; T=tests/test-lead-stamp.sh; F=scripts/lead-stamp
mkdir -p "$HOME/.cache"; r=$(mktemp -d "$HOME/.cache/perturb-ls-raw.XXXXXX") || exit 1
trap 'rm -rf "${r:?}"' EXIT
grep -q '^# ---- --am-i-lead$' "$ROOT/$T" || { echo "FAIL: the end of the ruling section is not found in $T"; exit 1; }
tree() {
  mkdir -p "$1/tests"; cp -r "$ROOT/scripts" "$ROOT/config.json" "$1/"
  sed '/^# ---- --am-i-lead$/,$d' "$ROOT/$T" > "$1/$T"; printf 'echo "lead-stamp: $PASS passed, $FAIL failed"\n[ "$FAIL" = 0 ]\n' >> "$1/$T"; }
run() {   # run <dir> <name> <old> <new>
  local w=$1; tree "$w"
  OLD="$3" NEW="$4" python3 -I -c 'import os, sys
p = sys.argv[1]; s = open(p).read(); o = os.environ["OLD"]
if s.count(o) != 1: sys.exit(1)
open(p, "w").write(s.replace(o, os.environ["NEW"]))' "$w/$F" || { echo "NOT APPLIED: $2"; return; }
  timeout -k 5 150 bash "$w/$T" > "$w/log" 2>&1
  if ! grep -q ' passed, ' "$w/log"; then echo "NO RESULT: $2"
  elif grep '^FAIL' "$w/log" | grep -qE 'raw|round header|that line added|prints the line'; then
    echo "RED: $2 ($(grep -c '^FAIL' "$w/log"): $(grep '^FAIL' "$w/log" | grep -m1 -E 'raw|round header|that line added|prints the line' | cut -c7-120))"
  else echo "SURVIVED: $2"; fi; }
k=0
tree "$r/base"; bash "$r/base/$T" > "$r/base/log" 2>&1 || { echo "FAIL: the unmutated copy is not green"; grep '^FAIL' "$r/base/log"; exit 1; }
mutant() { k=$((k + 1)); run "$r/m$k" "$@" > "$r/r$(printf %02d "$k")" & [ $((k % JOBS)) = 0 ] && wait; return 0; }
mutant raw-block-not-read       'if not found and not any(' 'if False and not any('
mutant malformed-line-passed    ' and not any(CANDIDATE.search(x) for x in plain)' ''
mutant no-header-needed         'h = ROUND_HDR.match(lines[0]) if lines else None' 'h = re.match("()", "") and re.match("(3)(.*)", "3" + "f" * 40)'
mutant first-verdict-wins       'if len(verdicts) != 1:' 'if len(verdicts) < 1:'
mutant first-model-wins         'if len(decl["model"]) != 1:' 'if len(decl["model"]) < 1:'
mutant any-model                'MODEL.match(decl["model"][0])' 're.match(r"model:\s*(\S+)$", decl["model"][0])'
mutant verdict-with-a-tail      're.fullmatch(r"VERDICT: " + OUTCOME, verdicts[0])' 're.match(r"VERDICT: " + OUTCOME, verdicts[0])'
mutant verdict-in-any-case      're.fullmatch(r"VERDICT: " + OUTCOME, verdicts[0])' 're.fullmatch(r"(?i:VERDICT: " + OUTCOME + ")", verdicts[0])'
mutant always-merge             'return v.group(1), model, int(h.group(1)), h.group(2)' 'return "MERGE", model, int(h.group(1)), h.group(2)'
mutant wrong-round              'model, int(h.group(1)), h.group(2)' 'model, int(h.group(1)) + 1, h.group(2)'
mutant wrong-head               'model, int(h.group(1)), h.group(2)' 'model, int(h.group(1)), h.group(2)[:7]'
mutant line-not-printed         '    if raw:' '    if False:'
mutant line-always-printed      '    if raw:' '    if True:'
wait; cat "$r"/r[0-9]*; echo "$k mutants"
[ "$(cat "$r"/r[0-9]* | grep -c '^RED: ')" = "$k" ] && echo "ALL RED" || { echo "PERTURB FAIL"; exit 1; }
