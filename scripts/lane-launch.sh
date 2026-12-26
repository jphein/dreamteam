#!/usr/bin/env bash
# lane-launch.sh — start a lane AND register it: the lead's launch procedure as one command (dreamteam issue 336).
#
# Why: until 2026-12-04 a lane was started by hand (tmux new-session, then a typed brief), so nothing wrote down
# where it ran or how to bring it back, and a reboot lost all seven. A lane started through this script has a
# record in the lane registry from its first second; scripts/lane-relaunch.sh brings exactly those back at boot.
#
#   lane-launch.sh <name> --cwd DIR [--sid UUID] [--model M] [--brief "one line"]
#
#   <name>     the lane's name = its tmux session name (never the lead's)
#   --cwd      the directory its Claude Code runs in (must exist)
#   --sid      resume this Claude Code session; without it a NEW session is started, and its id reaches the record
#              through the SessionStart hook (`lane-registry.sh record --hook` refreshes a registered lane)
#   --model    passed to claude as --model
#   --brief    one line typed into the lane once its prompt is there (C-u, the text, a 2 s pause, Enter, the input
#              box read back); without it nothing is typed
#
# It starts the lane EXACTLY as the relaunch does: both source scripts/lib/lane-launch-lib.sh (launch, brief,
# resumable). Stdout is ONE line, the new pane's id (%N); what happened is said on stderr.
# Order: the checks; the RECORD (name, host, cwd, model, parked no; session id and pane cleared); the launch; the
# session id (when one was given) and the pane (session:window.pane) added to the record; the brief. Registered
# before it is started, so the new lane's SessionStart hook always finds a record to write its session id into,
# and a lane whose brief did not land is still registered. When tmux cannot start the session the registry is
# put back as it was. A launch without --sid or --model CLEARS those fields of an older record.
# Refused, nothing started: a tmux session of that name already exists (running or not: never a second one, never
# someone's shell taken over) · a record of that name for another host · a --sid that is not a session started in
# --cwd (see resumable in the lib) · a registry dir that is not trusted.
# It takes the relaunch's lock (waiting up to 30 s), so a boot relaunch and a launch by the lead never race for
# one name.
# MCP and plugin allowlist (Flow 47114ed6): before the launch, scripts/lib/lane_mcp.py writes the lane's allowlist into
# its settings sidecar ($DIR/<name>.settings, which launch() passes as --settings and the boot relaunch reuses): the
# fleet default (config/lane-mcp.json, or DREAMTEAM_LANE_MCP_DEFAULT) turns the claude.ai connectors and the
# catalogued plugins it does not allow off; the lane's own entry in the host-local $DIR/lane-mcp.json (or
# DREAMTEAM_LANE_MCP) may name connectors, plugins, or "connectors": "all". The sidecar's other keys are kept. A
# per-lane file or default that cannot be used, or a sidecar the lib refuses, starts nothing. LANE_LAUNCH_MCP=off
# leaves the sidecar as it is (said on stderr). It applies at launch only, never to a running session. A host with NO
# per-lane file gets the full set and a line saying so, never a refusal (the lib takes its own keys out of the sidecar).
# Not an authorization boundary: this user can start or resume any of its sessions without this script.
# Outside the claim: another process of the same user that acts on the tmux server meanwhile (kills the session,
# renames it, types into the pane). The pane id pins WHERE this script types; it cannot stop the same user's other
# processes from touching that pane.
# Exit: 0 started and recorded (and the brief taken, when one was given) · 1 refused, not started, not recorded,
# or the brief did not land (the line on stderr says which) · 22 bad arguments · 75 the lock stayed held.
set -uo pipefail
ROOT="${CLAUDE_PLUGIN_ROOT:-$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)}"
REG="$ROOT/scripts/lane-registry.sh"
DIR="${DREAMTEAM_LANE_REGISTRY:-$HOME/.claude/state/dreamteam/lanes}"
ENVF="${LEAD_LAUNCH_ENV:-$HOME/.config/claude-code/env.sh}"
PROJECTS="${DREAMTEAM_CLAUDE_PROJECTS:-$HOME/.claude/projects}"
PANE_PLAIN="${DREAMTEAM_PANE_PLAIN:-$ROOT/scripts/lib/pane_plain.py}"
READY_S="${LANE_RELAUNCH_READY_S:-90}"; PAUSE_S="${LANE_RELAUNCH_PAUSE_S:-2}"; STEP_S="${LANE_RELAUNCH_STEP_S:-1}"
LOCK_WAIT_S="${LANE_LAUNCH_LOCK_WAIT_S:-30}"
LEAD="${DREAMTEAM_LEAD_SESSION:-spire}"
MCP_DEFAULT="${DREAMTEAM_LANE_MCP_DEFAULT:-$ROOT/config/lane-mcp.json}"; MCP_LOCAL="${DREAMTEAM_LANE_MCP:-$DIR/lane-mcp.json}"
HOST="${DREAMTEAM_CHECK_HOST:-$(hostname -s 2>/dev/null || hostname 2>/dev/null || echo unknown)}"; HOST=$(printf '%s' "$HOST" | tr 'A-Z' 'a-z')
fail() { echo "lane-launch: $1" >&2; exit "${2:-1}"; }
. "$ROOT/scripts/lib/lane-launch-lib.sh" || fail "no lane-launch-lib.sh beside this script"

name="${1:-}"; [[ "$name" =~ ^[A-Za-z0-9][A-Za-z0-9_.-]{0,62}$ ]] || fail "usage: lane-launch.sh <name> --cwd DIR [--sid UUID] [--model M] [--brief \"one line\"]" 22; shift
[ "$name" != "$LEAD" ] && [ "$name" != spire ] || fail "the lead is not a lane: refused" 22
cwd=""; sid=""; model=""; BRIEF=""
while [ "$#" -gt 0 ]; do
  [ "$#" -ge 2 ] || fail "$1 needs a value" 22
  case "$1" in
    --cwd)   [[ "$2" =~ ^/[A-Za-z0-9_./\ +@-]*$ ]] && [[ "$2" != *..* ]] || fail "the cwd must be an absolute plain path" 22; cwd=$2 ;;
    --sid)   [[ "$2" =~ ^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$ ]] || fail "the session id is not a uuid" 22; sid=$2 ;;
    --model) [[ "$2" =~ ^[A-Za-z0-9][][A-Za-z0-9_.:-]{0,62}$ ]] || fail "the model name is not plain" 22; model=$2 ;;
    --brief) case "$2" in *$'\n'*|*$'\r'*|"") fail "the brief must be one line" 22 ;; esac; BRIEF=$2 ;;
    *) fail "unknown option $1" 22 ;;
  esac; shift 2
done
[ -n "$cwd" ] || fail "--cwd is needed" 22
[[ "$ENVF" =~ ^/[A-Za-z0-9_./-]+$ ]] || fail "the env file path is not plain" 22
[[ "$READY_S" =~ ^[0-9]+$ ]] && [[ "$PAUSE_S" =~ ^[0-9]+(\.[0-9]+)?$ ]] && [[ "$STEP_S" =~ ^[0-9]+(\.[0-9]+)?$ ]] && [[ "$LOCK_WAIT_S" =~ ^[0-9]+$ ]] || fail "the wait settings must be numbers" 22

why=$(bash "$REG" trust 2>&1) || fail "${why#lane-registry: }"
LOCK="$DIR/.relaunch.lock"
[ ! -L "$LOCK" ] || fail "the lock file is a symlink: refused"
exec 9>> "$LOCK" || fail "the lock file could not be opened"
flock -w "$LOCK_WAIT_S" 9 || fail "a relaunch run held the lock for $LOCK_WAIT_S s: nothing started" 75

[ -d "$cwd" ] || fail "the directory $cwd is not there: nothing started"
if tm has-session -t "=$name" 2>/dev/null; then fail "a tmux session named $name already exists: nothing started (a lane is never started twice, and a session this script did not start is never taken over)"; fi
if [ -e "$DIR/$name.lane" ] || [ -L "$DIR/$name.lane" ]; then
  # an old record of this lane is fine (it is rewritten after the launch); one the registry refuses, or one that
  # belongs to another host, is not: nothing is started on top of it
  rec=$(bash "$REG" get "$name" 2>/dev/null) || fail "the record of $name that is there is refused (lane-registry.sh get $name says why): nothing started"
  [ "$(printf '%s\n' "$rec" | sed -n 's/^host=//p' | head -n 1)" = "$HOST" ] || fail "$name is recorded for another host: nothing started (forget it here first)"
fi
if [ -n "$sid" ]; then
  resumable "$cwd" "$sid"
  case "$?" in
    0) ;;
    1) fail "session ${sid%%-*} has no transcript on this host: nothing started" ;;
    *) fail "session ${sid%%-*} was not started in $cwd: nothing started" ;;
  esac
fi

# REGISTER FIRST. The lane's own SessionStart hook only refreshes a lane that has a record, and it can fire before
# this script gets to its next line: a record written after the launch would lose a new session's id for good.
# The record says what is being started NOW: an old session id, pane or model never survives a fresh launch.
had=0; prev=""
if [ -e "$DIR/$name.lane" ]; then had=1; prev=$(cat -- "$DIR/$name.lane") || fail "the record of $name could not be read: nothing started"; fi
bash "$REG" record "$name" --cwd "$cwd" --sid "" --pane "" --model "$model" --parked no >/dev/null || fail "$name could not be registered: nothing started"
undo() {    # the launch did not happen: the registry, and the sidecar the allowlist wrote, are put back as they were
  if [ "$had" = 1 ]; then ( umask 077; t=$(mktemp "$DIR/.lane.XXXXXX") && printf '%s\n' "$prev" > "$t" && mv -T -f -- "$t" "$DIR/$name.lane" ) 2>/dev/null
  else bash "$REG" forget "$name" >/dev/null 2>&1; fi
  # after the registry: forget removes <name>.settings too, so an older sidecar is written back only once that has run
  if [ "${side_saved:-0}" = 1 ]; then
    if [ "$side_had" = 1 ]; then ( umask 077; t=$(mktemp "$DIR/.settings.XXXXXX") && printf '%s' "$side_prev" > "$t" && mv -T -f -- "$t" "$DIR/$name.settings" ) 2>/dev/null
    else rm -f -- "$DIR/$name.settings"; fi
  fi
}
# the allowlist goes into the sidecar BEFORE the launch reads it (a refused sidecar or allowlist starts nothing)
if [ "${LANE_LAUNCH_MCP:-on}" = off ]; then
  echo "lane-launch: $name: MCP allowlist skipped (LANE_LAUNCH_MCP=off): its settings sidecar is left as it is" >&2
else
  lane_settings "$name" >/dev/null || { undo; fail "the settings file $DIR/$name.settings is refused: nothing started"; }
  side_had=0; side_prev=""
  if [ -e "$DIR/$name.settings" ]; then side_had=1; side_prev=$(cat -- "$DIR/$name.settings"; printf x) || { undo; fail "the settings file of $name could not be read: nothing started"; }; side_prev=${side_prev%x}; fi
  side_saved=1
  say=$(python3 -I "$ROOT/scripts/lib/lane_mcp.py" "$name" "$DIR/$name.settings" "$MCP_DEFAULT" "$MCP_LOCAL" 2>&1) \
    || { undo; fail "the MCP allowlist could not be applied (${say#lane_mcp: }): nothing started"; }
  echo "lane-launch: $name: $say" >&2
fi
pane=$(launch "$name" "$cwd" "$sid" "$model"); lrc=$?
[ "$lrc" != 3 ] || { undo; fail "the settings file $DIR/$name.settings is refused: nothing started"; }
[ "$lrc" = 0 ] || { undo; fail "tmux could not start the session $name: nothing recorded"; }
where=""
if [[ "$pane" =~ ^%[0-9]+$ ]]; then
  where=$(tm display -p -t "$pane" '#{session_name}:#{window_index}.#{pane_index}' 2>/dev/null) || where=""
  [[ "$where" =~ ^[A-Za-z0-9_.-]+:[0-9]+\.[0-9]+$ ]] && [ "${where%%:*}" = "$name" ] || where=""
fi
# afterwards only what the launch itself told us: the session id when one was GIVEN (a new session's id is the
# hook's to write, and may be there already), and the pane
set -- "$name"; [ -z "$sid" ] || set -- "$@" --sid "$sid"; [ -z "$where" ] || set -- "$@" --pane "$where"
[ "$#" -eq 1 ] || bash "$REG" record "$@" >/dev/null || fail "the lane $name is RUNNING and registered, but its session id or pane could not be added to the record (lane-registry.sh get $name)"
[[ "$pane" =~ ^%[0-9]+$ ]] || fail "the session $name was started and recorded, but tmux did not name its pane: nothing typed (look at it: tmux attach -t $name)"
echo "$pane"
echo "lane-launch: $name started in $cwd (pane $pane${sid:+, resume ${sid%%-*}}${model:+, model $model}) and recorded" >&2
[ -n "$BRIEF" ] || exit 0
brief "$pane"
case "$?" in
  0) echo "lane-launch: $name: brief submitted" >&2 ;;
  1) fail "$name: brief NOT typed: no prompt after ${READY_S} s" ;;
  3) fail "$name: brief NOT confirmed: no input box on its screen after Enter" ;;
  *) fail "$name: brief NOT submitted: the line is still in the input box" ;;
esac
