#!/usr/bin/env bash
# dreamteam — sweep-remote-compact.sh: the lead's sweep, item 2 (a lane's context at 45 % or more gets /compact),
# for lanes that run on ANOTHER host. Flow row 19f0b211; friction a5db679.
#
# Why (2026-12-09): the sweep's item 2 walks `tmux list-panes -a` on the host it runs on, so a lane on serialhub sat at
# 47 % context for 7 h after two HANDOFF-then-compact orders; a session cannot compact itself, and the lead keyed it
# by hand over ssh. The lane registry names every lane's host, and poke.sh already types into a lane on another host
# over ssh with the pause + read-back protocol (issue 339); this script is the missing caller.
#
# Usage: sweep-remote-compact.sh [--dry-run]
#   For each registered, unparked lane whose host is not this one: read its pane over ssh (the ONE pane of the tmux
#   session of its exact name; two panes or none = said, not guessed), and when ctx >= threshold, the pane is not
#   busy, its input box holds nothing typed, and the lane was not nudged in the last 6 h: `poke.sh <lane> /compact`.
#   Prints one line per lane acted on or unreadable, in the sweep's own wording:
#     pane <lane>@<host>: ctx N% → /compact sent (item 2)
#     pane <lane>@<host>: UNREAD (<why>)      pane <lane>@<host>: ctx N% → /compact NOT taken (poke exit C)
#   A lane that cannot be read is SAID, never skipped in silence. Exit 0 unless the registry cannot be read (1).
# Env (seams for the tests): SRC_REGISTRY (lane-registry.sh), SRC_SSH, SRC_POKE, SRC_PLAIN (pane_plain.py), SRC_HOST,
#   SRC_STATE (nudge markers), SRC_THRESHOLD (45), SRC_HOLD (21600 s between nudges).
set -uo pipefail
ROOT="${CLAUDE_PLUGIN_ROOT:-$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)}"
REG="${SRC_REGISTRY:-$ROOT/scripts/lane-registry.sh}"
POKE="${SRC_POKE:-$ROOT/scripts/poke.sh}"
PLAIN="${SRC_PLAIN:-$ROOT/scripts/lib/pane_plain.py}"
HOST="${SRC_HOST:-$(hostname -s 2>/dev/null || hostname)}"
ST="${SRC_STATE:-$HOME/.local/state/sweep-remote-compact}"
THR="${SRC_THRESHOLD:-45}"; HOLD="${SRC_HOLD:-21600}"
DRY=0; [ "${1:-}" = --dry-run ] && DRY=1
rssh() { if [ -n "${SRC_SSH:-}" ]; then $SRC_SSH "$@"; else ssh -o BatchMode=yes -o ConnectTimeout=8 "$@"; fi; }
shq() { local w=${1//\'/\'\\\'\'}; printf "'%s' " "$w"; }

lanes=$(bash "$REG" list --all 2>/dev/null) || { echo "sweep-remote-compact: the lane registry cannot be read" >&2; exit 1; }
mkdir -p "$ST" 2>/dev/null
while IFS=$'\t' read -r name rhost parked _; do
  [ -n "$name" ] || continue
  [[ "$name" =~ ^[A-Za-z0-9][A-Za-z0-9_.-]*$ ]] && [[ "$rhost" =~ ^[a-z0-9][a-z0-9.-]*$ ]] || continue
  [ "$rhost" != "$HOST" ] && [ "$parked" != yes ] || continue
  tag="$name@$rhost"
  mapfile -t rp < <(rssh "$rhost" "tmux list-panes -s -t $(shq "=$name:")-F '#{pane_id}'" 2>/dev/null)
  if [ "${#rp[@]}" != 1 ] || [[ ! "${rp[0]}" =~ ^%[0-9]+$ ]]; then
    echo "pane $tag: UNREAD (its tmux session has ${#rp[@]} panes in all windows, or ssh failed)"; continue
  fi
  raw=$(rssh "$rhost" "tmux capture-pane -p -e -t ${rp[0]} -S -30" 2>/dev/null) || raw=""
  if [ -z "$raw" ]; then echo "pane $tag: UNREAD (capture failed)"; continue; fi
  out=$(printf '%s' "$raw" | python3 -I "$PLAIN" 2>/dev/null) || { echo "pane $tag: UNREAD (the pane reader failed)"; continue; }
  typed=$(printf '%s' "$raw" | python3 -I "$PLAIN" --typed 2>/dev/null) || { echo "pane $tag: UNREAD (the input-box reader failed)"; continue; }
  ctx=$(printf '%s' "$out" | grep -oE 'ctx [0-9]+%' | tail -1 | grep -oE '[0-9]+')
  [ -n "$ctx" ] && [ "$ctx" -ge "$THR" ] || continue
  busy=$(printf '%s' "$out" | tail -8 | grep -cE '^[✻*●] .*(Worked|Unfurling|Thinking|…)')
  m="$ST/nudged-$name"
  [ -z "$typed" ] && [ "$busy" -eq 0 ] || continue
  if [ -f "$m" ] && [ $(( $(date +%s) - $(stat -c %Y "$m") )) -le "$HOLD" ]; then continue; fi
  if [ "$DRY" = 1 ]; then echo "pane $tag: ctx ${ctx}% → would send /compact (dry run)"; continue; fi
  bash "$POKE" "$name" /compact >/dev/null 2>&1; rc=$?
  if [ "$rc" = 0 ]; then touch "$m"; echo "pane $tag: ctx ${ctx}% → /compact sent (item 2)"
  else echo "pane $tag: ctx ${ctx}% → /compact NOT taken (poke exit $rc)"; fi
done <<< "$lanes"
exit 0
