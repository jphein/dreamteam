#!/usr/bin/env bash
# dreamteam tests — scripts/owner-map.sh: one line of the owner map changed under a lock, from the live file
# (Flow row 6e8d79a8: a whole-file write from an old copy dropped six rows another lane had added).
# "Byte-identical" below is always `cmp` on bytes, never a comparison of lines: a missing final newline is a byte.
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
seed() { rm -rf "$T/cfg"; mkdir -p "$T/cfg"; printf 'alpha\tlane-a\nbeta\tlane-b\t2026-11-30 a note · kept\ngamma/repo\tlane-c\n' > "$M"; }
baks() { ls "$T/cfg" | grep -c '^repo-owners\.tsv\.bak-' || true; }
# every byte of file $1 that is not on a line whose key is $2 (line endings included): the instrument for "the others
# are untouched". Written here, apart from the tool's own check, so the two cannot share a mistake.
others() { KEY="$2" python3 -I -c 'import os,sys
k=os.environ["KEY"].encode()
sys.stdout.buffer.write(b"\n".join(r for r in open(sys.argv[1],"rb").read().split(b"\n") if r.rstrip(b"\r").split(b"\t")[0]!=k))' "$1"; }
same_others() { cmp -s <(others "$1" "$3") <(others "$2" "$3"); }   # same_others <before> <after> <key>

bash -n "$S" && ok "bash -n" || bad "bash -n"

# 1. add: a new key goes last; the old file is a byte-for-byte PREFIX of the new one; a dated backup holds the old file
seed; cp "$M" "$T/before"; om add delta lane-d "2026-12-03 why"; rc=$?
[ "$rc" = 0 ] && [ "$(tail -n 1 "$M")" = $'delta\tlane-d\t2026-12-03 why' ] && cmp -s -n "$(stat -c %s "$T/before")" "$T/before" "$M" && [ "$(wc -l < "$M")" = 4 ] \
  && ok "add: the new line is last and the old file is a byte prefix of the new one" || bad "add: rc=$rc $(cat -A "$M")"
[ "$(baks)" = 1 ] && cmp -s "$T/cfg/"repo-owners.tsv.bak-* "$T/before" && ok "add: one dated backup, byte-equal to the old file" || bad "add backup: $(ls "$T/cfg")"
grep -q "added delta → lane-d (4 lines)" "$T/out" && ok "add says what it did and the line count" || bad "add message: $(cat "$T/out")"
om add epsilon lane-e; [ "$(tail -n 1 "$M")" = $'epsilon\tlane-e' ] && ok "add without a note writes two fields" || bad "no-note add: $(tail -n 1 "$M" | cat -A)"

# 2. add on a key that is there: same lane and no note is unchanged (no write, no backup); another lane is exit 3
seed; cp "$M" "$T/before"; om add alpha lane-a; rc=$?
[ "$rc" = 0 ] && cmp -s "$M" "$T/before" && [ "$(baks)" = 0 ] && grep -q unchanged "$T/out" && ok "add, same lane: unchanged, no backup" || bad "add same: rc=$rc"
om add alpha lane-z "2026-12-03 x"; rc=$?
[ "$rc" = 3 ] && cmp -s "$M" "$T/before" && [ "$(baks)" = 0 ] && grep -q "use set" "$T/err" && ok "add, another lane: exit 3, nothing written, the message names set" || bad "add conflict: rc=$rc $(cat "$T/err")"

# 3. set: the line is changed WHERE IT STANDS; every other byte is identical
seed; cp "$M" "$T/before"; om set beta lane-x "2026-12-03 moved by the lead"; rc=$?
[ "$rc" = 0 ] && [ "$(sed -n 2p "$M")" = $'beta\tlane-x\t2026-11-30 a note · kept; 2026-12-03 moved by the lead' ] && same_others "$T/before" "$M" beta && [ "$(wc -l < "$M")" = 3 ] \
  && ok "set: changed in place; the note is APPENDED after '; '; every other byte identical" || bad "set: rc=$rc $(cat -A "$M")"
grep -q "beta: lane-b → lane-x" "$T/out" && ok "set says old → new" || bad "set message: $(cat "$T/out")"
cp "$M" "$T/before"; b=$(baks); om set beta lane-x; rc=$?
[ "$rc" = 0 ] && cmp -s "$M" "$T/before" && [ "$(baks)" = "$b" ] && ok "set, same lane, no note: unchanged, no backup; the note that is there stays" || bad "identical set wrote: $(sed -n 2p "$M")"
om set beta lane-x "2026-12-04 a second word"; [ "$(sed -n 2p "$M")" = $'beta\tlane-x\t2026-11-30 a note · kept; 2026-12-03 moved by the lead; 2026-12-04 a second word' ] \
  && ok "a second note is appended to the first two, in order: a note is never replaced" || bad "second note: $(sed -n 2p "$M")"
om set alpha lane-a "2026-12-03 first note on a line without one"; [ "$(sed -n 1p "$M")" = $'alpha\tlane-a\t2026-12-03 first note on a line without one' ] && ok "a note on a line that had none becomes its third field" || bad "first note: $(sed -n 1p "$M" | cat -A)"
om set zeta/site lane-z; [ "$(tail -n 1 "$M")" = $'zeta/site\tlane-z' ] && ok "set on a new owner/repo key appends it" || bad "set new: $(tail -n 1 "$M")"

# 4. moving a key to another lane needs a note; a note needs its date, and the date must be a real one
seed; cp "$M" "$T/before"
om set beta lane-x; rc=$?; [ "$rc" = 22 ] && grep -q "needs a note" "$T/err" && ok "set to another lane without a note: 22" || bad "move without a note rc=$rc"
for n in "moved by the lead" "12-03 moved" "2026-12-03" "2026-12-03moved" "2026-13-01 moved" "2026-02-30 moved" " 2026-12-03 moved"; do
  om set beta lane-x "$n"; [ "$?" = 22 ] || bad "note '$n' accepted"
done; ok "notes without a leading real date are 22 (no date, a short date, the date alone, no space, month 13, February 30, a leading space)"
om set beta lane-x "2024-02-29 leap day"; [ "$?" = 0 ] && ok "a real leap day is a date" || bad "leap day refused"
seed; cp "$M" "$T/before"; om set alpha lane-a $'2026-12-03 two\tfields'; r1=$?; om set alpha lane-a $'2026-12-03 two\nlines'; r2=$?
[ "$r1" = 22 ] && [ "$r2" = 22 ] && cmp -s "$M" "$T/before" && ok "a note with a tab or a newline: 22, nothing written" || bad "note rc $r1 $r2"

# 5. a key with MORE THAN ONE line is refused, both lines named; --merge folds them and keeps every note
seed; printf 'beta\tlane-old\t2026-11-01 older\nalpha\tlane-dup\n' >> "$M"; cp "$M" "$T/before"
om set beta lane-x "2026-12-03 x"; rc=$?
[ "$rc" = 4 ] && cmp -s "$M" "$T/before" && [ "$(baks)" = 0 ] && grep -q "line 2: beta" "$T/err" && grep -q "line 4: beta" "$T/err" && grep -q -- "--merge" "$T/err" \
  && ok "set on a duplicated key: exit 4, nothing written, both lines named with their numbers, --merge named" || bad "duplicate: rc=$rc $(cat "$T/err")"
om add beta lane-b; [ "$?" = 4 ] && cmp -s "$M" "$T/before" && ok "add on a duplicated key: exit 4 too" || bad "add duplicate"
om set --merge beta lane-x "2026-12-03 folded"; rc=$?
[ "$rc" = 0 ] && [ "$(grep -c -P '^beta\t' "$M")" = 1 ] && [ "$(sed -n 2p "$M")" = $'beta\tlane-x\t2026-11-30 a note · kept; 2026-11-01 older; 2026-12-03 folded' ] && same_others "$T/before" "$M" beta \
  && [ "$(grep -c -P '^alpha\t' "$M")" = 2 ] && grep -q "1 duplicate line(s) folded" "$T/out" \
  && ok "--merge: one line where the first stood, both old notes and the new one in order, another key's duplicate untouched" || bad "merge: rc=$rc $(cat -A "$M")"
seed; printf 'beta\tlane-b\n' >> "$M"; om add --merge beta lane-b; [ "$?" = 0 ] && [ "$(grep -c -P '^beta\t' "$M")" = 1 ] && ok "add --merge on a duplicated key with the same lane folds it" || bad "add --merge: $(cat -A "$M")"
om set --merge; [ "$?" = 22 ] && ok "--merge with nothing after it: 22" || bad "bare --merge"
om get --merge alpha; [ "$?" = 22 ] && ok "--merge is not an option of get" || bad "get --merge"

# 6. BYTES: a last record without a newline. It is not the target → it stays without one. A new line after it →
#    exactly one newline is put between. It IS the target → it stays the last line, still without a newline.
seed; printf 'omega\tlane-o' >> "$M"; cp "$M" "$T/before"
om set beta lane-b "2026-12-03 note"; rc=$?
[ "$rc" = 0 ] && [ "$(tail -c 1 "$M" | od -An -c | tr -d ' ')" = o ] && same_others "$T/before" "$M" beta && ok "a set elsewhere leaves the unterminated last record WITHOUT a newline (cmp on every other byte)" || bad "unterminated, set elsewhere: $(tail -c 20 "$M" | od -c | head -2)"
cp "$M" "$T/before"; om add psi lane-p
[ "$(tail -n 2 "$M" | head -n 1)" = $'omega\tlane-o' ] && [ "$(tail -n 1 "$M")" = $'psi\tlane-p' ] && cmp -s -n "$(stat -c %s "$T/before")" "$T/before" "$M" \
  && [ "$(( $(stat -c %s "$M") - $(stat -c %s "$T/before") ))" = "$(printf '\npsi\tlane-p\n' | wc -c)" ] && ok "an add after it: the old bytes are a prefix, then ONE newline, the line, its newline" || bad "unterminated, add: $(cat -A "$M")"
seed; printf 'omega\tlane-o' >> "$M"; cp "$M" "$T/before"; om set omega lane-o "2026-12-03 n"
[ "$(tail -c 1 "$M" | od -An -c | tr -d ' ')" = n ] && [ "$(tail -n 1 "$M")" = $'omega\tlane-o\t2026-12-03 n' ] && same_others "$T/before" "$M" omega && ok "the unterminated last record as the target keeps its ending: still no final newline" || bad "unterminated target: $(cat -A "$M")"
seed; printf 'alpha\tlane-a\r\nbeta\tlane-b\r\n' > "$M"; cp "$M" "$T/before"; om set beta lane-b "2026-12-03 n"
[ "$(sed -n 2p "$M" | od -An -c | tr -d ' \n' | tail -c 4)" = '\r\n' ] && same_others "$T/before" "$M" beta && ok "a CRLF file keeps each line's own ending" || bad "crlf: $(cat -A "$M")"
seed; printf 'x\xff\xfey\tlane-q\n' >> "$M"; cp "$M" "$T/before"; om set alpha lane-a "2026-12-03 n"
same_others "$T/before" "$M" alpha && ok "a line with bytes that are not UTF-8 is carried over byte for byte" || bad "non-UTF-8 line changed"

# 7. the incident: two lanes at once, each adding six; neither loses the other's row
seed
( export DREAMTEAM_OWNER_MAP_WAIT=20; for i in 1 2 3 4 5 6; do bash "$S" add "rw-$i" realmwatch >/dev/null 2>&1; done ) &
( export DREAMTEAM_OWNER_MAP_WAIT=20; for i in 1 2 3 4 5 6; do bash "$S" add "nm-$i" nebula-management >/dev/null 2>&1; done ) &
wait
[ "$(wc -l < "$M")" = 15 ] && [ "$(grep -c -P '^rw-[1-6]\trealmwatch$' "$M")" = 6 ] && [ "$(grep -c -P '^nm-[1-6]\tnebula-management$' "$M")" = 6 ] && [ "$(sed -n 1p "$M")" = $'alpha\tlane-a' ] \
  && ok "two writers at once: all twelve rows and the three old ones are there" || bad "concurrent: $(wc -l < "$M") lines"
[ -z "$(ls -A "$T/cfg" | grep -v -e '^repo-owners\.tsv$' -e '^repo-owners\.tsv\.lock$' -e '^repo-owners\.tsv\.bak-')" ] && ok "no temp file left" || bad "left: $(ls -A "$T/cfg")"

# 8. a held lock: exit 75, nothing written
seed; cp "$M" "$T/before"
( exec 8>> "$M.lock"; flock 8; om add held lane-h; echo "$?" > "$T/rc" )
[ "$(cat "$T/rc")" = 75 ] && cmp -s "$M" "$T/before" && ok "a held lock: exit 75, nothing written" || bad "held lock: rc=$(cat "$T/rc")"

# 9. refused: a symlinked map, a directory as the map, a relative path, a symlinked lock; the target is untouched
seed; mv "$M" "$T/real.tsv"; ln -s "$T/real.tsv" "$M"; cp "$T/real.tsv" "$T/before"
om add s lane-s; rc=$?; [ "$rc" = 1 ] && cmp -s "$T/real.tsv" "$T/before" && grep -q symlink "$T/err" && ok "a symlinked map: refused, its target untouched" || bad "symlink map rc=$rc"
om get alpha; [ "$?" = 1 ] && ok "get refuses a symlinked map too" || bad "get followed a symlink"
rm -rf "$T/cfg"; mkdir -p "$M"; om add s lane-s; [ "$?" = 1 ] && [ -z "$(ls -A "$M")" ] && ok "a directory as the map: refused" || bad "dir map"
seed; DREAMTEAM_REPO_OWNERS="rel/map.tsv" om add s lane-s; [ "$?" = 22 ] && ok "a relative map path: 22" || bad "relative path"
seed; echo SENTINEL > "$T/sent"; ln -s "$T/sent" "$M.lock"; cp "$M" "$T/before"; om add s lane-s; rc=$?
[ "$rc" = 1 ] && [ "$(cat "$T/sent")" = SENTINEL ] && cmp -s "$M" "$T/before" && ok "a symlinked lock: refused, its target and the map untouched" || bad "symlink lock rc=$rc"

# 10. arguments: bad keys and lanes are 22 with nothing written; usage errors are 22
seed; cp "$M" "$T/before"
for k in "" "a b" $'a\tb' "a/b/c" "../x" ".." "x/." "a/" "/a" 'a$b'; do om add "$k" lane-a; [ "$?" = 22 ] || bad "key '$k' accepted"; done; ok "bad keys refused (empty, space, tab, two slashes, dot and dot-dot parts, a leading or trailing slash, a dollar)"
for l in "" "Lane" "a b" "-a" "a_b" "$(printf 'a%.0s' $(seq 1 64))"; do om set alpha "$l" "2026-12-03 n"; [ "$?" = 22 ] || bad "lane '$l' accepted"; done; ok "bad lanes refused (empty, upper case, space, leading hyphen, underscore, 64 characters)"
for a in "" "nope" "get" "get a b" "list x" "add a" "set a" "add a b c d"; do
  # shellcheck disable=SC2086
  om $a; [ "$?" = 22 ] || bad "arguments '$a' not 22"
done; ok "usage errors are 22"
cmp -s "$M" "$T/before" && [ "$(baks)" = 0 ] && ok "none of the refused calls wrote the map or a backup" || bad "a refused call wrote"

# 11. get and list
seed; om get beta; [ "$?" = 0 ] && [ "$(cat "$T/out")" = lane-b ] && ok "get prints the lane" || bad "get: $(cat "$T/out")"
om get nobody; [ "$?" = 1 ] && [ ! -s "$T/out" ] && ok "get on an absent key: exit 1, nothing printed" || bad "get absent"
om get gamma/repo; [ "$(cat "$T/out")" = lane-c ] && ok "get by owner/repo" || bad "get owner/repo"
om list; cmp -s "$T/out" "$M" && ok "list prints the map" || bad "list"
rm -rf "$T/cfg"; om get alpha; [ "$?" = 1 ] && om list; [ "$?" = 1 ] && ok "no map: get and list fail" || bad "no map"

# 12. the first add on a host with no map creates it (and its directory); no backup of nothing
rm -rf "$T/cfg"; om add first lane-f; rc=$?
[ "$rc" = 0 ] && [ "$(cat "$M")" = $'first\tlane-f' ] && [ "$(baks)" = 0 ] && ok "no map yet: created with the one line, no backup" || bad "create: rc=$rc"

# 13. the file's mode is kept
seed; chmod 640 "$M"; om add mode lane-m; [ "$(stat -c %a "$M")" = 640 ] && ok "the map's mode is kept" || bad "mode $(stat -c %a "$M")"

# 14. python3 missing: nothing written, exit 1 (the change is never guessed)
seed; cp "$M" "$T/before"; mkdir -p "$T/nopy"; for b in bash cat awk mktemp mkdir dirname flock rm date stat cmp cp chmod mv wc; do ln -sf "$(command -v "$b")" "$T/nopy/$b"; done
PATH="$T/nopy" om add nopy lane-n; rc=$?; [ "$rc" = 1 ] && cmp -s "$M" "$T/before" && [ "$(baks)" = 0 ] && ok "no python3: exit 1, nothing written" || bad "no python3: rc=$rc"

# 15. what the two checks read still works on a map with notes (third column ignored)
seed; om set alpha lane-a "2026-12-03 a dated note"
[ "$(awk -F '\t' '$1 == "alpha" { print $2; exit }' "$M")" = lane-a ] && ok "a noted line still reads as key and lane for the checks" || bad "noted line unreadable"

# 17. a line ends at a newline and nowhere else; a note cannot carry a control byte
# (a) another key's line holds a lone CR, a VT and an FF, each followed by text shaped like beta's line: none of them is
#     a line of beta's, so add appends a real one and the odd line is carried over byte for byte
printf 'alpha\tlane-a\t2026-11-01 x\rbeta\tlane-z\013beta\tlane-y\014beta\tlane-w\ngamma\tlane-c\n' > "$M"; cp "$M" "$T/before"
om add beta lane-b; rc=$?
[ "$rc" = 0 ] && [ "$(tail -n 1 "$M")" = $'beta\tlane-b' ] && cmp -s -n "$(stat -c %s "$T/before")" "$T/before" "$M" && [ "$(wc -l < "$M")" = 3 ] \
  && ok "a lone CR, VT or FF inside another line starts no line: beta is added, the odd line is byte-identical" || bad "odd-line add: rc=$rc $(cat -A "$M")"
cp "$M" "$T/before"; om set alpha lane-a "2026-12-03 word"; rc=$?
[ "$rc" = 0 ] && same_others "$T/before" "$M" alpha && [ "$(sed -n 1p "$M")" = $'alpha\tlane-a\t2026-11-01 x\rbeta\tlane-z\013beta\tlane-y\014beta\tlane-w; 2026-12-03 word' ] && [ "$(wc -l < "$M")" = 3 ] \
  && ok "a note is appended to that line whole: its CR, VT and FF stay where they were" || bad "odd-line set: rc=$rc $(cat -A "$M")"
# (b) every control byte in a note is refused, nothing written
seed; cp "$M" "$T/before"; n=0
for c in 001 007 010 013 014 033 034 035 036 037 177; do
  om set beta lane-b "2026-12-03 a$(printf "\\$c")b"; [ "$?" = 22 ] && cmp -s "$M" "$T/before" && n=$((n + 1)) || bad "a note holding byte \\$c was accepted"
done
[ "$n" = 11 ] && grep -q "control byte" "$T/err" && [ "$(baks)" = 0 ] && ok "a note holding a control byte (VT, FF, 0x1c-0x1f, ESC, DEL and others): 22, nothing written" || bad "control bytes: $n of 11 refused"
LC_ALL=C.UTF-8 om set beta lane-b "2026-12-03 café · ok"; rc=$?
[ "$rc" = 0 ] && grep -q "café · ok" "$M" && ok "a note in UTF-8 is not a control byte" || bad "utf-8 note refused rc=$rc"

# 16. the rule is written down
grep -q "owner-map.sh" "$ROOT/docs/CHECKS.md" && grep -qi "nobody writes the file whole\|never written whole" "$ROOT/docs/CHECKS.md" && ok "docs/CHECKS.md carries the rule and the tool" || bad "docs/CHECKS.md lacks the rule"

echo "owner-map: $PASS passed, $FAIL failed"; [ "$FAIL" -eq 0 ]
