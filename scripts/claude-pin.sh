#!/usr/bin/env bash
# claude-pin.sh <lane-host> [--dry-run]: put a lane host on the lead host's claude version (docs/LANE-TOOLS.md).
#
# The version is where the lead's ~/.local/bin/claude symlink RESOLVES (readlink -f): it must be a file directly inside
# ~/.local/share/claude/versions/, and its name, a plain version <V>, is the version; never a literal. On the target,
# over ssh:
#   - refuse while any claude runs there (`pgrep -x claude`: an exact process name, so the pgrep cannot match itself);
#   - take a lock (mkdir ~/.local/share/claude/.pin.lock; a held lock refuses, nothing changed), released on exit;
#   - a versions/<V> already there is kept only when its sha256 is the lead's; otherwise (or when missing) the lead's
#     bytes are copied to a temp name, the temp file's sha256 checked, then chmod and mv: never a half-written or
#     foreign binary under the final name;
#   - the link is swapped atomically (a new symlink under a temp name, then mv -T over ~/.local/bin/claude);
#   - `claude --version` is read back; its first word must be <V>, else the old link is put back and the pin fails.
# --dry-run prints the plan, takes no lock and changes nothing.
# Exit: 0 done (or planned) · 1 refused (a live claude, a held lock, an unreadable or odd version, a failed step) · 2 usage.
set -uo pipefail
me=claude-pin
die() { echo "$me: $1" >&2; exit "${2:-1}"; }
host="" dry=0
for a in "$@"; do
  case "$a" in
    --dry-run) dry=1 ;;
    -*) die "unknown option $a" 2 ;;
    *) [ -z "$host" ] || die "one target host only" 2; host=$a ;;
  esac
done
[ -n "$host" ] || die "usage: claude-pin.sh <lane-host> [--dry-run]" 2

[ -L "$HOME/.local/bin/claude" ] || die "no ~/.local/bin/claude symlink on this host"
src=$(readlink -f -- "$HOME/.local/bin/claude") || die "$HOME/.local/bin/claude does not resolve"
vdir=$(readlink -f -- "$HOME/.local/share/claude/versions") || die "no ~/.local/share/claude/versions on this host"
[ "$(dirname -- "$src")" = "$vdir" ] || die "the lead's claude resolves to $src, not a file inside $vdir"
V=$(basename -- "$src")
[[ "$V" =~ ^[0-9]+(\.[0-9]+)*([-+][0-9A-Za-z.]+)?$ ]] || die "the lead's claude points at '$V', not a plain version"
[ -f "$src" ] && [ -x "$src" ] || die "$src is not an executable file"
want=$(sha256sum < "$src" | cut -d' ' -f1)
[[ "$want" =~ ^[0-9a-f]{64}$ ]] || die "could not hash $src"

rsh() { ssh -o BatchMode=yes -- "$host" "$1"; }
rsha() { rsh "sha256sum < \"\$HOME/$1\" 2>/dev/null | cut -d' ' -f1"; }
rsh 'pgrep -x claude >/dev/null'; live=$?
case "$live" in
  0) die "a claude process is running on $host; pin it when none is (nothing changed)" ;;
  1) ;;
  *) die "could not tell whether claude runs on $host (ssh/pgrep exit $live); nothing changed" ;;
esac
# read_old: the target's current link target, "" when there is no link; exit 1 when it cannot be read (a transport
# failure is never taken for "no link", xreview r2 finding 5) or when ~/.local/bin/claude is not a symlink
read_old() {
  local o rc
  o=$(rsh 'l="$HOME/.local/bin/claude"; if [ -L "$l" ]; then readlink -- "$l" || exit 4; elif [ -e "$l" ]; then exit 3; fi')
  rc=$?
  case "$rc" in
    0) [[ "$o" =~ ^[A-Za-z0-9._/+-]*$ ]] || { echo "$me: the claude link on $host points at an odd path; fix it by hand" >&2; return 1; }
       printf '%s' "$o" ;;
    3) echo "$me: ~/.local/bin/claude on $host is not a symlink; fix it by hand" >&2; return 1 ;;
    *) echo "$me: could not read the claude link on $host (exit $rc)" >&2; return 1 ;;
  esac
}
final=".local/share/claude/versions/$V"

if [ "$dry" = 1 ]; then
  oldlink=$(read_old) || die "nothing changed"
  old=${oldlink:+$(basename -- "$oldlink")}; old=${old:-none}
  have=$(rsha "$final" || true)
  echo "$me: plan for $host: claude $old -> $V"
  if [ "$have" = "$want" ]; then echo "  versions/$V is already there, sha256 matches"
  elif [ -n "$have" ]; then echo "  versions/$V is there with another sha256: recopy ($(stat -c %s "$src") bytes)"
  else echo "  copy versions/$V ($(stat -c %s "$src") bytes)"; fi
  echo "  lock, link ~/.local/bin/claude -> ~/.local/share/claude/versions/$V atomically, read claude --version back"
  exit 0
fi

rsh 'mkdir -p "$HOME/.local/share/claude/versions" "$HOME/.local/bin"' || die "cannot make the versions dir on $host"
rsh 'mkdir "$HOME/.local/share/claude/.pin.lock"' || die "another pin holds the lock on $host (~/.local/share/claude/.pin.lock); nothing changed"
swapped=0 done=0 oldlink="" old=none
swap() {  # swap <target>: point ~/.local/bin/claude at <target> atomically (a temp symlink, then mv -T)
  rsh "ln -sfn \"$1\" \"\$HOME/.local/bin/.claude.pin.$$\" && mv -T -f \"\$HOME/.local/bin/.claude.pin.$$\" \"\$HOME/.local/bin/claude\""
}
restore() {  # put the old link back and CHECK that it is back
  local now
  if [ -n "$oldlink" ]; then swap "$oldlink"; else rsh 'rm -f "$HOME/.local/bin/claude"'; fi
  rsh "rm -f \"\$HOME/.local/bin/.claude.pin.$$\"" 2>/dev/null
  now=$(read_old 2>/dev/null) && [ "$now" = "$oldlink" ]
}
finish() {  # EXIT: after a swap that did not complete, the old link goes back (an interrupt too); then the lock goes
  local rc=$?
  if [ "$swapped" = 1 ] && [ "$done" = 0 ]; then
    if restore; then echo "$me: the old link is back on $host ($old)" >&2
    else echo "$me: COULD NOT restore the old link on $host (was ${oldlink:-none}); fix ~/.local/bin/claude there by hand" >&2; rc=1; fi
  fi
  rsh "rmdir \"\$HOME/.local/share/claude/.pin.lock\"" 2>/dev/null
  exit "$rc"
}
trap finish EXIT
trap 'exit 1' INT TERM HUP
# read under the lock (xreview r2 finding 4): another pin that finished before this lock is what a rollback restores
oldlink=$(read_old) || die "nothing changed"
old=${oldlink:+$(basename -- "$oldlink")}; old=${old:-none}
have=$(rsha "$final" || true)

if [ "$have" != "$want" ]; then
  tmp=".local/share/claude/versions/.$V.tmp.$$"
  scp -q -o BatchMode=yes -- "$src" "$host:$tmp" || { rsh "rm -f \"\$HOME/$tmp\""; die "copy to $host failed"; }
  got=$(rsha "$tmp" || true)
  [ "$got" = "$want" ] || { rsh "rm -f \"\$HOME/$tmp\""; die "the copy on $host has sha256 ${got:-none}, not $want"; }
  rsh "chmod 755 \"\$HOME/$tmp\" && mv -f \"\$HOME/$tmp\" \"\$HOME/$final\"" \
    || { rsh "rm -f \"\$HOME/$tmp\""; die "could not move versions/$V into place on $host"; }
fi

swapped=1   # set first: the remote swap may succeed even when its report is lost
swap "\$HOME/$final" || die "could not link claude on $host"
now=$(rsh '"$HOME/.local/bin/claude" --version' 2>/dev/null) || die "claude --version failed on $host after the link"
[ "${now%% *}" = "$V" ] || die "claude on $host reads back '$now', not $V"
done=1
echo "$me: $host: claude $old -> $V (reads back: $now)"
