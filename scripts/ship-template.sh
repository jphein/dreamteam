#!/usr/bin/env bash
# dreamteam — ship-template.sh: the skeleton a one-off ship script starts from (TOOLING-FRICTION 2026-11-27 09:55).
# Copy it, fill in the CONFIG block (or export the SHIP_* variables), run it. It commits only when:
#   1. every TESTS and FIX file is staged and the commit message exists (a missing file stops it here);
#   2. the new TESTS, copied onto the OLD code, FAIL (red first: zero failing means the tests do not test the fix);
#   3. the FIX is copied, the gate passes, and the TESTS now pass;
#   4. exactly the TESTS and FIX files are staged, each by name.
# It never pushes and never merges. `scripts/ship-lint.sh` passes it; keep it that way when you edit a copy.
# Exit 0 committed · 1 a step refused (the message says which; nothing is committed) · 2 the CONFIG is incomplete,
# or the stage or the commit message is under a synced tree.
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
# STAGE and MSG_FILE are made absolute ONCE, here, before the synced check: the very values checked below are the ones
# used after the cd into REPO (a relative path would be checked in one dir and read in another). No cd until then.
# So a relative SHIP_STAGE or SHIP_MSG_FILE is relative to the caller's working directory, never to REPO.
case $STAGE in /*) ;; *) STAGE="$PWD/$STAGE" ;; esac
case $MSG_FILE in /*) ;; *) MSG_FILE="$PWD/$MSG_FILE" ;; esac
# The stage and the commit message are per-run working state: under a synced tree every rewrite is copied to every
# host, so a stage or message path there is refused (Flow 6d0bc531). The judge is scripts/lane-workdir.sh --check
# when it is beside this script (or at SHIP_LANE_WORKDIR); without it, a built-in check of ~/Projects and ~/.claude, so
# a copy of this template elsewhere keeps working. The default stage above is not in a synced tree.
LANE_WORKDIR="${SHIP_LANE_WORKDIR:-$(cd "$(dirname "$0")" && pwd)/lane-workdir.sh}"
strict_path() {  # the path with its longest existing prefix resolved strictly; 1 when that cannot be established
  local p="$1" tail="" r nl=$'\n'
  case $p in *"$nl"*) return 1 ;; esac          # $( ) strips trailing newlines: a newline in a path is refused, so
  case $p in /*) ;; *) p="$PWD/$p" ;; esac      # every value passed through $( ) here is lossless
  while :; do
    if r=$(realpath -e -- "$p" 2>/dev/null && printf .); then   # the sentinel keeps a trailing newline visible
      r=${r%.}; r=${r%"$nl"}
      case $r in ''|*"$nl"*) return 1 ;; esac   # a resolved name with a newline in it: refused, never trimmed
      [ -z "$tail" ] || { [ -d "$r" ] && [ -x "$r" ]; } || return 1   # below it, "missing" must be a real ENOENT
      if [ "$r" = / ]; then printf '%s\n' "${tail:-/}"; else printf '%s%s\n' "$r" "$tail"; fi; return 0
    fi
    { [ -e "$p" ] || [ -L "$p" ]; } && return 1   # it is there, yet does not resolve: a loop, a dangling link
    [ "$p" != / ] || return 1
    case ${p##*/} in ..) return 1 ;; .|'') ;; *) tail="/${p##*/}$tail" ;; esac
    p=${p%/*}; [ -n "$p" ] || p=/
  done
}
synced_path() {  # 0 synced (or the helper refuses) · 1 not synced · 2 a path could not be resolved
  if [ -x "$LANE_WORKDIR" ]; then "$LANE_WORKDIR" --check "$1" && return 1; return 0; fi
  local p r1 r2
  p=$(strict_path "$1") && r1=$(strict_path "$HOME/Projects") && r2=$(strict_path "$HOME/.claude") || return 2
  [ -n "$p" ] && [ -n "$r1" ] && [ -n "$r2" ] || return 2
  # the boundary slash goes on the root with its own trailing slash stripped, so a root of / is "" + "/*" (everything
  # is under it), never "//*" (nothing is). Stripped into variables first: bash 5.3 does not apply ${r%/} written
  # inside a case pattern (measured: r=/ there gave no match, the same value from a variable did).
  local b1=${r1%/} b2=${r2%/}
  case "$p/" in "$b1"/*|"$b2"/*) return 0 ;; esac
  return 1
}
[ -x "$LANE_WORKDIR" ] || echo "ship: lane-workdir.sh not found at $LANE_WORKDIR: only ~/Projects and ~/.claude are checked; configured sync folders are not checked" >&2
for p in "$STAGE" "$MSG_FILE"; do
  sp=0; synced_path "$p" || sp=$?
  case $sp in
    0) echo "ship: $p is under a synced tree: keep the stage and the commit message outside it (scripts/lane-workdir.sh <lane> <task>)" >&2; exit 2 ;;
    2) echo "ship: cannot resolve $p or a synced root (an unsearchable dir, a loop, a dangling link, a newline in a name, or no realpath): refused" >&2; exit 2 ;;
  esac
done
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
