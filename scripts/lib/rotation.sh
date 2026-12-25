# shellcheck shell=bash
# dreamteam — the helpers of docs/LANE-ROTATION.md and docs/LEAD-ROTATION.md (sourced, never run). Both actors source
# this file, in every command block that calls one: a new session inherits no shell function from the old one.
# Source it from the dreamteam checkout: . scripts/lib/rotation.sh
#
# PANES: a record (the lane registry, the lead record) holds a POSITION, session:window.pane. `tmux swap-pane` moves a
# pane id (%N) together with its process, so after a swap a position holds the other process and a %N still holds its
# own. A lane's place is therefore always named by its position.
#
# Seams: DREAMTEAM_CLAUDE_SESSIONS (default ~/.claude/sessions), DREAMTEAM_TMUX_SOCKET (tmux -L).
_ROTATION_LIB=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
rotation_tmux() { tmux ${DREAMTEAM_TMUX_SOCKET:+-L "$DREAMTEAM_TMUX_SOCKET"} "$@"; }
pane_claude() {   # pane_claude <tmux target>: "<pid> <session id>" of the ONE Claude in that pane (its own process or a child)
  local pp p f n=0 got=""
  pp=$(rotation_tmux display -p -t "$1" '#{pane_pid}' 2>/dev/null) && [ -n "$pp" ] || return 1
  for p in "$pp" $(pgrep -P "$pp"); do
    f="${DREAMTEAM_CLAUDE_SESSIONS:-$HOME/.claude/sessions}/$p.json"
    [ -f "$f" ] || continue
    n=$((n + 1)); got=$(python3 -I "$_ROTATION_LIB/session_meta.py" "$p" < "$f" | cut -d' ' -f1,2)
  done
  [ "$n" = 1 ] && [ -n "$got" ] && echo "$got"
}
pane_sid() { local r; r=$(pane_claude "$1") && echo "${r#* }"; }       # the session id only
pane_position() { rotation_tmux display -p -t "$1" '#{session_name}:#{window_index}.#{pane_index}'; }
unit_of() { sed -n 's#^0::.*/##p' "/proc/$1/cgroup" 2>/dev/null; }      # the systemd unit a pid lives in

# rotation_back <lane position> <temporary target> <old session id> <new session id>
# The ONE reversal of a rotation, whether or not the panes were swapped: afterwards the lane's place runs the old
# session. It swaps at most once, and only when the temporary pane holds the old session. rc 0 means both identities
# were read back: the lane's place runs the old id, and the temporary pane runs the new id or no Claude at all. Only
# then may the caller restore the record and retire the temporary session. rc 1: nothing may be retired.
rotation_back() {
  local lane="$1" temp="$2" old="$3" new="$4" l t
  [[ "$lane" =~ ^[A-Za-z0-9_.-]+:[0-9]+\.[0-9]+$ ]] || { echo "rotation_back: REFUSED: the lane's place must be session:window.pane, not '$lane'" >&2; return 1; }
  [ -n "$old" ] && [ "$old" != "$new" ] || { echo "rotation_back: REFUSED: the old session id is empty, or is the new one" >&2; return 1; }
  l=$(pane_sid "$lane"); t=$(pane_sid "$temp")
  if [ "$l" != "$old" ]; then
    [ "$t" = "$old" ] || { echo "rotation_back: REFUSED: neither $lane nor $temp runs the old session; nothing swapped" >&2; return 1; }
    rotation_tmux swap-pane -d -s "$temp" -t "$lane" || return 1
    l=$(pane_sid "$lane"); t=$(pane_sid "$temp")
  fi
  [ "$l" = "$old" ] || { echo "rotation_back: REFUSED: $lane does not run the old session" >&2; return 1; }
  [ -z "$t" ] || [ "$t" = "$new" ] || { echo "rotation_back: REFUSED: $temp runs a session that is neither the old nor the new one" >&2; return 1; }
  echo "rotation_back: $lane runs the old session ${old:0:8}"
}
