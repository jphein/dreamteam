#!/usr/bin/env bash
# dreamteam tests — the testing log is one file per PR (Sen 2026-12-15 16:23: docs/TESTING-LOG.md conflicted on almost every PR that
# day, two PRs each appending to one file). Pins: the directory and its README exist; every other file in it is named
# YYYY-MM-DD-<slug>.md; the old log carries the FROZEN notice near its top; CLAUDE.md sends readers and writers to the directory.
# Not detected (stated in CLAUDE.md, "none yet"): an entry appended to the frozen log, which is exactly what a conflicting PR does.
set -uo pipefail
ROOT="${TESTING_LOG_ROOT:-$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)}"
PASS=0; FAIL=0
ok()  { PASS=$((PASS+1)); echo "PASS: $1"; }
bad() { FAIL=$((FAIL+1)); echo "FAIL: $1"; }
D="$ROOT/docs/testing-log"
[ -d "$D" ] && ok "docs/testing-log/ exists" || bad "docs/testing-log/ is missing"
[ -s "$D/README.md" ] && ok "its README exists and is not empty" || bad "docs/testing-log/README.md is missing or empty"
grep -q 'YYYY-MM-DD-<slug>.md' "$D/README.md" 2>/dev/null && ok "the README states the name rule" || bad "the README does not state the name rule"
badnames=$(find "$D" -mindepth 1 -maxdepth 1 ! -name README.md 2>/dev/null | while read -r f; do b=$(basename "$f"); [ -f "$f" ] && printf '%s' "$b" | grep -qE '^[0-9]{4}-[0-9]{2}-[0-9]{2}-[a-z0-9-]+\.md$' || echo "$b"; done)
[ -z "$badnames" ] && ok "every other entry is a file named YYYY-MM-DD-<slug>.md" || bad "entries with a bad name or not a file: $badnames"
head -n 12 "$ROOT/docs/TESTING-LOG.md" | grep -q 'FROZEN 2026-12-15' && ok "the old log carries the FROZEN notice near its top" || bad "the old log has no FROZEN notice"
grep -q 'docs/testing-log/' "$ROOT/CLAUDE.md" && ok "CLAUDE.md names the directory" || bad "CLAUDE.md does not name docs/testing-log/"
grep -q 'Add your suite.s entry as its own file' "$ROOT/CLAUDE.md" && ok "CLAUDE.md tells writers to add their own file" || bad "CLAUDE.md still tells writers to append to the old log"
# --- scripts/testing-log.sh: a fragment named from the branch, listed by date; two sibling branches each add one and both apply ---
T="$ROOT/scripts/testing-log.sh"
[ -x "$T" ] && ok "scripts/testing-log.sh exists and is executable" || bad "scripts/testing-log.sh is missing or not executable"
n=$("$T" name 'feat/Testing_Log: per-branch!' 2026-12-20 2>/dev/null)
[ "$n" = "2026-12-20-feat-testing-log-per-branch.md" ] && ok "name: a branch becomes YYYY-MM-DD-<slug>.md (slashes, case, punctuation folded)" || bad "name gave '$n'"
printf '%s' "$n" | grep -qE '^[0-9]{4}-[0-9]{2}-[0-9]{2}-[a-z0-9-]+\.md$' && ok "the made name passes the directory's name rule" || bad "the made name breaks the name rule"
"$T" name '///' 2026-12-20 >/dev/null 2>&1 && bad "name accepted a branch with no letters or digits" || ok "name refuses a branch with no slug (negative control)"
"$T" name 'x' 20261220 >/dev/null 2>&1 && bad "name accepted a bad date" || ok "name refuses a bad date"

W=$(mktemp -d); trap 'rm -rf -- "$W"' EXIT
export GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_SYSTEM=/dev/null GIT_AUTHOR_NAME=t GIT_AUTHOR_EMAIL=t@t GIT_COMMITTER_NAME=t GIT_COMMITTER_EMAIL=t@t
R="$W/repo"; mkdir -p "$R/docs/testing-log"
cp "$D/README.md" "$R/docs/testing-log/"; cp "$ROOT/docs/TESTING-LOG.md" "$R/docs/"
( cd "$R" && git init -q -b main && git add -A && git commit -qm base ) >/dev/null 2>&1
mkfrag() { # <branch> <date> <text>: a branch off the base whose one change is its own fragment
  ( cd "$R" && git checkout -q -b "$1" main && f=$(TESTING_LOG_ROOT="$R" "$T" name "$1" "$2") && printf -- '- **%s**\n' "$3" > "docs/testing-log/$f" && git add -A && git commit -qm "$1" ) >/dev/null 2>&1
}
mkfrag feat/alpha 2026-12-20 "alpha suite"
mkfrag fix/beta 2026-12-18 "beta suite"
( cd "$R" && git checkout -q main && git merge -q --no-edit feat/alpha && git merge -q --no-edit fix/beta ) >/dev/null 2>&1 \
  && ok "two sibling branches each add a fragment: both merge into main without conflict" || bad "sibling fragments conflicted"
( cd "$R" && git rev-list --max-parents=0 main > "$W/base" ) >/dev/null 2>&1
( cd "$R" && git format-patch -q --stdout "$(cat "$W/base")..feat/alpha" > "$W/a.patch" && git format-patch -q --stdout "$(cat "$W/base")..fix/beta" > "$W/b.patch" \
  && git checkout -q -b viapatch "$(cat "$W/base")" && git am -q "$W/a.patch" && git am -q "$W/b.patch" ) >/dev/null 2>&1 \
  && ok "both patches also apply in turn (git am) on the base" || bad "a fragment patch does not apply"
( cd "$R" && git checkout -q main ) >/dev/null 2>&1
{ [ -f "$R/docs/testing-log/2026-12-20-feat-alpha.md" ] && [ -f "$R/docs/testing-log/2026-12-18-fix-beta.md" ]; } && ok "both fragments are in main under their branch names" || bad "a fragment is missing after the merges"
# negative control: the old way (both append to one file) conflicts
( cd "$R" && git checkout -q -b old1 "$(cat "$W/base")" && echo one >> docs/TESTING-LOG.md && git commit -qam o1 \
  && git checkout -q -b old2 "$(cat "$W/base")" && echo two >> docs/TESTING-LOG.md && git commit -qam o2 \
  && git checkout -q old1 && git merge -q --no-edit old2 ) >/dev/null 2>&1 \
  && bad "appending to the one old log did not conflict (the control is not a control)" || ok "control: two branches appending to the one old log DO conflict"
( cd "$R" && git merge --abort; git checkout -q main ) >/dev/null 2>&1
out=$(TESTING_LOG_ROOT="$R" "$T" list 2>&1)
first=$(printf '%s\n' "$out" | sed -n 1p); last=$(printf '%s\n' "$out" | tail -n 1)
case "$first" in 2026-12-20*) ok "list: newest date first";; *) bad "list first line: $first";; esac
case "$last" in 2026-12-18*) ok "list: oldest last";; *) bad "list last line: $last";; esac
printf '%s\n' "$out" | grep -q 'alpha suite' && ok "list shows each fragment's first line" || bad "list lacks the first line of a fragment"
printf '%s\n' "$out" | grep -q 'README' && bad "list shows the README as a fragment" || ok "list leaves the README out"
out2=$(TESTING_LOG_ROOT="$R" "$T" list --since 2026-12-19 2>&1)
{ [ "$(printf '%s\n' "$out2" | grep -c .)" = 1 ] && printf '%s' "$out2" | grep -q alpha; } && ok "list --since D drops older fragments" || bad "--since gave: $out2"
TESTING_LOG_ROOT="$R" "$T" list --since nonsense >/dev/null 2>&1 && bad "list accepted a bad --since" || ok "list refuses a bad --since"
TESTING_LOG_ROOT="$W/none" "$T" list >/dev/null 2>&1 && bad "list on a missing directory exited 0" || ok "list on a missing directory fails (never an empty success)"
echo "testing-log tests: $PASS passed, $FAIL failed"
[ "$FAIL" = 0 ]
