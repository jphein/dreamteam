#!/usr/bin/env bash
# ticket-suite.sh [TREE] — the per-file suite loop of a merge-result gate ticket (job.sh), one place instead of a copy
# per ticket (fleet row d313214f, 12-28). Runs every TREE/hooks/tests and TREE/tests test file and prints one line per
# file: "<path relative to TREE> <rc>". A ticket compares two such listings (base and head) for newly failing files.
#   test-*.sh       bash FILE
#   test_*.py       python3 -I FILE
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
  timeout -k 5 "$T" python3 -I "$f" > "$L" 2>&1; echo "$f $?"
done
exit 0
