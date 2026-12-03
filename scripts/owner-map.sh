#!/usr/bin/env bash
# dreamteam — owner-map.sh: change ONE line of the owner map, under a lock, from the live file.
#
#   owner-map.sh get <key>                    print the key's lane (exit 1 when the key is not in the map)
#   owner-map.sh list                         print the map
#   owner-map.sh add <key> <lane> [note]      add the key; the same lane already there is "unchanged"; another lane
#                                             already there is refused (exit 3): say `set` when you mean to move it
#   owner-map.sh set <key> <lane> [note]      add the key, or replace its line where it stands
#
# The map (`~/.config/dreamteam/repo-owners.tsv`, or $DREAMTEAM_REPO_OWNERS) is `key<TAB>lane[<TAB>note]` per line; the
# key is a directory name or `owner/repo`. CHECK unpushed-commits and CHECK interface-issues route by it.
#
# Why this exists (2026-12-02, Flow row 6e8d79a8): the map is one file written by several lanes. A lane added its line
# by writing the WHOLE file from a copy made hours before, and six rows another lane had added in between were gone
# for four hours. A dated backup did not help: nobody knew rows were missing. So nobody writes the file whole. A
# change is one line, made here:
#   - under `flock` on <map>.lock for the read, the change and the rename (waits up to 10 s, then exit 75);
#   - from the LIVE file, read inside the lock; every other line is carried over byte for byte, and that is CHECKED
#     before the rename (the lines that are not the key's must be identical before and after, in order);
#   - a dated copy first (<map>.bak-YYYYMMDD-HHMMSS-<pid>), then a temp file in the same directory and `mv -T`;
#   - duplicates of the key are folded into its first line (append + dedupe); other keys are never touched.
# Refused: a map that is a symlink or not a plain file, a key or lane that is not plain (below), a tab or newline
# in the note. Exit: 0 done or unchanged · 1 not in the map (get) or a failure · 3 the key has another lane (add) ·
# 22 bad arguments · 75 the lock is held.
set -uo pipefail
MAP="${DREAMTEAM_REPO_OWNERS:-$HOME/.config/dreamteam/repo-owners.tsv}"
usage() { echo "usage: owner-map.sh get <key> | list | add <key> <lane> [note] | set <key> <lane> [note]" >&2; exit 22; }
fail() { echo "owner-map: $1" >&2; exit "${2:-1}"; }

verb="${1:-}"; [ -n "$verb" ] || usage
case "$verb" in
  list) [ "$#" -eq 1 ] || usage ;;
  get)  [ "$#" -eq 2 ] || usage ;;
  add|set) [ "$#" -ge 3 ] && [ "$#" -le 4 ] || usage ;;
  *) usage ;;
esac
case "$MAP" in /*) ;; *) fail "the map path must be absolute" 22 ;; esac
[ ! -L "$MAP" ] || fail "the map is a symlink: refused"
if [ -e "$MAP" ] && [ ! -f "$MAP" ]; then fail "the map is not a plain file: refused"; fi

key="${2:-}"; lane="${3:-}"; note="${4:-}"
if [ "$verb" != list ]; then
  [[ "$key" =~ ^[A-Za-z0-9._-]+(/[A-Za-z0-9._-]+)?$ ]] || fail "the key must be a directory name or owner/repo ([A-Za-z0-9._-])" 22
  case "/$key/" in */./*|*/../*) fail "the key must not be . or .." 22 ;; esac
fi
if [ "$verb" = add ] || [ "$verb" = set ]; then
  [[ "$lane" =~ ^[a-z0-9][a-z0-9-]{0,62}$ ]] || fail "the lane must be a plain lane name ([a-z0-9-])" 22
  case "$note" in *$'\t'*|*$'\n'*|*$'\r'*) fail "the note holds a tab or a newline" 22 ;; esac
fi

lookup() { LOOKUP="$1" awk -F '\t' '$1 == ENVIRON["LOOKUP"] { print $2; found = 1; exit } END { exit found ? 0 : 1 }' "$MAP"; }

case "$verb" in
  list) [ -f "$MAP" ] || fail "no map at $MAP"; cat -- "$MAP" || fail "the map could not be read"; exit 0 ;;
  get)  [ -f "$MAP" ] || fail "no map at $MAP"; lookup "$key"; exit $? ;;
esac

# --- add / set: everything below happens under the lock -----------------------------------------------------------
dir=$(dirname -- "$MAP"); mkdir -p -- "$dir" 2>/dev/null && [ -d "$dir" ] || fail "no directory $dir"
LOCK="$MAP.lock"
if [ -L "$LOCK" ] || { [ -e "$LOCK" ] && { [ ! -f "$LOCK" ] || [ ! -O "$LOCK" ]; }; }; then fail "the lock file is not a plain file of ours: refused"; fi
exec 9>> "$LOCK" || fail "the lock file could not be opened"
flock -w "${DREAMTEAM_OWNER_MAP_WAIT:-10}" 9 || fail "the lock is held (another change is being made)" 75

[ ! -L "$MAP" ] || fail "the map is a symlink: refused"
[ -e "$MAP" ] || : >> "$MAP" || fail "the map could not be created"
[ -f "$MAP" ] || fail "the map is not a plain file: refused"
tmp=$(mktemp "$dir/.repo-owners.XXXXXX") || fail "no temp file in $dir"
old=$(mktemp "$dir/.repo-owners.XXXXXX") || { rm -f -- "$tmp"; fail "no temp file in $dir"; }
trap 'rm -f -- "$tmp" "$old"' EXIT
cat -- "$MAP" > "$old" || fail "the map could not be read"         # ONE read of the live file; all work is on it

cur=$(LOOKUP="$key" awk -F '\t' '$1 == ENVIRON["LOOKUP"] { print $2; exit }' "$old")
n=$(LOOKUP="$key" awk -F '\t' '$1 == ENVIRON["LOOKUP"] { c++ } END { print c + 0 }' "$old")
if [ "$verb" = add ] && [ "$n" -gt 0 ]; then
  if [ "$cur" = "$lane" ] && [ "$n" -eq 1 ]; then echo "owner-map: unchanged ($key is $lane)"; exit 0; fi
  [ "$cur" = "$lane" ] || fail "$key is $cur in the map; use set to move it to $lane" 3
fi
new="$key"$'\t'"$lane"; [ -n "$note" ] && new="$new"$'\t'"$note"
if [ "$n" -eq 1 ] && LOOKUP="$key" NEW="$new" awk -F '\t' '$1 == ENVIRON["LOOKUP"] && $0 == ENVIRON["NEW"] { same = 1 } END { exit same ? 0 : 1 }' "$old"; then
  echo "owner-map: unchanged ($key is $lane)"; exit 0
fi
# the key's first line is replaced where it stands, its later duplicates are dropped, a new key goes last; a last line
# without a newline is completed, never joined to the new one
LOOKUP="$key" NEW="$new" awk -F '\t' '
  $1 == ENVIRON["LOOKUP"] { if (!done) { print ENVIRON["NEW"]; done = 1 } ; next }
  { print }
  END { if (!done) print ENVIRON["NEW"] }' "$old" > "$tmp" || fail "the new map could not be written"

# checked before the rename: every line that is not the key's is carried over, in order; the key has exactly one line
if ! cmp -s <(LOOKUP="$key" awk -F '\t' '$1 != ENVIRON["LOOKUP"]' "$old") <(LOOKUP="$key" awk -F '\t' '$1 != ENVIRON["LOOKUP"]' "$tmp"); then
  fail "the other lines would change: nothing written"
fi
[ "$(LOOKUP="$key" awk -F '\t' '$1 == ENVIRON["LOOKUP"] { c++ } END { print c + 0 }' "$tmp")" = 1 ] || fail "the key would not have exactly one line: nothing written"
cmp -s -- "$old" "$MAP" || fail "the map changed while the lock was held (someone wrote it without this tool): nothing written"

bak="$MAP.bak-$(date +%Y%m%d-%H%M%S)-$$"
if [ -s "$old" ]; then cp -p -- "$MAP" "$bak" || fail "the backup could not be made: nothing written"; fi
chmod --reference="$MAP" -- "$tmp" 2>/dev/null || true
mv -T -f -- "$tmp" "$MAP" || fail "the map could not be replaced"
if [ "$n" -eq 0 ]; then echo "owner-map: added $key → $lane ($(wc -l < "$MAP") lines; backup ${bak##*/})"
else echo "owner-map: $key: ${cur:-?} → $lane$([ "$n" -gt 1 ] && echo ", $((n - 1)) duplicate line(s) folded") ($(wc -l < "$MAP") lines; backup ${bak##*/})"; fi
