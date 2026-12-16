#!/usr/bin/env bash
# dreamteam tests — the testing log is one file per PR (Sen 2026-12-15 16:23: docs/TESTING-LOG.md conflicted on almost every PR that
# day, two PRs each appending to one file). Pins: the directory and its README exist; every other file in it is named
# YYYY-MM-DD-<slug>.md; the old log carries the FROZEN notice near its top; CLAUDE.md sends readers and writers to the directory.
# Not detected (stated in CLAUDE.md, "none yet"): an entry appended to the frozen log, which is exactly what a conflicting PR does.
set -uo pipefail
ROOT="${TESTING_LOG_ROOT:-$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)}"
PASS=0; FAIL=0
ok()  { PASS=$((PASS+1)); echo "PASS: $1"; }
bad() { FAIL=$((FAIL+1)); echo "FAIL: $1"; }
D="$ROOT/docs/testing-log"
[ -d "$D" ] && ok "docs/testing-log/ exists" || bad "docs/testing-log/ is missing"
[ -s "$D/README.md" ] && ok "its README exists and is not empty" || bad "docs/testing-log/README.md is missing or empty"
grep -q 'YYYY-MM-DD-<slug>.md' "$D/README.md" 2>/dev/null && ok "the README states the name rule" || bad "the README does not state the name rule"
badnames=$(find "$D" -mindepth 1 -maxdepth 1 ! -name README.md 2>/dev/null | while read -r f; do b=$(basename "$f"); [ -f "$f" ] && printf '%s' "$b" | grep -qE '^[0-9]{4}-[0-9]{2}-[0-9]{2}-[a-z0-9-]+\.md$' || echo "$b"; done)
[ -z "$badnames" ] && ok "every other entry is a file named YYYY-MM-DD-<slug>.md" || bad "entries with a bad name or not a file: $badnames"
head -n 12 "$ROOT/docs/TESTING-LOG.md" | grep -q 'FROZEN 2026-12-15' && ok "the old log carries the FROZEN notice near its top" || bad "the old log has no FROZEN notice"
grep -q 'docs/testing-log/' "$ROOT/CLAUDE.md" && ok "CLAUDE.md names the directory" || bad "CLAUDE.md does not name docs/testing-log/"
grep -q 'Add your suite.s entry as its own file' "$ROOT/CLAUDE.md" && ok "CLAUDE.md tells writers to add their own file" || bad "CLAUDE.md still tells writers to append to the old log"
echo "testing-log tests: $PASS passed, $FAIL failed"
[ "$FAIL" = 0 ]
