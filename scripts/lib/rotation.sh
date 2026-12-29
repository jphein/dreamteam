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
# then may the caller restore the record and retire the temporary session (rotation_retire). rc 1: nothing may be.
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

_ROTATION_PANES='#{session_name} #{window_index}.#{pane_index} #{pane_id} #{pane_pid} #{pane_dead}'
_rotation_start() { sed -E 's/^.*\) //' "/proc/$1/stat" 2>/dev/null | cut -d' ' -f20; }   # /proc/PID/stat field 22
# _rotation_pane <listing> <%N>: that pane as it is now: its lines, and for a live one its process's start time
_rotation_pane() {
  local line start="" pid dead
  line=$(awk -v i="$2" '$3 == i' <<<"$1")
  read -r _ _ _ pid dead <<<"$line"
  [ -z "$pid" ] || [ "$dead" = 1 ] || start=$(_rotation_start "$pid")
  printf '%s|%s' "$line" "$start"
}
_rotation_judged() { local w; w=$(pane_claude "$1") || return 1; echo "$w $(_rotation_start "${w%% *}")"; }   # "<pid> <sid> <start>"

# rotation_retire <temporary session> <session id expected in its :0.0>
# Retires the temporary session by killing the panes that were judged, never the whole session: every pane of it is
# looked at first. A live pane other than :0.0, a pane another session also holds, or a :0.0 that does not run the
# expected id (an empty one expects no Claude) refuses and kills nothing. For each judged pane the pid and start time
# are recorded (and the judged Claude's), and read again before the first kill and before each one: any change,
# a dead pane come back included, refuses. The kill itself is guarded by the tmux server: in the same command the pane
# must still be of this session, with the same pid and dead state, in a window no other session holds. So a respawn or
# a late link cannot slip in. What cannot be closed: a process replaced INSIDE a pane, with no respawn, between the
# last read and the kill (two tmux calls: typically milliseconds, potentially longer under contention).
# rc 0: retired (the session is gone), or there was no such session. rc 1: refused, or "incomplete retirement": the
# session still has panes. A caller forgets, removes and reports nothing on rc 1.
rotation_retire() {
  local s="$1" expect="$2" listing name pos id pid dead first="" who="" i left ids=() seen=()
  [[ "$s" =~ ^[A-Za-z0-9_.-]+$ ]] || { echo "rotation_retire: REFUSED: not a session name" >&2; return 1; }
  listing=$(rotation_tmux list-panes -a -F "$_ROTATION_PANES" 2>/dev/null) || { echo "rotation_retire: REFUSED: tmux could not be asked" >&2; return 1; }
  while read -r name pos id pid dead; do
    [ "$name" = "$s" ] || continue
    if [ "$dead" = 1 ]; then ids+=("$id")
    elif [ "$pos" = 0.0 ]; then first=$id
    else echo "rotation_retire: REFUSED: $s has another live pane ($pos); look at it; nothing killed" >&2; return 1
    fi
  done <<<"$listing"
  [ -z "$first" ] || ids=("$first" "${ids[@]}")
  for id in "${ids[@]}"; do
    [ "$(awk -v i="$id" '$3 == i' <<<"$listing" | wc -l)" = 1 ] || { echo "rotation_retire: REFUSED: pane $id of $s is shared with another session; nothing killed" >&2; return 1; }
    seen+=("$(_rotation_pane "$listing" "$id")")
  done
  if [ -n "$first" ]; then
    who=$(_rotation_judged "$first") && [ "$(cut -d' ' -f2 <<<"$who")" = "$expect" ] || { echo "rotation_retire: REFUSED: $s:0.0 does not run the expected session; nothing killed" >&2; return 1; }
  fi
  _rotation_unchanged() {   # _rotation_unchanged <index into ids>
    local now
    now=$(rotation_tmux list-panes -a -F "$_ROTATION_PANES" 2>/dev/null) || return 1
    [ "$(_rotation_pane "$now" "${ids[$1]}")" = "${seen[$1]}" ] || return 1
    [ "${ids[$1]}" != "$first" ] || [ "$(_rotation_judged "$first")" = "$who" ]
  }
  for i in "${!ids[@]}"; do
    _rotation_unchanged "$i" || { echo "rotation_retire: REFUSED: pane ${ids[$i]} of $s changed since it was judged; nothing killed" >&2; return 1; }
  done
  for i in "${!ids[@]}"; do
    _rotation_unchanged "$i" || { echo "rotation_retire: incomplete retirement: pane ${ids[$i]} of $s changed since it was judged" >&2; return 1; }
    read -r _ _ id pid dead <<<"${seen[$i]%|*}"
    rotation_tmux if-shell -F -t "$id" "#{&&:#{==:#{session_name},$s},#{&&:#{==:#{pane_pid},$pid},#{&&:#{==:#{pane_dead},$dead},#{==:#{window_linked},0}}}}" "kill-pane -t $id" \
      || { echo "rotation_retire: incomplete retirement: pane $id of $s could not be killed" >&2; return 1; }
  done
  if listing=$(rotation_tmux list-panes -a -F "$_ROTATION_PANES" 2>&1); then
    left=$(awk -v s="$s" '$1 == s {printf "%s ", $2}' <<<"$listing")
    [ -z "$left" ] || { echo "rotation_retire: incomplete retirement: session $s still has panes ( $left); look at them" >&2; return 1; }
  else   # the last session of a server takes the server with it: only that answer counts as gone
    case "$listing" in
      *"no server running"* | *"No such file or directory"* | *"server exited"* | *"lost server"*) ;;
      *) echo "rotation_retire: incomplete retirement: tmux could not be asked whether $s is gone" >&2; return 1 ;;
    esac
  fi
}

# THE LEAD'S NEW SESSION (docs/LEAD-ROTATION.md). It is started by scripts/lead-launch.sh --fresh, the one way a lead is
# started: its own model, its own scope with the OOM preference, its id on the command line, its mail name. That launcher
# refuses while the RECORDED lead is alive, and in a rotation the old lead is alive on purpose. So the launcher is given
# a small state directory of its own, <state>/lead-next: a record that names an id nobody has, and a pane name
# (next-<8 hex>) from which the launcher makes the scope name lead-next-<8 hex>. The real record and the real lock are not touched. The session itself must not
# keep that directory as its state, so the env file made here puts both variables back as the caller has them, then
# reads the real env file.
_ROTATION_NOTE='<!-- lead rotation: start -->'
_ROTATION_NOTE_END='<!-- lead rotation: end -->'

# rotation_lead_start <state directory> <the lead's directory> <nonce> <handoff file>
# Puts a note at the top of the lead's scratch/lead/HANDOFF.md (the file --fresh tells the new session to read first),
# which says that it is not the lead yet, and starts tmux session lead-next. rc 0: its process carries a session id, and
# that id is printed. rc 1: refused or not started, with the reason; the rollback cleans up.
rotation_lead_start() {
  local state="$1" cwd="$2" nonce="$3" handoff="$4" plain='^/[A-Za-z0-9_./-]+$' next hf launcher envf sid holder v i id=""
  next="$state/lead-next"; hf="$cwd/scratch/lead/HANDOFF.md"
  launcher="$(dirname "$_ROTATION_LIB")/lead-launch.sh"; envf="${LEAD_LAUNCH_ENV:-$HOME/.config/claude-code/env.sh}"
  for v in "$state" "$cwd" "$handoff" "$launcher" "$envf"; do
    [[ "$v" =~ $plain ]] || { echo "rotation_lead_start: REFUSED: not a plain absolute path: '$v'" >&2; return 1; }
  done
  [[ "$nonce" =~ ^[0-9a-f]{16}$ ]] || { echo "rotation_lead_start: REFUSED: the nonce is not 16 hex characters" >&2; return 1; }
  [ -f "$envf" ] && [ -r "$envf" ] || { echo "rotation_lead_start: REFUSED: the launch-env file $envf cannot be read" >&2; return 1; }
  [ -d "$cwd/scratch/lead" ] || { echo "rotation_lead_start: REFUSED: there is no $cwd/scratch/lead" >&2; return 1; }
  holder=$(rotation_tmux list-sessions -F '#{session_name}' 2>/dev/null) || { echo "rotation_lead_start: REFUSED: tmux could not be asked" >&2; return 1; }
  ! grep -qxF lead-next <<<"$holder" || { echo "rotation_lead_start: REFUSED: a session lead-next is already there: look at it" >&2; return 1; }
  [ ! -e "$next" ] && [ ! -L "$next" ] || { echo "rotation_lead_start: REFUSED: $next is left from another rotation: roll that one back first" >&2; return 1; }
  read -r sid < /proc/sys/kernel/random/uuid || return 1
  (umask 077; mkdir "$next" || exit 1
    printf 'session=%s\npane=next-%s:0.0\ncwd=%s\n' "$sid" "${nonce:0:8}" "$cwd" > "$next/lead.session" || exit 1
    { for v in LEAD_WATCHDOG_STATE LEAD_LAUNCH_ENV; do
        if [ -n "${!v+x}" ]; then printf 'export %s=%q\n' "$v" "${!v}"; else printf 'unset %s\n' "$v"; fi
      done
      printf '. %s\n' "$envf"; } > "$next/env.sh" || exit 1
    { printf '%s\n' "$_ROTATION_NOTE"
      printf '**You are NOT the lead yet, whatever else you were told. Start no watches, read no mail, send nothing.**\n'
      printf 'Write exactly %s into %s and then wait for a message that starts with "rotation: you are the lead".\n' "$nonce" "$state/lead-rotation.ack"
      printf 'After that message, read %s and do what the message says.\n' "$handoff"
      printf '%s\n' "$_ROTATION_NOTE_END"
      if [ -e "$hf" ]; then cat "$hf" || exit 1; fi; } > "$next/HANDOFF.new" || exit 1
    if [ -e "$hf" ]; then cp -- "$hf" "$next/HANDOFF.before" || exit 1; fi
    cat "$next/HANDOFF.new" > "$hf") || { echo "rotation_lead_start: REFUSED: $next or $hf could not be written" >&2; return 1; }
  # the pane's own process becomes the new lead: when it ends or is refused, the session is gone, and a rollback sees that
  rotation_tmux new-session -d -s lead-next -x 200 -y 50 -c "$cwd" \
    "exec bash -lc 'exec env LEAD_WATCHDOG_STATE=$next LEAD_LAUNCH_ENV=$next/env.sh bash $launcher --fresh'" \
    || { echo "rotation_lead_start: tmux could not make the session lead-next" >&2; return 1; }
  for ((i = 0; i < 150; i++)); do
    id=$(rotation_lead_id) && { echo "lead-next started: ${id:0:8}"; return 0; }
    rotation_tmux has-session -t =lead-next 2>/dev/null || break
    sleep 0.2
  done
  echo "rotation_lead_start: lead-next did not start: $(tail -n 1 "$next/lead-launch.log" 2>/dev/null || echo "no reason was logged")" >&2
  return 1
}

# rotation_lead_id: the session id on the command line of lead-next's own process; rc 1 when there is none
rotation_lead_id() {
  local pid a prev=""
  pid=$(rotation_tmux display -p -t =lead-next:0.0 '#{pane_pid}' 2>/dev/null) && [[ "$pid" =~ ^[0-9]+$ ]] || return 1
  while IFS= read -r -d '' a; do
    if [ "$prev" = --session-id ]; then
      [[ "$a" =~ ^[0-9a-f]{8}(-[0-9a-f]{4}){3}-[0-9a-f]{12}$ ]] || return 1
      echo "$a"; return 0
    fi
    prev=$a
  done 2>/dev/null < "/proc/$pid/cmdline"
  return 1
}

# rotation_lead_clean <state directory> <the lead's directory>: after lead-next was retired, take away what the start
# made: the note at the top of HANDOFF.md (and nothing else in it), the answer file, the small state directory.
rotation_lead_clean() {
  local state="$1" hf="$2/scratch/lead/HANDOFF.md" rest
  [ -n "$state" ] || return 1
  if [ -f "$hf" ] && [ "$(head -n 1 "$hf")" = "$_ROTATION_NOTE" ] && [ "$(grep -cxF -- "$_ROTATION_NOTE_END" "$hf")" = 1 ]; then
    rest=$(sed "1,/^$_ROTATION_NOTE_END\$/d" "$hf"; echo x) || return 1
    printf '%s' "${rest%x}" > "$hf" || return 1
  fi
  rm -f -- "$state/lead-rotation.ack"
  rm -rf -- "$state/lead-next"
}
