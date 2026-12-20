#!/usr/bin/env bash
# dreamteam — scripts/gate-tree.sh [--merge BRANCH] SRC SHA DEST: build the tree a hand-written gate script tests, as a
# real git checkout of exactly SHA (never `git archive SHA | tar -x`: that tree has no .git, so every suite that calls
# `git ls-files` or any other git command exits 128 in it).
#
#   SRC   a URL (https://, ssh://, file://), a path to a local git repo, or a path to a git bundle file (hosts that cannot
#         fetch a private repo, gpu0 and gpu1, are handed a bundle). A local path or bundle may be relative.
#   SHA   a full 40-hex lower-case commit id; anything else is refused.
#   DEST  a path that must not exist; its parent must. It is made here, and is the only thing this script ever deletes:
#         on a failure it removes the DEST it made in this run, never a path that was there before.
#   --merge BRANCH  (optional; before or after the three) after the checkout of SHA, fetch BRANCH from the same SRC and
#         merge it into the checkout: a throwaway merge commit with a fixed identity (gate-tree), never a fast-forward,
#         so its parents are SHA and the branch tip. BRANCH is resolved on SRC by git fetch's own rules (`main`,
#         `refs/heads/main`, or `origin/main` in a local clone; a tag of the same name wins, as it does in git).
#
# stdout on success: the absolute DEST on line 1; with --merge also, as the last line,
#   GATE-TREE head=<SHA> base=<branch tip sha> tree=<HEAD^{tree}> merged=<merge commit sha | no>
# (merged=no: SHA already contains the branch tip; no merge commit is made and the tree is SHA's own).
# Quiet otherwise; every refusal or failure is ONE line on stderr.
#   exit 0  the tree is ready
#   exit 1  a fetch, checkout or verify failed (the sha is not in SRC, HEAD is not SHA, ...); the DEST it made is gone
#   exit 2  usage or a refusal (bad sha, bad branch name, DEST exists, parent missing, SRC unreadable or not a repo or
#           bundle) before anything is made; and with --merge, a BRANCH not in SRC (the DEST it made is gone)
#   exit 3  with --merge, the merge conflicts; the conflicting paths are named and the DEST it made is gone
#
# How SHA is fetched, by SRC kind (measured with git 2.43, 2026-12-20, in throwaway repos):
#   - local path and URL: `git fetch --depth 1 SRC SHA`. Over protocol v2 (git's default since 2.26) the server side
#     serves any sha by id, a non-tip commit and even an unreachable one, from a local path and from file:// alike. Over
#     protocol v0 an unadvertised sha is refused ("Server does not allow request for unadvertised object"), so when the
#     by-id fetch fails the fallback fetches every ref of SRC, full depth, and looks for SHA there (exit 1 if absent).
#   - bundle: always the refs (`+refs/*:refs/gate-tree/src/*`), with no --depth. git ignores --depth for a bundle (it
#     warns, which would break "quiet") and unpacks the whole bundle whatever is asked for, so fetching its refs costs
#     the same and does not lean on a by-id fetch from a bundle (which did work in 2.43, by resolving the sha after
#     unpacking). A bundle with prerequisites (an incremental one) fails here: a gate needs a complete bundle.
#   - --merge: no --depth at all, for both SHA and BRANCH. A merge needs history to find a merge base: with depth 1 on
#     both sides `git merge-base` finds none and the merge is refused (measured). Deepening until merge-base succeeds
#     was measured too (dreamteam, a head 40 commits behind main: 4 rounds of --deepen=10, 1.2 s, against 1.3 s for the
#     full fetch from a local path); the full fetch is chosen, since it is no slower there and its merge base is right
#     by construction (a shallow boundary can hide the best common ancestor).
# Hardening: SRC never starts with a dash; only the file, https and ssh transports are allowed (no ext::); hooks are
# off (core.hooksPath=/dev/null) and the new repo gets no template; rerere and signing are off for the merge.
# Read-only on SRC; no network beyond SRC. Tests: tests/test-gate-tree.sh; mutants: tests/perturb-gate-tree.sh.
set -u

usage() { echo "usage: gate-tree.sh [--merge BRANCH] SRC SHA DEST" >&2; exit 2; }
refuse() { echo "gate-tree: $1" >&2; exit 2; }

branch="" have_merge=0 pos=()
while [ $# -gt 0 ]; do
  case "$1" in
    --merge)
      [ "$have_merge" = 0 ] || refuse "--merge given twice"
      [ $# -ge 2 ] || refuse "--merge needs a branch name"
      have_merge=1; branch=$2; shift 2 ;;
    --merge=*) [ "$have_merge" = 0 ] || refuse "--merge given twice"; have_merge=1; branch=${1#--merge=}; shift ;;
    --) shift; while [ $# -gt 0 ]; do pos+=("$1"); shift; done ;;
    -?*) refuse "unknown option: $1" ;;
    *) pos+=("$1"); shift ;;
  esac
done
[ "${#pos[@]}" -eq 3 ] || usage
src=${pos[0]} sha=${pos[1]} dest=${pos[2]}

[[ $sha =~ ^[0-9a-f]{40}$ ]] || refuse "SHA must be a full 40-hex lower-case commit id"
if [ "$have_merge" = 1 ]; then
  case "$branch" in ''|-*|+*) refuse "invalid branch name for --merge" ;; esac
  git check-ref-format --branch "$branch" >/dev/null 2>&1 || refuse "invalid branch name for --merge"
fi

# SRC: a URL, a local repo dir, or a bundle file (local paths made absolute: git runs inside DEST)
kind=""
case "$src" in
  -*) refuse "SRC must not start with a dash" ;;
  *://*) kind=url ;;
  *)
    if [ -d "$src" ]; then
      src=$(cd -- "$src" 2>/dev/null && pwd -P) || refuse "SRC is not readable: ${pos[0]}"
      kind=path
    elif [ -f "$src" ]; then
      [ -r "$src" ] || refuse "SRC is not readable: $src"
      IFS= read -r first < "$src" 2>/dev/null || first=""
      case "$first" in "# v2 git bundle"|"# v3 git bundle") ;; *) refuse "SRC is a file but not a git bundle: $src" ;; esac
      sdir=$(cd -- "$(dirname -- "$src")" && pwd -P) || refuse "SRC is not readable"
      src="$sdir/$(basename -- "$src")"
      kind=bundle
    else
      refuse "SRC is not a URL, a readable git repo or a bundle: $src"
    fi ;;
esac

# DEST: must not exist (a dangling symlink counts), its parent must; made with a plain mkdir so a race refuses too
case "$dest" in */) refuse "DEST must not end in a slash" ;; esac
name=$(basename -- "$dest")
case "$name" in ''|.|..) refuse "DEST must name a new directory" ;; esac
if [ -e "$dest" ] || [ -L "$dest" ]; then refuse "DEST exists; it is never reused or deleted: $dest"; fi
parent=$(dirname -- "$dest")
[ -d "$parent" ] || refuse "the parent of DEST does not exist: $parent"
parent=$(cd -- "$parent" && pwd -P) || refuse "the parent of DEST is not usable: $parent"
dest="$parent/$name"
mkdir -- "$dest" 2>/dev/null || refuse "could not make DEST (it may have appeared meanwhile): $dest"
made=1

cleanup() { if [ "${made:-0}" = 1 ]; then rm -rf -- "$dest"; made=0; fi; }
fail() { cleanup; echo "gate-tree: $2" >&2; exit "$1"; }
trap 'fail 130 "interrupted"' INT TERM HUP

g() {
  git -C "$dest" -c core.hooksPath=/dev/null -c protocol.allow=never -c protocol.file.allow=always \
    -c protocol.https.allow=always -c protocol.ssh.allow=always -c advice.detachedHead=false \
    -c rerere.enabled=false -c commit.gpgsign=false -c user.name=gate-tree -c user.email=gate-tree@invalid "$@"
}
last() { printf '%s\n' "$1" | grep . | tail -1; }

out=$(git -c init.defaultBranch=gate-tree init -q --template= "$dest" 2>&1) || fail 1 "git init failed: $(last "$out")"

# fetch SHA (see the header for which path each SRC kind takes and why)
depth=(--depth 1); [ "$have_merge" = 1 ] && depth=()
if [ "$kind" = bundle ]; then
  out=$(g fetch -q --no-tags -- "$src" '+refs/*:refs/gate-tree/src/*' 2>&1) || fail 1 "fetch from the bundle failed: $(last "$out")"
elif ! out=$(g fetch -q --no-tags "${depth[@]}" -- "$src" "$sha" 2>&1); then
  out=$(g fetch -q --no-tags -- "$src" '+refs/*:refs/gate-tree/src/*' 2>&1) || fail 1 "fetch from SRC failed: $(last "$out")"
fi
g cat-file -e "$sha" 2>/dev/null || fail 1 "$sha is not in SRC"

out=$(g checkout -q --detach "$sha" 2>&1) || fail 1 "checkout of $sha failed: $(last "$out")"
head=$(g rev-parse HEAD 2>/dev/null)
[ "$head" = "$sha" ] || fail 1 "HEAD is ${head:-unknown}, not $sha (not a commit id?)"

if [ "$have_merge" = 0 ]; then
  printf '%s\n' "$dest"; exit 0
fi

out=$(g fetch -q --no-tags -- "$src" "+$branch:refs/gate-tree/base" 2>&1) || fail 2 "branch $branch is not in SRC: $(last "$out")"
base=$(g rev-parse --verify -q 'refs/gate-tree/base^{commit}') || fail 2 "branch $branch did not resolve to a commit"
if g merge-base --is-ancestor "$base" HEAD 2>/dev/null; then
  merged=no
else
  if ! out=$(g merge -q --no-ff --no-edit -m "gate-tree: $sha + $branch ($base)" "$base" 2>&1); then
    files=$(g diff --name-only --diff-filter=U 2>/dev/null | head -10 | tr '\n' ' ')
    [ -n "$files" ] && fail 3 "merging $branch ($base) into $sha conflicts in: ${files% }"
    fail 1 "merging $branch ($base) into $sha failed: $(last "$out")"
  fi
  merged=$(g rev-parse HEAD 2>/dev/null)
  [ "$(g rev-parse HEAD^1 2>/dev/null)" = "$sha" ] && [ "$(g rev-parse HEAD^2 2>/dev/null)" = "$base" ] \
    || fail 1 "the merge commit's parents are not $sha and $base"
fi
tree=$(g rev-parse 'HEAD^{tree}' 2>/dev/null) || fail 1 "no tree at HEAD"
printf '%s\n' "$dest" "GATE-TREE head=$sha base=$base tree=$tree merged=$merged"
exit 0
