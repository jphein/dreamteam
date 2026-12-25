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
# pane_claude <target>: "<pid> <session id>" of the ONE Claude in that pane (its own process or a child). The target is
# session:window.pane or %N. rc 0 found · rc 1 ABSENT: there is no such pane, or it is dead · rc 2 UNJUDGED: tmux could
# not be asked, the target has another form, or a live pane shows no single readable Claude. Only rc 1 means nobody is
# there.
pane_claude() {
  local target="${1#=}" listing pos id pp dead pid="" isdead="" p f n=0 got=""
  [[ "$target" =~ ^([A-Za-z0-9_.-]+:[0-9]+\.[0-9]+|%[0-9]+)$ ]] || return 2
  listing=$(rotation_tmux list-panes -a -F '#{session_name}:#{window_index}.#{pane_index} #{pane_id} #{pane_pid} #{pane_dead}' 2>/dev/null) || return 2
  while read -r pos id pp dead; do
    if [ "$pos" = "$target" ] || [ "$id" = "$target" ]; then pid=$pp; isdead=$dead; fi
  done <<<"$listing"
  [ -n "$pid" ] && [ "$isdead" != 1 ] || return 1
  for p in "$pid" $(pgrep -P "$pid"); do
    f="${DREAMTEAM_CLAUDE_SESSIONS:-$HOME/.claude/sessions}/$p.json"
    [ -f "$f" ] || continue
    n=$((n + 1)); got=$(python3 -I "$_ROTATION_LIB/session_meta.py" "$p" < "$f" | cut -d' ' -f1,2)
  done
  [ "$n" = 1 ] && [ -n "$got" ] || return 2
  echo "$got"
}
pane_sid() { local r; r=$(pane_claude "$1") || return; echo "${r#* }"; }   # the session id only; pane_claude's rc
unit_of() { sed -n 's#^0::.*/##p' "/proc/$1/cgroup" 2>/dev/null; }      # the systemd unit a pid lives in

# rotation_back <lane position> <temporary target> <old session id> <new session id>
# The ONE reversal of a rotation, whether or not the panes were swapped: afterwards the lane's place runs the old
# session. It swaps at most once, and only when the temporary pane holds the old session. rc 0 means both identities
# were read back: the lane's place runs the old id, and the temporary pane runs the new id or is positively absent (an
# unjudged pane is refused, never taken for empty). Only
# then may the caller restore the record and retire the temporary session. rc 1: nothing may be retired.
rotation_back() {
  local lane="$1" temp="$2" old="$3" new="$4" l t trc
  [[ "$lane" =~ ^[A-Za-z0-9_.-]+:[0-9]+\.[0-9]+$ ]] || { echo "rotation_back: REFUSED: the lane's place must be session:window.pane, not '$lane'" >&2; return 1; }
  [ -n "$old" ] && [ "$old" != "$new" ] || { echo "rotation_back: REFUSED: the old session id is empty, or is the new one" >&2; return 1; }
  l=$(pane_sid "$lane"); t=$(pane_sid "$temp")
  if [ "$l" != "$old" ]; then
    [ "$t" = "$old" ] || { echo "rotation_back: REFUSED: neither $lane nor $temp runs the old session; nothing swapped" >&2; return 1; }
    rotation_tmux swap-pane -d -s "$temp" -t "$lane" || return 1
    l=$(pane_sid "$lane")
  fi
  t=$(pane_sid "$temp"); trc=$?
  [ "$l" = "$old" ] || { echo "rotation_back: REFUSED: $lane does not run the old session" >&2; return 1; }
  case "$trc" in
    0) [ "$t" = "$new" ] || { echo "rotation_back: REFUSED: $temp runs a session that is neither the old nor the new one" >&2; return 1; } ;;
    1) ;;
    *) echo "rotation_back: REFUSED: who runs in $temp could not be judged; look at that pane" >&2; return 1 ;;
  esac
  echo "rotation_back: $lane runs the old session ${old:0:8}"
}
