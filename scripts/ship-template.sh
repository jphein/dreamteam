#!/usr/bin/env bash
# dreamteam — ship-template.sh: the skeleton a one-off ship script starts from (TOOLING-FRICTION 2026-11-27 09:55).
# Copy it, fill in the CONFIG block (or export the SHIP_* variables), run it. It commits only when:
#   1. every TESTS and FIX file is staged and the commit message exists (a missing file stops it here);
#   2. the new TESTS, copied onto the OLD code, FAIL (red first: zero failing means the tests do not test the fix);
#   3. the FIX is copied, the gate passes, and the TESTS now pass;
#   4. exactly the TESTS and FIX files are staged, each by name.
# It never pushes and never merges. `scripts/ship-lint.sh` passes it; keep it that way when you edit a copy.
# Exit 0 committed · 1 a step refused (the message says which; nothing is committed) · 2 the CONFIG is incomplete.
set -euo pipefail

# ---- CONFIG: fill in, or export SHIP_* ------------------------------------------------------------------------------
REPO="${SHIP_REPO:-$HOME/work/CHANGE-ME}"     # the clone to commit in (never a Syncthing'd ~/Projects tree)
STAGE="${SHIP_STAGE:-$HOME/ship-stage}"        # the new versions, at the same relative paths as in REPO
BRANCH="${SHIP_BRANCH:-fix/CHANGE-ME}"
BASE="${SHIP_BASE:-origin/master}"             # the old code the tests must fail on
read -r -a TESTS <<<"${SHIP_TESTS:-}"          # test files, relative to REPO, e.g. "__tests__/a.test.ts"
read -r -a FIX <<<"${SHIP_FIX:-}"              # fix files, relative to REPO
MSG_FILE="${SHIP_MSG_FILE:-$STAGE/COMMIT_MSG}" # the whole commit message, trailer included

# How many tests FAIL in the given files: print one integer. Edit for the repo's runner; SHIP_COUNT_FAILING_CMD
# overrides it (run as `bash -c "$SHIP_COUNT_FAILING_CMD" _ <files>`).
count_failing() {
  if [ -n "${SHIP_COUNT_FAILING_CMD:-}" ]; then bash -c "$SHIP_COUNT_FAILING_CMD" _ "$@"; return; fi
  { pnpm exec vitest run "$@" 2>&1 || true; } | sed 's/\x1b\[[0-9;]*m//g' | { grep -cE '^ +(×|✗|FAIL) ' || true; }
}
# The gate on the fixed tree: exit 0 when green. SHIP_GATE_CMD overrides it.
gate() {
  if [ -n "${SHIP_GATE_CMD:-}" ]; then bash -c "$SHIP_GATE_CMD" _ "$@"; return; fi
  pnpm exec vitest run "$@"
}
# ---------------------------------------------------------------------------------------------------------------------

die() { echo "ship: $*; nothing committed" >&2; exit 1; }
case "$REPO$STAGE$BRANCH" in *CHANGE-ME*) echo "ship: fill in the CONFIG block (REPO, STAGE, BRANCH)" >&2; exit 2 ;; esac
[ "${#TESTS[@]}" -gt 0 ] || { echo "ship: TESTS is empty: a ship script without a test is not this template" >&2; exit 2; }
[ "${#FIX[@]}" -gt 0 ] || { echo "ship: FIX is empty" >&2; exit 2; }

# 1. Everything staged, before git is touched.
for f in "${TESTS[@]}" "${FIX[@]}"; do
  [ -f "$STAGE/$f" ] || die "staged file missing: $STAGE/$f"
done
[ -s "$MSG_FILE" ] || die "commit message missing or empty: $MSG_FILE"

cd "$REPO"
git rev-parse --git-dir >/dev/null
[ -z "$(git status --porcelain --untracked-files=no)" ] || die "working tree of $REPO is not clean"
git switch -q -C "$BRANCH" "$BASE"

# 2. Red first: the new tests on the OLD code must fail.
for f in "${TESTS[@]}"; do
  mkdir -p "$(dirname "$f")"
  cp -- "$STAGE/$f" "$f"
done
red="$(count_failing "${TESTS[@]}")"
[[ "$red" =~ ^[0-9]+$ ]] || die "count_failing printed '$red', not a number"
[ "$red" -gt 0 ] || die "red first: 0 tests fail on $BASE, so they do not test the fix"
echo "ship: red first: $red failing on $BASE"

# 3. The fix, the gate, and the tests green.
for f in "${FIX[@]}"; do
  mkdir -p "$(dirname "$f")"
  cp -- "$STAGE/$f" "$f"
done
gate "${TESTS[@]}" || die "gate red"
green="$(count_failing "${TESTS[@]}")"
[ "$green" = 0 ] || die "$green tests still fail after the fix"

# 4. Stage by name; exactly these files; commit.
for f in "${TESTS[@]}" "${FIX[@]}"; do
  git add -- "$f"
done
want="$(printf '%s\n' "${TESTS[@]}" "${FIX[@]}" | sort -u)"
have="$(git diff --cached --name-only | sort -u)"
[ "$want" = "$have" ] || die "staged files differ from TESTS+FIX: $(echo "$have" | tr '\n' ' ')"
git commit -q -F "$MSG_FILE"
echo "ship: committed $(git rev-parse --short HEAD) on $BRANCH (not pushed)"
