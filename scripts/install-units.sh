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
#   • every Exec* script path the service names (ExecStart, ExecStartPre/Post, ExecStop…) (%h expanded to $HOME) exists: the unit runs that path on this
#     host, so a tree that lacks it (an unaligned checkout) is refused, naming the path;
#   • systemd-analyze --user verify passes on the two files, read from a staging copy, BEFORE they are placed.
#   • the timer starts only its own service (no Unit= naming another), and neither file names Also=;
#   • no unit path in the user dir is a directory.
#   Then each file is placed as a regular file (a mktemp file + mv -T, never a link into a synced tree, never written
#   through a link), systemctl --user daemon-reload, enable --now the TIMER only (the oneshot service is started by
#   it), and the next fire is printed. A failed placement or reload, or an INT/TERM/HUP from the first backup until
#   the reload succeeds, puts every unit placed so far back as it was (and reloads again if the reload had begun);
#   once the put-back starts, further signals are ignored. The enable step is not covered: units placed and loaded
#   but not enabled is a valid state, said on stderr, and a rerun finishes it.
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

exec_paths() {   # <service file> → the script path of each Exec* line (%h → $HOME): the first argument ending in
                 # .sh/.py, quotes stripped, else the command itself. Oracle rows on #700 (12-29): a quoted path, spaces
                 # around =, a \ continuation, a last line with no newline and ExecStartPre/Post/Stop… are all read;
                 # words are split without globbing.
  local line buf="" rest w found
  local -a logical=() words
  while IFS= read -r line || [ -n "$line" ]; do
    line="$buf$line"; buf=""
    case "$line" in *\\) buf="${line%\\} "; continue ;; esac
    logical+=("$line")
  done < "$1"
  [ -z "$buf" ] || logical+=("$buf")
  for line in "${logical[@]}"; do
    [[ "$line" =~ ^[[:space:]]*Exec(Start|StartPre|StartPost|Condition|Reload|Stop|StopPost)[[:space:]]*=[[:space:]]*(.*)$ ]] || continue
    rest="${BASH_REMATCH[2]}"
    while [[ "$rest" == [-@:+!]* ]]; do rest="${rest:1}"; done
    read -r -a words <<< "$rest"
    [ "${#words[@]}" -gt 0 ] || continue   # an empty Exec…= only resets the list
    found=""
    for w in "${words[@]}"; do
      w="${w#[\"\']}"; w="${w%[\"\']}"
      case "$w" in *.sh|*.py) found="$w"; break ;; esac
    done
    if [ -z "$found" ]; then found="${words[0]}"; found="${found#[\"\']}"; found="${found%[\"\']}"; fi
    printf '%s\n' "${found//%h/$HOME}"
  done
}

case "$verb" in
  install)
    [ $# -gt 0 ] || usage
    bases=()
    for n in "$@"; do
      b=$(base_of "$n") || { echo "install-units: '$n' is not a unit name (letters, digits, dashes)" >&2; exit 22; }
      case " ${bases[*]-} " in *" $b "*) continue ;; esac   # named twice: once (Oracle r2 on #700: a second pass wrote through a link)
      bases+=("$b")
    done
    stage=$(mktemp -d "${XDG_RUNTIME_DIR:-$HOME/.cache}/install-units.XXXXXX") || { echo "install-units: no staging dir" >&2; exit 1; }
    keep=0   # 1 once an old copy could not be moved back: the staging dir then holds the only copy and is not removed
    trap '[ "$keep" = 1 ] || rm -rf -- "${stage:?}"' EXIT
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
      if grep -qE '^[[:space:]]*Also[[:space:]]*=' "$stage/$b.service" "$stage/$b.timer"; then
        echo "install-units: REFUSED: $b names Also=: enable would enable another unit too (install it by hand)" >&2; exit 3
      fi
      if grep -E '^[[:space:]]*Unit[[:space:]]*=' "$stage/$b.timer" | grep -qvE "^[[:space:]]*Unit[[:space:]]*=[[:space:]]*$b\.service[[:space:]]*$"; then
        echo "install-units: REFUSED: $b.timer starts a unit other than $b.service (install it by hand)" >&2; exit 3
      fi
      if ! out=$(systemd-analyze --user verify "$stage/$b.service" "$stage/$b.timer" 2>&1); then
        echo "install-units: REFUSED: systemd-analyze verify failed for $b:" >&2; printf '%s\n' "$out" | head -n 8 | sed 's/^/  /' >&2; exit 3
      fi
    done
    if [ "$DRY" = 1 ]; then
      for b in "${bases[@]}"; do echo "would install $b.service and $b.timer into $UD, reload, enable --now $b.timer"; done
      exit 0
    fi
    for b in "${bases[@]}"; do for ext in service timer; do
      if [ -d "$UD/$b.$ext" ]; then echo "install-units: REFUSED: $UD/$b.$ext is a directory" >&2; exit 3; fi
    done; done
    mkdir -p "$UD" "$stage/old" || { echo "install-units: cannot create $UD" >&2; exit 1; }
    placed=(); tmp=""; reloaded=0   # tmp is ours alone: a tmp from the environment is never removed (Oracle r3 on #700)
    restore() {   # put every unit placed so far back as it was (the old file or link, or nothing), once; Oracle rows on #700
      local t
      trap '' INT TERM HUP   # a second signal must not re-run this: its second pass would rm a unit just put back
      [ -z "$tmp" ] || rm -f -- "${tmp:?}"   # a temp file a signal caught before its move
      tmp=""
      for t in "${placed[@]}"; do
        if [ -e "$stage/old/$t" ] || [ -L "$stage/old/$t" ]; then
          if ! mv -fT -- "$stage/old/$t" "${UD:?}/$t"; then   # Oracle r4 on #700: never delete the only old copy
            keep=1; echo "install-units: could not put back $UD/$t: its old copy is kept at $stage/old/$t" >&2; continue
          fi
        else rm -f -- "${UD:?}/$t"; fi
        echo "restored $UD/$t" >&2
      done
      placed=()
    }
    trap 'trap "" INT TERM HUP; echo "install-units: interrupted: the old units are put back" >&2; restore
          [ "$reloaded" = 0 ] || systemctl --user daemon-reload || true; exit 130' INT TERM HUP
    for b in "${bases[@]}"; do
      for ext in service timer; do
        t="$b.$ext"
        if [ -e "$UD/$t" ] || [ -L "$UD/$t" ]; then
          cp -P -- "$UD/$t" "$stage/old/$t" || { echo "install-units: cannot keep the old $UD/$t" >&2; restore; exit 1; }
        fi
        placed+=("$t")   # before the move: a signal during it puts this one back too (its old copy, or nothing)
        tmp=$(mktemp "$UD/.$t.XXXXXX") \
          && { cp -- "$stage/$t" "$tmp" && mv -fT -- "$tmp" "$UD/$t" || { rm -f -- "$tmp"; false; }; } \
          || { echo "install-units: cannot place $UD/$t" >&2; restore; exit 1; }
        echo "placed  $UD/$t"
      done
    done
    tmp=""
    reloaded=1   # the trap stays armed through the reload: a signal here puts the old units back and reloads them
    if ! systemctl --user daemon-reload; then
      echo "install-units: daemon-reload failed: the old units are put back" >&2; restore
      systemctl --user daemon-reload || true; exit 1
    fi
    trap - INT TERM HUP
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
