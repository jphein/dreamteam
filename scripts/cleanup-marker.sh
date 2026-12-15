#!/usr/bin/env bash
# dreamteam — clean-shutdown marker clear  (SessionEnd hook)
#
# Clears the active-marker so the next SessionStart's crash-audit does NOT
# false-positive. A SessionEnd firing means the session ended through the normal
# harness path (not a kill), so any team it owned shut down cleanly.
#
# NOTE: an OOM kill / terminal loss does NOT fire SessionEnd — which is exactly
# the point: the marker survives an unclean exit and crash-audit detects it.
set -uo pipefail
ROOT="${CLAUDE_PLUGIN_ROOT:-$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)}"
STATE="${DREAMTEAM_STATE:-$ROOT/state}"

# #10: a marker present at SessionEnd means a team ran this session AND it's a
# clean exit (an OOM/terminal-loss never fires SessionEnd): a completion card is filed. No marker → no team ran → no card.
#
# ORDER (row ab30a809, measured 2026-12-15): everything LOCAL comes first, the palace card LAST and DETACHED. The hook runs
# under the harness's SessionEnd limit (hooks.json: 5 s) while palace-file.sh may take up to ~16 s when the daemon is slow
# or unreachable (familiar asleep: connect 3 s, max-time 8 s, one retry). With the card first, an unreachable palace made
# the hook die at 5 s (rc 124) BEFORE the marker was cleared and BEFORE the scope was stopped: the next SessionStart's
# crash-audit false-positived and the project's `sleep infinity` anchor stayed for days. Now the marker and the scopes are
# dealt with in milliseconds, whatever the palace does; the card goes out from a process of its own (setsid, never the
# hook's wait), and palace-file.sh ATTEMPTS to queue it when the send fails (a slow or refusing palace). NOT promised: a card
# survives the host going down, the harness killing the writer's cgroup or process tree, a hook killed between the marker
# removal and the launch (the local steps are bounded by `timeout 2` each, so that window is a few seconds at worst), or
# palace-file.sh's own silent no-ops (no env file, no curl/jq). `setsid` takes the writer out of the hook's process group
# and the stdout/stderr/stdin redirects keep it off the hook's pipes; it does not protect against a cgroup kill. The card
# is telemetry; the marker and scope work is what the hook is for.
_CARD=""
if [ -f "$STATE/active" ]; then
  _MTEAM="$(jq -r '.team // "?"' "$STATE/active" 2>/dev/null || echo '?')"; [ -n "$_MTEAM" ] || _MTEAM="?"
  _COUNTS="$(timeout 2 bash "$ROOT/scripts/roster.sh" --json 2>/dev/null \
    | jq -r '.counts | "\(.lead) lead, \(.active) active, \(.idle) idle, \(.dead) dead"' 2>/dev/null || true)"
  [ -n "$_COUNTS" ] || _COUNTS="roster unavailable"
  _CARD="clean shutdown — team ${_MTEAM} · roster: ${_COUNTS} · $(date +%FT%T)"
fi

rm -f "$STATE/active"

# Tear down containment scopes that hold nothing but their anchor. Two targets:
#   1. THIS project's scope (#19: per-project name via lib.sh) — same-project
#      sibling sessions may still have agents there, so only stop when empty.
#   2. The LEGACY shared scope (dreamteam-agents) — transition sweeper: every
#      project's agents are migrating to per-project scopes, so once no agent
#      proc lives in the shared one, any clean session-end may retire it.
# shellcheck source=lib.sh
. "$ROOT/scripts/lib.sh" 2>/dev/null || true
DT_SCOPE="$(command -v dreamteam_scope_name >/dev/null 2>&1 && dreamteam_scope_name || echo dreamteam-agents)"
stop_scope_if_empty() {
  local scope="$1" pid
  # Two scopes are never a SessionEnd's to stop (2026-11-16 23:41). The dreamteam-nightly-* prefix is RESERVED for
  # the guarded nightly's runner scope: it is a name exemption, not an ownership check, and an orphan of it ends on its
  # own RuntimeMaxSec (the night's cap). And a scope the caller marks DREAMTEAM_SCOPE_OWNED=1 (its runner owns it).
  # Every other scope is still judged by the rule below, whose "no claude process" test is a weak proof of empty. "No claude process inside" is no proof of empty: tmux 3.6 moves every pane into its own
  # tmux-spawn-*.scope, so the night's scope held only its tmux server, and stopping it killed the runner.
  case "$scope" in dreamteam-nightly-*) return 0;; esac
  [ "${DREAMTEAM_SCOPE_OWNED:-0}" = 1 ] && [ "$scope" = "${DREAMTEAM_SCOPE_NAME:-}" ] && return 0
  timeout 2 systemctl --user is-active --quiet "$scope.scope" 2>/dev/null || return 0
  for pid in $(timeout 2 pgrep -f 'claude/versions' 2>/dev/null); do
    grep -q "$scope.scope" "/proc/$pid/cgroup" 2>/dev/null && return 0   # occupied — leave it
  done
  timeout 2 systemctl --user stop "$scope.scope" 2>/dev/null || true
}
if command -v systemctl >/dev/null 2>&1; then
  stop_scope_if_empty "$DT_SCOPE"
  [ "$DT_SCOPE" != "dreamteam-agents" ] && stop_scope_if_empty "dreamteam-agents"
fi

# The card, last and detached (see ORDER above): the hook never waits for the palace.
if [ -n "$_CARD" ]; then
  if command -v setsid >/dev/null 2>&1; then
    PALACE_LOCK_WAIT=30 setsid bash "$ROOT/scripts/palace-file.sh" --topic dreamteam "$_CARD" >/dev/null 2>&1 </dev/null &
  else
    PALACE_LOCK_WAIT=30 bash "$ROOT/scripts/palace-file.sh" --topic dreamteam "$_CARD" >/dev/null 2>&1 </dev/null &
  fi
  disown 2>/dev/null || true
fi
exit 0
