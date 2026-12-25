#!/usr/bin/env bash
# dreamteam — mark a gate clone disposable, so lanehost-cache-prune.sh may remove it once it is idle and pushed
# (Sen 2026-12-24 22:59, Flow 20e1c2e9: the pruner is opt-in; an unmarked clone is never a candidate).
#
#   lanehost-mark-disposable.sh <clone dir> <owner>
#
# Writes <clone>/.disposable (mode 0600), three lines:
#   owner=<lane or agent name>   sha=<HEAD, 40 hex, read now>   when=<epoch seconds, now>
# and lists /.disposable in the clone's .git/info/exclude, so the marker never makes the clone dirty. The pruner keeps a
# clone whose HEAD has moved since it was marked (someone worked in it after the gate). Call it from a gate script right
# after the clone is made and checked out. Exit 0 marked; 2 usage or not a git clone; 1 a write failed.
set -uo pipefail
[ $# -eq 2 ] || { echo "usage: lanehost-mark-disposable.sh <clone dir> <owner>" >&2; exit 2; }
d=$1 owner=$2
[[ "$owner" =~ ^[A-Za-z0-9][A-Za-z0-9_.@-]{0,63}$ ]] || { echo "owner must be a name (letters, digits, _ . @ -)" >&2; exit 2; }
[ -d "$d" ] && [ ! -L "$d" ] && [ -d "$d/.git" ] && [ ! -L "$d/.git" ] || { echo "$d is not a git clone (a real dir with a .git dir)" >&2; exit 2; }
sha=$(git -C "$d" rev-parse --verify -q 'HEAD^{commit}') && [[ "$sha" =~ ^[0-9a-f]{40}$ ]] || { echo "$d has no HEAD commit" >&2; exit 2; }
m="$d/.disposable"
[ ! -L "$m" ] || { echo "$m is a symlink: refused" >&2; exit 1; }
ex="$d/.git/info/exclude"
mkdir -p "$d/.git/info" || exit 1
grep -qxF '/.disposable' "$ex" 2>/dev/null || printf '/.disposable\n' >> "$ex" || exit 1
tmp="$m.tmp.$$"
( umask 077; printf 'owner=%s\nsha=%s\nwhen=%s\n' "$owner" "$sha" "$(date +%s)" > "$tmp" ) && mv -f -- "$tmp" "$m" || { rm -f -- "$tmp"; exit 1; }
echo "marked $d disposable (owner $owner, HEAD ${sha:0:8})"
