#!/usr/bin/env bash
# tests/run.sh runs every suite with HOME pointed at a private directory and the real one in DREAMTEAM_REAL_HOME. The hook's
# suite must find the installed pass through DREAMTEAM_REAL_HOME then, not look for it in the private home (dt#567 r4: on a
# host with the pass installed the full suite failed part B for that reason). This runs the suite in that environment shape.
# It reads the real home's pass; it writes nothing there. A host without the pass fails here as in the suite itself (by design).
set -uo pipefail
R="$(cd "$(dirname "$0")/.." && pwd)"
T=$(mktemp -d "${XDG_RUNTIME_DIR:-${DREAMTEAM_REAL_HOME:-$HOME}/.cache}/test-pre-push-hook-runsh-env.XXXXXX") || { echo "FAIL: mktemp"; exit 1; }
trap 'rm -rf -- "$T"' EXIT
mkdir -p "$T/home/.cache"
REAL=${DREAMTEAM_REAL_HOME:-$HOME}
env -u PD_PREPUSH_UNDER_TEST HOME="$T/home" DREAMTEAM_REAL_HOME="$REAL" bash "$R/tests/test-pre-push-hook.sh" > "$T/out" 2>&1; rc=$?
if [ "$rc" = 0 ] && grep -q "^PASS: a planted contact name is refused" "$T/out"; then
  echo "PASS: the hook suite finds the installed pass from a private HOME with DREAMTEAM_REAL_HOME set"
  echo "test-pre-push-hook-runsh-env: 1 passed, 0 failed"; exit 0
fi
echo "FAIL: the hook suite under run.sh's environment shape (rc $rc): $(grep -E '^FAIL' "$T/out" | head -n 2 | tr '\n' '|')"
echo "test-pre-push-hook-runsh-env: 0 passed, 1 failed"; exit 1
