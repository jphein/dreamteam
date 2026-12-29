#!/usr/bin/env bash
# fleet-idle-survey.sh: every Claude lane pane on the lane hosts, BUSY, IDLE or DEAF, with its context percent.
# The lead's survey (scratch/lead, Sen), brought into the repo with the deaf-pane check (Flow a842ef11, friction ed3aff4
# and 9e5802c, Sen 2026-12-27 10:2x). DEAF: the input box holds the SAME typed text and no turn runs, for
# FLEET_SURVEY_DEAF_S seconds (default 600) or more. On 12-27 six lane panes sat 1-5 h like that: Claude Code's diff
# side panel was open and the session read every key and dropped it; a pane that is DEAF gets a relaunch by exact pid
# (lane-relaunch.sh --only), never more typing.
#
#   fleet-idle-survey.sh                    survey this host and FLEET_SURVEY_HOSTS over ssh; prints the marked lines
#   fleet-idle-survey.sh --pane HOST SESS   one pane's line from its `tmux capture-pane -p -e` text on stdin:
#                                           HOST SESS BUSY|IDLE|NOCLAUDE CTX HASH (HASH: 12 hex of the typed text, or -)
#   fleet-idle-survey.sh --mark             those lines on stdin, marked against the state dir: IDLE becomes DEAF
#
# Reads only tmux pane text, never a secret. The typed text never leaves the host it was read on: only its hash does,
# and the output never carries it. The box is read by scripts/lib/pane_plain.py (the same rule as every other reader):
# a FAINT suggestion is not typed text, and a turn runs only when the footer says so.
# State: FLEET_SURVEY_STATE (default ~/.cache/dreamteam/fleet-idle-survey), one file per host and session holding
# "<first-seen epoch> <hash>"; FLEET_SURVEY_NOW overrides the clock (tests). Exit 22 on bad arguments.
set -uo pipefail
HOSTS="${FLEET_SURVEY_HOSTS-serialhub gpu0 gpu1 ubox0 exchange disks nodered}"
STATE="${FLEET_SURVEY_STATE:-$HOME/.cache/dreamteam/fleet-idle-survey}"
DEAF_S="${FLEET_SURVEY_DEAF_S:-600}"
# a pane read on this host uses the pane_plain.py of the tree this script runs from (the same version as the survey); a
# remote host gets pane_line by declare -f without this variable, so it reads with its own ~/Projects copy
FLEET_SURVEY_PANE_PLAIN="${FLEET_SURVEY_PANE_PLAIN:-$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/lib/pane_plain.py}"
export FLEET_SURVEY_PANE_PLAIN
usage() { echo "usage: fleet-idle-survey.sh [--pane HOST SESSION | --mark]" >&2; exit 22; }

# pane_line HOST SESSION < capture: runs on the host that holds the pane (shipped over ssh by declare -f)
pane_line() {
  local cap plain st busy typed hash ctx pp="${FLEET_SURVEY_PANE_PLAIN:-$HOME/Projects/dreamteam/scripts/lib/pane_plain.py}"
  cap=$(cat)
  plain=$(printf '%s\n' "$cap" | python3 -I "$pp" 2>/dev/null) || plain=$(printf '%s\n' "$cap")
  busy=$(printf '%s\n' "$cap" | python3 -I "$pp" --busy 2>/dev/null)
  ctx=$(printf '%s\n' "$plain" | grep -o 'ctx [0-9]*%' | sed -n 1p); ctx=${ctx#ctx }
  # a host without pane_plain.py (it syncs only where ~/Projects does) gets the old reading: esc to interrupt is BUSY
  if [ "$busy" = busy ] || { [ -z "$busy" ] && printf '%s' "$plain" | grep -q 'esc to interrupt'; }; then st=BUSY
  elif [ "$busy" = idle ] || [ -n "$ctx" ]; then st=IDLE
  else st=NOCLAUDE; fi
  hash=-
  if [ "$st" = IDLE ]; then   # --typed is the box's real text: typed, or queued behind a turn that never comes; never faint
    typed=$(printf '%s\n' "$cap" | python3 -I "$pp" --typed 2>/dev/null)
    [ -n "$(printf '%s' "$typed" | tr -d '[:space:]')" ] && hash=$(printf '%s' "$typed" | sha256sum | cut -c1-12)
  fi
  printf '%s %s %s %s %s\n' "$1" "$2" "$st" "${ctx:--}" "$hash"
}

survey_local() {
  local s
  for s in $(tmux list-sessions -F '#S' 2>/dev/null); do
    tmux capture-pane -p -e -t "$s" 2>/dev/null | pane_line "$1" "$s"
  done
}

mark() {
  local now h s st ctx hash key f first seen age
  now="${FLEET_SURVEY_NOW:-$(date +%s)}"
  [[ "$now" =~ ^[0-9]+$ ]] && [[ "$DEAF_S" =~ ^[0-9]+$ ]] || { echo "fleet-idle-survey: the clock and FLEET_SURVEY_DEAF_S must be numbers" >&2; exit 22; }
  mkdir -p "$STATE" || exit 1
  while read -r h s st ctx hash; do
    [ -n "${s:-}" ] || continue
    [[ "$h$s" =~ ^[A-Za-z0-9_.@-]+$ ]] || continue
    f="$STATE/$h@$s"
    [ "$st" = NOCLAUDE ] && { rm -f -- "$f"; continue; }
    if [ "$st" = IDLE ] && [ "$hash" != - ]; then
      first=""; seen=""
      [ -f "$f" ] && read -r first seen < "$f"
      if [ "$seen" = "$hash" ] && [[ "$first" =~ ^[0-9]+$ ]]; then
        age=$(( now - first ))
        if [ "$age" -ge "$DEAF_S" ]; then
          printf '%-10s %-22s %-8s %s  typed text held %dm, no turn running\n' "$h" "$s" DEAF "$ctx" $(( age / 60 ))
          continue
        fi
      else
        printf '%s %s\n' "$now" "$hash" > "$f"
      fi
    else
      rm -f -- "$f"
    fi
    printf '%-10s %-22s %-8s %s\n' "$h" "$s" "$st" "$ctx"
  done
}

case "${1:-}" in
  --pane) [ "$#" = 3 ] || usage; pane_line "$2" "$3"; exit 0 ;;
  --mark) [ "$#" = 1 ] || usage; mark; exit 0 ;;
  "") ;;
  *) usage ;;
esac
self=$(hostname -s 2>/dev/null || hostname)
{
  survey_local "$self"
  for h in $HOSTS; do
    [ "$h" = "$self" ] && continue
    ssh -o BatchMode=yes -o ConnectTimeout=8 "$h" "$(declare -f pane_line survey_local); survey_local $h" 2>/dev/null
  done
} | mark | sort -k3,3 -k1,1
