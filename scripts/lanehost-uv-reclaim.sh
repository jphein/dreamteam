#!/usr/bin/env bash
# dreamteam: reclaim uv archive entries no environment uses, on a lane host (Sen 2026-12-24 21:24, Flow 4c2320a3:
# gpu0 / at 82%, 4.3 GiB of its 6.3 GiB uv cache was in files no venv linked).
#
#   lanehost-uv-reclaim.sh            dry run: measure and decide, remove nothing
#   lanehost-uv-reclaim.sh --commit   remove each eligible entry, then `uv cache prune`
#
# Why uv's own tools miss it: a venv's files are HARD LINKS into <cache>/archive-v0/<id>/ (uv's default link mode),
# and `uv cache prune` keeps every archive entry its index still points at, whether or not any environment still
# links it. Measured on gpu1 2026-12-24 21:28 (uv 0.13.9): a file's link count is 2 with the venv and 1 once the venv
# is gone, `uv cache prune` keeps the orphaned entry, and after the entry is deleted a reinstall downloads it again
# and imports fine. So an entry whose every file has one link is a copy of what the index can fetch again.
#
# An entry <cache>/archive-v0/<id> is removed ONLY when every one of these holds (the first that fails is counted):
#   dir        a real directory, not a symlink (anything else in archive-v0 is never touched, only counted)
#   symlinked  no symlink under UVR_SCAN_DIRS points into it (uv's symlink link mode: a link count cannot see those)
#   linked     no regular file inside has more than one link (some environment, venv or uv's own, still uses it)
#   recent     nothing inside, the entry itself included, was modified in the last UVR_DAYS days (default 14)
# The decision and the removal both run while this script holds <cache>/.lock EXCLUSIVELY. uv holds that lock shared
# while it runs (probed 21:29: an exclusive non-blocking flock reads busy during `uv run`, and a uv started while we
# hold it waits), so no uv can link an entry between the check and the removal. A busy lock means nothing is
# reclaimed this run: a fact, not a failure. A cache with no .lock is refused (a uv that does not lock).
#
# An entry is renamed to archive-v0/.reclaim-trash/<id> first and deleted there (Flow f05bfb5f). The index still names the entry,
# so a run stopped in the middle of a plain rm -rf would leave half a package that uv installs as it is; a missing one it fetches
# again. The move is one rename call, never `mv`, which copies and then deletes when a rename is refused (Flow 2e790020); an
# entry that cannot be renamed stays. The trash is inside archive-v0 because that can be a mount of its own, and a rename
# never crosses a mount (Flow 28f696f6).
# What a stopped run left in the trash is cleared by the next --commit, under the same lock, or by any `uv cache prune`:
# it deletes what the index does not name in archive-v0, dot-directories too, and waits for the lock while this script holds
# it (probed 2027-01-01, uv 0.13.9).
#
# Fails closed (rc 1, nothing removed): a symlink scan that fails or times out, a cache, archive or trash dir that is a
# symlink, no .lock. A removal or the closing `uv cache prune` that fails is rc 1 after the rest is done.
# Output: one summary line on stdout, `uv archive: …`, for the weekly prune's CHECK line; removed entries on stderr.
# Seams: UVR_CACHE (default $UV_CACHE_DIR, else ~/.cache/uv), UVR_DAYS, UVR_SCAN_DIRS (':'-separated; default
# ~/srv:~/Projects:~/.local:~/.cache, the ones that exist), UVR_SCAN_TIMEOUT (seconds, default 900).
set -uo pipefail
commit=0
case "${1-}" in --commit) commit=1 ;; "") ;; *) echo "uv archive: usage: lanehost-uv-reclaim.sh [--commit]"; exit 22 ;; esac
cache="${UVR_CACHE:-${UV_CACHE_DIR:-$HOME/.cache/uv}}" days="${UVR_DAYS:-14}" tmo="${UVR_SCAN_TIMEOUT:-900}"
scan="${UVR_SCAN_DIRS:-$HOME/srv:$HOME/Projects:$HOME/.local:$HOME/.cache}"
[[ "$days" =~ ^[0-9]{1,4}$ ]] && [ "$((10#$days))" -ge 1 ] || { echo "uv archive: UVR_DAYS is not a number of days (1 to 9999); nothing reclaimed"; exit 1; }
[[ "$tmo" =~ ^[0-9]{1,5}$ ]] || { echo "uv archive: UVR_SCAN_TIMEOUT is not a number of seconds; nothing reclaimed"; exit 1; }
days=$((10#$days))
[ -e "$cache" ] || { echo "uv archive: no uv cache at $cache; nothing to reclaim"; exit 0; }
[ -d "$cache" ] && [ ! -L "$cache" ] || { echo "uv archive: cache $cache is not a real directory; nothing reclaimed"; exit 1; }
A="$cache/archive-v0"
[ -e "$A" ] || { echo "uv archive: no archive-v0 in $cache; nothing to reclaim"; exit 0; }
[ -d "$A" ] && [ ! -L "$A" ] || { echo "uv archive: $A is not a real directory; nothing reclaimed"; exit 1; }
A=$(cd -P -- "$A" && pwd -P) || { echo "uv archive: $A not readable; nothing reclaimed"; exit 1; }
[ -f "$cache/.lock" ] && [ ! -L "$cache/.lock" ] || { echo "uv archive: no $cache/.lock (a uv that does not lock its cache); nothing reclaimed"; exit 1; }

# --- which entries does a symlink point into? (uv's symlink link mode leaves every link count at 1) ----------------
# The cache itself is not scanned: uv's index (wheels-v*, sdists-v*) points at archive entries with symlinks, so
# every entry has one (gpu0 dry run 2026-12-24 21:3x: 650 of 650 "symlinked", 484 from wheels-v8, 166 from
# sdists-v11). Those are the pointers `uv cache prune` drops when they dangle, not environments.
creal=$(cd -P -- "$cache" && pwd -P) || { echo "uv archive: cache $cache not readable; nothing reclaimed"; exit 1; }
dirs=()
IFS=: read -r -a cand <<< "$scan"
for d in "${cand[@]}"; do [ -n "$d" ] && [ -d "$d" ] && dirs+=("$d"); done
declare -A linked_by_symlink=()
if [ ${#dirs[@]} -gt 0 ]; then
  out=$(timeout -k 10 "$tmo" nice -n 15 ionice -c3 find "${dirs[@]}" -xdev \( -path "$cache" -o -path "$creal" \) -prune -o -type l -print0 2>/dev/null | while IFS= read -r -d '' l; do
          t=$(readlink -f -- "$l" 2>/dev/null) || continue
          case "$t" in "$A"/*) r=${t#"$A"/}; printf '%s\n' "${r%%/*}" ;; esac
        done; exit "${PIPESTATUS[0]}")
  rc=$?
  [ "$rc" = 0 ] || { echo "uv archive: the symlink scan failed or timed out (rc $rc) under ${dirs[*]}; nothing reclaimed"; exit 1; }
  while IFS= read -r id; do [ -n "$id" ] && linked_by_symlink["$id"]=1; done <<< "$out"
fi

# --- hold uv's cache lock exclusively for the decision and the removal ------------------------------------------
exec 9<> "$cache/.lock" || { echo "uv archive: $cache/.lock not openable; nothing reclaimed"; exit 1; }
if ! flock -n -x 9; then echo "uv archive: uv is running (its cache lock is held); nothing reclaimed this run"; exit 0; fi

trash="$A/.reclaim-trash"
declare -A why=()
eligible=() total=0 notdir=0
for e in "$A"/* "$A"/.[!.]*; do
  [ -e "$e" ] || [ -L "$e" ] || continue
  [ "$e" != "$trash" ] || continue   # looked at below
  total=$((total+1))
  id=${e##*/}
  if [ -L "$e" ] || [ ! -d "$e" ]; then notdir=$((notdir+1)); continue; fi
  if [ -n "${linked_by_symlink[$id]-}" ]; then why[symlinked]=$(( ${why[symlinked]-0} + 1 )); continue; fi
  if [ -n "$(find "$e" -type f -links +1 -print -quit 2>/dev/null)" ]; then why[linked]=$(( ${why[linked]-0} + 1 )); continue; fi
  if [ -n "$(find "$e" -newermt "$days days ago" -print -quit 2>/dev/null)" ]; then why[recent]=$(( ${why[recent]-0} + 1 )); continue; fi
  eligible+=("$e")
done
kept=""
for r in symlinked linked recent; do [ -z "${why[$r]-}" ] || kept+="${kept:+, }$r ${why[$r]}"; done
kept=${kept:-none}; [ "$notdir" = 0 ] || kept+=", not dirs $notdir (untouched)"
if [ -L "$trash" ] || { [ -e "$trash" ] && [ ! -d "$trash" ]; }; then echo "uv archive: $trash is not a real directory; nothing reclaimed"; exit 1; fi
stale=0 note=""
for e in "$trash"/* "$trash"/.[!.]*; do if [ -e "$e" ] || [ -L "$e" ]; then stale=$((stale+1)); fi; done
[ "$stale" = 0 ] || note="; $stale left by a stopped run"
gib() { awk -v k="$1" 'BEGIN { printf "%.1f", int(k / 1048576 * 10) / 10 }'; }   # KiB in, GiB out, rounded DOWN

if [ "$commit" = 0 ]; then
  kb=0; for e in ${eligible[@]+"${eligible[@]}"}; do k=$(du -sk -- "$e" 2>/dev/null | cut -f1); kb=$((kb + ${k:-0})); done
  echo "uv archive: dry run, ${#eligible[@]} of $total entries eligible ($(gib $kb) GiB); kept: $kept$note"
  exit 0
fi
rename() { python3 -I -c 'import os, sys; os.rename(sys.argv[1], sys.argv[2])' "$1" "$2" 2>/dev/null; }
removed=0 kb=0 failed="" stuck=0 first=""
if [ "$stale" -gt 0 ]; then
  if rm -rf -- "$trash" 2>/dev/null && [ ! -e "$trash" ]; then note+=" cleared"; else failed="$stale left by a stopped run not cleared"; note=""; fi
fi
mkdir -p -- "$trash" 2>/dev/null
for e in ${eligible[@]+"${eligible[@]}"}; do
  k=$(du -sk -- "$e" 2>/dev/null | cut -f1)
  gone="$trash/${e##*/}"
  if ! rename "$e" "$gone"; then stuck=$((stuck+1)); first=${first:-${e##*/}}; continue; fi
  if rm -rf -- "$gone" 2>/dev/null && [ ! -e "$e" ] && [ ! -e "$gone" ]; then removed=$((removed+1)); kb=$((kb + ${k:-0}))
    printf 'removed %q (%s KiB)\n' "$e" "${k:-?}" >&2
  else failed+="${failed:+, }removing ${e##*/} failed"; fi
done
[ "$stuck" = 0 ] || failed+="${failed:+, }$stuck not moved out of archive-v0 in one step (the first: $first; is archive-v0 not writable, is $trash a mount of its own, or is there a leftover of the same name in $trash?)"
rmdir -- "$trash" 2>/dev/null   # stays only with something in it
flock -u 9; exec 9>&-
# the index may still point at what is gone: uv fetches it again when asked (the probe above); prune drops what dangles
if command -v uv > /dev/null 2>&1; then
  UV_CACHE_DIR="$cache" timeout -k 10 1800 nice -n 15 ionice -c3 uv cache prune < /dev/null > /dev/null 2>&1 || failed+="${failed:+, }uv cache prune failed"
fi
echo "uv archive: $removed of $total entries removed ($(gib $kb) GiB) of ${#eligible[@]} eligible; kept: $kept$note${failed:+; $failed}"
[ -z "$failed" ]
