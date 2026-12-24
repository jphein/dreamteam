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
# the lanes the cases below write are known through the tests' seam (one name per line); 17 pins the real sources
for l in a b c d e f g h i j k l m n o p q r s t u v w x y z dup old zzz; do echo "lane-$l"; done > "$T/known"
printf 'realmwatch\nnebula-management\n' >> "$T/known"
export DREAMTEAM_OWNER_MAP_LANES="$T/known"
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
( export DREAMTEAM_OWNER_MAP_WAIT=20; for i in 1 2 3 4 5 6; do bash "$S" add "rw-$i" realmwatch >/dev/null 2>&1; done ) & w1=$!
( export DREAMTEAM_OWNER_MAP_WAIT=20; for i in 1 2 3 4 5 6; do bash "$S" add "nm-$i" nebula-management >/dev/null 2>&1; done ) & w2=$!
wait "$w1"; wait "$w2"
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
seed; cp "$M" "$T/before"; mkdir -p "$T/nopy"; for b in bash cat awk mktemp mkdir dirname flock rm date stat cmp cp chmod mv wc realpath touch; do ln -sf "$(command -v "$b")" "$T/nopy/$b"; done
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

# 18. no symlink anywhere on the way (xreview round 1): a symlinked map directory or ancestor is refused before
#     anything is created or opened; nothing is made through it
rm -rf "$T/cfg" "$T/realcfg"; mkdir -p "$T/realcfg"; printf 'alpha\tlane-a\n' > "$T/realcfg/repo-owners.tsv"; cp "$T/realcfg/repo-owners.tsv" "$T/before"; ln -s "$T/realcfg" "$T/cfg"
om add s lane-s; rc=$?
[ "$rc" = 1 ] && grep -q "component of the map's directory is a symlink" "$T/err" && cmp -s "$T/realcfg/repo-owners.tsv" "$T/before" && [ "$(ls -A "$T/realcfg")" = repo-owners.tsv ] \
  && ok "a symlinked map DIRECTORY: refused, the real file untouched, no lock, temp or backup made through it" || bad "symlinked dir: rc=$rc $(ls -A "$T/realcfg" | tr '\n' ' ') $(cat "$T/err")"
om get alpha; r1=$?; om list; r2=$?; [ "$r1" = 1 ] && [ "$r2" = 1 ] && [ ! -s "$T/out" ] && ok "get and list refuse a symlinked directory too (nothing printed)" || bad "read through a symlinked dir: $r1 $r2"
rm -f "$T/cfg"; mkdir -p "$T/anc-real/cfg"; printf 'alpha\tlane-a\n' > "$T/anc-real/cfg/repo-owners.tsv"; ln -s "$T/anc-real" "$T/anc"
DREAMTEAM_REPO_OWNERS="$T/anc/cfg/repo-owners.tsv" om set alpha lane-b "2026-12-04 n"; rc=$?
[ "$rc" = 1 ] && [ "$(cat "$T/anc-real/cfg/repo-owners.tsv")" = $'alpha\tlane-a' ] && [ "$(ls -A "$T/anc-real/cfg")" = repo-owners.tsv ] && ok "a symlinked ANCESTOR: refused, nothing written through it" || bad "symlinked ancestor: rc=$rc"
mkdir -p "$T/tgt"; ln -s "$T/tgt" "$T/lnk"
DREAMTEAM_REPO_OWNERS="$T/lnk/new/deep/repo-owners.tsv" om add s lane-s; rc=$?
[ "$rc" = 1 ] && [ -z "$(ls -A "$T/tgt")" ] && ok "missing directories under a symlink are not created through it" || bad "mkdir through a symlink: rc=$rc $(ls -A "$T/tgt")"
seed; DREAMTEAM_REPO_OWNERS="$T/cfg/../cfg//repo-owners.tsv" om add dots lane-d; rc=$?
[ "$rc" = 0 ] && grep -q -P '^dots\tlane-d$' "$M" && ok "a path with .. and // that names a real directory is not mistaken for a symlink" || bad "dotted path: rc=$rc $(cat "$T/err")"

# 19. substitution races, made deterministic: the tool waits at a named point (its test seam), the suite swaps the
#     file, the tool goes on. What was tested BEFORE the open proves nothing; the open file itself is asked.
race() {  # race <point> <swap command> <owner-map args…>   → rc in $T/rc; "stuck" when the point was never reached
  local point="$1" swap="$2"; shift 2; rm -f "$T/fifo" "$T/fifo.go" "$T/rc"; mkfifo "$T/fifo" "$T/fifo.go"
  ( DREAMTEAM_OWNER_MAP_TEST_PAUSE="$point" DREAMTEAM_OWNER_MAP_TEST_FIFO="$T/fifo" PATH="${RACE_PATH:-$PATH}" bash -c 'echo $$ > "$0"; exec bash "$@"' "$T/pid" "$S" "$@" > "$T/out" 2> "$T/err"; echo $? > "$T/rc" ) &
  local job=$!
  if timeout 10 cat "$T/fifo" > /dev/null; then eval "$swap"; timeout 10 bash -c 'echo go > "$0"' "$T/fifo.go" || echo stuck > "$T/rc"; else echo stuck > "$T/rc"; fi
  wait "$job"
}
seed; printf 'alpha\tlane-zzz\t2026-01-01 not ours\n' > "$T/sent"; cp "$T/sent" "$T/sent.before"; cp "$M" "$T/before"
race before-map-open 'mv "$M" "$T/aside"; ln -s "$T/sent" "$M"' set alpha lane-b "2026-12-04 n"
[ "$(cat "$T/rc")" = 1 ] && [ -L "$M" ] && cmp -s "$T/sent" "$T/sent.before" && cmp -s "$T/aside" "$T/before" && [ "$(baks)" = 0 ] && grep -q "changed while being opened" "$T/err" \
  && ok "the map swapped for a symlink between the check and the open: refused, the target neither read into the map nor written" || bad "map substitution: rc=$(cat "$T/rc") $(cat "$T/err")"
seed; cp "$M" "$T/before"; echo SENTINEL > "$T/sent"; rm -f "$M.lock"
race before-lock-open 'ln -s "$T/sent" "$M.lock"' add raced lane-r
[ "$(cat "$T/rc")" = 1 ] && [ "$(cat "$T/sent")" = SENTINEL ] && cmp -s "$M" "$T/before" && grep -q "without following a symlink (symlink)" "$T/err" \
  && ok "the lock swapped for a symlink between the check and the open: refused, the map untouched" || bad "lock substitution: rc=$(cat "$T/rc") $(cat "$M" | tr '\n' ' ')"
seed; cp "$M" "$T/before"
race before-map-open ':' set alpha lane-b "2026-12-04 n"; [ "$(cat "$T/rc")" = 0 ] && [ "$(sed -n 1p "$M")" = $'alpha\tlane-b\t2026-12-04 n' ] && ok "the seam itself changes nothing: paused and released, the change is made" || bad "seam control: rc=$(cat "$T/rc")"
DREAMTEAM_OWNER_MAP_TEST_PAUSE=before-map-open DREAMTEAM_OWNER_MAP_TEST_FIFO="$T/before" om get alpha; [ "$?" = 0 ] && ok "the seam does nothing unless it is given a FIFO" || bad "seam without a fifo"

#     a directory component that becomes a symlink while the tool is about to create it: nothing is made behind it
rm -rf "$T/mk" "$T/tgt2"; mkdir -p "$T/mk" "$T/tgt2"
DREAMTEAM_REPO_OWNERS="$T/mk/new/deep/repo-owners.tsv" race before-mkdir 'ln -s "$T/tgt2" "$T/mk/new"' add raced lane-r
[ "$(cat "$T/rc")" = 1 ] && [ -z "$(ls -A "$T/tgt2")" ] && grep -q "is a symlink" "$T/err" && ok "a directory swapped for a symlink before it is created: refused, nothing made behind the symlink" || bad "mkdir race: rc=$(cat "$T/rc") tgt2=[$(ls -A "$T/tgt2" | tr '\n' ' ')] $(cat "$T/err")"
rm -rf "$T/mk"; mkdir -p "$T/mk"; DREAMTEAM_REPO_OWNERS="$T/mk/new/deep/repo-owners.tsv" om add made lane-m
[ "$?" = 0 ] && [ "$(cat "$T/mk/new/deep/repo-owners.tsv")" = $'made\tlane-m' ] && ok "missing directories that are plain are still created" || bad "plain mkdir: $(cat "$T/err")"
#     a lock that is a DANGLING symlink: the open would create its target; refused before any open
seed; cp "$M" "$T/before"; rm -f "$M.lock" "$T/nolock"; ln -s "$T/nolock" "$M.lock"; om add s lane-s; rc=$?
[ "$rc" = 1 ] && [ ! -e "$T/nolock" ] && cmp -s "$M" "$T/before" && ok "a lock that is a dangling symlink: refused, its target is not created" || bad "dangling lock: rc=$rc target=$(ls "$T/nolock" 2>&1)"

#     round 3: the map's DIRECTORY swapped for a symlink after its components were looked at and before it is entered
rm -rf "$T/cfg" "$T/realcfg"; mkdir -p "$T/cfg" "$T/realcfg"; printf 'alpha\tlane-a\n' > "$T/realcfg/repo-owners.tsv"; cp "$T/realcfg/repo-owners.tsv" "$T/before"
race before-enter 'rmdir "$T/cfg"; ln -s "$T/realcfg" "$T/cfg"' add raced lane-r
[ "$(cat "$T/rc")" = 1 ] && cmp -s "$T/realcfg/repo-owners.tsv" "$T/before" && [ "$(ls -A "$T/realcfg")" = repo-owners.tsv ] && grep -q "is a symlink" "$T/err" \
  && ok "the map's directory swapped for a symlink just before it is entered: refused, nothing made or written behind it" || bad "dir substitution: rc=$(cat "$T/rc") $(ls -A "$T/realcfg" | tr '\n' ' ') $(cat "$T/err")"
rm -f "$T/cfg"
#     round 3: the same swap with a DANGLING symlink: an open that follows it would CREATE its target before any
#     check could refuse; the no-follow open creates nothing
seed; cp "$M" "$T/before"; rm -f "$M.lock" "$T/nolock"
race before-lock-open 'ln -s "$T/nolock" "$M.lock"' add raced lane-r
[ "$(cat "$T/rc")" = 1 ] && [ ! -e "$T/nolock" ] && [ -L "$M.lock" ] && cmp -s "$M" "$T/before" && grep -q "(symlink)" "$T/err" \
  && ok "the lock swapped for a DANGLING symlink before the open: refused, its target is never created" || bad "dangling lock race: rc=$(cat "$T/rc") target=$(ls "$T/nolock" 2>&1) $(cat "$T/err")"
#     round 3: a symlink hidden by `..`: the text link/.. collapses to its parent, the kernel goes to the parent of the
#     link's TARGET. Every original component is looked at before the path is normalised.
rm -rf "$T/safe" "$T/far"; mkdir -p "$T/safe" "$T/far/sub"; ln -s "$T/far/sub" "$T/safe/link"; printf 'alpha\tlane-a\n' > "$T/safe/repo-owners.tsv"; cp "$T/safe/repo-owners.tsv" "$T/before"
DREAMTEAM_REPO_OWNERS="$T/safe/link/../repo-owners.tsv" om set alpha lane-b "2026-12-04 n"; rc=$?
[ "$rc" = 1 ] && grep -q "is a symlink ($T/safe/link)" "$T/err" && cmp -s "$T/safe/repo-owners.tsv" "$T/before" && [ "$(ls -A "$T/safe" | tr '\n' ' ')" = "link repo-owners.tsv " ] && [ -z "$(ls -A "$T/far" | grep -v '^sub$')" ] \
  && ok "a symlink followed by .. in the path: refused by name, nothing written at the collapsed path nor at the real one" || bad "link/..: rc=$rc $(cat "$T/err") safe=[$(ls -A "$T/safe" | tr '\n' ' ')] far=[$(ls -A "$T/far" | tr '\n' ' ')]"
DREAMTEAM_REPO_OWNERS="$T/safe/link/../repo-owners.tsv" om get alpha; [ "$?" = 1 ] && [ ! -s "$T/out" ] && ok "get refuses that path too" || bad "get through link/.."
#     round 4: the link is literally named `*`. Split by an unquoted expansion, that component would expand against
#     the caller's directory (here one holding the plain names a and b) and the real link would go unlooked at.
rm -rf "$T/safe" "$T/far" "$T/globcwd"; mkdir -p "$T/safe" "$T/far/sub" "$T/globcwd/a" "$T/globcwd/b"; ln -s "$T/far/sub" "$T/safe/*"; printf 'alpha\tlane-a\n' > "$T/safe/repo-owners.tsv"; cp "$T/safe/repo-owners.tsv" "$T/before"
( cd "$T/globcwd" && DREAMTEAM_REPO_OWNERS="$T/safe/*/../repo-owners.tsv" bash "$S" set alpha lane-b "2026-12-04 n" > "$T/out" 2> "$T/err"; echo $? > "$T/rc" )
[ "$(cat "$T/rc")" = 1 ] && grep -q -F "is a symlink ($T/safe/*)" "$T/err" && cmp -s "$T/safe/repo-owners.tsv" "$T/before" && [ "$(ls -A "$T/safe" | wc -l)" = 2 ] && [ "$(ls -A "$T/far")" = sub ] && [ -z "$(ls -A "$T/far/sub")" ] \
  && ok "a symlink literally named * followed by ..: looked at by its own name, refused, nothing written (no expansion against the caller's directory)" || bad "glob component: rc=$(cat "$T/rc") $(cat "$T/err") safe=[$(ls -A "$T/safe" | tr '\n' ' ')]"
rm -rf "$T/globdir"; mkdir -p "$T/globdir/[ab]?*"; ( cd "$T/globcwd" && DREAMTEAM_REPO_OWNERS="$T/globdir/[ab]?*/new/repo-owners.tsv" bash "$S" add g lane-g > "$T/out" 2> "$T/err"; echo $? > "$T/rc" )
[ "$(cat "$T/rc")" = 0 ] && [ "$(cat "$T/globdir/[ab]?*/new/repo-owners.tsv")" = $'g\tlane-g' ] && [ -z "$(ls -A "$T/globcwd/a" "$T/globcwd/b" | grep -v ':$')" ] && ok "a plain directory whose name is a glob pattern is used by that name, and a missing one under it is made there" || bad "glob-named dir: rc=$(cat "$T/rc") $(cat "$T/err")"

# 20. the backup is created, never opened over something: a taken name gets a counter, a symlink there is not followed
mkdir -p "$T/fixdate"; printf '#!/bin/sh\n[ "$1" = "+%%Y%%m%%d-%%H%%M%%S" ] && { echo 20260101-000000; exit 0; }\nexec %s "$@"\n' "$(command -v date)" > "$T/fixdate/date"; chmod +x "$T/fixdate/date"
seed; cp "$M" "$T/before"
RACE_PATH="$T/fixdate:$PATH" race before-backup 'B="$M.bak-20260101-000000-$(cat "$T/pid")"; echo OLDER-BACKUP > "$B"' set alpha lane-b "2026-12-04 n"
B="$M.bak-20260101-000000-$(cat "$T/pid")"
[ "$(cat "$T/rc")" = 0 ] && [ "$(cat "$B")" = OLDER-BACKUP ] && cmp -s "$B-1" "$T/before" && [ "$(baks)" = 2 ] && grep -q "backup ${B##*/}-1" "$T/out" \
  && ok "a backup name that is taken: the older backup is untouched, this one goes beside it with a counter and is named" || bad "backup collision: rc=$(cat "$T/rc") $(ls "$T/cfg" | tr '\n' ' ')"
seed; cp "$M" "$T/before"; echo SENTINEL > "$T/sent"
RACE_PATH="$T/fixdate:$PATH" race before-backup 'ln -s "$T/sent" "$M.bak-20260101-000000-$(cat "$T/pid")"' set alpha lane-b "2026-12-04 n"
B="$M.bak-20260101-000000-$(cat "$T/pid")"
[ "$(cat "$T/rc")" = 0 ] && [ "$(cat "$T/sent")" = SENTINEL ] && [ -L "$B" ] && cmp -s "$B-1" "$T/before" && ok "a symlink at the backup's name: not followed, its target untouched, the backup made beside it" || bad "backup symlink: rc=$(cat "$T/rc") sent=$(cat "$T/sent")"
seed; cp "$M" "$T/before"
RACE_PATH="$T/fixdate:$PATH" race before-backup 'for n in "" -1 -2 -3 -4 -5 -6 -7 -8 -9; do ln -s /dev/null "$M.bak-20260101-000000-$(cat "$T/pid")$n"; done' set alpha lane-b "2026-12-04 n"
[ "$(cat "$T/rc")" = 1 ] && cmp -s "$M" "$T/before" && grep -q "backup" "$T/err" && ok "symlinks to a device at every backup name (they pass a no-clobber open): no backup, so nothing written" || bad "device backup: rc=$(cat "$T/rc") $(cat "$T/err")"
seed; om set alpha lane-b "2026-12-04 n"; b=$(ls "$T/cfg" | grep '^repo-owners\.tsv\.bak-'); [ "$(stat -c %a "$T/cfg/$b")" = "$(stat -c %a "$M")" ] && [ ! -L "$T/cfg/$b" ] && ok "the backup has the map's mode" || bad "backup mode"

# 21. queued and concurrent writers, and what a reader sees. Every overlap is FORCED and every process is ours by pid:
#     each writer has its OWN barrier (a FIFO pair at a named point of the tool), each background job's pid is kept
#     and waited for by that pid, and "it is waiting for the lock" is said by the queued writer ITSELF: its barrier
#     is about-to-wait, a point the tool reaches only after it has found the lock held and before it waits for it.
declare -A BG=()
start() {  # start <tag> <point> <owner-map args…>: a writer that stops at <point>; returns once it is there
  local tag="$1" point="$2"; shift 2; rm -f "$T/fifo.$tag" "$T/fifo.$tag.go" "$T/rc.$tag" "$T/pid.$tag"; mkfifo "$T/fifo.$tag" "$T/fifo.$tag.go"
  ( DREAMTEAM_OWNER_MAP_WAIT=30 DREAMTEAM_OWNER_MAP_TEST_PAUSE="$point" DREAMTEAM_OWNER_MAP_TEST_FIFO="$T/fifo.$tag" \
      bash -c 'echo $$ > "$0"; exec bash "$@"' "$T/pid.$tag" "$S" "$@" > "$T/out.$tag" 2> "$T/err.$tag"; echo $? > "$T/rc.$tag" ) &
  BG[$tag]=$!
  timeout 10 cat "$T/fifo.$tag" > /dev/null          # returns when the tool has said it is at the point
}
go() { timeout 10 bash -c 'echo go > "$0"' "$T/fifo.$1.go"; }
done_() { wait "${BG[$1]}"; RC=$(cat "$T/rc.$1" 2>/dev/null); }   # the job's own pid (waited for in THIS shell), then the tool's exit code in RC
#     (a) the same key added by two: A holds the lock, stopped just before it publishes; B finds the lock held and
#         says so at its own barrier, then waits; then one line, both exit 0, and B SAYS it found the key there
seed
start A before-publish add same lane-s; sa=$?; start B about-to-wait add same lane-s; sb=$?; q=$sb; go B
mid=$(grep -c -P '^same\t' "$M"); go A; done_ A; ra=$RC; done_ B; rb=$RC
[ "$sa$sb$q" = 000 ] && [ "$mid" = 0 ] && [ "$ra$rb" = 00 ] && [ "$(grep -c -P '^same\t' "$M")" = 1 ] && [ "$(wc -l < "$M")" = 4 ] && grep -q "unchanged (same is lane-s)" "$T/out.B" \
  && ok "the same key added by two writers, each behind its own barrier, overlap forced: one line, both exit 0, the queued one finds it there" || bad "same-key adds: barriers=$sa$sb queued=$q rc=$ra/$rb lines=$(grep -c -P '^same\t' "$M") out.B=$(cat "$T/out.B" 2>&1)"
#         control: a writer that finds the lock FREE never stops at about-to-wait (nobody says "go" here)
seed; rm -f "$T/fifo.F" "$T/fifo.F.go"; mkfifo "$T/fifo.F" "$T/fifo.F.go"
DREAMTEAM_OWNER_MAP_TEST_PAUSE=about-to-wait DREAMTEAM_OWNER_MAP_TEST_FIFO="$T/fifo.F" timeout 10 bash "$S" add free lane-f > "$T/out" 2> "$T/err"; rc=$?
[ "$rc" = 0 ] && grep -q -P '^free\tlane-f$' "$M" && ok "a writer that finds the lock free does not stop at about-to-wait" || bad "free lock: rc=$rc (124 = it waited at the barrier)"
#     (b) a queued writer works from the map as it is AFTER its wait: A publishes a row for one key while B, already
#         queued, changes another; both changes are there
seed
start A before-publish add held lane-h; sa=$?; start B about-to-wait set alpha lane-q "2026-12-04 queued"; sb=$?; q=$sb; go B
go A; done_ A; ra=$RC; done_ B; rb=$RC
[ "$sa$sb$q" = 000 ] && [ "$ra$rb" = 00 ] && grep -q -P '^held\tlane-h$' "$M" && [ "$(sed -n 1p "$M")" = $'alpha\tlane-q\t2026-12-04 queued' ] && [ "$(wc -l < "$M")" = 4 ] \
  && ok "a queued writer reads the map after its wait: the holder's row and its own change are both there" || bad "queued writer: barriers=$sa$sb queued=$q rc=$ra/$rb $(cat -A "$M" | tr '\n' ' ')"
#     (c) readers sampling ACROSS the publication: two readers (a plain open of the name, and the tool's own list)
#         take snapshots without pause from before the writer is released until after it has finished; every
#         snapshot that was read is, byte for byte, the exact old file or the exact new one. Nothing else, ever.
seed; cp "$M" "$T/old"; { printf 'alpha\tlane-b\t2026-12-04 n\n'; tail -n +2 "$T/old"; } > "$T/new"
reader() {  # reader <tag> <command…>: sample until $T/stop exists; counts in $T/seen.<tag>: old new other failed
  local tag="$1" o=0 n=0 x=0 f=0; shift
  while [ ! -e "$T/stop" ]; do
    if "$@" > "$T/snap.$tag" 2>/dev/null; then
      if cmp -s "$T/snap.$tag" "$T/old"; then o=$((o + 1)); elif cmp -s "$T/snap.$tag" "$T/new"; then n=$((n + 1)); else x=$((x + 1)); cp "$T/snap.$tag" "$T/odd.$tag.$x"; fi
    else f=$((f + 1)); fi
    echo "$o $n $x $f" > "$T/seen.$tag"
  done
}
rm -f "$T/stop" "$T"/seen.*
start A before-publish set alpha lane-b "2026-12-04 n"; sa=$?
reader open cat "$M" & R1=$!; reader list bash "$S" list & R2=$!
for _ in $(seq 1 200); do [ "$(cut -d' ' -f1 "$T/seen.open" 2>/dev/null || echo 0)" -ge 5 ] && [ "$(cut -d' ' -f1 "$T/seen.list" 2>/dev/null || echo 0)" -ge 2 ] && break; sleep 0.05; done
go A; done_ A; ra=$RC
for _ in $(seq 1 200); do [ "$(cut -d' ' -f2 "$T/seen.open" 2>/dev/null || echo 0)" -ge 5 ] && [ "$(cut -d' ' -f2 "$T/seen.list" 2>/dev/null || echo 0)" -ge 2 ] && break; sleep 0.05; done
: > "$T/stop"; wait "$R1"; wait "$R2"
read -r o1 n1 x1 f1 < "$T/seen.open"; read -r o2 n2 x2 f2 < "$T/seen.list"
[ "$sa" = 0 ] && [ "$ra" = 0 ] && [ "$x1$x2" = 00 ] && [ "$f1$f2" = 00 ] && [ "$o1" -ge 5 ] && [ "$n1" -ge 5 ] && [ "$o2" -ge 2 ] && [ "$n2" -ge 2 ] && cmp -s "$M" "$T/new" \
  && ok "readers sampling across the publication ($((o1 + n1)) opens, $((o2 + n2)) lists): every snapshot is the exact old file or the exact new one, none failed, none was anything else" || bad "readers across publication: open old=$o1 new=$n1 other=$x1 failed=$f1; list old=$o2 new=$n2 other=$x2 failed=$f2; rc=$ra"
#         a reader whose open is overtaken by a publication (stopped between its open and its check, a writer
#         publishes, it goes on): it looks again and gives the whole new file; it does not call the map a symlink
seed; cp "$M" "$T/old"; { printf 'alpha\tlane-b\t2026-12-04 n\n'; tail -n +2 "$T/old"; } > "$T/new"
start R after-map-open list; sr=$?
bash "$S" set alpha lane-b "2026-12-04 n" > /dev/null 2>&1; rw=$?
go R; done_ R
[ "$sr" = 0 ] && [ "$rw" = 0 ] && [ "$RC" = 0 ] && cmp -s "$T/out.R" "$T/new" && ok "a reader overtaken by a publication between its open and its check looks again: the whole new file, exit 0" || bad "overtaken reader: start=$sr writer=$rw rc=$RC $(cat "$T/err.R" 2>&1)"
#         and a descriptor opened before the change still reads the whole old file; the name holds a new inode
seed; cp "$M" "$T/before"; exec 6< "$M"; i0=$(stat -c %i "$M"); om set alpha lane-b "2026-12-04 n"
[ "$(stat -c %i "$M")" != "$i0" ] && cmp -s "$T/before" /proc/self/fd/6 && ! cmp -s "$M" "$T/before" && ok "a descriptor opened before a change still reads the whole old file: the map is replaced by a rename, never written in place" || bad "reader descriptor: the open file changed under the reader"
exec 6<&-

# 16. the rule is written down
grep -q "owner-map.sh" "$ROOT/docs/CHECKS.md" && grep -qi "nobody writes the file whole\|never written whole" "$ROOT/docs/CHECKS.md" && ok "docs/CHECKS.md carries the rule and the tool" || bad "docs/CHECKS.md lacks the rule"

# 17. a retired lane cannot hold an owner (Sen 2026-12-22 14:3x: palace-nemotron held five keys a week after it stopped)
seed; cp "$M" "$T/before"; om add delta retired-lane "2026-12-22 x"; rc=$?
[ "$rc" = 6 ] && cmp -s "$M" "$T/before" && [ "$(baks)" = 0 ] && grep -q "retired-lane is not a known lane" "$T/err" \
  && ok "add to an unknown lane: exit 6, nothing written, the message names the lane" || bad "add unknown: rc=$rc $(cat "$T/err")"
om set alpha retired-lane "2026-12-22 x"; rc=$?
[ "$rc" = 6 ] && cmp -s "$M" "$T/before" && ok "set to an unknown lane: exit 6, nothing written" || bad "set unknown: rc=$rc"
seed; om add delta realm; [ "$?" = 6 ] && ok "a lane that is only a part of a known name (realm, realmwatch) is unknown" || bad "substring lane accepted"
om set alpha lane-b "2026-12-22 moved"; [ "$?" = 0 ] && grep -q $'^alpha\tlane-b' "$M" && ok "set to a known lane still works" || bad "set known: $(cat "$T/err")"
: > "$T/none"; seed; DREAMTEAM_OWNER_MAP_LANES="$T/none" om add delta lane-a; rc=$?
[ "$rc" = 6 ] && grep -q "no lane name could be read" "$T/err" && ok "no lane name readable: exit 6, never a pass" || bad "no names: rc=$rc $(cat "$T/err")"
printf 'Not A Lane\n../up\n' > "$T/junk"; seed; DREAMTEAM_OWNER_MAP_LANES="$T/junk" om check; rc=$?
[ "$rc" = 6 ] && grep -q "no lane name could be read" "$T/err" && ok "a seam of only non-names: exit 6 (each line must be a lane name)" || bad "junk seam: rc=$rc $(cat "$T/err")"
seed; printf 'stale\tretired-lane\n' >> "$M"; om check; rc=$?
[ "$rc" = 1 ] && [ "$(cat "$T/out")" = $'stale\tretired-lane' ] && ok "check: prints the line whose lane is unknown, exit 1" || bad "check: rc=$rc $(cat -A "$T/out")"
seed; om check; rc=$?
[ "$rc" = 0 ] && [ ! -s "$T/out" ] && ok "check: every lane known, exit 0 and no output" || bad "check clean: rc=$rc $(cat "$T/out")"
om check extra; [ "$?" = 22 ] && ok "check takes no argument" || bad "check with an argument"
# the real sources (known_lanes.py), hermetic: a throwaway root with the libs, a fixture catalog, an overlay, no registry
R2="$T/root"; mkdir -p "$R2/scripts/lib"; cp "$ROOT"/scripts/lib/{config_merge,org_lookup}.py "$R2/scripts/lib/"; cp "${KNOWN_LANES_PY:-$ROOT/scripts/lib/known_lanes.py}" "$R2/scripts/lib/known_lanes.py"
printf '{"org": {}}\n' > "$R2/config.json"; printf '{"ownerMap": {"knownLanes": ["far-lane", "Bad Name"]}}\n' > "$R2/config.testhost.json"
printf 'agents:\n  - id: cat-lane\n    status: active\n    aliases: [cat-deadlines, "Bad Alias", 7]\n  - id: old-lane\n    status: retired\n    aliases: [old-alias]\n  - id: plain-lane\n    aliases: xy\n' > "$T/agents.yaml"
kl() { env -u DREAMTEAM_OWNER_MAP_LANES CLAUDE_PLUGIN_ROOT="$R2" DREAMTEAM_HOST=testhost DREAMTEAM_AGENTS_CATALOG="$T/agents.yaml" "$@"; }
seed; kl bash "$S" add k1 cat-lane >/dev/null 2>&1; [ "$?" = 0 ] && ok "known: an active catalog id" || bad "catalog id refused"
seed; kl bash "$S" add k2 plain-lane >/dev/null 2>&1; [ "$?" = 0 ] && ok "known: a catalog id with no status" || bad "no-status id refused"
seed; kl bash "$S" add k3 far-lane >/dev/null 2>&1; [ "$?" = 0 ] && ok "known: a lane in the overlay's knownLanes" || bad "overlay lane refused"
seed; kl bash "$S" add k4 old-lane >/dev/null 2>&1; [ "$?" = 6 ] && ok "unknown: a retired catalog id" || bad "retired id accepted"
seed; kl bash "$S" add k6 cat-deadlines >/dev/null 2>&1; [ "$?" = 0 ] && ok "known: an active agent's catalog alias (Flow 5550c573)" || bad "catalog alias refused"
seed; kl bash "$S" add k7 old-alias >/dev/null 2>&1; [ "$?" = 6 ] && ok "unknown: a retired agent's alias" || bad "retired alias accepted"
seed; kl bash "$S" add k8 x >/dev/null 2>&1; [ "$?" = 6 ] && ok "unknown: a letter of an aliases string (a string is not a list)" || bad "aliases string split"
seed; kl DREAMTEAM_AGENTS_CATALOG=off DREAMTEAM_HOST=nohost bash "$S" add k5 cat-lane >/dev/null 2> "$T/err"; rc=$?
[ "$rc" = 6 ] && grep -q "no lane name could be read" "$T/err" && ok "no source readable: exit 6" || bad "no source: rc=$rc $(cat "$T/err")"
kl DREAMTEAM_AGENTS_CATALOG=off DREAMTEAM_HOST=nohost python3 -I "$R2/scripts/lib/known_lanes.py" "$R2" > "$T/out" 2>/dev/null; rc=$?
[ "$rc" = 1 ] && [ ! -s "$T/out" ] && ok "known_lanes.py itself: no source read is exit 1, no names" || bad "helper no source: rc=$rc $(cat "$T/out")"
kl python3 -I "$R2/scripts/lib/known_lanes.py" "$R2" > "$T/out" 2>/dev/null; rc=$?
[ "$rc" = 0 ] && [ "$(tr '\n' ' ' < "$T/out")" = "cat-deadlines cat-lane far-lane plain-lane " ] && ok "known_lanes.py itself: the names, sorted, the bad overlay entry and bad aliases dropped, a string aliases not split, exit 0" || bad "helper ok: rc=$rc $(cat "$T/out")"

echo "owner-map: $PASS passed, $FAIL failed"; [ "$FAIL" -eq 0 ]
