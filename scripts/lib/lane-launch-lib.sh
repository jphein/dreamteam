# lane-launch-lib.sh — how a lane is started and briefed: ONE implementation, sourced by scripts/lane-launch.sh (the
# lead starts a lane) and scripts/lane-relaunch.sh (a boot brings the registered ones back). Sourced, never run.
#
# The caller sets: ROOT, ENVF (the env file a lane's shell sources: a plain absolute path, checked by the caller),
# PROJECTS (Claude Code's projects dir), PANE_PLAIN, READY_S, PAUSE_S, STEP_S, and BRIEF before calling brief().
#
# What this is NOT: an authorization boundary. Every process of this user can run `claude --resume <any session id>`
# by itself; nothing here grants anything the user id does not already have, and nothing here can stop one lane of
# this user from resuming another's session. The checks below exist so that a STALE or MISTAKEN record does not
# start the wrong session in the wrong place: they are correctness, not security.
# Same-uid tmux interference is outside the claim: a pane id pins where the brief is typed, but any process of
# this user can kill, rename or type into that pane meanwhile, and nothing here detects or prevents it.

tm() { tmux ${DREAMTEAM_TMUX_SOCKET:+-L "$DREAMTEAM_TMUX_SOCKET"} "$@"; }

# the box as a person sees it: what is really typed on the input line (nothing when it is empty or only a suggestion)
typed() {
  local raw; raw=$(tm capture-pane -p -e -t "$1" 2>/dev/null) || return 1
  if [ -f "$PANE_PLAIN" ]; then printf '%s' "$raw" | python3 -I "$PANE_PLAIN" --typed 2>/dev/null
  else   # no parser: the last ❯ line inside a frame, its text (an empty box is an empty answer, exit 0: a grep that
         # matched nothing failed the pipeline under pipefail and read as "still in the box", #340 round 2)
    printf '%s' "$raw" | LC_ALL=C sed 's/\x1b\[[0-9;:?]*[ -\/]*[@-~]//g' \
      | awk '/^[[:space:]]*[╭╰]?───/ { if (p != "") last = p; r = 1; p = ""; next } /^(│ )?❯/ { if (r) p = $0 }
             END { sub(/^(│ )?❯ ?/, "", last); sub(/[[:space:]]*│?[[:space:]]*$/, "", last); print last }'
  fi
}
ready() {   # the input box is on the screen: only a box state the parser recognises is a yes (#340 round 2); a ❯ line in
  local raw st  # conversation text, a failed interpreter or an empty answer is not
  raw=$(tm capture-pane -p -e -t "$1" 2>/dev/null) || return 1
  if [ -f "$PANE_PLAIN" ]; then
    st=$(printf '%s' "$raw" | python3 -I "$PANE_PLAIN" --state 2>/dev/null) || return 1
    case "$st" in typed|queued|ghost|empty) return 0;; *) return 1;; esac
  fi
  # no parser: a ❯ line counts only inside a frame (a rule above it and a rule below it), as Claude Code draws the box
  printf '%s' "$raw" | LC_ALL=C sed 's/\x1b\[[0-9;:?]*[ -\/]*[@-~]//g' \
    | awk '/^[[:space:]]*[╭╰]?───/ { if (p) found = 1; r = 1; p = 0; next } /^(│ )?❯/ { if (r) p = 1 } END { exit !found }'
}

# resumable <cwd> <sid>: may this session id be resumed in this directory?
#   0 yes: its transcript is a plain file under the project dir Claude Code derives from <cwd> (every character
#     that is not a letter or a digit becomes -), AND the transcript's own first recorded cwd equals <cwd> byte for
#     byte (the dir name is a lossy key: /x/a_b and /x/a-b share one project dir)
#   1 no transcript of that id anywhere on this host (a stale record)
#   2 a transcript exists, but not of a session started in <cwd> (a stale or foreign record)
resumable() {
  local proj t got
  proj=$(printf '%s' "$1" | LC_ALL=C sed 's/[^A-Za-z0-9]/-/g')
  t="$PROJECTS/$proj/$2.jsonl"
  if [ ! -f "$t" ] || [ -L "$t" ] || [ -L "$PROJECTS/$proj" ]; then
    compgen -G "$PROJECTS/*/$2.jsonl" >/dev/null 2>&1 && return 2
    return 1
  fi
  got=$(timeout --kill-after=1 10 python3 -I "$ROOT/scripts/lib/transcript_cwd.py" "$t" 2>/dev/null) || return 2
  [ "$got" = "$1" ] || return 2
}

# launch <name> <cwd> <sid or ""> <model or "">: a detached tmux session of that name in that directory running
# Claude Code (resuming <sid> when one is given); prints the new pane's id (%N). Exit: tmux's.
launch() {
  local cmd="bash -lc '. $ENVF; claude${3:+ --resume $3} --permission-mode bypassPermissions${4:+ --model \"$4\"}'"
  local -a run=()
  if [ "${LANE_RELAUNCH_SCOPE:-auto}" != off ] && command -v systemd-run >/dev/null 2>&1; then
    run=(systemd-run --user --scope --quiet --collect "--unit=lane-tmux-$1-$(date +%s)")
  fi
  "${run[@]}" tmux ${DREAMTEAM_TMUX_SOCKET:+-L "$DREAMTEAM_TMUX_SOCKET"} new-session -d -P -F '#{pane_id}' -s "$1" -x 200 -y 50 -c "$2" "$cmd" 2>/dev/null 9>&-
  # 9>&-: a tmux SERVER started here lives on after this run and would otherwise keep the run's lock descriptor
  # open for ever; every later run would then be refused as "another run holds the lock" (found on a real tmux)
}

# brief <pane id>: type $BRIEF into THAT pane and see it taken.
#   0 taken · 1 Claude never showed its prompt (nothing typed) · 2 the line is still in the box
#   3 no input box on the screen afterwards (an empty read there proves nothing)
brief() {
  local waited=0 left
  until ready "$1"; do
    [ "$waited" -lt "$READY_S" ] || return 1
    sleep "$STEP_S"; waited=$((waited + 1))
  done
  tm send-keys -t "$1" C-u 2>/dev/null || return 1
  tm send-keys -t "$1" -l "$BRIEF" 2>/dev/null || return 1
  sleep "$PAUSE_S"                                      # the pause: without it the line does not submit
  tm send-keys -t "$1" Enter 2>/dev/null || return 1
  sleep "$STEP_S"
  ready "$1" || return 3                                # no input box to read: "empty" would not mean "taken"
  left=$(typed "$1") || return 2
  [ -z "$left" ] && return 0
  sleep "$PAUSE_S"; tm send-keys -t "$1" Enter 2>/dev/null; sleep "$STEP_S"
  ready "$1" || return 3
  left=$(typed "$1") || return 2
  [ -z "$left" ]  && return 0
  return 2
}
