#!/usr/bin/env bash
# dreamteam tests — scripts/owner-map.sh: one line of the owner map changed under a lock, from the live file
# (Flow row 6e8d79a8: a whole-file write from an old copy dropped six rows another lane had added).
set -uo pipefail
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
S="${OWNER_MAP_SCRIPT:-$ROOT/scripts/owner-map.sh}"
T=$(mktemp -d "${XDG_RUNTIME_DIR:-$HOME/.cache}/test-owner-map.XXXXXX") || exit 2
trap 'rm -rf -- "$T"' EXIT
PASS=0; FAIL=0
ok()  { PASS=$((PASS+1)); echo "PASS: $1"; }
bad() { FAIL=$((FAIL+1)); echo "FAIL: $1"; }
M="$T/cfg/repo-owners.tsv"; export DREAMTEAM_REPO_OWNERS="$M" DREAMTEAM_OWNER_MAP_WAIT=1
om() { bash "$S" "$@" > "$T/out" 2> "$T/err"; }
seed() { rm -rf "$T/cfg"; mkdir -p "$T/cfg"; printf 'alpha\tlane-a\nbeta\tlane-b\ta note · kept\ngamma/repo\tlane-c\n' > "$M"; }
baks() { ls "$T/cfg" | grep -c '^repo-owners\.tsv\.bak-' || true; }

bash -n "$S" && ok "bash -n" || bad "bash -n"

# 1. add: a new key goes last; every other line is byte-identical; a dated backup holds the old file
seed; cp "$M" "$T/before"; om add delta lane-d "why"; rc=$?
[ "$rc" = 0 ] && [ "$(tail -n 1 "$M")" = $'delta\tlane-d\twhy' ] && [ "$(wc -l < "$M")" = 4 ] && cmp -s <(head -n 3 "$M") "$T/before" \
  && ok "add: the new line is last, the three old lines are byte-identical" || bad "add: rc=$rc $(cat -A "$M")"
[ "$(baks)" = 1 ] && cmp -s "$T/cfg/"repo-owners.tsv.bak-* "$T/before" && ok "add: one dated backup, equal to the old file" || bad "add backup: $(ls "$T/cfg")"
grep -q "added delta → lane-d (4 lines" "$T/out" && ok "add says what it did and the line count" || bad "add message: $(cat "$T/out")"
om add epsilon lane-e; [ "$(tail -n 1 "$M")" = $'epsilon\tlane-e' ] && ok "add without a note writes two fields" || bad "no-note add: $(tail -n 1 "$M" | cat -A)"

# 2. add on a key that is there: same lane is unchanged (no write, no backup); another lane is refused with 3
seed; cp "$M" "$T/before"; om add alpha lane-a; rc=$?
[ "$rc" = 0 ] && cmp -s "$M" "$T/before" && [ "$(baks)" = 0 ] && grep -q unchanged "$T/out" && ok "add, same lane: unchanged, no backup" || bad "add same: rc=$rc"
om add alpha lane-z; rc=$?
[ "$rc" = 3 ] && cmp -s "$M" "$T/before" && [ "$(baks)" = 0 ] && grep -q "use set" "$T/err" && ok "add, another lane: exit 3, nothing written, the message names set" || bad "add conflict: rc=$rc $(cat "$T/err")"

# 3. set: the line is replaced WHERE IT STANDS; the others are byte-identical; a note is replaced or dropped as given
seed; om set beta lane-x "moved 12-03"; rc=$?
[ "$rc" = 0 ] && [ "$(sed -n 2p "$M")" = $'beta\tlane-x\tmoved 12-03' ] && [ "$(sed -n 1p "$M")" = $'alpha\tlane-a' ] && [ "$(sed -n 3p "$M")" = $'gamma/repo\tlane-c' ] && [ "$(wc -l < "$M")" = 3 ] \
  && ok "set: replaced in place, neighbours untouched, same line count" || bad "set: rc=$rc $(cat -A "$M")"
grep -q "beta: lane-b → lane-x" "$T/out" && ok "set says old → new" || bad "set message: $(cat "$T/out")"
om set beta lane-x; [ "$(sed -n 2p "$M")" = $'beta\tlane-x' ] && ok "set without a note drops the old note (the line is what was given)" || bad "set no note: $(sed -n 2p "$M" | cat -A)"
b=$(baks); cp "$M" "$T/before"; om set beta lane-x; rc=$?; [ "$rc" = 0 ] && cmp -s "$M" "$T/before" && [ "$(baks)" = "$b" ] && ok "set to the identical line: unchanged, no backup" || bad "identical set wrote"
om set zeta/site lane-z; [ "$(tail -n 1 "$M")" = $'zeta/site\tlane-z' ] && ok "set on a new owner/repo key appends it" || bad "set new: $(tail -n 1 "$M")"

# 4. dedupe: duplicates of THE KEY fold into its first line; duplicates of other keys are not touched
seed; printf 'beta\tlane-old\nalpha\tlane-dup\n' >> "$M"; om set beta lane-x; rc=$?
[ "$rc" = 0 ] && [ "$(grep -c -P '^beta\t' "$M")" = 1 ] && [ "$(sed -n 2p "$M")" = $'beta\tlane-x' ] && [ "$(grep -c -P '^alpha\t' "$M")" = 2 ] && grep -q "1 duplicate line(s) folded" "$T/out" \
  && ok "set folds the key's duplicates into its first line and leaves another key's duplicate alone" || bad "dedupe: $(cat -A "$M")"
seed; printf 'beta\tlane-b\n' >> "$M"; om add beta lane-b; [ "$(grep -c -P '^beta\t' "$M")" = 1 ] && ok "add on a duplicated key with the same lane folds it" || bad "add dedupe: $(cat -A "$M")"

# 5. the incident: two lanes, each holding an OLD view, both add; neither loses the other's row
seed
( export DREAMTEAM_OWNER_MAP_WAIT=20; for i in 1 2 3 4 5 6; do bash "$S" add "rw-$i" realmwatch >/dev/null 2>&1; done ) &
( export DREAMTEAM_OWNER_MAP_WAIT=20; for i in 1 2 3 4 5 6; do bash "$S" add "nm-$i" nebula-management >/dev/null 2>&1; done ) &
wait
[ "$(wc -l < "$M")" = 15 ] && [ "$(grep -c -P '^rw-[1-6]\trealmwatch$' "$M")" = 6 ] && [ "$(grep -c -P '^nm-[1-6]\tnebula-management$' "$M")" = 6 ] && [ "$(sed -n 1p "$M")" = $'alpha\tlane-a' ] \
  && ok "two writers at once: all twelve rows and the three old ones are there" || bad "concurrent: $(wc -l < "$M") lines"
[ -z "$(ls -A "$T/cfg" | grep -v -e '^repo-owners\.tsv$' -e '^repo-owners\.tsv\.lock$' -e '^repo-owners\.tsv\.bak-')" ] && ok "no temp file left" || bad "left: $(ls -A "$T/cfg")"

# 6. a held lock: exit 75, nothing written
seed; cp "$M" "$T/before"
( exec 8>> "$M.lock"; flock 8; om add held lane-h; echo "$?" > "$T/rc" )
[ "$(cat "$T/rc")" = 75 ] && cmp -s "$M" "$T/before" && ok "a held lock: exit 75, nothing written" || bad "held lock: rc=$(cat "$T/rc")"

# 7. a last line without a newline is kept and completed, never joined to the new line
seed; printf 'omega\tlane-o' >> "$M"; om add psi lane-p
[ "$(sed -n 4p "$M")" = $'omega\tlane-o' ] && [ "$(sed -n 5p "$M")" = $'psi\tlane-p' ] && ok "an unterminated last record is kept as its own line" || bad "unterminated: $(cat -A "$M")"

# 8. refused: a symlinked map, a directory as the map, a relative path, a symlinked lock; the target is untouched
seed; mv "$M" "$T/real.tsv"; ln -s "$T/real.tsv" "$M"; cp "$T/real.tsv" "$T/before"
om add s lane-s; rc=$?; [ "$rc" = 1 ] && cmp -s "$T/real.tsv" "$T/before" && grep -q symlink "$T/err" && ok "a symlinked map: refused, its target untouched" || bad "symlink map rc=$rc"
om get alpha; [ "$?" = 1 ] && ok "get refuses a symlinked map too" || bad "get followed a symlink"
rm -rf "$T/cfg"; mkdir -p "$M"; om add s lane-s; [ "$?" = 1 ] && [ -z "$(ls -A "$M")" ] && ok "a directory as the map: refused" || bad "dir map"
seed; DREAMTEAM_REPO_OWNERS="rel/map.tsv" om add s lane-s; [ "$?" = 22 ] && ok "a relative map path: 22" || bad "relative path"
seed; echo SENTINEL > "$T/sent"; ln -s "$T/sent" "$M.lock"; cp "$M" "$T/before"; om add s lane-s; rc=$?
[ "$rc" = 1 ] && [ "$(cat "$T/sent")" = SENTINEL ] && cmp -s "$M" "$T/before" && ok "a symlinked lock: refused, its target and the map untouched" || bad "symlink lock rc=$rc"

# 9. arguments: bad keys, lanes and notes are 22 with nothing written; usage errors are 22
seed; cp "$M" "$T/before"
for k in "" "a b" $'a\tb' "a/b/c" "../x" ".." "x/." "a/" "/a" 'a$b'; do om add "$k" lane-a; [ "$?" = 22 ] || bad "key '$k' accepted"; done; ok "bad keys refused (empty, space, tab, two slashes, dot and dot-dot parts, a leading or trailing slash, a dollar)"
for l in "" "Lane" "a b" "-a" "a_b" "$(printf 'a%.0s' $(seq 1 64))"; do om set alpha "$l"; [ "$?" = 22 ] || bad "lane '$l' accepted"; done; ok "bad lanes refused (empty, upper case, space, leading hyphen, underscore, 64 characters)"
om set alpha lane-a $'two\tfields'; r1=$?; om set alpha lane-a $'two\nlines'; r2=$?; [ "$r1" = 22 ] && [ "$r2" = 22 ] && ok "a note with a tab or a newline: 22" || bad "note rc $r1 $r2"
for a in "" "nope" "get" "get a b" "list x" "add a" "set a" "add a b c d"; do
  # shellcheck disable=SC2086
  om $a; [ "$?" = 22 ] || bad "arguments '$a' not 22"
done; ok "usage errors are 22"
cmp -s "$M" "$T/before" && [ "$(baks)" = 0 ] && ok "none of the refused calls wrote the map or a backup" || bad "a refused call wrote"

# 10. get and list
seed; om get beta; [ "$?" = 0 ] && [ "$(cat "$T/out")" = lane-b ] && ok "get prints the lane" || bad "get: $(cat "$T/out")"
om get nobody; [ "$?" = 1 ] && [ ! -s "$T/out" ] && ok "get on an absent key: exit 1, nothing printed" || bad "get absent"
om get gamma/repo; [ "$(cat "$T/out")" = lane-c ] && ok "get by owner/repo" || bad "get owner/repo"
om list; cmp -s "$T/out" "$M" && ok "list prints the map" || bad "list"
rm -rf "$T/cfg"; om get alpha; [ "$?" = 1 ] && om list; [ "$?" = 1 ] && ok "no map: get and list fail" || bad "no map"

# 11. the first add on a host with no map creates it (and its directory); no backup of nothing
rm -rf "$T/cfg"; om add first lane-f; rc=$?
[ "$rc" = 0 ] && [ "$(cat "$M")" = $'first\tlane-f' ] && [ "$(baks)" = 0 ] && ok "no map yet: created with the one line, no backup" || bad "create: rc=$rc"

# 12. the file's mode is kept
seed; chmod 640 "$M"; om add mode lane-m; [ "$(stat -c %a "$M")" = 640 ] && ok "the map's mode is kept" || bad "mode $(stat -c %a "$M")"

# 13. what the two checks read still works on a map with notes (third column ignored)
seed; om set alpha lane-a "a dated note"
[ "$(awk -F '\t' '$1 == "alpha" { print $2; exit }' "$M")" = lane-a ] && ok "a noted line still reads as key and lane for the checks" || bad "noted line unreadable"

# 14. the rule is written down
grep -q "owner-map.sh" "$ROOT/docs/CHECKS.md" && grep -qi "nobody writes the file whole\|never written whole" "$ROOT/docs/CHECKS.md" && ok "docs/CHECKS.md carries the rule and the tool" || bad "docs/CHECKS.md lacks the rule"

echo "owner-map: $PASS passed, $FAIL failed"; [ "$FAIL" -eq 0 ]
