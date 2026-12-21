#!/usr/bin/env bash
# dreamteam tests — scripts/gate-tree.sh: the tree a hand-written gate tests must be a real git checkout of the exact sha
# (a tree from `git archive SHA | tar -x` has no .git, and any suite that calls `git ls-files` exits 128 there).
# Hermetic: every repo, bundle and DEST lives under one mktemp dir beneath GATE_TREE_TEST_BASE (default
# $HOME/.cache/gate-tree-tests; never /tmp or /var/tmp); git reads no global or system config; no network (sources are a local path, a file:// URL, a bundle).
# GATE_TREE_UNDER_TEST runs these cases against another copy (tests/perturb-gate-tree.sh).
set -uo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
GT="${GATE_TREE_UNDER_TEST:-$ROOT/scripts/gate-tree.sh}"
BASE="${GATE_TREE_TEST_BASE:-$HOME/.cache/gate-tree-tests}"; mkdir -p "$BASE"
TMP="$(mktemp -d "$BASE/test-gate-tree.XXXXXX")"
trap 'chmod -R u+rwx "$TMP" 2>/dev/null; rm -rf "$TMP"' EXIT
export GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_NOSYSTEM=1 GIT_TERMINAL_PROMPT=0
unset GIT_CONFIG_COUNT GIT_DIR GIT_WORK_TREE
PASS=0; FAIL=0
ok()  { PASS=$((PASS+1)); echo "PASS: $1"; }
bad() { FAIL=$((FAIL+1)); echo "FAIL: $1"; }
check() { if [ "$2" = "$3" ]; then ok "$1"; else bad "$1 (want [$3], got [$2])"; fi; }

# ---- fixture: main c1 c2 c3; feat off c2 (no clash); clash off c2 (adds f3 differently); behind = c2; tag v1 on c3; c1 is at no tip (a non-tip sha even under protocol v0)
SRC="$TMP/src"
git init -q -b main "$SRC"
gc() { git -C "$SRC" -c user.name=t -c user.email=t@invalid -c commit.gpgsign=false "$@"; }
mkdir -p "$SRC/sub"
echo one > "$SRC/f1"; echo deep > "$SRC/sub/s1"; gc add f1 sub/s1; gc commit -q -m c1
echo two > "$SRC/f2"; gc add f2; gc commit -q -m c2
echo three > "$SRC/f3"; gc add f3; gc commit -q -m c3
C1=$(gc rev-parse HEAD~2); C2=$(gc rev-parse HEAD~1); C3=$(gc rev-parse HEAD)
gc switch -q -c feat "$C2"; echo feature > "$SRC/feat.txt"; gc add feat.txt; gc commit -q -m feat1
echo more >> "$SRC/feat.txt"; gc add feat.txt; gc commit -q -m feat2; FEAT=$(gc rev-parse HEAD)
gc switch -q -c clash "$C2"; echo other > "$SRC/f3"; gc add f3; gc commit -q -m clash; CLASH=$(gc rev-parse HEAD)
gc switch -q main; gc branch behind "$C2"
gc tag -a -m annotated v1 "$C3"; TAGOBJ=$(gc rev-parse v1)
BUNDLE="$TMP/src.bundle"; gc bundle create -q "$BUNDLE" --all
NOTIN=1111111111111111111111111111111111111111
SRCREFS=$(gc for-each-ref --format='%(refname) %(objectname)')

# ---- the stub "suite": lists the checkout with git ls-files and compares it to the expected file list
SUITE="$TMP/stub-suite.sh"
cat > "$SUITE" <<'EOF'
#!/usr/bin/env bash
# stub suite <expected-list-file>: run in a tree; exit git's own status if git ls-files fails, 1 on a mismatch, 0 on a match
got=$(git ls-files) || exit $?
[ "$got" = "$(cat "$1")" ]
EOF
expect() { git -C "$SRC" ls-tree -r --name-only "$1" > "$TMP/expect.$2"; echo "$TMP/expect.$2"; }
suite_in() { (cd "$1" && bash "$SUITE" "$2" >/dev/null 2>&1); echo $?; }
# content fingerprint: sorted file list + one hash over every file's hash, .git left out
fp() { (cd "$1" && find . -path ./.git -prune -o -type f -print | LC_ALL=C sort | while IFS= read -r f; do printf '%s %s\n' "$(sha256sum < "$f" | cut -c1-64)" "$f"; done | sha256sum | cut -c1-64); }
archive_tree() { mkdir "$2"; git -C "$SRC" archive "$1" | tar -x -C "$2"; }

N=0
run() {   # run <args...>: sets RC, OUT, ERR
  N=$((N+1))
  "$GT" "$@" > "$TMP/out.$N" 2> "$TMP/err.$N"; RC=$?
  OUT=$(cat "$TMP/out.$N"); ERR=$(cat "$TMP/err.$N")
}
dest() { echo "$TMP/d$1"; }

# ---- 0. NEGATIVE CONTROL: the instrument sees the failure in an archive tree, and passes in the source checkout
archive_tree "$C3" "$TMP/arch"
rc=$(suite_in "$TMP/arch" "$(expect "$C3" c3)")
check "negative control: stub suite in a git-archive tree exits 128" "$rc" 128
check "positive control: stub suite in the source checkout passes" "$(suite_in "$SRC" "$(expect "$C3" c3)")" 0
# positive control for the fallback cases below: under protocol v0 a by-id fetch of a non-tip sha is refused
probe="$TMP/probe-v0"; git init -q "$probe"
if git -C "$probe" -c protocol.version=0 fetch -q --depth 1 "file://$SRC" "$C1" 2>/dev/null; then
  bad "control: protocol v0 refuses an unadvertised sha by id (it did not: the fallback cases test nothing)"
else ok "control: protocol v0 refuses an unadvertised sha by id"; fi

# ---- 1. builds that must pass: every source kind, tip and non-tip
build_ok() {   # build_ok <label> <src> <sha> [env...]
  local label=$1 src=$2 sha=$3; shift 3
  local d; d=$(dest "$N-ok"); N=$((N+1))
  env "$@" "$GT" "$src" "$sha" "$d" > "$TMP/o" 2> "$TMP/e"; local rc=$?
  check "$label: exit 0" "$rc" 0
  check "$label: stdout is exactly DEST" "$(cat "$TMP/o")" "$d"
  check "$label: stderr empty (quiet)" "$(cat "$TMP/e")" ""
  check "$label: HEAD equals SHA" "$(git -C "$d" rev-parse HEAD 2>/dev/null)" "$sha"
  check "$label: stub suite passes (git ls-files works)" "$(suite_in "$d" "$(expect "$sha" "$sha")")" 0
  [ -d "$TMP/arch-$sha" ] || archive_tree "$sha" "$TMP/arch-$sha"
  check "$label: content equals git archive of SHA" "$(fp "$d")" "$(fp "$TMP/arch-$sha")"
  check "$label: worktree clean" "$(git -C "$d" status --porcelain 2>&1)" ""
}
build_ok "local path, tip"         "$SRC"         "$C3"
build_ok "local path, old sha"     "$SRC"         "$C1"
build_ok "file:// URL, tip"        "file://$SRC"  "$C3"
build_ok "file:// URL, old sha"    "file://$SRC"  "$C1"
build_ok "bundle, tip"             "$BUNDLE"      "$C3"
build_ok "bundle, old sha"         "$BUNDLE"      "$C1"
build_ok "bundle, other branch"    "$BUNDLE"      "$FEAT"
build_ok "file:// v0 (fallback), old sha" "file://$SRC" "$C1" GIT_CONFIG_COUNT=1 GIT_CONFIG_KEY_0=protocol.version GIT_CONFIG_VALUE_0=0
build_ok "local path v0 (fallback), old sha" "$SRC" "$C1" GIT_CONFIG_COUNT=1 GIT_CONFIG_KEY_0=protocol.version GIT_CONFIG_VALUE_0=0

# a bundle takes the refs path (+refs/*:refs/gate-tree/src/*), never a by-id fetch. The tree is the same either way (git
# ignores --depth for a bundle, and its warning is captured), so the refs under refs/gate-tree/src/ are the trace of the
# path taken. Control: a local-path build fetches by id and holds none, so the instrument tells the two paths apart.
BREFS=$(git bundle list-heads "$BUNDLE" | awk '$2 ~ /^refs\// { sub(/^refs\//, "refs/gate-tree/src/", $2); print $2 }' | LC_ALL=C sort)
[ -n "$BREFS" ] && ok "control: the bundle lists refs" || bad "control: the bundle lists no refs (the next check tests nothing)"
d=$(dest brefs); "$GT" "$BUNDLE" "$C1" "$d" > /dev/null 2>&1
check "bundle SRC: fetched by the refs path (its refs are under refs/gate-tree/src/)" \
  "$(git -C "$d" for-each-ref --format='%(refname)' refs/gate-tree/src/ 2>/dev/null | LC_ALL=C sort)" "$BREFS"
d=$(dest prefs); "$GT" "$SRC" "$C1" "$d" > /dev/null 2>&1
check "control: a local-path build fetches by id (no refs under refs/gate-tree/src/)" \
  "$(git -C "$d" rev-parse HEAD 2>/dev/null) $(git -C "$d" for-each-ref refs/gate-tree/src/ 2>/dev/null | grep -c .)" "$C1 0"

# relative SRC and DEST, run from another directory
(cd "$TMP" && "$GT" src "$C2" rel-dest > "$TMP/o" 2> "$TMP/e"); rc=$?
check "relative SRC and DEST: exit 0" "$rc" 0
check "relative SRC and DEST: stdout is the absolute DEST" "$(cat "$TMP/o")" "$(cd "$TMP" && pwd -P)/rel-dest"
check "relative SRC and DEST: HEAD equals SHA" "$(git -C "$TMP/rel-dest" rev-parse HEAD 2>/dev/null)" "$C2"
(cd "$TMP" && "$GT" src.bundle "$C1" rel-dest-b > "$TMP/o" 2> "$TMP/e"); rc=$?
check "relative bundle SRC: exit 0, HEAD equals SHA" "$rc $(git -C "$TMP/rel-dest-b" rev-parse HEAD 2>/dev/null)" "0 $C1"

# the source is never written: same refs and no new objects dir entries for its HEAD
check "the source's refs are unchanged" "$(gc for-each-ref --format='%(refname) %(objectname)')" "$SRCREFS"
check "the source is still on main at C3" "$(gc rev-parse HEAD) $(gc symbolic-ref --short HEAD)" "$C3 main"

# ---- 2. refusals before anything is made (exit 2, one line on stderr, DEST never created)
refuse() {   # refuse <label> <want-rc> <dest> <args...>
  local label=$1 want=$2 d=$3; shift 3
  run "$@"
  check "$label: exit $want" "$RC" "$want"
  check "$label: nothing on stdout" "$OUT" ""
  check "$label: one line on stderr" "$(printf '%s\n' "$ERR" | grep -c .)" 1
  if [ -n "$d" ]; then [ -e "$d" ] || [ -L "$d" ] && bad "$label: DEST exists afterwards" || ok "$label: DEST does not exist afterwards"; fi
}
d=$(dest short);   refuse "short sha"             2 "$d" "$SRC" "${C3:0:12}" "$d"
d=$(dest 39);      refuse "39-hex sha"            2 "$d" "$SRC" "${C3:0:39}" "$d"
d=$(dest 41);      refuse "41-hex sha"            2 "$d" "$SRC" "${C3}0" "$d"
d=$(dest upper);   refuse "upper-case sha"        2 "$d" "$SRC" "$(printf '%s' "$C3" | tr a-f A-F)" "$d"
d=$(dest nonhex);  refuse "non-hex sha"           2 "$d" "$SRC" "g${C3:1}" "$d"
d=$(dest ref);     refuse "a ref name, not a sha" 2 "$d" "$SRC" main "$d"
d=$(dest nl);      refuse "sha with a newline"    2 "$d" "$SRC" "$C3"$'\n'"$C3" "$d"
d=$(dest usage);   refuse "two arguments"         2 "$d" "$SRC" "$C3"
d=$(dest usage4);  refuse "four arguments"        2 "$d" "$SRC" "$C3" "$d" extra
d=$(dest nosrc);   refuse "SRC missing"           2 "$d" "$TMP/no-such-repo" "$C3" "$d"
mkdir "$TMP/locked"; cp -r "$SRC/.git" "$TMP/locked/.git"; chmod 000 "$TMP/locked"
d=$(dest locked);  refuse "SRC unreadable (mode 000)" 2 "$d" "$TMP/locked" "$C3" "$d"
chmod 700 "$TMP/locked"
printf 'not a bundle\n' > "$TMP/junk.file"
d=$(dest junk);    refuse "SRC a file that is not a bundle" 2 "$d" "$TMP/junk.file" "$C3" "$d"
d=$(dest dash);    refuse "SRC starting with a dash" 2 "$d" "--upload-pack=touch $TMP/pwned;file://$SRC" "$C3" "$d"
[ -e "$TMP/pwned" ] && bad "a dash SRC ran a command" || ok "a dash SRC ran no command"
# the case above is refused by the option parser (an unknown option); after "--" a dash SRC reaches the SRC rule itself.
# A real repo of that name sits in the cwd, so without the rule the build would go ahead. Control: ./-src builds.
git clone -q "$SRC" "$TMP/-src"
(cd "$TMP" && "$GT" ./-src "$C3" "$(dest dashok)" > "$TMP/o" 2> "$TMP/e"); rc=$?
check "control: the repo named -src builds when named ./-src" "$rc $(git -C "$(dest dashok)" rev-parse HEAD 2>/dev/null)" "0 $C3"
d=$(dest dashdd); (cd "$TMP" && "$GT" -- -src "$C3" "$d" > "$TMP/o" 2> "$TMP/e"); rc=$?
check "SRC starting with a dash after --: exit 2, nothing on stdout, DEST not made" \
  "$rc [$(cat "$TMP/o")] $({ [ -e "$d" ] || [ -L "$d" ]; } && echo made || echo absent)" "2 [] absent"
check "SRC starting with a dash after --: the reason is the dash rule" "$(cat "$TMP/e")" "gate-tree: SRC must not start with a dash"
refuse "DEST parent missing" 2 "$TMP/no-parent/d" "$SRC" "$C3" "$TMP/no-parent/d"
[ -e "$TMP/no-parent" ] && bad "DEST parent missing: the parent was created" || ok "DEST parent missing: the parent was not created"
d=$(dest dot);     refuse "DEST is ." 2 "" "$SRC" "$C3" "$TMP/."

# DEST exists: refused and left exactly as it was (a dir with content, a file, a dangling symlink, an empty dir)
mkdir "$TMP/exists"; echo keep > "$TMP/exists/marker"
run "$SRC" "$C3" "$TMP/exists"
check "DEST is an existing dir: exit 2" "$RC" 2
check "DEST is an existing dir: content untouched" "$(ls -A "$TMP/exists") $(cat "$TMP/exists/marker")" "marker keep"
mkdir "$TMP/exists-empty"
run "$SRC" "$C3" "$TMP/exists-empty"
check "DEST is an existing empty dir: exit 2, still there and empty" "$RC [$(ls -A "$TMP/exists-empty" 2>&1)]" "2 []"
echo keep > "$TMP/exists-file"
run "$SRC" "$C3" "$TMP/exists-file"
check "DEST is an existing file: exit 2, untouched" "$RC $(cat "$TMP/exists-file")" "2 keep"
ln -s "$TMP/nowhere" "$TMP/exists-link"
run "$SRC" "$C3" "$TMP/exists-link"
check "DEST is a dangling symlink: exit 2, link kept, target not made" "$RC $(readlink "$TMP/exists-link") $([ -e "$TMP/nowhere" ] && echo made || echo absent)" "2 $TMP/nowhere absent"

# ---- 3. failures after DEST is made: exit 1, one line, and the DEST this run made is gone
gone() {   # gone <label> <want-rc> <dest> <args...>
  local label=$1 want=$2 d=$3; shift 3
  run "$@"
  check "$label: exit $want" "$RC" "$want"
  check "$label: nothing on stdout" "$OUT" ""
  check "$label: one line on stderr" "$(printf '%s\n' "$ERR" | grep -c .)" 1
  { [ -e "$d" ] || [ -L "$d" ]; } && bad "$label: the DEST it made is still there" || ok "$label: the DEST it made is gone"
}
d=$(dest notin-p); gone "sha not in source (local path)" 1 "$d" "$SRC" "$NOTIN" "$d"
d=$(dest notin-f); gone "sha not in source (file://)"    1 "$d" "file://$SRC" "$NOTIN" "$d"
d=$(dest notin-b); gone "sha not in source (bundle)"     1 "$d" "$BUNDLE" "$NOTIN" "$d"
d=$(dest notin-u); gone "file:// URL to nothing"         1 "$d" "file://$TMP/no-such-repo" "$C3" "$d"
d=$(dest tag);     gone "an annotated tag object's id (HEAD would not equal SHA)" 1 "$d" "$SRC" "$TAGOBJ" "$d"
d=$(dest tagb);    gone "an annotated tag object's id from a bundle" 1 "$d" "$BUNDLE" "$TAGOBJ" "$d"
TREE=$(gc rev-parse "$C3^{tree}")
d=$(dest tree);    gone "a tree id" 1 "$d" "$SRC" "$TREE" "$d"
# the ext:: transport runs a command: never allowed, even when SRC looks like a URL
d=$(dest ext);     gone "an ext:: SRC" 1 "$d" "ext::sh -c touch% $TMP/pwned-ext #://x" "$C3" "$d"
[ -e "$TMP/pwned-ext" ] && bad "an ext:: SRC ran its command" || ok "an ext:: SRC ran no command"
# hooks never run: a core.hooksPath from the caller's config with a post-checkout hook that leaves a mark
mkdir "$TMP/hooks"; printf '#!/bin/sh\ntouch "%s"\n' "$TMP/hook-ran" > "$TMP/hooks/post-checkout"
cp "$TMP/hooks/post-checkout" "$TMP/hooks/post-merge"; chmod +x "$TMP/hooks/post-checkout" "$TMP/hooks/post-merge"
git clone -q "$SRC" "$TMP/hookctl"; git -C "$TMP/hookctl" -c core.hooksPath="$TMP/hooks" checkout -q --detach "$C1"
check "control: that hooksPath does run a post-checkout hook in plain git" "$([ -e "$TMP/hook-ran" ] && echo ran || echo none)" ran
rm -f "$TMP/hook-ran"
GIT_CONFIG_COUNT=1 GIT_CONFIG_KEY_0=core.hooksPath GIT_CONFIG_VALUE_0="$TMP/hooks" "$GT" --merge main "$SRC" "$FEAT" "$(dest hooks)" >/dev/null 2>&1; rc=$?
check "a caller's hooksPath: exit 0, no hook ran" "$rc $([ -e "$TMP/hook-ran" ] && echo ran || echo none)" "0 none"
# a sibling the run did not make survives its cleanup
mkdir "$TMP/sib"; echo keep > "$TMP/sib/k"
d="$TMP/sib-dest"; gone "failure beside a sibling dir" 1 "$d" "$SRC" "$NOTIN" "$d"
check "the sibling dir is untouched" "$(cat "$TMP/sib/k")" keep

# ---- 4. --merge <branch>: the merge result of SHA and the branch tip
merge_ok() {   # merge_ok <label> <src> <head> <branch> <base-sha> <expect-merged:yes|no>
  local label=$1 src=$2 head=$3 br=$4 base=$5 want=$6 d; d=$(dest "m$N"); N=$((N+1))
  "$GT" --merge "$br" "$src" "$head" "$d" > "$TMP/o" 2> "$TMP/e"; local rc=$?
  check "$label: exit 0" "$rc" 0
  check "$label: stderr empty" "$(cat "$TMP/e")" ""
  check "$label: first stdout line is DEST" "$(sed --sandbox -n 1p "$TMP/o")" "$d"
  check "$label: two stdout lines" "$(grep -c . "$TMP/o")" 2
  local tree merged
  if [ "$want" = yes ]; then
    merged=$(git -C "$d" rev-parse HEAD 2>/dev/null)
    check "$label: merge parents are SHA and the branch tip" "$(git -C "$d" rev-parse HEAD^1 HEAD^2 2>/dev/null | tr '\n' ' ')" "$head $base "
    tree=$(gc merge-tree --write-tree "$head" "$base" 2>/dev/null | head -1)
    check "$label: tree equals git merge-tree of SHA and the tip" "$(git -C "$d" rev-parse 'HEAD^{tree}' 2>/dev/null)" "$tree"
    git -C "$SRC" ls-tree -r --name-only "$tree" > "$TMP/expect.m$N"
    check "$label: stub suite passes in the merged tree" "$(suite_in "$d" "$TMP/expect.m$N")" 0
  else
    merged=no; tree=$(gc rev-parse "$head^{tree}")
    check "$label: HEAD stays SHA (the head already holds the branch)" "$(git -C "$d" rev-parse HEAD 2>/dev/null)" "$head"
  fi
  check "$label: the GATE-TREE line" "$(sed --sandbox -n 2p "$TMP/o")" "GATE-TREE head=$head base=$base tree=$tree merged=$merged"
  check "$label: worktree clean" "$(git -C "$d" status --porcelain 2>&1)" ""
}
merge_ok "merge main into feat (local path)" "$SRC"        "$FEAT" main "$C3" yes
merge_ok "merge main into feat (file://)"    "file://$SRC" "$FEAT" main "$C3" yes
merge_ok "merge main into feat (bundle)"     "$BUNDLE"     "$FEAT" main "$C3" yes
merge_ok "head behind the branch: a real merge commit, never a fast-forward" "$SRC" "$C1" main "$C3" yes
merge_ok "head already holds the branch: merged=no" "$SRC" "$C3" behind "$C2" no
merge_ok "branch named in full (refs/heads/main)" "$SRC" "$FEAT" refs/heads/main "$C3" yes
(GIT_CONFIG_COUNT=1 GIT_CONFIG_KEY_0=protocol.version GIT_CONFIG_VALUE_0=0 "$GT" --merge main "file://$SRC" "$FEAT" "$(dest v0m)" > "$TMP/o" 2> "$TMP/e"); rc=$?
check "merge under protocol v0 (file://): exit 0, parents right" "$rc $(git -C "$(dest v0m)" rev-parse HEAD^1 HEAD^2 2>/dev/null | tr '\n' ' ')" "0 $FEAT $C3 "
d=$(dest morder); "$GT" "$SRC" "$FEAT" "$d" --merge main > "$TMP/o" 2> "$TMP/e"; rc=$?
check "--merge after the positionals works too" "$rc $(git -C "$d" rev-parse HEAD^2 2>/dev/null)" "0 $C3"

# conflict: exit 3, one line naming the path, DEST gone
d=$(dest conflict); run --merge main "$SRC" "$CLASH" "$d"
check "conflicting merge: exit 3" "$RC" 3
check "conflicting merge: nothing on stdout" "$OUT" ""
check "conflicting merge: one stderr line naming f3" "$(printf '%s\n' "$ERR" | grep -c .) $(printf '%s' "$ERR" | grep -c 'f3')" "1 1"
[ -e "$d" ] && bad "conflicting merge: the DEST it made is still there" || ok "conflicting merge: the DEST it made is gone"
d=$(dest conflict-b); run --merge main "$BUNDLE" "$CLASH" "$d"
check "conflicting merge from a bundle: exit 3, DEST gone" "$RC $([ -e "$d" ] && echo kept || echo gone)" "3 gone"

# a branch not in SRC: refused (2), DEST gone
d=$(dest nobranch); gone "--merge with a branch not in SRC" 2 "$d" --merge nosuch "$SRC" "$FEAT" "$d"
d=$(dest nobranch-b); gone "--merge with a branch not in the bundle" 2 "$d" --merge nosuch "$BUNDLE" "$FEAT" "$d"
# bad branch names: refused before anything is made
d=$(dest bplus);  refuse "--merge +main (a forced refspec)" 2 "$d" --merge +main "$SRC" "$FEAT" "$d"
check "--merge +main: the reason says invalid" "$(printf '%s' "$ERR" | grep -c 'invalid')" 1
d=$(dest bdash);  refuse "--merge -x" 2 "$d" --merge -x "$SRC" "$FEAT" "$d"
d=$(dest bcolon); refuse "--merge a:b" 2 "$d" --merge a:b "$SRC" "$FEAT" "$d"
check "--merge a:b: the reason says invalid" "$(printf '%s' "$ERR" | grep -c 'invalid')" 1
d=$(dest bcaret); refuse "--merge main^{}" 2 "$d" --merge 'main^{}' "$SRC" "$FEAT" "$d"
check "--merge main^{}: the reason says invalid" "$(printf '%s' "$ERR" | grep -c 'invalid')" 1
# HEAD passes the '' / -* / +* filter, and git fetch WOULD resolve it on SRC (measured, git 2.43), but it is not a valid
# branch name (check-ref-format --branch refuses it): refused before any use, with that reason, and no DEST made
d=$(dest bhead);  refuse "--merge HEAD (fetch would resolve it)" 2 "$d" --merge HEAD "$SRC" "$FEAT" "$d"
check "--merge HEAD: the reason is the branch-name rule" "$ERR" "gate-tree: invalid branch name for --merge"
d=$(dest bempty); refuse "--merge with an empty name" 2 "$d" --merge '' "$SRC" "$FEAT" "$d"
d=$(dest bnone);  refuse "--merge with no name" 2 "$d" "$SRC" "$FEAT" "$d" --merge
d=$(dest btwice); refuse "--merge given twice" 2 "$d" --merge main --merge main "$SRC" "$FEAT" "$d"
d=$(dest bopt);   refuse "an unknown option" 2 "$d" --frobnicate "$SRC" "$FEAT" "$d"

# without --merge: one stdout line, no GATE-TREE line (behaviour unchanged)
d=$(dest plain); "$GT" "$SRC" "$FEAT" "$d" > "$TMP/o" 2>/dev/null
check "without --merge: stdout is DEST alone" "$(cat "$TMP/o")" "$d"

echo "gate-tree: $PASS passed, $FAIL failed"
[ "$FAIL" = 0 ]
