#!/usr/bin/env bash
# lane-views.sh — open one view window per running lane, from the lane registry, on the desktop you run it on.
#
# Why (friction row 2026-12-08 08:20): the desktop's view windows needed the terminal's terminfo on the lane host and
# ControlMaster=no (the desktop's ssh mux to the lane host hit its session cap); 38 duplicate windows
# came from hand-rolled launches, and one of them ended a lane. One launcher instead:
#
#   lane-views.sh --host HOST [--host HOST2 ...] [--dry-run] [LANE ...]
#
# For each host, ONE probe over ssh (BatchMode, ControlMaster=no) reads `lane-registry.sh list` there and, per lane,
# whether its tmux session runs, whether a client is attached to it, and whether the host knows xterm-ghostty.
# A host without the registry script, or a registry that fails, fails the probe (exit 3), never an empty lane list.
# Then, per running, unparked lane (only the named ones when LANEs are given):
#   - a client already on the lane, or a window opened by this script in the last 30 s: no window ("already open" /
#     "just opened");
#   - else a detached terminal window running
#       ssh -t -o ControlMaster=no -o ControlPath=none HOST 'TERM=<t> tmux attach-session -t =<lane>'
#     a client on the lane's OWN session. No second session is made: the lane's name, as its own pane and every '#S'
#     reader see it, never changes, and nothing keeps its windows once the lane's session ends (round 2: a grouped
#     view-<lane> session did both). Closing the window detaches that client only. The lane's size follows the
#     attached clients (tmux window-size), so a small desktop window can shrink the lane's pane while it is attached.
#     <t> is xterm-ghostty when the host has its terminfo, else xterm-256color.
# Nothing here ends a session, a pane, a server or a process. Names come from the remote probe, so each must match
# the registry's name pattern (and TERM its own) before it is used; a row that does not is refused and named.
#
# Exit: 0 ok · 1 a refused row or a named lane the host does not list · 3 a host unreachable, no registry there or the
# registry failed (the probe failed) · 22 usage.
# Seams (tests): LANE_VIEWS_SSH, LANE_VIEWS_TERMINAL (default ghostty; called as TERMINAL --title=T -e CMD...),
# LANE_VIEWS_SETSID (default setsid -f), LANE_VIEWS_STATE (the just-opened marks), LANE_VIEWS_REGISTRY (the remote
# lane-registry.sh, default ~/Projects/dreamteam/scripts/lane-registry.sh on the host).
set -uo pipefail
RX_NAME='^[A-Za-z0-9][A-Za-z0-9_.-]{0,62}$'
RX_TERM='^(xterm-ghostty|xterm-256color)$'
SSH=${LANE_VIEWS_SSH:-ssh}
TERMINAL=${LANE_VIEWS_TERMINAL:-ghostty}
read -r -a SETSID <<< "${LANE_VIEWS_SETSID:-setsid -f}"
STATE=${LANE_VIEWS_STATE:-${XDG_STATE_HOME:-$HOME/.local/state}/dreamteam/lane-views}
REG=${LANE_VIEWS_REGISTRY:-'~/Projects/dreamteam/scripts/lane-registry.sh'}
HOLD=30

usage() { echo "usage: lane-views.sh --host HOST [--host HOST ...] [--dry-run] [LANE ...]" >&2; exit 22; }
hosts=(); lanes=(); dry=0
while [ "$#" -gt 0 ]; do
  case "$1" in
    --host) [ "$#" -ge 2 ] && [[ "$2" =~ ^[A-Za-z0-9][A-Za-z0-9_.-]*$ ]] || usage; hosts+=("$2"); shift 2 ;;
    --dry-run) dry=1; shift ;;
    -h|--help) sed -n '2,24p' "$0"; exit 0 ;;
    -*) usage ;;
    *) [[ "$1" =~ $RX_NAME ]] || { echo "lane-views: '$1' is not a lane name" >&2; exit 22; }; lanes+=("$1"); shift ;;
  esac
done
[ "${#hosts[@]}" -gt 0 ] || usage
[ "$dry" = 1 ] || mkdir -p "$STATE" || { echo "lane-views: cannot make $STATE" >&2; exit 1; }

# The probe: a fixed text (no name from here goes into it); the registry path is the only value, inserted unquoted
# so a leading ~ expands on the host (it comes from LANE_VIEWS_REGISTRY or the default, never from the probe). The
# remote shell has no pipefail of its own: the probe sets it, and checks the registry is there first.
probe='set -o pipefail
[ -f '"$REG"' ] || { echo "no registry" >&2; exit 3; }
t=xterm-256color; infocmp xterm-ghostty >/dev/null 2>&1 && t=xterm-ghostty
'"$REG"' list | while IFS="	" read -r name host parked sid cwd model; do
  alive=no; tmux has-session -t "=$name" 2>/dev/null && alive=yes
  viewed=no; [ "$alive" = yes ] && [ -n "$(tmux list-clients -t "=$name" 2>/dev/null)" ] && viewed=yes
  printf "%s\t%s\t%s\t%s\t%s\n" "$name" "$parked" "$alive" "$viewed" "$t"
done'

wanted() { [ "${#lanes[@]}" -eq 0 ] && return 0; local l; for l in "${lanes[@]}"; do [ "$l" = "$1" ] && return 0; done; return 1; }
rc=0
for h in "${hosts[@]}"; do
  if ! rows=$("$SSH" -o BatchMode=yes -o ConnectTimeout=10 -o ControlMaster=no -o ControlPath=none "$h" "$probe"); then
    echo "lane-views: $h: the probe failed (unreachable, or no registry there)"; rc=3; continue
  fi
  seen=()
  while IFS=$'\t' read -r name parked alive viewed term; do
    [ -n "$name" ] || continue
    if ! [[ "$name" =~ $RX_NAME ]] || ! [[ "$term" =~ $RX_TERM ]] || ! [[ "$parked$alive$viewed" =~ ^(yes|no)(yes|no)(yes|no)$ ]]; then
      echo "lane-views: $h: a probe row was refused (a name or value outside its pattern)"; [ "$rc" = 3 ] || rc=1; continue
    fi
    seen+=("$name")
    wanted "$name" || continue
    v="view-$name@$h"
    if [ "$parked" = yes ]; then echo "$v: parked, no window"; continue; fi
    if [ "$alive" = no ]; then echo "$v: lane not running, no window"; continue; fi
    if [ "$viewed" = yes ]; then echo "$v: already open"; continue; fi
    mark="$STATE/$h--$name"
    if [ -f "$mark" ] && [ $(( $(date +%s) - $(stat -c %Y "$mark") )) -lt "$HOLD" ]; then echo "$v: just opened, no second window"; continue; fi
    cmd=(ssh -t -o ControlMaster=no -o ControlPath=none "$h" "TERM=$term tmux attach-session -t =$name")
    if [ "$dry" = 1 ]; then echo "$v: would open: $TERMINAL --title=$v -e ${cmd[*]}"; continue; fi
    : > "$mark"
    "${SETSID[@]}" "$TERMINAL" "--title=$v" -e "${cmd[@]}" </dev/null >/dev/null 2>&1
    echo "$v: opened"
  done <<< "$rows"
  for l in ${lanes[@]+"${lanes[@]}"}; do
    found=0; for s in ${seen[@]+"${seen[@]}"}; do [ "$s" = "$l" ] && found=1; done
    [ "$found" = 1 ] || { echo "view-$l@$h: not registered on $h"; [ "$rc" = 3 ] || rc=1; }
  done
done
exit "$rc"
