#!/usr/bin/env bash
# dreamteam tests — ship-lint.sh + ship-template.sh (TOOLING-FRICTION 2026-11-27 09:55: two commits went out without
# the work they claimed: `set -uo pipefail` without -e, a missing test file `cp`'d unchecked, a commit that still ran).
#
# ship-lint (a text reader): red on a script without errexit (R1) and on its unguarded cp/git stages (R2); red on a
# stage after `set +e`; red on a repo write after the commit (R3); green on the negative controls (errexit on, a
# `-o errexit` spelling, a heredoc commit message or a multi-line quoted -m that mentions cp or '>'); green on the
# template; exit 2 on an unreadable file. W4 (a warning): a PR body, gate comment, payload or bundle path under
# ~/Projects or ~/.claude; controls: a findings note in scratch, a body in the lane work dir.
# ship-template (run for real in a throwaway git repo): a missing TESTS file stops it before git is touched; tests
# that already pass on the old code stop it (red first); a red gate stops it; the happy path commits exactly the
# TESTS and FIX files, by name, and nothing is pushed. Without SHIP_STAGE the stage is the lane work dir
# (Flow 6d0bc531): an unset SHIP_STAGE keeps \$HOME/ship-stage and a filled one commits; a stage or message under a
# synced root exits 2, through lane-workdir.sh --check or, without the helper, the built-in ~/Projects / ~/.claude check.
#
# Hermetic: everything lives under a mktemp dir, HOME included; the SUTs come from this checkout (seams SHIP_LINT_SH,
# SHIP_TEMPLATE_SH). tests/perturb-ship-lint.sh runs this suite against a mutant reader and expects it red.
set -uo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
LINT="${SHIP_LINT_SH:-$ROOT/scripts/ship-lint.sh}"
TEMPLATE="${SHIP_TEMPLATE_SH:-$ROOT/scripts/ship-template.sh}"
TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT INT TERM
export HOME="$TMP/home"
mkdir -p "$HOME"
# the template finds lane-workdir.sh through SHIP_LANE_WORKDIR (a mutant copy of the template lives elsewhere)
export SHIP_LANE_WORKDIR="${LANE_WORKDIR_SH:-$ROOT/scripts/lane-workdir.sh}"
unset XDG_STATE_HOME XDG_CONFIG_HOME SHIP_STAGE SHIP_LANE SHIP_MSG_FILE
export GIT_AUTHOR_NAME=t GIT_AUTHOR_EMAIL=t@t GIT_COMMITTER_NAME=t GIT_COMMITTER_EMAIL=t@t GIT_CONFIG_GLOBAL=/dev/null

PASS=0 FAIL=0
ok() { PASS=$((PASS + 1)); echo "  ok   $1"; }
bad() { FAIL=$((FAIL + 1)); echo "  FAIL $1"; [ -n "${2:-}" ] && echo "$2" | sed 's/^/       /'; }
lint() { "$LINT" "$@" 2>&1; }

fx() { cat >"$TMP/$1"; echo "$TMP/$1"; }

echo "== ship-lint"
f=$(fx no-errexit.sh <<'EOF'
#!/usr/bin/env bash
set -uo pipefail
cd ~/work/repo || exit 1
cp ~/stage/a.test.ts __tests__/a.test.ts
cp ~/stage/fix.ts lib/fix.ts || exit 1
git add __tests__/a.test.ts lib/fix.ts
git commit -q -m "fix"
EOF
)
out=$(lint "$f"); rc=$?
[ "$rc" = 1 ] && echo "$out" | grep -q ':4: R1 no-errexit' && ok "R1: no errexit is red, named at the first stage (line 4)" || bad "R1 (rc=$rc)" "$out"
echo "$out" | grep -q ':4: R2 unguarded: `cp`' && ok "R2: the unguarded cp (line 4) is named" || bad "R2 cp line 4" "$out"
echo "$out" | grep -q ':5: R2' && bad "R2: a cp with || exit 1 must not be named" "$out" || ok "R2: a cp with || exit 1 is not named"
echo "$out" | grep -q ':6: R2 unguarded: `git add`' && echo "$out" | grep -q ':7: R2 unguarded: `git commit`' &&
  ok "R2: unguarded git add and git commit are named" || bad "R2 git add/commit" "$out"

f=$(fx errexit.sh <<'EOF'
#!/usr/bin/env bash
set -euo pipefail
cp ~/stage/a.test.ts __tests__/a.test.ts
git add __tests__/a.test.ts
git commit -q -F - <<'MSG'
fix: the message mentions cp a b and writes > notes.txt, inside a heredoc
MSG
git -c user.name=x commit --amend -q -m 'one
two > three
Co-Authored-By: X <x@example.invalid>'
echo done > /dev/null
EOF
)
out=$(lint "$f"); rc=$?
[ "$rc" = 0 ] && ok "negative control: errexit on, heredoc and multi-line -m text are not stages" || bad "negative control (rc=$rc)" "$out"

f=$(fx git-c.sh <<'EOF'
#!/usr/bin/env bash
set -uo pipefail
git -c user.name="Jeffrey Hein" -c user.email='a b' commit -q -m "fix"
EOF
)
out=$(lint "$f"); rc=$?
[ "$rc" = 1 ] && echo "$out" | grep -q ':3: R2 unguarded: `git commit`' &&
  ok "R2: \`git -c k=\"a b\" commit\` is still a git commit (a quoted value with a space is one argument)" ||
  bad "git -c quoted (rc=$rc)" "$out"

f=$(fx errexit-o.sh <<'EOF'
#!/bin/bash
set -o errexit -o nounset
cp a b
EOF
)
out=$(lint "$f"); rc=$?
[ "$rc" = 0 ] && ok "set -o errexit counts as errexit" || bad "set -o errexit (rc=$rc)" "$out"

f=$(fx plus-e.sh <<'EOF'
#!/bin/bash
set -euo pipefail
cp a b
set +e
cp c d
cp e f || exit 1
set -e
git add d f
git commit -q -m x
EOF
)
out=$(lint "$f"); rc=$?
[ "$rc" = 1 ] && echo "$out" | grep -q ':5: R2' && ! echo "$out" | grep -qE ':(3|6|8|9): R' &&
  ok "R2: only the unguarded stage inside set +e (line 5) is named" || bad "set +e region (rc=$rc)" "$out"

f=$(fx write-after.sh <<'EOF'
#!/bin/bash
set -euo pipefail
cp ~/stage/a.ts lib/a.ts
git add lib/a.ts
git commit -q -m "fix"
cp ~/stage/a.test.ts __tests__/a.test.ts
echo "x" > notes.md
echo "log" >> "$HOME/ship.log"
EOF
)
out=$(lint "$f"); rc=$?
[ "$rc" = 1 ] && echo "$out" | grep -q ':6: R3 write-after: `cp`' && echo "$out" | grep -q ':7: R3 write-after: `> notes.md`' &&
  ! echo "$out" | grep -q ':8: R3' && ok "R3: a cp and a relative > after the commit are named; a \$HOME log is not" ||
  bad "R3 (rc=$rc)" "$out"

out=$(lint "$TEMPLATE"); rc=$?
[ "$rc" = 0 ] && ok "the template passes ship-lint" || bad "template lint (rc=$rc)" "$out"

# W4 synced-draft (Flow 6d0bc531): a PR body, gate comment, payload or bundle written under ~/Projects or ~/.claude is
# copied to every synced host on each rewrite; a warning (exit stays 0), the line named
f=$(fx drafts.sh <<'EOF'
#!/usr/bin/env bash
set -euo pipefail
gh api repos/o/r/pulls -f title=t -F body=@$HOME/Projects/p/scratch/pr-body.md
git bundle create ~/Projects/p/scratch/x.bundle HEAD
printf 'gate\n' > "${HOME}/.claude/scratch/gate-comment.md"
printf 'notes\n' > ~/Projects/p/scratch/findings.md
printf 'body\n' > ~/.local/state/lane-work/lane-a/t/pr-body.md
cp out.json ~/Projects/p/scratch/payloads/payload-1.json
EOF
)
out=$(lint "$f"); rc=$?
[ "$rc" = 0 ] && echo "$out" | grep -q ':3: W4 synced-draft' && echo "$out" | grep -q ':4: W4 synced-draft' && echo "$out" | grep -q ':5: W4 synced-draft' && echo "$out" | grep -q ':8: W4 synced-draft' &&
  ok "W4: a PR body, a bundle, a gate comment and a payload under ~/Projects or ~/.claude are warned (exit stays 0)" || bad "W4 (rc=$rc)" "$out"
echo "$out" | grep -qE ':(6|7): W4' && bad "W4 controls: findings.md in scratch and a lane-work body must not warn" "$out" || ok "W4 controls: a findings note in scratch and a body in lane-work are not warned"

out=$(lint "$TMP/does-not-exist.sh"); rc=$?
[ "$rc" = 2 ] && ok "an unreadable file exits 2" || bad "unreadable (rc=$rc)" "$out"

echo "== ship-template (a throwaway repo)"
REPO="$TMP/repo" STAGE="$TMP/stage"
mkdir -p "$REPO" "$STAGE/lib" "$STAGE/tests"
git -C "$REPO" init -q -b master
mkdir -p "$REPO/lib"
printf 'f() { echo old; }\n' >"$REPO/lib/f.sh"
git -C "$REPO" add lib/f.sh && git -C "$REPO" commit -q -m base
printf 'f() { echo new; }\n' >"$STAGE/lib/f.sh"
printf '. lib/f.sh; [ "$(f)" = new ]\n' >"$STAGE/tests/f.test.sh"
printf 'fix(f): new\n' >"$STAGE/COMMIT_MSG"
COUNT='n=0; for t in "$@"; do bash "$t" >/dev/null 2>&1 || n=$((n+1)); done; echo $n'
GATE='for t in "$@"; do bash "$t" || exit 1; done'
run_template() {
  env SHIP_REPO="$REPO" SHIP_STAGE="$STAGE" SHIP_BRANCH=fix/f SHIP_BASE=master SHIP_TESTS="tests/f.test.sh" \
    SHIP_FIX="lib/f.sh" SHIP_COUNT_FAILING_CMD="$COUNT" SHIP_GATE_CMD="$GATE" "$@" bash "$TEMPLATE" 2>&1
}
commits() { git -C "$REPO" rev-list --all --count; }

before=$(commits)
out=$(run_template SHIP_TESTS="tests/f.test.sh tests/missing.test.sh"); rc=$?
[ "$rc" = 1 ] && echo "$out" | grep -q 'staged file missing: .*tests/missing.test.sh' && [ "$(commits)" = "$before" ] &&
  [ "$(git -C "$REPO" branch --show-current)" = master ] &&
  ok "a missing TESTS file stops it before git is touched (no branch, no commit)" || bad "missing TESTS (rc=$rc)" "$out"

printf 'true\n' >"$STAGE/tests/already.test.sh"
out=$(run_template SHIP_TESTS="tests/already.test.sh"); rc=$?
[ "$rc" = 1 ] && echo "$out" | grep -q 'red first: 0 tests fail' && [ "$(commits)" = "$before" ] &&
  ok "tests that already pass on the old code stop it (red first)" || bad "red first (rc=$rc)" "$out"
git -C "$REPO" switch -q master && git -C "$REPO" reset -q --hard && git -C "$REPO" clean -qfd

out=$(run_template SHIP_GATE_CMD="exit 1"); rc=$?
[ "$rc" = 1 ] && echo "$out" | grep -q 'gate red' && [ "$(commits)" = "$before" ] &&
  ok "a red gate stops it (no commit)" || bad "gate red (rc=$rc)" "$out"
git -C "$REPO" switch -q master && git -C "$REPO" reset -q --hard && git -C "$REPO" clean -qfd

out=$(run_template); rc=$?
files=$(git -C "$REPO" show --name-only --format= fix/f 2>/dev/null | sort | tr '\n' ' ')
[ "$rc" = 0 ] && echo "$out" | grep -q 'red first: 1 failing on master' && [ "$files" = "lib/f.sh tests/f.test.sh " ] &&
  [ "$(git -C "$REPO" log -1 --format=%s fix/f)" = "fix(f): new" ] && [ -z "$(git -C "$REPO" remote)" ] &&
  ok "the happy path commits exactly TESTS+FIX by name, after red first; nothing pushed" ||
  bad "happy path (rc=$rc, files=$files)" "$out"

# an unset SHIP_STAGE keeps its old place, $HOME/ship-stage (not a synced tree): a caller that fills it still commits
git -C "$REPO" switch -q master && git -C "$REPO" reset -q --hard && git -C "$REPO" clean -qfd
mkdir -p "$HOME/ship-stage/lib" "$HOME/ship-stage/tests"
cp "$STAGE/lib/f.sh" "$HOME/ship-stage/lib/f.sh"; cp "$STAGE/tests/f.test.sh" "$HOME/ship-stage/tests/f.test.sh"; printf 'fix(g): new\n' >"$HOME/ship-stage/COMMIT_MSG"
out=$(env SHIP_REPO="$REPO" SHIP_BRANCH=fix/g SHIP_BASE=master SHIP_TESTS="tests/f.test.sh" SHIP_FIX="lib/f.sh" \
  SHIP_COUNT_FAILING_CMD="$COUNT" SHIP_GATE_CMD="$GATE" bash "$TEMPLATE" 2>&1); rc=$?
files=$(git -C "$REPO" show --name-only --format= fix/g 2>/dev/null | sort | tr '\n' ' ')
[ "$rc" = 0 ] && [ "$files" = "lib/f.sh tests/f.test.sh " ] && [ "$(git -C "$REPO" log -1 --format=%s fix/g)" = "fix(g): new" ] && [ ! -e "$HOME/.local/state/lane-work" ] &&
  ok "no SHIP_STAGE: the stage is still \$HOME/ship-stage, and a filled one commits as before" || bad "default stage (rc=$rc, files=$files)" "$out"
git -C "$REPO" switch -q master && git -C "$REPO" reset -q --hard && git -C "$REPO" clean -qfd
# a stage or commit message under a synced tree is refused (exit 2), with the helper or without it
before=$(commits)
out=$(run_template SHIP_STAGE="$HOME/Projects/p/scratch/stage"); rc=$?
[ "$rc" = 2 ] && echo "$out" | grep -q 'synced' && [ "$(commits)" = "$before" ] && [ ! -e "$HOME/Projects" ] &&
  ok "a SHIP_STAGE under ~/Projects: 2, nothing made or committed" || bad "synced stage (rc=$rc)" "$out"
out=$(run_template SHIP_MSG_FILE="$HOME/.claude/scratch/COMMIT_MSG"); rc=$?
[ "$rc" = 2 ] && echo "$out" | grep -q 'synced' && [ "$(commits)" = "$before" ] && ok "a SHIP_MSG_FILE under ~/.claude: 2, no commit" || bad "synced msg (rc=$rc)" "$out"
out=$(run_template SHIP_LANE_WORKDIR="$TMP/no-such-helper.sh" SHIP_STAGE="$HOME/Projects/p/scratch/stage"); rc=$?
[ "$rc" = 2 ] && echo "$out" | grep -q 'synced' && [ "$(commits)" = "$before" ] && ok "no lane-workdir.sh: the built-in check still refuses a stage under ~/Projects (2)" || bad "no helper synced (rc=$rc)" "$out"
out=$(run_template SHIP_LANE_WORKDIR="$TMP/no-such-helper.sh"); rc=$?
[ "$rc" = 0 ] && [ "$(echo "$out" | grep -c 'sync folders are not checked')" = 1 ] &&
  ok "no lane-workdir.sh: an ordinary stage still commits, with one warning that configured sync folders are not checked" || bad "no helper ordinary (rc=$rc)" "$out"
git -C "$REPO" switch -q master && git -C "$REPO" reset -q --hard && git -C "$REPO" clean -qfd
# round 2 (3): without the helper, a realpath that fails is a refusal (2), never a silent pass
mkdir -p "$TMP/fakebin"; printf '#!/bin/sh\nexit 1\n' >"$TMP/fakebin/realpath"; chmod +x "$TMP/fakebin/realpath"
before=$(commits)
out=$(run_template SHIP_LANE_WORKDIR="$TMP/no-such-helper.sh" PATH="$TMP/fakebin:$PATH"); rc=$?
[ "$rc" = 2 ] && echo "$out" | grep -q 'cannot resolve' && [ "$(commits)" = "$before" ] && ok "no lane-workdir.sh and realpath fails: 2, said, no commit (not judged by an empty path)" || bad "realpath fails (rc=$rc)" "$out"
# round 4 (4): without the helper the longest existing prefix resolves strictly: a stage behind a real unsearchable dir
# (hidden/link -> ~/Projects, hidden chmod 000) is refused (2), not read as an unresolved, unsynced path
mkdir -p "$HOME/hidden" "$HOME/Projects/p"; ln -s "$HOME/Projects/p" "$HOME/hidden/link"; chmod 000 "$HOME/hidden"
before=$(commits)
out=$(run_template SHIP_LANE_WORKDIR="$TMP/no-such-helper.sh" SHIP_STAGE="$HOME/hidden/link/stage"); rc=$?
chmod 700 "$HOME/hidden"; rm -rf "$HOME/hidden" "$HOME/Projects"
[ "$rc" = 2 ] && echo "$out" | grep -q 'cannot resolve' && [ "$(commits)" = "$before" ] && ok "no lane-workdir.sh: a stage behind a chmod 000 dir is 2 (cannot resolve), no commit" || bad "unsearchable stage (rc=$rc)" "$out"
git -C "$REPO" switch -q master 2>/dev/null; git -C "$REPO" reset -q --hard; git -C "$REPO" clean -qfd
# round 5 (1): $( ) strips trailing newlines, so the fallback refuses any newline in a path or in a resolved root:
# ~/Projects a symlink to a real dir named "sync<newline>"; a stage under that dir, and a stage elsewhere, are both 2
NLD="$TMP/sync"$'\n'; mkdir -p "$NLD/stage" "$TMP/plain-stage"; cp -r "$STAGE/." "$NLD/stage/"; cp -r "$STAGE/." "$TMP/plain-stage/"
ln -s "$NLD" "$HOME/Projects"
before=$(commits)
out=$(run_template SHIP_LANE_WORKDIR="$TMP/no-such-helper.sh" SHIP_STAGE="$NLD/stage"); rc=$?
git -C "$REPO" switch -q master 2>/dev/null; git -C "$REPO" reset -q --hard; git -C "$REPO" clean -qfd
[ "$rc" = 2 ] && echo "$out" | grep -q 'cannot resolve' && [ "$(commits)" = "$before" ] && ok "no lane-workdir.sh: a stage under a synced root whose real name ends in a newline: 2, no commit" || bad "newline root, stage under it (rc=$rc)" "$out"
out=$(run_template SHIP_LANE_WORKDIR="$TMP/no-such-helper.sh" SHIP_STAGE="$TMP/plain-stage"); rc=$?
git -C "$REPO" switch -q master 2>/dev/null; git -C "$REPO" reset -q --hard; git -C "$REPO" clean -qfd
[ "$rc" = 2 ] && echo "$out" | grep -q 'cannot resolve' && [ "$(commits)" = "$before" ] && ok "no lane-workdir.sh: a synced root that resolves to a name with a newline cannot be established: 2" || bad "newline root, plain stage (rc=$rc)" "$out"
# round 6 (1): a synced root that resolves to "/" (~/Projects a symlink to /): every stage is under it, so 2, never
# a pattern "//*" that matches nothing
rm -f "$HOME/Projects"; ln -s / "$HOME/Projects"
out=$(run_template SHIP_LANE_WORKDIR="$TMP/no-such-helper.sh" SHIP_STAGE="$TMP/plain-stage"); rc=$?
git -C "$REPO" switch -q master 2>/dev/null; git -C "$REPO" reset -q --hard; git -C "$REPO" clean -qfd
[ "$rc" = 2 ] && echo "$out" | grep -q 'under a synced tree' && [ "$(commits)" = "$before" ] && ok "no lane-workdir.sh: ~/Projects a symlink to /: any stage is under it, 2, no commit" || bad "root / (rc=$rc)" "$out"
rm -f "$HOME/Projects"; rm -rf "$NLD" "$TMP/plain-stage"
# a newline in the given path itself (no symlink, nothing synced): refused before any $( ), never trimmed
mkdir -p "$TMP/nlin"; cp -r "$STAGE/." "$TMP/nlin/"
out=$(run_template SHIP_LANE_WORKDIR="$TMP/no-such-helper.sh" SHIP_STAGE="$TMP/nlin" SHIP_MSG_FILE="$TMP/nlin/COMMIT"$'\n'"MSG"); rc=$?
git -C "$REPO" switch -q master 2>/dev/null; git -C "$REPO" reset -q --hard; git -C "$REPO" clean -qfd
[ "$rc" = 2 ] && echo "$out" | grep -q 'cannot resolve' && [ "$(commits)" = "$before" ] && ok "no lane-workdir.sh: a newline in the message path itself: 2 (cannot resolve), no commit" || bad "newline in a given path (rc=$rc)" "$out"
rm -rf "$TMP/nlin"
# round 5 (3): a relative SHIP_STAGE is made absolute once, before the check, and the same value is used after the
# template's cd into REPO: run from another dir, the stage there is what gets committed
mkdir -p "$TMP/relbase"; cp -r "$STAGE" "$TMP/relbase/rel-stage"
before=$(commits)
out=$(cd "$TMP/relbase" && run_template SHIP_STAGE=rel-stage SHIP_BRANCH=fix/rel); rc=$?
files=$(git -C "$REPO" show --name-only --format= fix/rel 2>/dev/null | sort | tr '\n' ' ')
[ "$rc" = 0 ] && [ "$files" = "lib/f.sh tests/f.test.sh " ] && ok "a relative SHIP_STAGE: made absolute once, checked and used as the same path (after the cd into REPO)" || bad "relative stage (rc=$rc, files=$files)" "$out"
git -C "$REPO" switch -q master 2>/dev/null; git -C "$REPO" reset -q --hard; git -C "$REPO" clean -qfd; rm -rf "$TMP/relbase"
git -C "$REPO" switch -q master && git -C "$REPO" reset -q --hard && git -C "$REPO" clean -qfd

out=$(env SHIP_TESTS="tests/f.test.sh" SHIP_FIX="lib/f.sh" bash "$TEMPLATE" 2>&1); rc=$?
[ "$rc" = 2 ] && echo "$out" | grep -q 'fill in the CONFIG' && ok "an unfilled CONFIG exits 2" || bad "unfilled CONFIG (rc=$rc)" "$out"

echo
echo "ship-lint: $PASS passed, $FAIL failed"
[ "$FAIL" = 0 ]
