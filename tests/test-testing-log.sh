#!/usr/bin/env bash
# dreamteam tests — the testing log is one file per PR (Sen 2026-12-15 16:23: docs/TESTING-LOG.md conflicted on almost every PR that
# day, two PRs each appending to one file). Pins: the directory and its README exist; every other file in it is named
# YYYY-MM-DD-<slug>.md; the old log carries the FROZEN notice near its top; CLAUDE.md sends readers and writers to the directory;
# the old log itself is pinned, by its line count and sha256 as of 59595b7 (#508, 2026-12-18 19:00, the last entry appended after the
# freeze: friction row 2026-12-18 18:53), so an entry appended to it, which is exactly what a conflicting PR does, fails this suite.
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
# The frozen log, byte for byte. A new entry goes in docs/testing-log/; if the old log must change for another reason (a typo, a
# moved path), the same PR updates both pins here and says why.
FROZEN_LINES=255
FROZEN_SHA=40c0401fb9bdddc33935afe189aeeda5943a8bc5f56dc6e27e3418578d7342aa
lines=$(wc -l < "$ROOT/docs/TESTING-LOG.md" 2>/dev/null) || lines=missing
[ "$lines" = "$FROZEN_LINES" ] && ok "the old log is $FROZEN_LINES lines, as frozen" \
  || bad "the old log is $lines lines, frozen at $FROZEN_LINES: add an entry as its own file in docs/testing-log/, not to the old log"
sha=$(sha256sum < "$ROOT/docs/TESTING-LOG.md" 2>/dev/null | cut -d' ' -f1)
[ "$sha" = "$FROZEN_SHA" ] && ok "the old log's sha256 is the frozen one" \
  || bad "the old log changed (sha256 ${sha:-none}, frozen ${FROZEN_SHA:0:12}): it is frozen, entries go in docs/testing-log/"
grep -q 'docs/testing-log/' "$ROOT/CLAUDE.md" && ok "CLAUDE.md names the directory" || bad "CLAUDE.md does not name docs/testing-log/"
grep -q 'Add your suite.s entry as its own file' "$ROOT/CLAUDE.md" && ok "CLAUDE.md tells writers to add their own file" || bad "CLAUDE.md still tells writers to append to the old log"
echo "testing-log tests: $PASS passed, $FAIL failed"
[ "$FAIL" = 0 ]
