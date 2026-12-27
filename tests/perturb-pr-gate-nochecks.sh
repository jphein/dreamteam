#!/usr/bin/env bash
# Mutants for the NO CHECKS line of scripts/pr-gate.sh (run by hand; tests/test-pr-gate-nochecks.sh is the suite).
# Each runs on a copy of scripts/, all at once (one takes about a second); a BASELINE must pass first. A mutant counts
# as RED only when the suite ran to its last line and an assertion failed. Exit 0 = the baseline is green, all are RED.
set -uo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
t=$(mktemp -d "${TMPDIR:-/tmp}/prgncm.XXXXXX"); trap 'rm -rf "${t:?}"' EXIT
python3 - "$ROOT/scripts" "$t" <<'PY' || exit 2
import pathlib, shutil, sys
src, out = sys.argv[1], pathlib.Path(sys.argv[2])
CMD = '$(dirname "$0")/pr-merge.sh --gated-sha $sha $repo $pr'
M = {
 "00 BASELINE": None,
 "01 no command named": (CMD, 'the local suite + review'),
 "02 the short sha": ('--gated-sha $sha ', '--gated-sha ${sha:0:8} '),
 "03 another directory": ('$(dirname "$0")/pr-merge.sh --gated-sha', '$(dirname "$0")/../pr-merge.sh --gated-sha'),
 "04 the repo is left out": ('$sha $repo $pr (', '$sha $pr ('),
 "05 no suite flags": (' --gate-rc 0 --suite', ''),
 "06 no local gate named": ('after a local gate (', 'run ('),
 "07 exit 1, not 4": ('  exit 4\n', '  exit 1\n'),
 "08 stdout only": ('say() { echo "$*"; echo "$*" >&2; }', 'say() { echo "$*"; }'),
 "09 the hint on a red PR too": ('say "GATE FAILED: ', 'say "' + CMD + ' GATE FAILED: '),
 "10 the hint on a green PR too": ('say "GATE OK: ', 'say "' + CMD + ' GATE OK: '),
}
for name, m in M.items():
    d = out / name.replace(' ', '_') / 'scripts'
    shutil.copytree(src, d)
    if m:
        p = d / 'pr-gate.sh'; s = p.read_text()
        if s.count(m[0]) != 1: sys.exit(f"mutant {name}: its text is there {s.count(m[0])} times, not once")
        p.write_text(s.replace(*m))
PY
for d in "$t"/*/; do GATE_SCRIPT="${d}scripts/pr-gate.sh" bash "$ROOT/tests/test-pr-gate-nochecks.sh" > "${d}out" 2>&1 & done; wait
rc=0
for d in "$t"/*/; do
  n=$(basename "$d"); f=$(grep -c '^FAIL: ' "${d}out"); last=$(tail -n 1 "${d}out")
  case "$n" in
    00_*) [ "$last" = "test-pr-gate-nochecks: all passed" ] && echo "green $n" || { echo "BROKEN $n: $last"; rc=1; } ;;
    *)    [ "$f" -gt 0 ] && [ "$last" = "test-pr-gate-nochecks: $f failed" ] && echo "RED   $n ($f)" || { echo "ALIVE $n: $last"; rc=1; } ;;
  esac
done
exit "$rc"
