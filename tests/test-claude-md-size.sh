#!/usr/bin/env bash
# CHECK claude-md-size (scripts/claude-md-size-check.sh, Flow row 741afec2) on fixture files, a private checks dir
# and a fixed host name: ok under the limit, warn over it (the line names the file and its size), the limit is a
# setting, a missing file / a symlink / a directory / an empty list / a bad setting is a fail and never an ok, a
# second file over the limit makes the whole line warn, the line has exactly three segments, the check name carries
# the host off familiar, a bad argument is 22, and the repo's own file is under the limit. Units are verified.
set -uo pipefail
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
CHK="$HERE/scripts/claude-md-size-check.sh"
T=$(mktemp -d "${TMPDIR:-/var/tmp}/test-cms.XXXXXX") || exit 1
trap 'rm -rf "${T:?}"' EXIT
pass=0; fail=0
ok()  { pass=$((pass+1)); echo "PASS: $1"; }
bad() { fail=$((fail+1)); echo "FAIL: $1"; }
chk() { if [ "$2" = "$3" ]; then ok "$1"; else bad "$1 (got '$2', want '$3')"; fi; }
has() { case "$2" in *"$3"*) ok "$1" ;; *) bad "$1 (no '$3' in: $2)" ;; esac; }

run() {   # run <files> [extra env…] : prints the line; rc in $RC
  local files="$1"; shift
  OUT=$(env DREAMTEAM_CHECKS_DIR="$T/checks" DREAMTEAM_CHECK_HOST=familiar DREAMTEAM_CLAUDE_MD_FILES="$files" "$@" bash "$CHK" 2>&1); RC=$?
}
mk() { head -c "$2" /dev/zero | tr '\0' 'x' > "$1"; }

mk "$T/small.md" 12000; mk "$T/big.md" 41000; mk "$T/edge.md" 30000; mk "$T/edge1.md" 30001
# 1 ok under the limit
run "$T/small.md"; chk "ok: rc 0" "$RC" 0
has "ok: status and size" "$OUT" "CHECK claude-md-size ok · small.md 12 KB, limit 30 KB · daily, owner Sen"
chk "ok: the published file holds the line" "$(cat "$T/checks/claude-md-size.line")" "$OUT"
# 2 warn over the limit
run "$T/big.md"; chk "warn: rc 0 (a line was published)" "$RC" 0
has "warn: status" "$OUT" "CHECK claude-md-size warn ·"
has "warn: names file, size and tokens" "$OUT" "big.md 41 KB (about 10k tokens a turn)"
# 3 the edge: exactly the limit is ok, one byte over warns
run "$T/edge.md"; has "edge: 30000 bytes is ok" "$OUT" "claude-md-size ok"
run "$T/edge1.md"; has "edge: 30001 bytes warns" "$OUT" "claude-md-size warn"
# 4 the limit is a setting
run "$T/small.md" DREAMTEAM_CLAUDE_MD_WARN_KB=10; has "setting: 10 KB limit warns on 12 KB" "$OUT" "claude-md-size warn"
run "$T/big.md" DREAMTEAM_CLAUDE_MD_WARN_KB=50; has "setting: 50 KB limit passes 41 KB" "$OUT" "claude-md-size ok"
run "$T/small.md" DREAMTEAM_CLAUDE_MD_WARN_KB=010; has "setting: 010 is ten, never octal" "$OUT" "over the 10 KB limit"
for v in 0 abc "" -5 1.5 1000000; do
  run "$T/small.md" DREAMTEAM_CLAUDE_MD_WARN_KB="$v"; has "setting '$v' is a fail" "$OUT" "claude-md-size fail"
done
# 5 two files: one over makes the line warn and names only that one
run "$T/small.md:$T/big.md"; has "two files: warn" "$OUT" "claude-md-size warn"
has "two files: the big one is named" "$OUT" "big.md 41 KB"
case "$OUT" in *"small.md"*) bad "two files: the small one is not named as over" ;; *) ok "two files: the small one is not named as over" ;; esac
# 6 an instrument that cannot see is a fail
run "$T/none.md"; has "missing file is a fail" "$OUT" "claude-md-size fail"
ln -s "$T/small.md" "$T/link.md"; run "$T/link.md"; has "symlink is a fail" "$OUT" "claude-md-size fail"
mkdir "$T/dir.md"; run "$T/dir.md"; has "directory is a fail" "$OUT" "claude-md-size fail"
run "$T/small.md:$T/none.md"; has "one good and one missing is a fail, not an ok" "$OUT" "claude-md-size fail"
run ""; has "empty list is a fail" "$OUT" "claude-md-size fail"
# 7 the shape of the line
run "$T/big.md"
n=$(printf '%s' "$OUT" | awk -F' · ' '{print NF}'); chk "the line has exactly three segments" "$n" 3
# 8 the name carries the host off familiar
OUT=$(env DREAMTEAM_CHECKS_DIR="$T/checks" DREAMTEAM_CHECK_HOST=serialhub DREAMTEAM_CLAUDE_MD_FILES="$T/small.md" bash "$CHK" 2>&1)
has "name carries the host" "$OUT" "CHECK claude-md-size-serialhub ok"
# 9 arguments
OUT=$(bash "$CHK" --nope 2>&1); chk "an argument is 22" "$?" 22
# 10 the repo's own file is under the limit (the reason this check exists)
OUT=$(env DREAMTEAM_CHECKS_DIR="$T/checks" DREAMTEAM_CHECK_HOST=familiar bash "$CHK" 2>&1)
has "this repo's own file is ok" "$OUT" "claude-md-size ok"
# 11 a file whose bytes change between runs is measured each time (no cache)
mk "$T/grow.md" 1000; run "$T/grow.md"; has "grow: small" "$OUT" "claude-md-size ok"
mk "$T/grow.md" 40000; run "$T/grow.md"; has "grow: after growth warns" "$OUT" "claude-md-size warn"
# 12 the units
if command -v systemd-analyze >/dev/null 2>&1; then
  U="$T/units"; mkdir -p "$U"
  cp "$HERE/systemd/dreamteam-claude-md-size.timer" "$U/"
  sed 's#^ExecStart=.*#ExecStart=/bin/true#' "$HERE/systemd/dreamteam-claude-md-size.service" > "$U/dreamteam-claude-md-size.service"
  if systemd-analyze verify "$U/dreamteam-claude-md-size.timer" "$U/dreamteam-claude-md-size.service" >/dev/null 2>&1; then ok "units verify"; else bad "units verify"; fi
  printf '[Timer]\nOnCalendar=not a time\n' > "$U/broken.timer"; : > "$U/broken.service"
  if systemd-analyze verify "$U/broken.timer" >/dev/null 2>&1; then bad "positive control: a broken timer must fail verify"; else ok "positive control: a broken timer fails verify"; fi
fi
grep -q '^ExecStart=/usr/bin/bash %h/Projects/dreamteam/scripts/claude-md-size-check.sh$' "$HERE/systemd/dreamteam-claude-md-size.service" && ok "service runs the repo's script" || bad "service runs the repo's script"
grep -q '^| claude-md-size ' "$HERE/docs/CHECKS.md" && ok "docs/CHECKS.md has the row" || bad "docs/CHECKS.md has the row"
echo "claude-md-size: $pass passed, $fail failed"
[ "$fail" -eq 0 ]
