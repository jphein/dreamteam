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
# under the harness's SessionEnd limit (hooks.json: 5 s); one palace send can take about 16 s when the daemon is slow or
# unreachable (connect 3 s, max-time 8 s, one retry), and a drain adds more. With the card first, an unreachable palace made
# the hook die at 5 s (rc 124) BEFORE the marker was cleared and BEFORE the scope was stopped: the next SessionStart's
# crash-audit false-positived and the project's `sleep infinity` anchor stayed for days. Now the marker and the scopes are
# dealt with before the palace is touched at all, and the card goes out from a process of its own, so the hook never waits for
# the palace. The local steps each have their own `timeout -k 1 2` bound; they are NOT promised to fit the 5 s together in the
# worst case (two scopes), and a hook killed between the marker removal and the launch loses the card. Delivery: palace-file.sh
# ATTEMPTS to queue the card when the send fails; not promised: a card surviving the host going down, a cgroup or process-tree
# kill of the writer (setsid leaves the hook's process group and the redirects keep it off the hook's pipes, nothing more), or
# palace-file.sh's own silent no-ops (no env file, no curl or jq). The card is telemetry; the marker and scope work is the hook's job.
_CARD=""
if [ -f "$STATE/active" ]; then
  _MTEAM="$(jq -r '.team // "?"' "$STATE/active" 2>/dev/null || echo '?')"; [ -n "$_MTEAM" ] || _MTEAM="?"
  _COUNTS="$(timeout -k 1 2 bash "$ROOT/scripts/roster.sh" --json 2>/dev/null \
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
  timeout -k 1 2 systemctl --user is-active --quiet "$scope.scope" 2>/dev/null || return 0
  # pgrep exits 1 for "no match" (the empty case) and 0 for matches; ANY other status (a timeout is 124, an error 2 or 3) means
  # the scan did not complete: occupancy is UNKNOWN, so the scope is left alone (xreview #420 r2).
  local pids prc
  pids="$(timeout -k 1 2 pgrep -f 'claude/versions' 2>/dev/null)"; prc=$?
  { [ "$prc" -eq 0 ] || [ "$prc" -eq 1 ]; } || return 0
  for pid in $pids; do
    grep -q "$scope.scope" "/proc/$pid/cgroup" 2>/dev/null && return 0   # occupied — leave it
  done
  timeout -k 1 2 systemctl --user stop "$scope.scope" 2>/dev/null || true
}
if command -v systemctl >/dev/null 2>&1; then
  stop_scope_if_empty "$DT_SCOPE"
  [ "$DT_SCOPE" != "dreamteam-agents" ] && stop_scope_if_empty "dreamteam-agents"
fi

# The card, last and detached (see ORDER above): the hook never waits for the palace. The detached writers of this hook
# take ONE lock among themselves: a drain in palace-file.sh replaces the queue file, so two sequential sessions' writers
# must not overlap (xreview #420 r1). The wait is long (300 s, CLEANUP_CARD_LOCK_WAIT: a writer can hold the lock through a
# send plus ten queued sends) and a writer that still has no lock then EXITS WITHOUT SENDING (a lost telemetry card, never a
# second writer inside the transaction; xreview #420 r3), and so does one that cannot OPEN the lock file (r4). A host
# without flock goes on unlocked as it always did. The hook
# itself never waits for any of this. Other callers of palace-file.sh are not made to wait by this PR; their overlap with a
# writer is the older, unchanged condition.
if [ -n "$_CARD" ]; then
  _W='if command -v flock >/dev/null 2>&1; then exec 9>>"$2/cleanup-card.lock" 2>/dev/null || exit 0; flock -w "${CLEANUP_CARD_LOCK_WAIT:-300}" 9 2>/dev/null || exit 0; fi; exec bash "$1/scripts/palace-file.sh" --topic dreamteam -- "$3"'
  if command -v setsid >/dev/null 2>&1; then
    setsid bash -c "$_W" _ "$ROOT" "$STATE" "$_CARD" >/dev/null 2>&1 </dev/null &
  else
    bash -c "$_W" _ "$ROOT" "$STATE" "$_CARD" >/dev/null 2>&1 </dev/null &
  fi
  disown 2>/dev/null || true
fi
exit 0
