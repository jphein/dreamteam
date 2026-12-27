#!/usr/bin/env bash
# dreamteam — perturb.sh: one mutation by hand. Break one line, see the test go red, get the file back.
#
#   perturb.sh <worktree> <file> <sed script> -- <test command> [args…]
#   perturb.sh ~/srv/wt/repo scripts/x.sh 's/-ge 80/-gt 80/' -- bash tests/test-x.sh
#
# Why (friction row 2026-12-20 03:03, the third time): a file was perturbed with sed, then put back with
# `git checkout -- <file>`, and its own uncommitted fix went with it. So this REFUSES a dirty tree, before it writes or
# runs anything: commit first, then perturb.
#
# <worktree> is the top of a git worktree, <file> a tracked regular file in it, written as `git ls-files` prints it. The
# sed script runs with --sandbox (no e, r or w). The test runs at the top of the worktree with stdin empty and Python's
# bytecode cache off (row 2026-12-14 22:50), twice: on the clean tree, where it must pass, then on the mutated one.
#
# Exit: 0  RED: the test caught the mutation
#       1  STILL GREEN: nothing catches it
#       3  the test is not green on the clean tree, so a red would prove nothing
#       5  the tree is not what it was at the start: look before you commit
#       6  the mutated run ended in 124, 126, 127 or by a signal: not a red, not a green
#      22  refused: bad arguments, a dirty tree, or a sed script that changed nothing. The mutation never ran.
# READ THE TAIL IT PRINTS: a mutant that fails on a syntax error is rc 0 here and still proves nothing.
#
# Both runs happen in a THROWAWAY worktree of the starting commit (Oracle #771 row 1): the real file is never written, so
# no exit, signal, SIGKILL, OOM kill or crash can leave the mutation in <worktree>. Files git ignores (a venv, an .env,
# built files) are linked in from the real tree; untracked files that are not ignored are not there. A killed run leaves
# its scratch dir under ${XDG_CACHE_HOME:-~/.cache}; the next run prunes the worktree entry. Tests: tests/test-perturb.sh.
set +e -uo pipefail   # +e: an errexit inherited through SHELLOPTS would turn a red into rc 1 (Oracle #771 row 4)
refuse() { echo "perturb: REFUSED: $1" >&2; exit 22; }

[ $# -ge 5 ] && [ "$4" = -- ] || refuse "usage: perturb.sh <worktree> <file> <sed script> -- <test command> [args]"
W=$1 F=$2 SED=$3; shift 4

# a caller's GIT_DIR or GIT_INDEX_FILE would point every check below at another repo
unset $(git rev-parse --local-env-vars)
W=$(cd -- "$W" 2>/dev/null && pwd -P) || refuse "no such directory: $1"
[ "$(git -C "$W" rev-parse --show-toplevel 2>/dev/null)" = "$W" ] || refuse "$W is not the top of a git worktree"
cd -- "$W" || refuse "cannot enter $W"
BASE=$(git rev-parse --verify -q 'HEAD^{commit}') || refuse "$W has no commit to restore from"
[ "$(git ls-files -z -- ":(literal)$F" 2>/dev/null | tr -d '\0')" = "$F" ] || refuse "$F is not a tracked file of $W"
[ -f "$F" ] && [ ! -L "$F" ] || refuse "$F is not a regular file"

# what would be lost: tracked changes anywhere, and the file itself by content (assume-unchanged hides it from status)
dirt() {
  local s; s=$(git --no-optional-locks status --porcelain --untracked-files=no) || { echo "git status failed"; return; }
  [ -z "$s" ] || { echo "$s"; return; }
  [ "$(git hash-object --path="$F" -- "$F" 2>/dev/null)" = "$(git rev-parse "$BASE:./$F" 2>/dev/null)" ] || echo "$F differs from ${BASE:0:12}"
}
d=$(dirt); [ -z "$d" ] || refuse "the tree is dirty; commit first:
$d"
git worktree prune 2>/dev/null   # entries of earlier runs that were killed before they could clean up

C=${XDG_CACHE_HOME:-$HOME/.cache}; mkdir -p -- "$C" || exit 2
T=$(mktemp -d "$C/perturb.XXXXXX") || exit 2
WT=$T/wt child=""
finish() {   # every way out: stop the test, drop the throwaway worktree, then go (the real tree was never written)
  local rc=$?
  trap '' INT TERM HUP PIPE; trap - EXIT
  [ -z "$child" ] || { kill -TERM -- "-$child"; wait "$child"; } 2>/dev/null
  cd -- "$W" 2>/dev/null; git worktree remove --force -- "$WT" >/dev/null 2>&1
  rm -rf -- "$T"; git worktree prune 2>/dev/null
  exit "$rc"
}
trap finish EXIT   # bash runs it on INT, TERM, HUP and PIPE too (the suite sends each)
git -c core.hooksPath=/dev/null worktree add -q --detach -- "$WT" "$BASE" >/dev/null 2>&1 \
  || { echo "perturb: could not make a throwaway worktree of ${BASE:0:12}" >&2; exit 2; }
while IFS= read -r -d '' g; do   # ignored inputs (a venv, an .env): linked from the real tree, never copied
  g=${g%/}; [ -e "$WT/$g" ] || [ -L "$WT/$g" ] && continue
  mkdir -p -- "$WT/$(dirname -- "$g")" && ln -s -- "$W/$g" "$WT/$g"
done < <(git ls-files -z --others --ignored --exclude-standard --directory)
wtdirt() {   # what the test changed in the throwaway worktree, $F excepted after the mutation ($1 = 1)
  local s; s=$(git -C "$WT" --no-optional-locks status --porcelain --untracked-files=no -- . ${1:+":(exclude,literal)$F"}) || { echo "git status failed"; return; }
  [ -z "$s" ] || { echo "$s"; return; }
  [ "$(git -C "$WT" rev-parse HEAD)" = "$BASE" ] || echo "HEAD moved from ${BASE:0:12} during the test"
}

export PYTHONDONTWRITEBYTECODE=1 PYTHONPYCACHEPREFIX=/dev/null/pyc
run() {   # output to a file: a reader that leaves early must not kill the test and pass for a red
  local rc
  set -m; ( cd -- "$WT" && exec "$@" ) < /dev/null > "$T/out" 2>&1 & child=$!; set +m   # its own process group: a signal here ends all of it
  wait "$child"; rc=$?; child=""
  return "$rc"
}

run "$@"; rc=$?
[ "$rc" = 0 ] || { tail -n 15 "$T/out"; echo "perturb: the test is not green on the clean tree (rc $rc): $*" >&2; exit 3; }
d=$(dirt)$(wtdirt); [ -z "$d" ] || refuse "the test itself changes the tree:
$d"

sed --sandbox -e "$SED" -- "$WT/$F" > "$T/new" || refuse "sed could not run that script"
! cmp -s -- "$WT/$F" "$T/new" || refuse "NOT APPLIED: the sed script changes nothing in $F"
echo "perturb: $F"; diff -- "$WT/$F" "$T/new" | head -n 20
cat -- "$T/new" > "$WT/$F" || exit 5   # the throwaway copy only; its mode is kept
run "$@"; rc=$?
tail -n 15 "$T/out"
d=$(dirt); [ "$(git rev-parse HEAD)" = "$BASE" ] || d="HEAD moved from ${BASE:0:12} during the test${d:+
$d}"
w=$(wtdirt 1); d=$d${w:+${d:+
}$w}
[ -z "$d" ] || { echo "perturb: $F in $W was never written, but the test changed a tree:
$d" >&2; exit 5; }
case "$rc" in
  0) echo "perturb: STILL GREEN: no check catches this mutation"; exit 1 ;;
  124 | 126 | 127) ;;
  *) [ "$rc" -gt 128 ] || { echo "perturb: RED (rc $rc); $F in $W was never written"; exit 0; } ;;
esac
echo "perturb: INCONCLUSIVE: the mutated run ended in rc $rc" >&2; exit 6
