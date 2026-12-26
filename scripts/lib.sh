#!/usr/bin/env bash
# dreamteam — shared helpers. Sourced by the gates + budget/idle scripts.
# Defensive: every function falls back cleanly if the `claude` CLI is absent.

# dreamteam_project_root — this session's project directory, worktree-aware:
# an agent running inside <repo>/.claude/worktrees/<name>/… belongs to <repo>.
# Seam: DREAMTEAM_PROJECT_DIR (tests / non-cwd callers).
dreamteam_project_root() {
  local d="${DREAMTEAM_PROJECT_DIR:-$PWD}"
  case "$d" in */.claude/worktrees/*) d="${d%%/.claude/worktrees/*}" ;; esac
  readlink -f "$d" 2>/dev/null || printf '%s' "$d"
}

# dreamteam_scope_name — the containment scope for THIS project (issue #19).
# Per-project scopes replace the one shared cap: scope membership == project
# membership (attribution for fleet.sh becomes trivial) and one project's
# runaway can no longer throttle every other project's fleet.
# Precedence: DREAMTEAM_SCOPE_NAME (tests + launch-dreamteam.sh) >
#   config .scope.name (pin per repo) > dreamteam-<project-basename,sanitized>
#   > dreamteam-agents (legacy shared fallback, unreachable in practice).
# Same-basename repos in different paths share a scope — acceptable, documented.
dreamteam_scope_name() {
  if [ -n "${DREAMTEAM_SCOPE_NAME:-}" ]; then printf '%s' "$DREAMTEAM_SCOPE_NAME"; return; fi
  local cfg="${DREAMTEAM_CONFIG:-${CLAUDE_PLUGIN_ROOT:-$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)}/config.json}"
  local n
  n="$(jq -r '.scope.name // empty' "$cfg" 2>/dev/null)" || n=""
  if [ -n "$n" ]; then printf '%s' "$n"; return; fi
  local p
  p="$(basename "$(dreamteam_project_root)" | tr '[:upper:]' '[:lower:]' | tr -c 'a-z0-9-' '-')"
  p="$(printf '%s' "$p" | sed 's/-*$//; s/^-*//' | cut -c1-32)"
  if [ -n "$p" ]; then printf 'dreamteam-%s' "$p"; else printf 'dreamteam-agents'; fi
}

# dreamteam_tier_status_file — path to the per-PROJECT memory-tier blackboard (#57/#69).
# The plugin $STATE dir is shared HOST-WIDE across every project using the plugin, so a
# bare $STATE/tier-status would last-writer-wins across concurrent fleets on a multi-fleet
# day (cross-project misattribution, #69). Namespacing by project basename fixes that.
# BOTH the writer (team-events.sh tier_note) and the reader (tier-status.sh) call THIS so
# the path can never drift between them. $1 = the caller's state dir.
dreamteam_tier_status_file() {
  local proj
  proj="$(basename "$(dreamteam_project_root 2>/dev/null || echo "$PWD")")"
  proj="$(printf '%s' "${proj:-unknown}" | tr -c 'A-Za-z0-9_.-' '_')"
  printf '%s/tier-status-%s' "${1:-.}" "${proj:-unknown}"
}

# dreamteam_current_team — THIS session's own team name (the "smol-team" fix).
# Bare roster/status calls used to default to the newest-mtime team config across the
# WHOLE host — in a multi-session host that is usually a NEIGHBOR's fleet (observed
# 2026-07-10: a battery-project team 'session-aa3e82fc' outranked this session's own
# team by mtime, so a bare roster showed the wrong fleet). The current session id IS in
# the environment (CLAUDE_CODE_SESSION_ID), so the OWNING team is discoverable
# deterministically — no guessing required. Resolution, most-authoritative first:
#   1) session-<first8 of id>  — the harness's own team-dir naming (cheap dir probe)
#   2) grep team configs for the FULL id — robust if the naming convention ever changes
# Echoes the team name, or NOTHING if the id is absent / no team matches — the caller
# then keeps its own last-resort fallback (fail-closed for --json, warn+newest for
# human). Seams: DREAMTEAM_SESSION_ID (id), DREAMTEAM_TEAMS_DIR (teams root).
dreamteam_current_team() {
  local id teams_dir short hit
  id="${DREAMTEAM_SESSION_ID:-${CLAUDE_CODE_SESSION_ID:-}}"
  [ -n "$id" ] || return 0
  teams_dir="${DREAMTEAM_TEAMS_DIR:-$HOME/.claude/teams}"
  short="session-${id:0:8}"                         # convention: session-<first 8 chars>
  if [ -f "$teams_dir/$short/config.json" ]; then printf '%s' "$short"; return 0; fi
  # the whole list, then its first file: no head to break a caller's pipefail. `|| :` inside keeps what grep printed when
  # it also met a file it could not read (rc 2), and keeps a no-match from failing a caller's set -e.
  hit="$(grep -rl -- "$id" "$teams_dir"/*/config.json 2>/dev/null || :)"
  hit=${hit%%$'\n'*}
  [ -n "$hit" ] && printf '%s' "$(basename "$(dirname "$hit")")"
  return 0
}

# count_agents — number of live Claude agents/sessions, system-wide.
# Combines two signals and takes the MAX, each cleaned of a distinct false-count:
#   • pgrep  — live `claude/versions` processes, EXCLUDING `claude agents` helper
#              invocations (the CLI call below is itself such a process; counting it
#              would be a self-inflating feedback loop, since this runs on every spawn).
#              This is the truth for in-process team subagents, which do NOT appear as
#              separate `claude agents` entries.
#   • claude agents --json — active sessions, EXCLUDING `done` AND `blocked`. Blocked
#              background sessions are often parked/stale (observed: a 10-day-old entry)
#              and aren't RAM consumers; any blocked session with a LIVE process is
#              already counted by pgrep. Excluding them avoids ghost-inflation of the cap.
# Bounded with `timeout` so a slow/hung CLI never stalls a hook. $1: the CLI's wait in seconds (default 4); 0 = the
# CLI is not asked and the pgrep count is the answer, as when the CLI is unavailable (mem-gate passes what its hook
# budget has left: TOOLING-FRICTION 2026-12-24 12:28).
count_agents() {
  local cli="" pg wait="${1:-4}"
  pg=$(pgrep -af 'claude/versions' 2>/dev/null | grep -vc ' agents ' || true); pg=${pg:-0}
  [ "$wait" = 0 ] || cli=$(timeout "$wait" claude agents --json 2>/dev/null \
        | jq '[.[] | (.state // .status // "active") as $s | select($s != "done" and $s != "blocked")] | length' 2>/dev/null)
  if [ -n "$cli" ] && [ "$cli" -ge 0 ] 2>/dev/null; then
    [ "$pg" -gt "$cli" ] && cli=$pg
    echo "$cli"
  else
    echo "$pg"                                # CLI unavailable → pgrep fallback
  fi
}
