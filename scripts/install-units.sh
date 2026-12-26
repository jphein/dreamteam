#!/usr/bin/env bash
# dreamteam — install-units.sh: install a dreamteam CHECK timer pair from the tree in one step, and say when an
# installed dreamteam unit differs from the tree's copy.
#
# WHY (friction row 2026-12-14 01:49, "dreamteam user units (deployed infra, by hand per host)"): each new CHECK timer
# (lane-liveness, claude-md-size, host-io, plugin-cache, …) was a hand procedure on every host: copy the .service and
# .timer into ~/.config/systemd/user, daemon-reload, enable --now, read the first line. timers-ctl.sh installs only its
# own four timers, so a host could lag silently.
#
#   install-units.sh [--dry-run] install <name>...   name: lane-liveness, dreamteam-lane-liveness or dreamteam-<n>.timer/.service
#   install-units.sh check                           every installed dreamteam-* unit against the tree
#
# install, ALL names checked before anything changes (one bad name: nothing installed):
#   • the tree (this script's repo, or CLAUDE_PLUGIN_ROOT) has systemd/dreamteam-<n>.service AND .timer, regular files,
#     not symlinks (a service with no timer is not a CHECK timer pair: install it by hand);
#   • every ExecStart script path the service names (%h expanded to $HOME) exists: the unit runs that path on this
#     host, so a tree that lacks it (an unaligned checkout) is refused, naming the path;
#   • systemd-analyze --user verify passes on the two files, read from a staging copy, BEFORE they are placed.
#   Then each file is placed as a regular file (copy + rename, never a link into a synced tree), systemctl --user
#   daemon-reload, enable --now the TIMER only (the oneshot service is started by it), and the next fire is printed.
# check: each dreamteam-*.service/.timer in the user unit dir (a file or a link) is compared, by content, with the
#   tree's systemd/ copy: "ok", "differs" or "no tree copy" per unit.
# Exit: 0 done (check: all equal) · 1 a step failed (check: one differs or has no tree copy) · 3 refused (nothing
#       changed) · 22 usage.
set -uo pipefail
ROOT="${CLAUDE_PLUGIN_ROOT:-$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)}"
UD="${XDG_CONFIG_HOME:-$HOME/.config}/systemd/user"
DRY=0
usage() { echo "usage: install-units.sh [--dry-run] install <name>... | check" >&2; exit 22; }
[ "${1:-}" = --dry-run ] && { DRY=1; shift; }
verb="${1:-}"; [ -n "$verb" ] || usage; shift

base_of() {   # <name> → dreamteam-<n>, or empty for a name that is not a plain unit name
  local n="$1"
  n="${n%.timer}"; n="${n%.service}"; n="${n#dreamteam-}"
  [[ "$n" =~ ^[a-z0-9][a-z0-9-]{0,62}$ ]] || return 1
  printf 'dreamteam-%s' "$n"
}

exec_paths() {   # <service file> → each ExecStart script path (%h → $HOME): the first argument ending in .sh/.py,
                 # else the command itself
  local line rest w
  while IFS= read -r line; do
    case "$line" in ExecStart=*) ;; *) continue ;; esac
    rest="${line#ExecStart=}"; rest="${rest#[-@:+!]}"; rest="${rest#[-@:+!]}"
    local found=""
    for w in $rest; do
      case "$w" in *.sh|*.py) found="$w"; break ;; esac
    done
    [ -n "$found" ] || found="${rest%% *}"
    printf '%s\n' "${found//%h/$HOME}"
  done < "$1"
}

case "$verb" in
  install)
    [ $# -gt 0 ] || usage
    bases=()
    for n in "$@"; do
      b=$(base_of "$n") || { echo "install-units: '$n' is not a unit name (letters, digits, dashes)" >&2; exit 22; }
      bases+=("$b")
    done
    stage=$(mktemp -d "${XDG_RUNTIME_DIR:-$HOME/.cache}/install-units.XXXXXX") || { echo "install-units: no staging dir" >&2; exit 1; }
    trap 'rm -rf "$stage"' EXIT
    for b in "${bases[@]}"; do
      for ext in service timer; do
        f="$ROOT/systemd/$b.$ext"
        if [ -L "$f" ]; then echo "install-units: REFUSED: $f is a symlink" >&2; exit 3; fi
        if [ ! -f "$f" ]; then
          [ "$ext" = timer ] && [ -f "$ROOT/systemd/$b.service" ] \
            && { echo "install-units: REFUSED: $b has no timer in the tree: not a CHECK timer pair (install it by hand)" >&2; exit 3; }
          echo "install-units: REFUSED: no $b.$ext in $ROOT/systemd" >&2; exit 3
        fi
        cp -- "$f" "$stage/$b.$ext" || { echo "install-units: cannot stage $f" >&2; exit 1; }
      done
      while IFS= read -r p; do
        [ -n "$p" ] || continue
        [ -e "$p" ] || { echo "install-units: REFUSED: $b.service runs $p, which this host does not have (align the tree first)" >&2; exit 3; }
      done < <(exec_paths "$stage/$b.service")
      if ! out=$(systemd-analyze --user verify "$stage/$b.service" "$stage/$b.timer" 2>&1); then
        echo "install-units: REFUSED: systemd-analyze verify failed for $b:" >&2; printf '%s\n' "$out" | head -n 8 | sed 's/^/  /' >&2; exit 3
      fi
    done
    if [ "$DRY" = 1 ]; then
      for b in "${bases[@]}"; do echo "would install $b.service and $b.timer into $UD, reload, enable --now $b.timer"; done
      exit 0
    fi
    mkdir -p "$UD" || { echo "install-units: cannot create $UD" >&2; exit 1; }
    for b in "${bases[@]}"; do
      for ext in service timer; do
        cp -- "$stage/$b.$ext" "$UD/.$b.$ext.new" && mv -f -- "$UD/.$b.$ext.new" "$UD/$b.$ext" \
          || { echo "install-units: cannot place $UD/$b.$ext" >&2; exit 1; }
        echo "placed  $UD/$b.$ext"
      done
    done
    systemctl --user daemon-reload || { echo "install-units: daemon-reload failed" >&2; exit 1; }
    rc=0
    for b in "${bases[@]}"; do
      if systemctl --user enable --now "$b.timer" >/dev/null 2>&1; then
        next=$(systemctl --user show -p NextElapseUSecRealtime --value "$b.timer" 2>/dev/null)
        echo "enabled $b.timer · next: ${next:-unknown}"
      else
        echo "install-units: enable --now $b.timer FAILED (its files are placed and loaded)" >&2; rc=1
      fi
    done
    exit "$rc"
    ;;
  check)
    [ $# -eq 0 ] || usage
    rc=0; n=0
    shopt -s nullglob
    for u in "$UD"/dreamteam-*.service "$UD"/dreamteam-*.timer; do
      name=$(basename "$u"); n=$((n + 1))
      if [ ! -f "$ROOT/systemd/$name" ]; then echo "no tree copy  $name"; rc=1
      elif cmp -s -- "$u" "$ROOT/systemd/$name"; then echo "ok            $name"
      else echo "differs       $name (installed copy is not the tree's: install-units.sh install ${name%.*})"; rc=1; fi
    done
    [ "$n" -gt 0 ] || echo "no dreamteam units installed in $UD"
    exit "$rc"
    ;;
  *) usage ;;
esac
