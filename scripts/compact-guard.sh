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
#               Also writes the session's last-compaction stamp
#               (scripts/compaction-stamp.sh: state/last-compaction/<session_id>.json)
#               and shows the post-compaction checklist (below) to the person.
# SessionStart (source compact) → the same checklist and roster as
#               additionalContext, the one form that reaches the model: a
#               PostCompact systemMessage is shown to the person only (plan
#               FRICTION 266: after a compaction the lead acted from its summary
#               without re-reading the project).
#
# The checklist, four lines, built from the payload's cwd (its git top level):
#   1. mempalace wake-up --wing <project>   2. read <top>/CLAUDE.md
#   3. a project CLI's --help before calling its verbs from memory
#   4. the HANDOFF: state/HANDOFF-auto.md and the newest scratch/**/HANDOFF*.md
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

# The last-compaction stamp (plan FRICTION 266), launched exactly as the log above: a 3 s deadline, stdout discarded,
# every diagnostic squeezed to one stderr line, never a change to this hook's stdout or exit code.
compaction_stamp() {
  local err rc p="compact-guard: compaction stamp: "
  if ! command -v timeout >/dev/null 2>&1 || [ ! -r "$ROOT/scripts/compaction-stamp.sh" ]; then
    echo "${p}can't start (no timeout command or no stamp script)" >&2; return 0
  fi
  err="$(DREAMTEAM_STATE="$STATE" timeout -k 1 3 bash "$ROOT/scripts/compaction-stamp.sh" <<< "$IN" 2>&1 >/dev/null)"; rc=$?
  err="$(printf '%s' "$err" | tr '\n\r' '  ' | cut -c1-400)"
  if [ -n "$err" ]; then case "$err" in "$p"*) ;; *) err="$p$err";; esac; printf '%s\n' "$err" >&2
  elif [ "$rc" != 0 ]; then echo "${p}didn't finish (timed out or failed, rc $rc)" >&2; fi
  return 0
}

# One line of payload text made safe to show: control characters dropped, capped.
clean() { printf '%s' "$1" | tr -d '\000-\037\177' | cut -c1-200; }
# The post-compaction checklist (plan FRICTION 266): four numbered lines for the payload's project.
checklist() {
  local top proj hand="" f n=0
  top="$(git -C "$CWD" rev-parse --show-toplevel 2>/dev/null)" || top=""
  [ -n "$top" ] || top="$CWD"
  proj="$(clean "$(basename -- "$top")")"
  if [ -d "$top/scratch" ] && command -v timeout >/dev/null 2>&1; then
    while IFS= read -r f && [ "$n" -lt 3 ]; do
      hand="$hand, $(clean "$f")"; n=$((n + 1))
    done < <(timeout -k 1 2 find "$top/scratch" -maxdepth 3 -type f -name 'HANDOFF*.md' -printf '%T@ %p\n' 2>/dev/null \
               | sort -rn | cut -d' ' -f2- | head -n 3)
  fi
  echo "1. mempalace wake-up --wing $proj (announce it) before acting from memory of this project."
  if [ -f "$top/CLAUDE.md" ]; then echo "2. Read $(clean "$top")/CLAUDE.md before acting in the project."
  else echo "2. No CLAUDE.md at $(clean "$top"): read the project's README before acting."; fi
  echo "3. Run a project CLI's --help (realm --list-commands for realm) before calling its verbs from memory."
  echo "4. Read the HANDOFF: $SNAP${hand}."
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
    compaction_stamp >/dev/null || true
    jq -n --arg msg "🕯 dreamteam: context was COMPACTED. Live roster (authoritative, do not trust summarized memory of it): $(roster_line). Full snapshot: $SNAP — idle agents are reusable via SendMessage. Before acting: $(checklist | tr '\n' ' ')" \
      '{"systemMessage": $msg}'
    ;;
  SessionStart)
    # only the start that follows a compaction; hooks.json matches "compact" too, and this keeps the rule here
    [ "$(jf '.source')" = compact ] || exit 0
    jq -n --arg ctx "🕯 dreamteam: this context was just rebuilt from a compaction summary. Live roster (authoritative): $(roster_line). Before acting in this project, do these four:
$(checklist)" \
      '{"hookSpecificOutput": {"hookEventName": "SessionStart", "additionalContext": $ctx}}'
    ;;
esac
exit 0
