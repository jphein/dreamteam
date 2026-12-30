#!/usr/bin/env bash
# dreamteam — train-freeze.sh: set, clear or show the marker that freezes a repo's default branch for a merge train
# (docs/TRAIN-GATE.md, part 5; Flow 7d8ce926: a frozen main moved twice in one evening, each time on a valid stamp).
#
#   train-freeze.sh set <owner/repo> <train> <train tip sha40> <PR>=<its head sha40> [<PR>=<sha40> …]
#   train-freeze.sh clear <owner/repo> <train>
#   train-freeze.sh show <owner/repo>
#
# While it is set, pr-merge.sh merges into that branch only the listed PRs, each at the listed head; a stamp does not
# lift it. The train's owner sets it before the first ticket and clears it after the last merge. A repo holds one
# marker: another train's `set` is refused, and `clear` must name the train that is there. The directory is made once, by
# hand. A marker does not expire: `show` says who set it and how long ago, and one left by a crashed train is cleared by
# hand. That only the owner sets and clears is a convention: nothing here checks it. Where the directory is not there,
# pr-merge.sh says so and merges as if nothing were frozen; where it is there but cannot be listed, it refuses.
#
# The marker is a file, <owner>__<repo> in lower case, in $DREAMTEAM_TRAIN_FREEZE_DIR (default: on the fleet's shared
# disk, so every host that merges reads the same one; a checkout's scratch/ is not the same directory on every host):
#   train <name>
#   tip <sha40>
#   set <UTC time> <who>  who set it: $DREAMTEAM_TRAIN_FREEZE_WHO, else $ASK_WHO, else this tmux session; no name, no marker
#   pr <N> <sha40>        one line per PR
# It is written whole beside its place and linked in, so a reader never sees half of one and two `set`s cannot both win.
#
# Exit: 0 done · 2 usage · 3 the directory is not there, or the file cannot be written · 4 already set, or not this train's
set -uo pipefail
DIR="${DREAMTEAM_TRAIN_FREEZE_DIR:-/srv/fleet/scratch/dreamteam/train-freeze}"
usage() { sed -n '5,7p' "$0" | sed 's/^# *//' >&2; exit 2; }
die() { echo "train-freeze: $2" >&2; exit "$1"; }
[ $# -ge 2 ] || usage
op=$1 repo=${2,,}
[[ "$repo" =~ ^[a-z0-9](-?[a-z0-9])*/[a-z0-9_.-]{1,100}$ ]] || usage
case "/$repo/" in */./*|*/../*) usage ;; esac
K="$DIR/${repo/\//__}"
who() {  # the setter's name, or nothing when there is none that is plain
  local w=${DREAMTEAM_TRAIN_FREEZE_WHO:-${ASK_WHO:-}}
  [ -n "$w" ] || [ -z "${TMUX_PANE:-}" ] || w=$(timeout -k 1 2 tmux display-message -p -t "$TMUX_PANE" '#{session_name}' 2>/dev/null)
  [[ "$w" =~ ^[A-Za-z0-9][A-Za-z0-9._@-]{0,63}$ ]] && printf '%s' "$w"
}
age() {  # one line: who set $K and how long ago
  local at by t d
  read -r at by < <(sed -n '3s/^set //p' -- "$K")
  if [[ "$at" =~ ^[0-9-]{10}T[0-9:]{8}Z$ ]] && [ -n "$by" ] && t=$(date -u -d "$at" +%s 2>/dev/null) && d=$(( $(date +%s) - t )) && [ "$d" -ge 0 ]; then
    printf 'train-freeze: set by %s, %dh %02dm ago\n' "$by" $((d / 3600)) $((d % 3600 / 60))
  else echo "train-freeze: who set it and when cannot be read from it"; fi
}
held() { sed -n '1s/^train //p' -- "$K" 2>/dev/null; }
case "$op" in
  set)
    [ $# -ge 5 ] || usage
    train=$3 tip=$4; shift 4
    [[ "$train" =~ ^[A-Za-z0-9][A-Za-z0-9._-]{0,39}$ ]] && [[ "$tip" =~ ^[0-9a-f]{40}$ ]] || usage
    by=$(who) || die 2 "no plain name for who sets this: export DREAMTEAM_TRAIN_FREEZE_WHO=<session>"
    body="train $train"$'\n'"tip $tip"$'\n'"set $(date -u +%Y-%m-%dT%H:%M:%SZ) $by"
    for p in "$@"; do [[ "$p" =~ ^([1-9][0-9]*)=([0-9a-f]{40})$ ]] || usage; body+=$'\n'"pr ${BASH_REMATCH[1]} ${BASH_REMATCH[2]}"; done
    [ -d "$DIR" ] || die 3 "$DIR is not there: set the marker on a host that has the share, or no other host sees it"
    tmp=$(mktemp "$DIR/.new.XXXXXX") || die 3 "cannot write in $DIR"
    trap 'rm -f -- "$tmp"' EXIT
    printf '%s\n' "$body" > "$tmp" && chmod 644 "$tmp" || die 3 "cannot write in $DIR"
    if ! ln -T -- "$tmp" "$K" 2>/dev/null; then
      if [ -e "$K" ] || [ -L "$K" ]; then die 4 "$repo is already frozen for train $(held): clear that one first ($K)"; fi
      die 3 "cannot write $K"
    fi
    echo "train-freeze: $repo is frozen for train $train ($# PRs)" ;;
  clear)
    [ $# -eq 3 ] || usage
    [ -d "$DIR" ] || die 3 "$DIR is not there: this host cannot tell"
    [ -e "$K" ] || [ -L "$K" ] || die 4 "$repo is not frozen"
    [ "$(held)" = "$3" ] || die 4 "$repo is frozen for train $(held), not $3: left as it is"
    rm -f -- "$K" || die 3 "cannot remove $K"
    echo "train-freeze: $repo is not frozen any more (train $3)" ;;
  show)
    [ $# -eq 2 ] || usage
    [ -d "$DIR" ] || die 3 "$DIR is not there: this host cannot tell"
    if [ -e "$K" ] || [ -L "$K" ]; then cat -- "$K" || die 3 "cannot read $K"; age; else echo "train-freeze: $repo is not frozen"; fi ;;
  *) usage ;;
esac
