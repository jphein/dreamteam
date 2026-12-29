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
#       2  no throwaway worktree could be made (the cache dir, mktemp or git worktree add failed)
#       3  the test is not green on the clean tree, so a red would prove nothing
#       5  the tree is not what it was at the start: look before you commit
#       6  the mutated run ended in 124, 126, 127 or by a signal: not a red, not a green
#      22  refused: bad arguments, a test argument naming <worktree> by its absolute path, a dirty tree, or a sed
#          script that changed nothing. The mutation never ran.
# READ THE TAIL IT PRINTS: a mutant that fails on a syntax error is rc 0 here and still proves nothing.
#
# Both runs happen in a THROWAWAY worktree of the starting commit (Oracle #771 row 1): no tracked file of <worktree> is
# written, so no exit, signal, SIGKILL, OOM kill or crash can leave the mutation in one. Files git ignores (a venv, an
# .env, built files) are LINKED in from the real tree, so a test that writes one writes the real copy: what the mutated
# run wrote there is listed in a NOTE and is not undone (Oracle #771 r2 row 1). Untracked files that are not ignored are
# not there. A test argument naming <worktree> by its absolute path is refused: it would test the unmutated real tree and
# report a false STILL GREEN (r2 row 3); give paths relative to the worktree top. The same false green comes through an
# EDITABLE INSTALL in a linked venv (a .pth or __editable__ finder naming the real tree, as uv sync and pip install -e
# write): a NOTE names it and a STILL GREEN says it may be false (r3 row 2). A KILLed run leaves its scratch dir under
# ${XDG_CACHE_HOME:-~/.cache}; the next run in the same repo removes it once its owner pid and its test are gone (r2 row 2).
# Tests: tests/test-perturb.sh.
set +e -uo pipefail   # +e: an errexit inherited through SHELLOPTS would turn a red into rc 1 (Oracle #771 row 4)
refuse() { echo "perturb: REFUSED: $1" >&2; exit 22; }

[ $# -ge 5 ] && [ "$4" = -- ] || refuse "usage: perturb.sh <worktree> <file> <sed script> -- <test command> [args]"
W=$1 F=$2 SED=$3; shift 4
RAW=$W
RAWL=$(cd -- "$W" 2>/dev/null && pwd -L)   # the spelling as the caller's shell sees it, symlinks kept (r4 row 2)

# a caller's GIT_DIR or GIT_INDEX_FILE would point every check below at another repo
unset $(git rev-parse --local-env-vars)
W=$(cd -- "$W" 2>/dev/null && pwd -P) || refuse "no such directory: $1"
[ "$(git -C "$W" rev-parse --show-toplevel 2>/dev/null)" = "$W" ] || refuse "$W is not the top of a git worktree"
cd -- "$W" || refuse "cannot enter $W"
# a test argument naming the real tree by its absolute path runs against the UNMUTATED tree: a false STILL GREEN
names_tree() {   # $1 = an argument, $2 = a spelling of the worktree; true when $2 appears as a whole path in $1
  local rest=$1 after c
  while [[ $rest == *"$2"* ]]; do
    after=${rest#*"$2"}; c=${after:0:1}
    [[ -z $c || ! $c =~ [A-Za-z0-9._-] ]] && return 0
    rest=$after
  done
  return 1
}
R2=${RAW%/}; [ -n "$R2" ] || R2=$W
[[ $R2 == /* ]] || R2=${RAWL:-$W}   # a relative spelling ("." or a repo-named dir) is no path: use its logical one (r3 row 1, r4 row 2)
for a in "$@"; do
  for sp in "$W" "$R2"; do
    names_tree "$a" "$sp" && refuse "a test argument names the worktree by its absolute path ($sp): it would test the unmutated real tree. Give paths relative to the worktree top: $a"
  done
done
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
git worktree prune 2>/dev/null   # entries whose directory is already gone

C=${XDG_CACHE_HOME:-$HOME/.cache}; mkdir -p -- "$C" || exit 2
# earlier runs of THIS repo that were KILLed: their worktree (holding the mutation) stays registered and on disk, which
# prune never removes. A dir is taken only when its owner pid is gone and its wt is a registered worktree of this repo.
wl=$(git worktree list --porcelain 2>/dev/null)
alive() {   # a pid file that is not a number, or a pid this uid may not signal (EPERM), counts as alive (r3 row 4)
  [[ $1 =~ ^[0-9]+$ ]] || return 0
  kill -0 "$1" 2>/dev/null || [ -d "/proc/$1" ]
}
for d in "$C"/perturb.??????; do
  [ -d "$d" ] && [ ! -L "$d" ] && [ -f "$d/pid" ] || continue
  o=$(cat -- "$d/pid" 2>/dev/null); alive "$o" && continue
  if [ -e "$d/child" ]; then k=$(cat -- "$d/child" 2>/dev/null); alive "$k" && continue; fi   # its test lives on
  dr=$(cd -- "$d" 2>/dev/null && pwd -P) || continue
  grep -qxF -e "worktree $d/wt" -e "worktree $dr/wt" <<<"$wl" || continue
  git worktree remove --force -- "$d/wt" >/dev/null 2>&1 && rm -rf -- "$d"
done
git worktree prune 2>/dev/null
T=$(mktemp -d "$C/perturb.XXXXXX") || exit 2
echo "$$" > "$T/pid" || { rm -rf -- "$T"; exit 2; }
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
linked=()
while IFS= read -r -d '' g; do   # ignored inputs (a venv, an .env): linked from the real tree, never copied
  g=${g%/}; [ -e "$WT/$g" ] || [ -L "$WT/$g" ] && continue
  mkdir -p -- "$WT/$(dirname -- "$g")" && ln -s -- "$W/$g" "$WT/$g" && linked+=("$g")
done < <(git ls-files -z --others --ignored --exclude-standard --directory)
# an editable install (a .pth or an __editable__ finder) in a linked path imports the REAL, unmutated tree (r3 row 2)
editable=""
if [ ${#linked[@]} -gt 0 ]; then
  while IFS= read -r -d '' f; do   # every absolute path in it, resolved: the real tree itself or below it, not a sibling (r4 row 3)
    while IFS= read -r q; do
      r=$(realpath -m -- "$q" 2>/dev/null) || continue
      if [[ $r == "$W" || $r == "$W"/* ]]; then editable+=$f$'\n'; break; fi
    done < <(grep -oE "/[^'\"[:space:],:]+" -- "$f" 2>/dev/null)
  done < <(for g in "${linked[@]}"; do find -H "$W/$g" -maxdepth 6 -type f \( -name '*.pth' -o -name '__editable__*' \) -print0 2>/dev/null; done)
  editable=$(head -n 6 <<<"${editable%$'\n'}")
  [ -z "$editable" ] || echo "perturb: NOTE: an editable install in a linked ignored path points at the REAL tree; a test that imports through it runs the unmutated code:
$editable" >&2
fi
wtdirt() {   # what the test changed in the throwaway worktree, $F excepted after the mutation ($1 = 1)
  local s; s=$(git -C "$WT" --no-optional-locks status --porcelain --untracked-files=no -- . ${1:+":(exclude,literal)$F"}) || { echo "git status failed"; return; }
  [ -z "$s" ] || { echo "$s"; return; }
  [ "$(git -C "$WT" rev-parse HEAD)" = "$BASE" ] || echo "HEAD moved from ${BASE:0:12} during the test"
}

export PYTHONDONTWRITEBYTECODE=1 PYTHONPYCACHEPREFIX=/dev/null/pyc
run() {   # output to a file: a reader that leaves early must not kill the test and pass for a red
  local rc
  set -m; ( cd -- "$WT" && exec "$@" ) < /dev/null > "$T/out" 2>&1 & child=$!; set +m; echo "$child" > "$T/child"   # its own process group: a signal here ends all of it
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
: > "$T/mark"
run "$@"; rc=$?
tail -n 15 "$T/out"
# the linked ignored paths are the REAL tree's: name what the mutated run wrote there (it is not undone)
if [ ${#linked[@]} -gt 0 ]; then
  wrote=$(for g in "${linked[@]}"; do find -H "$W/$g" -newer "$T/mark" -print 2>/dev/null; done)   # -H: a symlinked .venv too
  nw=$(grep -c "" <<<"$wrote")
  [ -z "$wrote" ] || echo "perturb: NOTE: the mutated run wrote ignored path(s) in the REAL tree through the links, not undone:
$(head -n 6 <<<"$wrote")$([ "$nw" -le 6 ] || printf '\n… and %s more' "$((nw - 6))")" >&2
fi
d=$(dirt); [ "$(git rev-parse HEAD)" = "$BASE" ] || d="HEAD moved from ${BASE:0:12} during the test${d:+
$d}"
w=$(wtdirt 1); d=$d${w:+${d:+
}$w}
[ -z "$d" ] || { echo "perturb: no tracked file in $W was written by perturb, but the test changed a tree:
$d" >&2; exit 5; }
case "$rc" in
  0) echo "perturb: STILL GREEN: no check catches this mutation${editable:+ (this green may be false: see the editable-install NOTE)}"; exit 1 ;;
  124 | 126 | 127) ;;
  *) [ "$rc" -gt 128 ] || { echo "perturb: RED (rc $rc); no tracked file in $W was written"; exit 0; } ;;
esac
echo "perturb: INCONCLUSIVE: the mutated run ended in rc $rc" >&2; exit 6
