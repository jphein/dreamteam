#!/usr/bin/env bash
# dreamteam — compaction guard (PreCompact + PostCompact hooks).
#
# PreCompact  → snapshot everything a post-compaction orchestrator needs into
#               state/HANDOFF-auto.md BEFORE the context is summarized: live
#               roster, git branch/dirty-state, recent footprint. A summary can
#               drop the roster; this file cannot.
# PostCompact → re-arm the fresh context immediately: systemMessage with the
#               live roster + pointer to the snapshot, so the orchestrator never
#               starts a post-compaction turn blind (the 2026-06-29 failure:
#               15 agents running, orchestrator couldn't name one of them).
#
# Routed by hook_event_name; always exits 0 (never block a compaction).
set -uo pipefail
ROOT="${CLAUDE_PLUGIN_ROOT:-$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)}"
STATE="${DREAMTEAM_STATE:-$ROOT/state}"
mkdir -p "$STATE"
SNAP="$STATE/HANDOFF-auto.md"

IN="$(cat 2>/dev/null || true)"
jf() { printf '%s' "$IN" | jq -r "$1 // empty" 2>/dev/null || true; }
EVENT="$(jf '.hook_event_name')"
TRIGGER="$(jf '.trigger // .matcher')"
CWD="$(jf '.cwd')"; [ -n "$CWD" ] || CWD="$PWD"
# Per-session roster (#4): PreCompact/PostCompact MAY carry team_name — thread it
# so the snapshot + re-arm show THIS session's team, not the mtime-newest one.
# Often absent on compaction payloads → empty → current newest-team fallback.
TEAM="$(jf '.team_name')"
TS=$(date +%FT%T)

# One line per compaction (plan FRICTION 265, Sen 2026-12-12 18:58): scripts/compaction-log.sh under a 3 s deadline
# (then KILL), its stdout discarded and the payload passed as a here-string, so it can't change this hook's
# systemMessage or exit code, and a hung logger (FIFO, lock, tmux) ends at the deadline. Limits, stated: SIGKILL can't
# end uninterruptible I/O at once, and the older snapshot steps below (mkdir, roster, git) have no deadline of their own.
compaction_log() {
  local err rc p="compact-guard: compaction log: "
  if ! command -v timeout >/dev/null 2>&1 || [ ! -r "$ROOT/scripts/compaction-log.sh" ]; then
    echo "${p}can't start (no timeout command or no logger script)" >&2; return 0
  fi
  # every launcher or logger diagnostic, squeezed to ONE stderr line (the logger's own line passes as it is)
  err="$(DREAMTEAM_STATE="$STATE" timeout -k 1 3 bash "$ROOT/scripts/compaction-log.sh" <<< "$IN" 2>&1 >/dev/null)"; rc=$?
  err="$(printf '%s' "$err" | tr '\n\r' '  ' | cut -c1-400)"
  if [ -n "$err" ]; then case "$err" in "$p"*) ;; *) err="$p$err";; esac; printf '%s\n' "$err" >&2
  elif [ "$rc" != 0 ]; then echo "${p}didn't finish (timed out or failed, rc $rc)" >&2; fi
  return 0
}

roster_json() { bash "$ROOT/scripts/roster.sh" ${TEAM:+--team "$TEAM"} --json 2>/dev/null || true; }
roster_line() {
  roster_json | jq -r 'if (.agents|length) > 0 then [.agents[] | "\(.name)(\(.status))"] | join(" ") else "no team" end' 2>/dev/null || echo "n/a"
}

# HANDOFF rotation (Flow row 45b17c44): scripts/lib/handoff_rotate.py keeps each HANDOFF LISTED for THIS session's
# lane (config .handoffRotation.lanes, the host's overlay) to its RESUME block and appends the rest to a dated
# archive beside it. Launched like the log above: `timeout -k 1 3` on the rotation alone (it adds up to about 4 s to
# this hook, which has no overall deadline; SIGKILL cannot end uninterruptible I/O at once), stdout discarded, every
# diagnostic squeezed to one stderr line, never a change to this hook's stdout or exit code. A SIGKILL at the deadline
# can leave the archive appended and the HANDOFF whole (the next run sees the text already archived and does not
# append it again), or one file `.HANDOFF*.rotate-*` (the kept part before the swap, the old file after it); it never
# leaves a HANDOFF cut short.
handoff_rotation() {
  local err rc p="compact-guard: handoff rotation: "
  if ! command -v timeout >/dev/null 2>&1 || [ ! -r "$ROOT/scripts/lib/handoff_rotate.py" ]; then
    echo "${p}can't start (no timeout command or no rotation script)" >&2; return 0
  fi
  err="$(CLAUDE_PLUGIN_ROOT="$ROOT" timeout -k 1 3 python3 -I -B "$ROOT/scripts/lib/handoff_rotate.py" hook <<< "$IN" 2>&1 >/dev/null)"; rc=$?
  err="$(printf '%s' "$err" | tr '\n\r' '  ' | cut -c1-400)"
  if [ -n "$err" ]; then case "$err" in "$p"*) ;; *) err="$p$err";; esac; printf '%s\n' "$err" >&2
  elif [ "$rc" != 0 ]; then echo "${p}didn't finish (timed out or failed, rc $rc)" >&2; fi
  return 0
}

case "$EVENT" in
  PreCompact)
    compaction_log >/dev/null || true
    handoff_rotation >/dev/null || true
    {
      echo "# dreamteam HANDOFF (auto) — written by PreCompact hook"
      echo "Updated: $TS   trigger: ${TRIGGER:-?}   cwd: $CWD"
      echo ""
      echo "## Roster (authoritative, at snapshot time)"
      bash "$ROOT/scripts/roster.sh" ${TEAM:+--team "$TEAM"} 2>/dev/null || echo "(roster unavailable)"
      echo ""
      echo "## Git"
      if git -C "$CWD" rev-parse --git-dir >/dev/null 2>&1; then
        echo "branch: $(git -C "$CWD" branch --show-current 2>/dev/null)"
        echo "dirty:  $(git -C "$CWD" status --porcelain 2>/dev/null | wc -l | tr -d ' ') file(s)"
        git -C "$CWD" worktree list 2>/dev/null | sed 's/^/  /'
      else
        echo "(not a git repo)"
      fi
      echo ""
      echo "## Recent footprint (dreamteam.log tail)"
      tail -n 5 "$STATE/dreamteam.log" 2>/dev/null || echo "(no spawns logged)"
      echo ""
      echo "## Post-compaction first actions"
      echo "1. Read this file + scratch/<team>/roster.md if present."
      echo "2. Verify roster liveness: bash \"$ROOT/scripts/roster.sh\""
      echo "3. Idle agents are REUSABLE via SendMessage — do not respawn them."
    } > "$SNAP" 2>/dev/null || true
    # Palace card (#10): file a SHORT index card so this checkpoint is recorded in
    # the palace even if the session is later lost — an index card, NOT the whole
    # HANDOFF. palace-file.sh self-gates (DREAMTEAM_TEST / no daemon → silent queue)
    # and writes no stdout, so the systemMessage below is byte-unchanged.
    _RJSON="$(roster_json)"
    _RTEAM="$(printf '%s' "$_RJSON" | jq -r '.team // "?"' 2>/dev/null || echo '?')"
    _RLINE="$(printf '%s' "$_RJSON" | jq -r 'if (.agents|length)>0 then [.agents[]|"\(.name)(\(.status))"]|join(" ") else "no team" end' 2>/dev/null || echo 'n/a')"
    _GB=""; _GD=""
    if git -C "$CWD" rev-parse --git-dir >/dev/null 2>&1; then
      _GB="$(git -C "$CWD" branch --show-current 2>/dev/null)"
      _GD="$(git -C "$CWD" status --porcelain 2>/dev/null | wc -l | tr -d ' ')"
    fi
    bash "$ROOT/scripts/palace-file.sh" --topic dreamteam \
      "compaction checkpoint (trigger: ${TRIGGER:-?}) — team ${_RTEAM} · roster: ${_RLINE} · git ${_GB:-?}${_GD:+ +${_GD} dirty} · $TS" \
      >/dev/null 2>&1 || true
    jq -n --arg msg "🕯 dreamteam: pre-compaction snapshot written → $SNAP (roster: $(roster_line))" \
      '{"systemMessage": $msg}'
    ;;
  PostCompact)
    jq -n --arg msg "🕯 dreamteam: context was COMPACTED. Live roster (authoritative, do not trust summarized memory of it): $(roster_line). Full snapshot: $SNAP — idle agents are reusable via SendMessage." \
      '{"systemMessage": $msg}'
    ;;
esac
exit 0
