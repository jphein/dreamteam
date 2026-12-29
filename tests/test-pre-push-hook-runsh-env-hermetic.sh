#!/usr/bin/env bash
# dt#567 r5: tests/test-pre-push-hook-runsh-env.sh must write nothing under DREAMTEAM_REAL_HOME, also when XDG_RUNTIME_DIR is unset
# (it fell back to the real home's .cache; the trap removed it, a SIGKILL would not have). The real home here is a fixture dir with
# the installed pass linked in and a READ-ONLY .cache, so a write there fails the wrapper, and the fixture is listed before and after.
set -uo pipefail
R="$(cd "$(dirname "$0")/.." && pwd)"
PASS_HOME=${DREAMTEAM_REAL_HOME:-$HOME}
T=$(mktemp -d "${XDG_RUNTIME_DIR:-$HOME/.cache}/test-runsh-env-hermetic.XXXXXX") || { echo "FAIL: mktemp"; exit 1; }
trap 'chmod -R u+w "$T" 2>/dev/null; rm -rf -- "$T"' EXIT
F="$T/fixture-real-home"; P="$T/private-home"
mkdir -p "$F/.claude/scripts" "$F/.cache" "$P/.cache"
for n in pd-prepush pd-scan; do
  [ -e "$PASS_HOME/.claude/scripts/$n" ] && ln -s "$PASS_HOME/.claude/scripts/$n" "$F/.claude/scripts/$n"
done
chmod a-w "$F/.cache"
snap() { find "$F" -printf '%p %y %s %T@\n' | LC_ALL=C sort; }
before=$(snap)
env -u XDG_RUNTIME_DIR -u PD_PREPUSH_UNDER_TEST HOME="$P" DREAMTEAM_REAL_HOME="$F" bash "$R/tests/test-pre-push-hook-runsh-env.sh" > "$T/out" 2>&1; rc=$?
after=$(snap)
ok=1
if [ "$rc" != 0 ]; then echo "FAIL: the wrapper failed with XDG_RUNTIME_DIR unset (rc $rc): $(tail -n 2 "$T/out" | tr '\n' '|')"; ok=0; fi
if [ "$before" != "$after" ]; then echo "FAIL: the fixture real home changed during the run"; ok=0; fi
if [ "$ok" = 1 ]; then echo "PASS: with XDG_RUNTIME_DIR unset the wrapper passes and leaves the real home untouched"; echo "test-pre-push-hook-runsh-env-hermetic: 1 passed, 0 failed"; exit 0; fi
echo "test-pre-push-hook-runsh-env-hermetic: 0 passed, 1 failed"; exit 1
