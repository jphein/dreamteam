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

# One line per compaction (plan FRICTION 265, Sen 2026-12-12 18:58): when did each session last compact, on which host.
# The plan's Hearth reads it so JP can tell when a lead's picture is fresh. Per-host file (state/ syncs between hosts,
# so one shared file would fork into conflict copies). Fields: ts, event, trigger, session id, host, tmux session:window
# (when in tmux), project (the cwd's base name). Never transcript text. Capped at COMPACT_LOG_MAX lines. It can never
# fail or slow the hook: every error is one line on stderr, the hook still exits 0 and prints the same systemMessage.
compaction_log() {
  local host log line tmx sid max n tmp
  host="$(hostname -s 2>/dev/null || uname -n 2>/dev/null || echo unknown)"
  host="$(printf '%s' "$host" | tr -cd 'A-Za-z0-9._-' | cut -c1-64)"; [ -n "$host" ] || host=unknown
  log="$STATE/compactions-$host.jsonl"
  max="${COMPACT_LOG_MAX:-2000}"; case "$max" in ''|*[!0-9]*) max=2000;; esac
  tmx=""
  if [ -n "${TMUX:-}" ] && command -v tmux >/dev/null 2>&1; then
    tmx="$(timeout 2 tmux display-message -p '#S:#I' 2>/dev/null | head -1 | cut -c1-80)" || tmx=""
  fi
  sid="$(jf '.session_id')"
  line="$(jq -cn --arg ts "$(date -Iseconds)" --arg ev "$EVENT" --arg tr "${TRIGGER:-}" --arg sid "$sid" \
            --arg host "$host" --arg tmux "$tmx" --arg project "$(basename -- "$CWD")" \
            '{ts:$ts, event:$ev, trigger:$tr, session_id:$sid, host:$host, tmux:$tmux, project:$project}')" \
    || { echo "compact-guard: compaction log: couldn't build the line" >&2; return 0; }
  printf '%s\n' "$line" >> "$log" || { echo "compact-guard: compaction log: couldn't append to $log" >&2; return 0; }
  n="$(wc -l < "$log" 2>/dev/null || echo 0)"
  if [ "${n:-0}" -gt $((max + max / 5)) ]; then           # trim with headroom, so it isn't rewritten every time
    tmp="$(mktemp "$log.XXXXXX" 2>/dev/null)" || { echo "compact-guard: compaction log: couldn't trim" >&2; return 0; }
    if tail -n "$max" "$log" > "$tmp" 2>/dev/null && mv -f "$tmp" "$log" 2>/dev/null; then :; else
      rm -f -- "$tmp"; echo "compact-guard: compaction log: couldn't trim $log" >&2
    fi
  fi
  return 0
}

roster_json() { bash "$ROOT/scripts/roster.sh" ${TEAM:+--team "$TEAM"} --json 2>/dev/null || true; }
roster_line() {
  roster_json | jq -r 'if (.agents|length) > 0 then [.agents[] | "\(.name)(\(.status))"] | join(" ") else "no team" end' 2>/dev/null || echo "n/a"
}

case "$EVENT" in
  PreCompact)
    compaction_log >/dev/null || true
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
