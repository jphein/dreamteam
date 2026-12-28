#!/usr/bin/env bash
# ticket-suite.sh [TREE] — the per-file suite loop of a merge-result gate ticket (job.sh), one place instead of a copy
# per ticket (fleet row d313214f, 12-28). Runs every TREE/hooks/tests and TREE/tests test file and prints one line per
# file: "<path relative to TREE> <rc>". A ticket compares two such listings (base and head) for newly failing files.
#   test-*.sh       bash FILE
#   test_*.py       python3 -I FILE, when it has an `if __name__ == "__main__"` guard or no `def test_` at all;
#                   a pytest-style file (def test_ / async def test_ and no guard) runs under `python3 -m pytest -q`,
#                   and on a host with no pytest it reads 5 (refused): run as a plain script it would only define the
#                   functions and exit 0, green whatever its tests say (the money gate, fleet row d313214f).
# Each file runs with a timeout of TICKET_SUITE_TIMEOUT seconds (default 900); its output goes to TMPDIR/one.log,
# overwritten per file. Exit 0 once every file has run; 22 for a TREE with neither tests dir.
set -uo pipefail
TREE="${1:-.}"
cd "$TREE" 2>/dev/null || { echo "ticket-suite: no such tree: $TREE" >&2; exit 22; }
[ -d tests ] || [ -d hooks/tests ] || { echo "ticket-suite: $TREE has no tests/ or hooks/tests/" >&2; exit 22; }
T="${TICKET_SUITE_TIMEOUT:-900}"; L="${TMPDIR:-/tmp}/one.log"
for f in hooks/tests/test-*.sh tests/test-*.sh; do
  [ -f "$f" ] || continue
  timeout -k 5 "$T" bash "$f" > "$L" 2>&1; echo "$f $?"
done
for f in hooks/tests/test_*.py tests/test_*.py; do
  [ -f "$f" ] || continue
  if grep -qE '^if __name__ *== *.__main__.' "$f" || ! grep -qE '^[[:space:]]*(async[[:space:]]+)?def test_' "$f"; then
    timeout -k 5 "$T" python3 -I "$f" > "$L" 2>&1; echo "$f $?"
  elif python3 -c 'import pytest' 2>/dev/null; then
    timeout -k 5 "$T" python3 -m pytest -q -p no:cacheprovider "$f" > "$L" 2>&1; echo "$f $?"
  else
    echo "ticket-suite: $f is pytest-style (def test_, no main guard) and this host has no pytest: refused" > "$L"; echo "$f 5"
  fi
done
exit 0
