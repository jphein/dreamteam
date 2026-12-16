#!/usr/bin/env bash
# dreamteam — the stamp-guard bash oracle in the suite (Flow eb161bd7, Sen 15:11).
#
# tests/oracle-stamp-guard.py runs every command in tests/oracle-stamp-guard.cases under REAL bash in a sandbox (stub
# signer, stub key watched by inotify, stub gh/curl that record bodies) and compares what bash actually did (ran the
# signer, opened the key, posted a stamp-shaped body) with scripts/stamp-guard.sh's enforce verdict for a non-lead
# session. Any FAIL-OPEN or UNMODELLED row is red. The oracle first proves its key-read instrument can see (a read
# through a symlink from a child after a cd is seen; a failed open and a stat are not) and exits 22 when it cannot:
# that is a FAIL here, never a pass, because a blind oracle would call every key read "not read".
set -uo pipefail
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
PYTHONDONTWRITEBYTECODE=1 python3 -I "$ROOT/tests/oracle-stamp-guard.py"
rc=$?
[ "$rc" -eq 22 ] && echo "oracle-stamp-guard: FAIL — the oracle could not run or its instrument is blind (rc 22)"
exit "$rc"
