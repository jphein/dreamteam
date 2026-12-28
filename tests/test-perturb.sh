#!/usr/bin/env bash
# dreamteam — tests/test-perturb.sh: scripts/perturb.sh, one mutation by hand without losing uncommitted work.
#
# Friction row 2026-12-20 03:03: a file was perturbed with sed and put back with `git checkout --`; its own uncommitted fix
# went with it. Pins: a dirty tree is refused before anything is written or run; the test must be green first; a mutation
# that changes nothing is refused; only a real red counts; the file is back at HEAD after red, green, a signal, a closed
# pipe, and a test that edits or commits it.
#
# Run standalone:  bash tests/test-perturb.sh        PERTURB_SCRIPT=<copy> runs it against a copy (tests/perturb-perturb.sh).
set -uo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
S="${PERTURB_SCRIPT:-$ROOT/scripts/perturb.sh}"
TMP="$(mktemp -d "${XDG_RUNTIME_DIR:-$HOME/.cache}/test-perturb.XXXXXX")" || exit 2; trap 'rm -rf -- "$TMP"' EXIT
export GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_SYSTEM=/dev/null XDG_CACHE_HOME="$TMP/cache"   # a killed run leaves its scratch here
export GIT_AUTHOR_NAME=t GIT_AUTHOR_EMAIL=t@example.invalid GIT_COMMITTER_NAME=t GIT_COMMITTER_EMAIL=t@example.invalid
PASS=0; FAIL=0
pass() { echo "PASS: $1"; PASS=$((PASS + 1)); }
fail() { echo "FAIL: $1"; FAIL=$((FAIL + 1)); }
is() { if [ "$2" = "$3" ]; then pass "$1"; else fail "$1 (got '$2', wanted '$3')"; fi; }
has() { if [[ "$2" == *"$3"* ]]; then pass "$1"; else fail "$1 (no '$3' in: ${2:0:200})"; fi; }

W="$TMP/w"
fresh() {   # a one-commit repo: rule.sh says yes, test.sh wants yes and logs each run outside the tree
  rm -rf -- "$W" "$TMP/runs"; mkdir -p "$W/sub"; : > "$TMP/runs"
  printf '#!/bin/sh\necho yes\n' > "$W/rule.sh"; chmod 755 "$W/rule.sh"
  printf 'keep\n' > "$W/other.txt"; printf 'x\n' > "$W/sub/a b.txt"; ln -s rule.sh "$W/link.sh"
  printf 'cat rule.sh >> "%s/runs"\n[ "$(sh rule.sh)" = yes ]\n' "$TMP" > "$W/test.sh"
  git -C "$W" init -q -b main && git -C "$W" add rule.sh other.txt "sub/a b.txt" link.sh test.sh && git -C "$W" commit -qm base
}
runs() { grep -c echo "$TMP/runs"; }
p() { out=$(timeout 60 bash "$S" "$@" 2>&1); rc=$?; }
clean() { is "$1: the tree is clean and the file is HEAD's" "$(git -C "$W" status --porcelain)$(git -C "$W" show HEAD:rule.sh | cmp - "$W/rule.sh" 2>&1)" ""; }

# --- the two verdicts
fresh; p "$W" rule.sh 's/yes/no/' -- sh test.sh
is "a caught mutation is rc 0" "$rc" 0; has "and says RED" "$out" "RED"; clean "after red"
is "the test ran twice: once clean, once mutated" "$(grep echo "$TMP/runs" | tr '\n' ,)" "echo yes,echo no,"
[ -x "$W/rule.sh" ] && pass "the file is still executable" || fail "the file lost its exec bit"
fresh; p "$W" rule.sh 's/echo/echo  /' -- sh test.sh
is "a mutation nobody catches is rc 1" "$rc" 1; has "and says STILL GREEN" "$out" "STILL GREEN"; clean "after green"
fresh; p "$W" 'sub/a b.txt' 's/x/y/' -- grep -q x 'sub/a b.txt'
is "a path with a space, and the test's own words kept whole" "$rc" 0
fresh; p "$W" rule.sh 's/yes/no/' -- sh -c 'sh test.sh || { echo "WHY: rule said no"; exit 1; }'
has "the mutant's own output is shown" "$out" "WHY: rule said no"

# --- a dirty tree is refused, nothing written, nothing run
dirty() {   # $1 = name; the tree was dirtied by the caller
  local before after; before=$(cd "$W" && cat rule.sh other.txt; git -C "$W" status --porcelain)
  p "$W" rule.sh 's/yes/no/' -- sh test.sh
  after=$(cd "$W" && cat rule.sh other.txt; git -C "$W" status --porcelain)
  is "$1: refused" "$rc" 22; is "$1: every byte still there" "$after" "$before"; is "$1: the test never ran" "$(runs)" 0
}
fresh; echo '# my uncommitted fix' >> "$W/rule.sh"; dirty "uncommitted fix in the file"; has "the refusal names the file" "$out" "rule.sh"
fresh; echo '# staged' >> "$W/rule.sh"; git -C "$W" add rule.sh; dirty "staged fix in the file"
fresh; echo more >> "$W/other.txt"; dirty "uncommitted edit in another file"
fresh; git -C "$W" update-index --assume-unchanged rule.sh; echo '# hidden' >> "$W/rule.sh"; dirty "edit hidden by assume-unchanged"
fresh; echo new > "$W/notes.txt"; p "$W" rule.sh 's/yes/no/' -- sh test.sh
is "CONTROL: an untracked file is at no risk and does not refuse" "$rc" 0; is "and it is still there" "$(cat "$W/notes.txt")" new

# --- a red that would prove nothing
fresh; p "$W" rule.sh 's/yes/no/' -- false
is "a test that is red before the mutation is rc 3" "$rc" 3; clean "baseline red"
fresh; p "$W" rule.sh 's/absent/no/' -- sh test.sh
is "a sed that changes nothing is refused" "$rc" 22; has "and says NOT APPLIED" "$out" "NOT APPLIED"
for code in 124 126 127 137; do
  fresh; p "$W" rule.sh 's/yes/no/' -- sh -c "grep -q yes rule.sh || exit $code"
  is "a mutated run ending in $code is not a red" "$rc" 6; clean "inconclusive $code"
done
# the real tree reached through a path the arguments do not spell (an env var): caught by the tree checks
fresh; REAL=$W p "$W" rule.sh 's/yes/no/' -- sh -c 'echo junk >> "$REAL/other.txt"'
is "a test that writes the REAL tree by its path is refused before the mutation" "$rc" 22; git -C "$W" checkout -q -- other.txt
fresh; REAL=$W p "$W" rule.sh 's/yes/no/' -- sh -c 'grep -q yes rule.sh || { git -C "$REAL" commit -q --allow-empty -m oops; exit 1; }'
is "a test that moves the REAL tree's HEAD by its path is rc 5" "$rc" 5; has "and says so" "$out" "HEAD moved"
fresh; p "$W" rule.sh 's/yes/no/' -- sh -c 'echo junk >> other.txt'
is "a test that dirties the tree by itself is refused before the mutation" "$rc" 22
is "and the file was never mutated" "$(cat "$W/rule.sh")" "$(git -C "$W" show HEAD:rule.sh)"

# --- bad arguments
fresh
p "$W" rule.sh 's/yes/no/'; is "no test command" "$rc" 22
p "$W" rule.sh 's/yes/no/' --; is "an empty test command" "$rc" 22
p "$W" rule.sh 's/yes/no/' sh test.sh; is "a command without --" "$rc" 22
p "$W/sub" 'a b.txt' 's/x/y/' -- true; is "not the top of a worktree" "$rc" 22; has "and says why" "$out" "not the top"
p "$TMP" rule.sh 's/yes/no/' -- true; is "not a git tree" "$rc" 22
p "$W" nope.sh 's/yes/no/' -- true; is "a file that is not there" "$rc" 22
p "$W" 'rule*' 's/yes/no/' -- true; is "a glob is not a file name" "$rc" 22
p "$W" link.sh 's/yes/no/' -- true; is "a symlink" "$rc" 22; has "and says why" "$out" "not a regular file"
echo u > "$W/untracked.sh"; p "$W" untracked.sh 's/u/v/' -- true; is "an untracked file (HEAD cannot give it back)" "$rc" 22; has "and says why" "$out" "not a tracked file"; rm -f "$W/untracked.sh"
p "$W" rule.sh 's/yes/no/;w stolen.txt' -- sh test.sh; is "a sed that writes a file" "$rc" 22
[ ! -e "$W/stolen.txt" ] && [ ! -e stolen.txt ] && pass "and it wrote none" || fail "sed's w command wrote a file"
clean "after every refusal"

# --- the file comes back whatever happens
fresh; p "$W" rule.sh 's/yes/no/' -- sh -c 'grep -q yes rule.sh || { echo "# more" >> rule.sh; chmod 600 rule.sh; exit 1; }'
is "a test that edits the mutated file" "$rc" 0; clean "edited by the test"
[ -x "$W/rule.sh" ] && pass "its exec bit is back" || fail "the exec bit the test took is gone"
fresh; base=$(git -C "$W" rev-parse HEAD)
p "$W" rule.sh 's/yes/no/' -- sh -c 'grep -q yes rule.sh || { git commit -qam oops; exit 1; }'
is "a test that commits the mutation: rc 5, never a quiet red" "$rc" 5
is "and the file is the starting commit's" "$(cat "$W/rule.sh")" "$(git -C "$W" show "$base:rule.sh")"
fresh; p "$W" rule.sh 's/yes/no/' -- sh -c 'grep -q yes rule.sh || { git commit -q --allow-empty -m oops; exit 1; }'
is "a test that only moves HEAD is seen too" "$rc" 5; has "and says so" "$out" "HEAD moved"
fresh; mkdir -p "$W/.git/hooks"; printf '#!/bin/sh\necho ran >> "%s/hook"\n' "$TMP" > "$W/.git/hooks/post-checkout"; chmod 755 "$W/.git/hooks/post-checkout"
p "$W" rule.sh 's/yes/no/' -- sh test.sh; [ ! -e "$TMP/hook" ] && pass "the restore runs no post-checkout hook" || fail "a post-checkout hook ran"
fresh; ( cd "$W" && GIT_DIR="$TMP/elsewhere" GIT_INDEX_FILE="$TMP/idx" timeout 60 bash "$S" "$W" rule.sh 's/yes/no/' -- sh test.sh ) >/dev/null 2>&1
is "GIT_DIR and GIT_INDEX_FILE from a caller are not used" "$?" 0; clean "with GIT_* set"

for sig in TERM INT HUP; do
  fresh; rm -f "$TMP/child"
  # a background job starts with INT ignored, and bash cannot undo that: python can
  python3 -I -c 'import os,signal,sys; signal.signal(signal.SIGINT, signal.SIG_DFL); os.execvp("bash", ["bash"] + sys.argv[1:])' "$S" "$W" rule.sh 's/yes/no/' -- sh -c "grep -q yes rule.sh || { sleep 300 & echo \$! > '$TMP/child'; wait; }" > "$TMP/sig.out" 2>&1 &
  pid=$!
  for _ in $(seq 200); do [ -s "$TMP/child" ] && break; sleep 0.05; done
  [ -s "$TMP/child" ] && pass "$sig: (the mutated run was under way)" || fail "$sig: the mutated run never started: this case tests nothing"
  is "$sig: the real file is HEAD's while the mutated run goes on (Oracle #771 row 1)" "$(cat "$W/rule.sh")" "$(git -C "$W" show HEAD:rule.sh)"
  python3 -I -c 'import os,signal,sys; os.kill(int(sys.argv[1]), getattr(signal, "SIG"+sys.argv[2]))' "$pid" "$sig"
  for _ in $(seq 200); do kill -0 "$pid" 2>/dev/null || break; sleep 0.05; done
  if kill -0 "$pid" 2>/dev/null; then fail "$sig: still running 10 s later"; kill -9 "$pid"; fi
  wait "$pid"; src=$?
  [ "$src" -gt 128 ] && pass "$sig: ends with a signal status ($src)" || fail "$sig: rc $src"
  clean "$sig"
  child=$(cat "$TMP/child" 2>/dev/null); sleep 0.1
  if [ -n "$child" ] && kill -0 "$child" 2>/dev/null; then fail "$sig: the test's own child lives on"; kill "$child"; else pass "$sig: the test's child is gone too"; fi
done
fresh; timeout 60 bash "$S" "$W" rule.sh 's/yes/no/' -- sh -c 'seq 20000; sh test.sh' 2>&1 | true
clean "output piped into a reader that left"

# --- Oracle #771 row 1: nothing uncatchable may leave the mutation in the real tree (SIGKILL, the OOM killer, timeout -k)
fresh; rm -f "$TMP/child"
setsid bash "$S" "$W" rule.sh 's/yes/no/' -- sh -c "grep -q yes rule.sh || { echo \$\$ > '$TMP/child'; sleep 300; }" > "$TMP/kill.out" 2>&1 &
pid=$!
for _ in $(seq 200); do [ -s "$TMP/child" ] && break; sleep 0.05; done
[ -s "$TMP/child" ] && pass "KILL: (the mutated run was under way)" || fail "KILL: the mutated run never started: this case tests nothing"
kill -KILL -- "-$pid" 2>/dev/null; wait "$pid" 2>/dev/null
clean "KILL of the whole group mid-run"
# the test runs in its own process group, so it lives on as an orphan: its leftover is kept while it runs (r3 row 4b)
p "$W" rule.sh 's/yes/no/' -- sh test.sh
is "KILL: while the orphaned test runs, the next run keeps its worktree" "$(git -C "$W" worktree list --porcelain | grep -c '^worktree ')" 2
kill -KILL -- "-$(cat "$TMP/child")" 2>/dev/null; sleep 0.2
p "$W" rule.sh 's/yes/no/' -- sh test.sh
is "KILL: the next run is not refused and catches the mutation" "$rc" 0
# Oracle #771 r2 row 2: the KILLed run's throwaway worktree (holding the mutation) is gone after the next run
is "KILL: the next run removes the killed run's worktree entry" "$(git -C "$W" worktree list --porcelain | grep -c '^worktree ')" 1
is "KILL: and its scratch dir" "$(find "$TMP/cache" -maxdepth 1 -name 'perturb.*' | wc -l)" 0
# a live run's scratch is never taken: a dir whose owner pid is alive stays
fresh; rm -f "$TMP/child"
setsid bash "$S" "$W" rule.sh 's/yes/no/' -- sh -c "grep -q yes rule.sh || { echo \$\$ > '$TMP/child'; sleep 300; }" > "$TMP/live.out" 2>&1 &
pid=$!
for _ in $(seq 200); do [ -s "$TMP/child" ] && break; sleep 0.05; done
p "$W" rule.sh 's/yes/no/' -- sh test.sh
is "a second run beside a live one still catches its mutation" "$rc" 0
is "and the live run's worktree is still there" "$(git -C "$W" worktree list --porcelain | grep -c '^worktree ')" 2
kill -TERM -- "-$pid" 2>/dev/null; wait "$pid" 2>/dev/null
is "the live run cleans up after itself" "$(find "$TMP/cache" -maxdepth 1 -name 'perturb.*' | wc -l)" 0

# --- Oracle #771 row 4: an errexit inherited through SHELLOPTS must not turn a red into rc 1 (STILL GREEN)
fresh; out=$(env SHELLOPTS=errexit timeout 60 bash "$S" "$W" rule.sh 's/yes/no/' -- sh test.sh 2>&1); rc=$?
is "SHELLOPTS=errexit: a caught mutation is still rc 0" "$rc" 0; has "and says RED" "$out" "RED"; clean "under SHELLOPTS=errexit"

# --- inputs git ignores (a venv, an .env) are there for the test
fresh; printf 'cfg\n' > "$W/local.cfg"; printf 'local.cfg\n' > "$W/.gitignore"; git -C "$W" add .gitignore; git -C "$W" commit -qm ignore
p "$W" rule.sh 's/yes/no/' -- sh -c '[ -f local.cfg ] && sh test.sh'
is "an ignored input the test reads is there: a red, not a baseline failure" "$rc" 0; is "and it is still there" "$(cat "$W/local.cfg")" cfg

# --- Oracle #771 r2 row 1: an ignored path is LINKED, so the mutated run's writes there reach the real copy; say so
fresh; mkdir -p "$W/out"; printf 'out/\n' > "$W/.gitignore"; git -C "$W" add .gitignore; git -C "$W" commit -qm ignore
p "$W" rule.sh 's/yes/no/' -- sh -c 'sh rule.sh > out/r; sh test.sh'
is "a test that writes an ignored dir: still a red" "$rc" 0
has "and a NOTE names the real path it wrote" "$out" "out/r"
has "and says it was not undone" "$out" "not undone"
[[ "$out" == *"never written"* ]] && fail "the RED line still claims 'never written'" || pass "no 'never written' claim"
fresh; p "$W" rule.sh 's/yes/no/' -- sh test.sh
[[ "$out" == *NOTE* ]] && fail "a NOTE with no ignored write" || pass "CONTROL: no NOTE when nothing ignored was written"

# --- Oracle #771 r2 row 3: a test argument that names the real tree by its absolute path would test the unmutated tree
fresh; p "$W" rule.sh 's/yes/no/' -- sh "$W/test.sh"
is "an absolute path into the real tree is refused, never a false STILL GREEN" "$rc" 22; has "and says why" "$out" "absolute path"
is "and the test never ran" "$(runs)" 0
fresh; p "$W" rule.sh 's/yes/no/' -- sh -c "cd '$W' && sh test.sh"
is "the real tree named inside a word is refused too" "$rc" 22
fresh; p "$W/" rule.sh 's/yes/no/' -- sh "$W/test.sh"
is "a trailing slash on the worktree does not hide it" "$rc" 22
fresh; ln -sfn "$W" "$TMP/wl"; p "$TMP/wl" rule.sh 's/yes/no/' -- sh "$TMP/wl/test.sh"
is "the worktree named through a symlink is refused under that spelling too" "$rc" 22; rm -f "$TMP/wl"
mkdir -p "$TMP/w-other"; fresh; p "$W" rule.sh 's/yes/no/' -- sh -c "ls '$TMP/w-other' >/dev/null; sh test.sh"
is "CONTROL: a sibling dir whose name starts like the worktree is not refused" "$rc" 0

# --- Oracle #771 r3 row 1: a RELATIVE worktree spelling is not a path to refuse ('.' or a dir named like the repo)
fresh; out=$(cd "$W" && timeout 60 bash "$S" . rule.sh 's/yes/no/' -- sh ./test.sh 2>&1); rc=$?
is "worktree '.' with a test './test.sh': a red, not refused" "$rc" 0
fresh; out=$(cd "$TMP" && timeout 60 bash "$S" w rule.sh 's/yes/no/' -- sh -c 'ls w/ 2>/dev/null; sh test.sh' 2>&1); rc=$?
is "worktree 'w' and a test naming a w/ dir inside it: a red, not refused" "$rc" 0
fresh; out=$(cd "$TMP" && timeout 60 bash "$S" "$TMP/w" rule.sh 's/yes/no/' -- sh -c 'ls w/ 2>/dev/null; sh test.sh' 2>&1); rc=$?
is "CONTROL: the same test with an absolute worktree is a red too" "$rc" 0
# r4 row 2: '.' from a cwd reached through a symlink, and a test naming the tree by that symlink spelling
fresh; ln -sfn "$W" "$TMP/L"; out=$(cd "$TMP/L" && timeout 60 bash "$S" . rule.sh 's/yes/no/' -- sh "$TMP/L/test.sh" 2>&1); rc=$?
is "worktree '.' from a symlinked cwd, test named through that symlink: refused, never a false STILL GREEN" "$rc" 22; rm -f "$TMP/L"

# --- Oracle #771 r3 row 3: writes through a SYMLINKED ignored path are named too, and a long list says how many it left out
fresh; mkdir -p "$TMP/venv-real"; ln -s "$TMP/venv-real" "$W/.venv"; printf '.venv\n' > "$W/.gitignore"; git -C "$W" add .gitignore; git -C "$W" commit -qm ignore
p "$W" rule.sh 's/yes/no/' -- sh -c 'sh rule.sh > .venv/m; sh test.sh'
is "a test that writes through a symlinked .venv: still a red" "$rc" 0
has "and a NOTE names what it wrote there" "$out" ".venv/m"
rm -rf -- "$TMP/venv-real"
fresh; mkdir -p "$W/out"; printf 'out/\n' > "$W/.gitignore"; git -C "$W" add .gitignore; git -C "$W" commit -qm ignore
p "$W" rule.sh 's/yes/no/' -- sh -c 'for i in 1 2 3 4 5 6 7 8; do sh rule.sh > out/r$i; done; sh test.sh'
has "eight ignored writes: the NOTE says how many it did not list" "$out" "and 2 more"

# --- Oracle #771 r3 row 2: an editable install in a linked ignored path imports the REAL tree; say so before the runs
SP=.venv/lib/python3.12/site-packages   # where a real venv keeps its .pth files (depth 4; r4 row 4)
fresh; RW=$(cd "$W" && pwd -P); mkdir -p "$W/$SP"; printf '%s\n' "$RW" > "$W/$SP/_e.pth"
printf '.venv/\n' > "$W/.gitignore"; git -C "$W" add .gitignore; git -C "$W" commit -qm ignore
p "$W" rule.sh 's/yes/no/' -- sh -c 'd=$(cat .venv/lib/python3.12/site-packages/_e.pth); [ "$(sh "$d/rule.sh")" = yes ]'
is "a test that reaches the real tree through a .pth: green (the case the NOTE is for)" "$rc" 1
has "and a NOTE names the editable install" "$out" "_e.pth"
has "and says the green may be false" "$out" "may be false"
fresh; mkdir -p "$W/.venv/lib"; printf '/usr/lib/elsewhere\n' > "$W/.venv/lib/_e.pth"
printf '.venv/\n' > "$W/.gitignore"; git -C "$W" add .gitignore; git -C "$W" commit -qm ignore
p "$W" rule.sh 's/yes/no/' -- sh test.sh
[[ "$out" == *editable* ]] && fail "an editable NOTE for a .pth naming another tree" || pass "CONTROL: no editable NOTE for a .pth elsewhere"
# r4 row 3: a setuptools finder (no .pth line), a symlink spelling of the real tree, and a sibling whose name starts like it
fresh; RW=$(cd "$W" && pwd -P); mkdir -p "$W/$SP"; printf "MAPPING = {'pkg': '%s/src'}\n" "$RW" > "$W/$SP/__editable___pkg_finder.py"
printf '.venv/\n' > "$W/.gitignore"; git -C "$W" add .gitignore; git -C "$W" commit -qm ignore
p "$W" rule.sh 's/yes/no/' -- sh test.sh
has "an __editable__ finder naming the real tree gets the NOTE" "$out" "__editable___pkg_finder.py"
fresh; ln -sfn "$W" "$TMP/wlink"; mkdir -p "$W/$SP"; printf '%s/src\n' "$TMP/wlink" > "$W/$SP/_e.pth"
printf '.venv/\n' > "$W/.gitignore"; git -C "$W" add .gitignore; git -C "$W" commit -qm ignore
p "$W" rule.sh 's/yes/no/' -- sh test.sh
has "a .pth naming the real tree through a symlink gets the NOTE" "$out" "_e.pth"; rm -f "$TMP/wlink"
fresh; mkdir -p "$TMP/w-other/src" "$W/$SP"; printf '%s/src\n' "$TMP/w-other" > "$W/$SP/_e.pth"
printf '.venv/\n' > "$W/.gitignore"; git -C "$W" add .gitignore; git -C "$W" commit -qm ignore
p "$W" rule.sh 's/yes/no/' -- sh test.sh
[[ "$out" == *editable* ]] && fail "an editable NOTE for a sibling whose name starts like the worktree" || pass "CONTROL: no editable NOTE for a sibling w-other"

# --- Oracle #771 r3 row 4: a leftover is taken only when its owner AND its test are surely gone
leftover() {   # $1 = what goes in the pid file, $2 = the child pid or empty; makes a registered leftover in the cache
  local d="$TMP/cache/perturb.zzzzzz"; mkdir -p "$d"; git -C "$W" worktree add -q --detach "$d/wt" HEAD 2>/dev/null
  printf '%s\n' "$1" > "$d/pid"; [ -z "$2" ] || printf '%s\n' "$2" > "$d/child"
}
kept() { [ -d "$TMP/cache/perturb.zzzzzz/wt" ] && pass "$1" || fail "$1 (taken)"; git -C "$W" worktree remove --force "$TMP/cache/perturb.zzzzzz/wt" 2>/dev/null; rm -rf -- "$TMP/cache/perturb.zzzzzz"; }
sh -c 'exit 0' & dead=$!; wait "$dead"
fresh; leftover abc ""; p "$W" rule.sh 's/yes/no/' -- sh test.sh; kept "a pid file that is not a number: kept"
if [ "$(id -u)" != 0 ]; then
  fresh; leftover 1 ""; p "$W" rule.sh 's/yes/no/' -- sh test.sh; kept "an owner pid this uid may not signal (EPERM) is alive: kept"
fi
sleep 300 & live=$!
fresh; leftover "$dead" "$live"; p "$W" rule.sh 's/yes/no/' -- sh test.sh; kept "owner gone but its test still running: kept"
kill "$live" 2>/dev/null; wait "$live" 2>/dev/null
fresh; leftover "$dead" "$dead"; p "$W" rule.sh 's/yes/no/' -- sh test.sh
[ -d "$TMP/cache/perturb.zzzzzz" ] && fail "owner and test both gone: still kept" || pass "CONTROL: owner and test both gone: taken"
rm -rf -- "$TMP/cache/perturb.zzzzzz"

# --- stale bytecode (friction row 2026-12-14 22:50)
fresh; p "$W" rule.sh 's/yes/no/' -- sh -c 'echo "$PYTHONDONTWRITEBYTECODE $PYTHONPYCACHEPREFIX" > "'"$TMP"'/env"; sh test.sh'
is "the test runs with the bytecode rule" "$(cat "$TMP/env")" "1 /dev/null/pyc"

echo "---"; echo "$PASS passed, $FAIL failed"; [ "$FAIL" -eq 0 ]
