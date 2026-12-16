#!/usr/bin/env bash
# dreamteam — ship-lint.sh <script>...: read one-off ship scripts and name each line that lets a commit go out
# without the work it claims (TOOLING-FRICTION 2026-11-27 09:55). Rules R1 no-errexit, R2 unguarded cp/mv/git add/
# git commit, R3 a repo write after the commit; the reader and its limits are in scripts/lib/ship_lint.py
# (`ship-lint.sh --help`). Exit 0 clean · 1 a finding · 2 usage or unreadable.
# New ship scripts start from scripts/ship-template.sh, which passes this lint and also checks at run time what a
# text reader cannot (every TESTS file exists, the tests fail on the old code before the fix goes in).
set -euo pipefail
# SHIP_LINT_PY: the reader to run (tests/perturb-ship-lint.sh points it at a mutant); default the one beside this script.
exec python3 -I "${SHIP_LINT_PY:-$(cd "$(dirname "$0")" && pwd)/lib/ship_lint.py}" "$@"
