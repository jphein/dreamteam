#!/usr/bin/env bash
# claude-pin.sh <lane-host> [--dry-run]: put a lane host on the lead host's claude version (docs/LANE-TOOLS.md).
#
# The version is the basename of the lead's ~/.local/bin/claude symlink target (…/versions/<V>), never a literal. On the
# target, over ssh: refuse while any claude runs there (`pgrep -x claude`: an exact process name, so the pgrep cannot match
# itself); copy ~/.local/share/claude/versions/<V> when it is missing (scp to a temp name, chmod, then mv: never a
# half-written binary under the final name); point ~/.local/bin/claude at it (ln -sfn); read `claude --version` back and
# print old -> new. --dry-run prints the plan and changes nothing.
# Exit: 0 done (or planned) · 1 refused (a live claude, an unreadable or odd version, a failed step) · 2 usage.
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

link=$(readlink "$HOME/.local/bin/claude" 2>/dev/null) || die "no ~/.local/bin/claude symlink on this host"
V=$(basename -- "$link")
[[ "$V" =~ ^[0-9]+(\.[0-9]+)*([-+][0-9A-Za-z.]+)?$ ]] || die "the lead's claude points at '$V', not a plain version"
src="$HOME/.local/share/claude/versions/$V"
[ -f "$src" ] && [ -x "$src" ] || die "$src is not an executable file"

rsh() { ssh -o BatchMode=yes -- "$host" "$1"; }
rsh 'pgrep -x claude >/dev/null'; live=$?
case "$live" in
  0) die "a claude process is running on $host; pin it when none is (nothing changed)" ;;
  1) ;;
  *) die "could not tell whether claude runs on $host (ssh/pgrep exit $live); nothing changed" ;;
esac
old=$(rsh 'readlink "$HOME/.local/bin/claude" 2>/dev/null' || true); old=${old:+$(basename -- "$old")}; old=${old:-none}
if rsh "test -f \"\$HOME/.local/share/claude/versions/$V\""; then have=1; else have=0; fi

if [ "$dry" = 1 ]; then
  echo "$me: plan for $host: claude $old -> $V"
  [ "$have" = 1 ] && echo "  versions/$V is already there" || echo "  copy versions/$V ($(stat -c %s "$src") bytes)"
  echo "  link ~/.local/bin/claude -> ~/.local/share/claude/versions/$V, then read claude --version back"
  exit 0
fi

if [ "$have" = 0 ]; then
  tmp=".local/share/claude/versions/.$V.tmp.$$"
  rsh 'mkdir -p "$HOME/.local/share/claude/versions" "$HOME/.local/bin"' || die "cannot make the versions dir on $host"
  scp -q -o BatchMode=yes -- "$src" "$host:$tmp" || { rsh "rm -f \"\$HOME/$tmp\""; die "copy to $host failed"; }
  rsh "chmod 755 \"\$HOME/$tmp\" && mv -f \"\$HOME/$tmp\" \"\$HOME/.local/share/claude/versions/$V\"" \
    || { rsh "rm -f \"\$HOME/$tmp\""; die "could not move versions/$V into place on $host"; }
fi
rsh "ln -sfn \"\$HOME/.local/share/claude/versions/$V\" \"\$HOME/.local/bin/claude\"" || die "could not link claude on $host"
now=$(rsh '"$HOME/.local/bin/claude" --version' 2>/dev/null) || die "claude --version failed on $host after the link"
echo "$me: $host: claude $old -> $V (reads back: $now)"
