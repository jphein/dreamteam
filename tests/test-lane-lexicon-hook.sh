#!/usr/bin/env bash
# launch() (scripts/lib/lane-launch-lib.sh) installs lexicon's own `lexicon validate` pre-commit hook in this host's
# lexicon clones (Flow 6ea8e0bf): the lane's start dir, plus, only when LANE_LEXICON_ROOTS is set, every git work tree
# one or two levels under each root it lists (no default root: Sen 2026-12-27, section 10); a lexicon clone is a git
# checkout holding hooks/lexicon-validate-precommit.sh and catalog/projects.yaml. Sections 1-5 pass the roots
# $H/work $H/Projects explicitly.
# It is installed the way lexicon's hooks/README.md says: .git/hooks/pre-commit -> ../../hooks/lexicon-validate-
# precommit.sh, in the COMMON git dir (a worktree shares its main clone's hooks). Idempotent; an existing pre-commit
# or a set core.hooksPath is never touched, only reported; a failure never fails the launch, never reaches launch's
# stdout, and a launch that failed installs nothing. Real throwaway git repos under a temporary HOME; tmux is a stub.
set -uo pipefail
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
LIB=${LANE_LAUNCH_LIB:-$ROOT/scripts/lib/lane-launch-lib.sh}
T=$(mktemp -d "${TMPDIR:-/var/tmp}/test-llh.XXXXXX") || exit 1
trap 'chmod -R u+w "${T:?}" 2>/dev/null; rm -rf "${T:?}"' EXIT
pass=0; fail=0
ok()  { pass=$((pass+1)); echo "PASS: $1"; }
bad() { fail=$((fail+1)); echo "FAIL: $1"; }
H="$T/home"; mkdir -p "$T/bin" "$T/lanes" "$T/projects" "$H"
export GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_NOSYSTEM=1
cat > "$T/bin/tmux" <<EOS
#!/usr/bin/env bash
(IFS='|'; echo "\$*") >> "$T/log"
case "\$1" in new-session) [ -e "$T/new.fail" ] && exit 1; echo "%41" ;; esac
exit 0
EOS
chmod +x "$T/bin/tmux"
printf 'export X=1\n' > "$T/env.sh"
g() { git -c user.name=t -c user.email=t@example.invalid -c init.defaultBranch=main "$@" >/dev/null 2>&1; }
lexrepo() {   # lexrepo <dir> [git init args]: a lexicon-shaped clone whose hook script exits with $FAKE_VALIDATE (default 0)
  mkdir -p "$1/hooks" "$1/catalog" "$1/vocabularies"
  printf '#!/usr/bin/env bash\necho "fake lexicon validate ran" >&2\nexit "${FAKE_VALIDATE:-0}"\n' > "$1/hooks/lexicon-validate-precommit.sh"
  chmod +x "$1/hooks/lexicon-validate-precommit.sh"; printf 'projects: []\n' > "$1/catalog/projects.yaml"
  g -C "$1" init -q "${@:2}"; g -C "$1" add -A; g -C "$1" commit -qm one
}
WANT=../../hooks/lexicon-validate-precommit.sh
installed() { [ -L "$1/.git/hooks/pre-commit" ] && [ "$(readlink "$1/.git/hooks/pre-commit")" = "$WANT" ]; }
# go <start dir>: launch lane "alpha" there with HOME=$H; rc in RC, stdout in OUT, stderr in $T/err
go() {
  : > "$T/log"
  OUT=$(env HOME="$H" PATH="$T/bin:$PATH" LANE_RELAUNCH_SCOPE=off bash -c '
    ROOT=$1 ENVF=$2 PROJECTS=$3 DIR=$4 PANE_PLAIN=/nonexistent READY_S=0 PAUSE_S=0 STEP_S=0
    unset DREAMTEAM_TMUX_SOCKET LANE_LEXICON_ROOTS
    [ -n "${ROOTS-}" ] && export LANE_LEXICON_ROOTS=$ROOTS
    . "$5"
    launch alpha "$6" "" ""' _ "$ROOT" "$T/env.sh" "$T/projects" "$T/lanes" "$LIB" "$1" 2>"$T/err")
  RC=$?
}

lexrepo "$H/work/group/clone-b"         # two levels under a root
lexrepo "$H/work/clone-a"               # one level
lexrepo "$H/Projects/clone-d"
lexrepo "$H/work/kept"; printf '#!/bin/sh\necho mine\n' > "$H/work/kept/.git/hooks/pre-commit"; chmod +x "$H/work/kept/.git/hooks/pre-commit"
cp "$H/work/kept/.git/hooks/pre-commit" "$T/kept.orig"
lexrepo "$H/work/hp"; git -C "$H/work/hp" config core.hooksPath .githooks
lexrepo "$H/Projects/a/b/main-e"; g -C "$H/Projects/a/b/main-e" worktree add -q -b wtb "$H/work/wt-c"   # main clone 3 deep under a listed root
lexrepo "$T/elsewhere/main-x"; g -C "$T/elsewhere/main-x" worktree add -q -b wtx "$H/work/wt-x"   # main clone outside the start dir and every root
lexrepo "$T/start/clone-s"               # the lane's own start dir, outside every root
lexrepo "$H/other-root/clone-f"          # under a root that is not in the default list
lexrepo "$H/work/a/b/deep"               # three levels: outside the scan
mkdir -p "$H/work/app" && g -C "$H/work/app" init -q   # a repo that is not lexicon
lexrepo "$H/work/sep" --separate-git-dir "$T/sep.git"   # its git dir is not <checkout>/.git: a relative link would dangle
lexrepo "$H/work/half"; rm -f "$H/work/half/catalog/projects.yaml"   # the script but no catalog: not lexicon-shaped
lexrepo "$T/start2/clone-t"              # a lane started in a SUBDIR of a clone
mkdir -p "$H/work/nogit/hooks" "$H/work/nogit/catalog"; cp "$H/work/clone-a/hooks/lexicon-validate-precommit.sh" "$H/work/nogit/hooks/"; : > "$H/work/nogit/catalog/projects.yaml"

# 1 the first launch: installs where it should, leaves the rest alone
ROOTS="$H/work $H/Projects" go "$T/start/clone-s"
[ "$RC" = 0 ] && [ "$OUT" = "%41" ] && ok "launch rc 0, stdout only the pane id" || bad "rc=$RC out=[$OUT] err=$(cat "$T/err")"
for r in "$H/work/group/clone-b" "$H/work/clone-a" "$H/Projects/clone-d" "$T/start/clone-s"; do
  installed "$r" && ok "installed ($WANT): ${r#"$T"/}" || bad "not installed: ${r#"$T"/} [$(ls -l "$r/.git/hooks/pre-commit" 2>&1)]"
done
installed "$H/Projects/a/b/main-e" && ok "a worktree under a root, its main clone under a listed root: installed in the common hooks dir" || bad "worktree common dir [$(ls -l "$H/Projects/a/b/main-e/.git/hooks/pre-commit" 2>&1)]"
[ ! -e "$T/elsewhere/main-x/.git/hooks/pre-commit" ] && [ ! -L "$T/elsewhere/main-x/.git/hooks/pre-commit" ] && ok "a worktree under a root, its main clone outside the start dir and every root: no link there" || bad "worktree wrote into an unlisted main clone [$(ls -l "$T/elsewhere/main-x/.git/hooks/pre-commit" 2>&1)]"
grep -q "worktree.*work/wt-x.*left out" "$T/err" && ok "... and reported" || bad "unlisted main clone not reported [$(cat "$T/err")]"
cmp -s "$H/work/kept/.git/hooks/pre-commit" "$T/kept.orig" && [ ! -L "$H/work/kept/.git/hooks/pre-commit" ] && ok "an existing pre-commit is kept byte for byte" || bad "existing pre-commit changed"
grep -q "kept.*work/kept" "$T/err" && ok "... and reported" || bad "kept not reported [$(cat "$T/err")]"
[ ! -e "$H/work/hp/.git/hooks/pre-commit" ] && [ ! -e "$H/work/hp/.githooks/pre-commit" ] && ok "core.hooksPath set: nothing written" || bad "hooksPath repo touched"
grep -q "core.hooksPath.*work/hp" "$T/err" && ok "... and reported" || bad "hooksPath not reported [$(cat "$T/err")]"
for r in "$H/work/a/b/deep" "$H/work/app"; do [ ! -e "$r/.git/hooks/pre-commit" ] && ok "untouched: ${r#"$H"/}" || bad "touched: $r"; done
[ ! -e "$H/work/nogit/.git" ] && ok "a lexicon-shaped dir that is not a git checkout: untouched" || bad "nogit touched"
[ ! -e "$T/sep.git/hooks/pre-commit" ] && grep -q "left out" <<<"$(grep 'work/sep' "$T/err")" && ok "a separate git dir: nothing written, reported" || bad "sep [$(ls "$T/sep.git/hooks" 2>&1 | tr '\n' ' ') $(cat "$T/err")]"
[ ! -e "$H/work/half/.git/hooks/pre-commit" ] && ! grep -q 'work/half' "$T/err" && ok "the script without catalog/projects.yaml: untouched, silent" || bad "half touched"
[ "$(grep -c 'installed' "$T/err")" = 5 ] && ok "one stderr note per install (5)" || bad "install notes: $(grep -c installed "$T/err") [$(cat "$T/err")]"

# 2 the installed hook is the one git runs: a failing validate refuses the commit, a passing one lets it through
echo x >> "$H/work/clone-a/catalog/projects.yaml"
FAKE_VALIDATE=1 git -C "$H/work/clone-a" -c user.name=t -c user.email=t@example.invalid commit -qam two > "$T/c1" 2>&1; c1=$?
FAKE_VALIDATE=0 git -C "$H/work/clone-a" -c user.name=t -c user.email=t@example.invalid commit -qam two > "$T/c2" 2>&1; c2=$?
[ "$c1" != 0 ] && grep -q "fake lexicon validate ran" "$T/c1" && [ "$c2" = 0 ] && ok "git runs it: a failing validate refuses the commit, a passing one commits" || bad "hook not run [c1=$c1 c2=$c2 $(cat "$T/c1")]"
echo y >> "$H/work/wt-c/catalog/projects.yaml"
FAKE_VALIDATE=1 git -C "$H/work/wt-c" -c user.name=t -c user.email=t@example.invalid commit -qam wt > "$T/c3" 2>&1; c3=$?
[ "$c3" != 0 ] && grep -q "fake lexicon validate ran" "$T/c3" && ok "a commit in the worktree runs it too" || bad "worktree commit [c3=$c3]"

# 3 idempotent: a second launch changes nothing and says nothing new about installs
ROOTS="$H/work $H/Projects" go "$T/start/clone-s"
[ "$RC" = 0 ] && ! grep -q 'installed' "$T/err" && installed "$H/work/clone-a" && ok "a second launch: nothing installed again, links unchanged" || bad "second launch [rc=$RC $(cat "$T/err")]"
grep -q "kept.*work/kept" "$T/err" && ok "... the kept pre-commit is reported again (the state is still worth seeing)" || bad "kept not re-reported"
[ "$(grep -c '^lane-launch-lib: kept' "$T/err")" = 1 ] && ok "... and the links it made itself are not reported as someone else's" || bad "own links reported [$(cat "$T/err")]"

# 4 a failure to install never fails the launch
lexrepo "$H/work/ro"; chmod 555 "$H/work/ro/.git/hooks"
ROOTS="$H/work $H/Projects" go "$T/start/clone-s"
[ "$RC" = 0 ] && [ "$OUT" = "%41" ] && ok "an unwritable hooks dir: launch rc 0, stdout the pane id" || bad "ro [rc=$RC out=$OUT]"
grep -q "could not install.*work/ro" "$T/err" && ok "... with one note naming it" || bad "ro not reported [$(cat "$T/err")]"
chmod 755 "$H/work/ro/.git/hooks"

# 5 a launch that failed installs nothing
lexrepo "$H/work/late"; : > "$T/new.fail"
ROOTS="$H/work $H/Projects" go "$T/start/clone-s"
[ "$RC" != 0 ] && [ ! -e "$H/work/late/.git/hooks/pre-commit" ] && ok "new-session failed: nothing installed, launch's rc kept" || bad "failed launch installed [rc=$RC]"
rm -f "$T/new.fail"

# 6 a start dir inside a clone (a subdir) installs at that clone's top; a non-lexicon repo as start dir is untouched
mkdir -p "$T/start2/clone-t/go/sub"; go "$T/start2/clone-t/go/sub"
installed "$T/start2/clone-t" && ok "started in a subdir: installed at the clone's top" || bad "subdir start [$(cat "$T/err")]"
go "$H/work/app"; [ "$RC" = 0 ] && [ ! -e "$H/work/app/.git/hooks/pre-commit" ] && ok "a non-lexicon repo as start dir: untouched" || bad "app start touched"

# 7 a root the launcher was not given: untouched, reached when LANE_LEXICON_ROOTS names it (and then only the listed
#   roots are scanned)
[ ! -e "$H/other-root/clone-f/.git/hooks/pre-commit" ] && ok "a clone under a root the launcher was not given: untouched" || bad "other-root touched unlisted"
lexrepo "$H/work/clone-g"
mkdir -p "$T/plain-nogit"; ROOTS="$H/other-root" go "$T/plain-nogit"
installed "$H/other-root/clone-f" && [ ! -e "$H/work/clone-g/.git/hooks/pre-commit" ] && ok "LANE_LEXICON_ROOTS names the only roots scanned" || bad "roots override [$(cat "$T/err")]"

# 8 a start dir that is not a git checkout at all is fine
mkdir -p "$T/plain"; go "$T/plain"
[ "$RC" = 0 ] && [ "$OUT" = "%41" ] && ok "a plain start dir: rc 0" || bad "plain start [rc=$RC]"

# 9 every other suite, perturb or probe that can reach launch() (it names lane-launch-lib.sh, lane-launch.sh or
#   lane-relaunch.sh) runs with LANE_LEXICON_ROOTS exported EMPTY, so the hook looks at no root of the real HOME even
#   when the caller's environment sets roots: run outside tests/run.sh (whose HOME is private) such a suite once linked
#   pre-commit hooks into the host's real lexicon clones (main's test-lane-session-key.sh, 2026-12-27, before section
#   10's scoping)
miss=""
for f in "$ROOT"/tests/*.sh; do
  [ "$f" = "$ROOT/tests/test-lane-lexicon-hook.sh" ] && continue
  grep -qE 'lane-launch-lib\.sh|lane-launch\.sh|lane-relaunch\.sh' "$f" || continue
  grep -qx 'export LANE_LEXICON_ROOTS=   # launch() looks at no lexicon clone of the real HOME (test-lane-lexicon-hook.sh 9)' "$f" || miss="$miss ${f##*/}"
done
[ -z "$miss" ] && ok "every suite that can reach launch() exports LANE_LEXICON_ROOTS empty" || bad "suites that can reach launch() without LANE_LEXICON_ROOTS emptied:$miss"

# 10 LANE_LEXICON_ROOTS unset: the installer is scoped to the lane's own clone (Sen 2026-12-27). Lexicon clones under
#    HOME/work and HOME/Projects (one and two levels down) get no link; the lane's own start dir, a lexicon clone, does
lexrepo "$H/work/own-u"; lexrepo "$H/work/grp/own-w"; lexrepo "$H/Projects/own-v"; lexrepo "$T/own/clone-o"
go "$T/own/clone-o"
[ "$RC" = 0 ] && installed "$T/own/clone-o" && ok "roots unset: the lane's own clone gets the hook" || bad "roots unset: own clone [rc=$RC $(cat "$T/err")]"
for r in "$H/work/own-u" "$H/work/grp/own-w" "$H/Projects/own-v"; do
  [ ! -e "$r/.git/hooks/pre-commit" ] && [ ! -L "$r/.git/hooks/pre-commit" ] && ok "roots unset: no link in ${r#"$H"/}" || bad "roots unset: linked into ${r#"$H"/} [$(ls -l "$r/.git/hooks/pre-commit" 2>&1)]"
done
grep -q 'own-[uvw]' "$T/err" && bad "roots unset: a note names a clone outside the start dir [$(cat "$T/err")]" || ok "roots unset: no note about any other clone"

# 11 a lane started in a git WORKTREE whose main clone lies outside the start dir (the Oracle's W1, 2026-12-27): the
#    hooks dir git reads is the main clone's, another clone, so nothing is linked and a note says why; when the main
#    clone is the start dir or under it, the worktree still installs there
lexrepo "$H/Projects/lexmain"; g -C "$H/Projects/lexmain" worktree add -q -b lane "$T/srv/wt/lex-lane"
go "$T/srv/wt/lex-lane"
[ "$RC" = 0 ] && [ ! -e "$H/Projects/lexmain/.git/hooks/pre-commit" ] && [ ! -L "$H/Projects/lexmain/.git/hooks/pre-commit" ] && ok "started in a worktree: no link in its main clone" || bad "worktree start linked the main clone [rc=$RC $(ls -l "$H/Projects/lexmain/.git/hooks/pre-commit" 2>&1)]"
grep -q "worktree.*srv/wt/lex-lane.*left out" "$T/err" && ok "... and reported" || bad "worktree start not reported [$(cat "$T/err")]"
lexrepo "$T/sib/lane-main"; g -C "$T/sib/lane-main" worktree add -q -b sib "$T/sib/lane"   # the main clone's path starts with the start dir's name
go "$T/sib/lane"
[ ! -e "$T/sib/lane-main/.git/hooks/pre-commit" ] && [ ! -L "$T/sib/lane-main/.git/hooks/pre-commit" ] && ok "a main clone whose path only shares the start dir's prefix is not under it: no link" || bad "sibling main clone linked [$(cat "$T/err")]"
mkdir -p "$T/nest/r"; lexrepo "$T/nest/m"; g -C "$T/nest/m" worktree add -q -b nested "$T/nest/r/wt"
ROOTS="$T/nest/r" go "$T/nest"
installed "$T/nest/m" && ok "a worktree whose main clone is under the start dir: installed there" || bad "nested main clone [$(cat "$T/err")]"

# 12 LANE_LEXICON_ROOTS is a blank-separated list of literal paths: a glob character is not expanded (a root names one
#    dir), so a root with * reaches only the dir of that exact name (spaces separate roots; ~ is not expanded)
lexrepo "$H/lit*/clone-l"; lexrepo "$H/lit-x/clone-x"
ROOTS="$H/lit*" go "$T/plain-nogit"
installed "$H/lit*/clone-l" && ok "a root with a glob character: the dir of that exact name is scanned" || bad "literal glob-named root [$(cat "$T/err")]"
[ ! -e "$H/lit-x/clone-x/.git/hooks/pre-commit" ] && [ ! -L "$H/lit-x/clone-x/.git/hooks/pre-commit" ] && ok "... and it is not expanded into other dirs" || bad "a root with a glob character expanded into lit-x [$(cat "$T/err")]"

echo "test-lane-lexicon-hook: $pass passed, $fail failed"
[ "$fail" = 0 ]
