#!/usr/bin/env bash
# dreamteam — memory budget reporter (shared by the gate + /dreamteam-status).
# Prints the live budget so the orchestrator can size a wave before spawning.
# Usage: mem-budget.sh            # human summary
#        mem-budget.sh --max      # just the integer MAX_AGENTS (for scripting)
#        mem-budget.sh --json     # one JSON object with the summary's numbers (issue 199; exit 5 when jq does not work)
set -uo pipefail
ROOT="${CLAUDE_PLUGIN_ROOT:-$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)}"
CFG="${DREAMTEAM_CONFIG:-$ROOT/config.json}"
# shellcheck source=/dev/null
[ -f "$ROOT/scripts/lib.sh" ] && . "$ROOT/scripts/lib.sh"
# the config with this host's overlay (config.<host>.json) deep-merged over it: scripts/lib/config.sh
. "$(dirname "${BASH_SOURCE[0]}")/lib/config.sh"
budget_invalid() { echo "dreamteam memory budget: CONFIG INVALID: $1 (the gate blocks every spawn until it is fixed)" >&2; exit 2; }
CFGJSON="$(dreamteam_config "$CFG")" || budget_invalid "this host's overlay exists but is not one readable JSON object"
BERR=$(mktemp -p "${XDG_RUNTIME_DIR:-${TMPDIR:-$HOME/.cache}}" .membudget.XXXXXX 2>/dev/null || mktemp); trap 'rm -f "$BERR"' EXIT
getcfg() { local v; v=$(dreamteam_int "$CFGJSON" memory "$1" "$2" 2>"$BERR") || budget_invalid "$(cat "$BERR")"; printf '%s' "$v"; }
getscope() { jq -r --arg k "$1" --arg d "$2" ".scope[\$k] // \$d" <<<"$CFGJSON" 2>/dev/null || printf '%s' "$2"; }
# every key the gate reads, validated the same way (an exit inside $( ) is the subshell's: || exit 2 carries it out)
PER_AGENT=$(getcfg perAgentMB 400) || exit 2; HOST_RESERVE=$(getcfg hostReserveMB 6000) || exit 2
BALLOON=$(getcfg balloonReserveMB 8000) || exit 2; MIN_AVAIL=$(getcfg minAvailableMB 8000) || exit 2
MAX_AGENTS=$(getcfg maxAgents 30) || exit 2; MIN_SWAP_FREE=$(getcfg minSwapFreeMB 0) || exit 2
SO=$(dreamteam_bool "$CFGJSON" memory scopeToDreamteam false 2>"$BERR") || budget_invalid "$(cat "$BERR")"
[ "$PER_AGENT" -ge 1 ] || budget_invalid "memory.perAgentMB is 0"

# Local-model lane reserve (#37) — held back only when the ollama lane is armed
# (.local.enabled == true); its resident model is invisible to the claude-proc
# accounting. ==false-safe. Default 9000 MUST match mem-gate.sh + dashboard-data.sh
# (test-roster.sh defaults-agreement guard enforces this).
getlocal() { local v; v=$(dreamteam_int "$CFGJSON" local "$1" "$2" 2>"$BERR") || budget_invalid "$(cat "$BERR")"; printf '%s' "$v"; }
LA=$(dreamteam_bool "$CFGJSON" local enabled false 2>"$BERR") || budget_invalid "$(cat "$BERR")"; [ "$LA" = true ] && LOCAL_ARMED=1 || LOCAL_ARMED=0
LOCAL_RESERVE=$(getlocal reserveMB 9000) || exit 2
[ "$LOCAL_ARMED" = 1 ] && LOCAL_EFF=$LOCAL_RESERVE || LOCAL_EFF=0

# Balloon reserve is sized for ONE team's build spikes. N teams can balloon
# CONCURRENTLY — 2026-08-15 10:16 OOM: emberburrito + burrito-fw rustc storms
# filled swap and oomd killed tmux.service (every session at once). Count
# scopes actually carrying weight (>=2GiB) and scale the reserve.
NLANES=0
for sc in $(systemctl --user list-units 'dreamteam-*.scope' --state=active --no-legend 2>/dev/null | awk '{print $1}'); do
  mc=$(systemctl --user show "$sc" -p MemoryCurrent --value 2>/dev/null); mc=${mc//[!0-9]/}
  [ -n "$mc" ] && [ "$mc" -ge 2147483648 ] && NLANES=$((NLANES+1))
done
[ "$NLANES" -gt 1 ] && BALLOON=$(( BALLOON * NLANES ))

AVAIL=$(free -m | awk '/^Mem:/{print $7}')
SWAP_USED=$(free -m | awk '/^Swap:/{print $3}')
# agent count via `claude agents --json` (real status), pgrep fallback — see lib.sh
if command -v count_agents >/dev/null 2>&1; then NAGENTS=$(count_agents); else
  NAGENTS=$(pgrep -fc 'claude/versions' 2>/dev/null || true); NAGENTS=${NAGENTS:-0}; fi
# BUDGET = how many MORE agents fit in free RAM (AVAIL already excludes what
# live agents consume — same semantics as mem-gate.sh). The old formula
# subtracted NAGENTS from this a second time, reporting "room: 0" on a box
# with 19 GiB free (2026-08-15). Count cap is enforced separately.
BUDGET=$(( (AVAIL - HOST_RESERVE - BALLOON - LOCAL_EFF) / PER_AGENT )); [ "$BUDGET" -lt 0 ] && BUDGET=0
ROOM_COUNT=$(( MAX_AGENTS - NAGENTS )); [ "$ROOM_COUNT" -lt 0 ] && ROOM_COUNT=0
ROOM=$(( BUDGET < ROOM_COUNT ? BUDGET : ROOM_COUNT ))
[ "$AVAIL" -lt "$MIN_AVAIL" ] && ROOM=0
CAP=$ROOM  # kept for consumers: --max = spawnable THIS WAVE (matches the gate)

if [ "${1:-}" = "--max" ]; then echo "$CAP"; exit 0; fi

# Local-lane reserve line — only rendered when the ollama lane is armed (#37).
LOCAL_LINE=""
[ "$LOCAL_ARMED" = 1 ] && LOCAL_LINE=$'\n'"  local reserve : ${LOCAL_RESERVE} MiB   (ollama lane armed — #37; held for the resident model)"

# Team scope footprint — only when the auto-containment scope is live. MemoryCurrent
# is the TRUE footprint: it includes the gradle/JVM child procs the claude-proc
# accounting is blind to (the 2026-07-01 16:06 oomd root cause; postmortem §5). Same
# MemoryCurrent sanitize as statusline.sh. Computed AFTER the --max fast path so the
# hot spawn gate stays untouched; renders nothing when the scope is inactive.
SCOPE_SUFFIX=""; SCOPE_ON=0; S_CUR_MIB=""; S_HIGH=""; S_MAX=""
DT_SCOPE="$(command -v dreamteam_scope_name >/dev/null 2>&1 && dreamteam_scope_name || echo dreamteam-agents)"
if systemctl --user is-active --quiet "$DT_SCOPE.scope" 2>/dev/null; then
  SMC=$(systemctl --user show "$DT_SCOPE.scope" -p MemoryCurrent --value 2>/dev/null); SMC=${SMC//[!0-9]/}
  S_HIGH=$(getscope memoryHigh 20G); S_MAX=$(getscope memoryMax 24G)
  S_CUR_MIB=""; [ -n "$SMC" ] && [ "${#SMC}" -le 15 ] && S_CUR_MIB=$(( SMC / 1048576 ))
  if [ -n "$S_CUR_MIB" ]; then CUR="$S_CUR_MIB MiB current"; else CUR="? MiB current"; fi
  SCOPE_ON=1
  SCOPE_SUFFIX=$'\n'"  team scope    : ${CUR} / high ${S_HIGH} / max ${S_MAX}   (${DT_SCOPE}.scope, true footprint incl. child procs)"
fi

waydroid_note=""
command -v waydroid >/dev/null 2>&1 && waydroid status 2>/dev/null | grep -q 'Session.*RUNNING' \
  && waydroid_note="  ⚠ Waydroid is RUNNING — it consumes RAM AND poisons OOM victim selection (Android oom_score_adj 900+). 'waydroid session stop' before a large run."

if [ "${1:-}" = "--json" ]; then
  # the same numbers as the summary below, one object on stdout (issue 199); a scope that is not active is null
  wr=false; [ -n "$waydroid_note" ] && wr=true
  lr=null; [ "$LOCAL_ARMED" = 1 ] && lr=$LOCAL_RESERVE
  jq -nc --argjson avail "$AVAIL" --argjson swap "${SWAP_USED:-0}" --argjson agents "$NAGENTS" --argjson per "$PER_AGENT" \
    --argjson host "$HOST_RESERVE" --argjson balloon "$BALLOON" --argjson lanes "$NLANES" --argjson lr "$lr" \
    --argjson budget "$BUDGET" --argjson count "$ROOM_COUNT" --argjson max "$MAX_AGENTS" --argjson room "$ROOM" \
    --argjson floor "$MIN_AVAIL" --argjson on "$SCOPE_ON" --arg sname "$DT_SCOPE.scope" --arg scur "$S_CUR_MIB" \
    --arg shigh "$S_HIGH" --arg smax "$S_MAX" --argjson wr "$wr" '
    {tool: "mem-budget", available_mib: $avail, swap_used_mib: $swap, live_agents: $agents, per_agent_mib: $per,
     host_reserve_mib: $host, balloon_mib: $balloon, build_lanes: $lanes, local_reserve_mib: $lr,
     memory_budget: $budget, count_room: $count, max_agents: $max, room: $room,
     min_available_mib: $floor, below_floor: ($avail < $floor),
     scope: (if $on == 1 then {name: ($sname | rtrimstr(".scope")), current_mib: ($scur | tonumber? // null), high: $shigh, max: $smax} else null end),
     waydroid_running: $wr}' || { echo "mem-budget: --json needs a working jq" >&2; exit 5; }
  exit 0
fi

cat <<EOF
dreamteam memory budget
  available RAM : ${AVAIL} MiB        swap used: ${SWAP_USED} MiB
  live agents   : ${NAGENTS}
  per-agent plan: ${PER_AGENT} MiB    host reserve: ${HOST_RESERVE} MiB    balloon reserve: ${BALLOON} MiB$([ "$NLANES" -gt 1 ] && printf ' (× %s active build lanes)' "$NLANES")${LOCAL_LINE}
  ─────────────────────────────────────────────
  room this wave: ${ROOM} more   (= min(memory budget ${BUDGET} more, count-cap remainder ${ROOM_COUNT} of ${MAX_AGENTS}))${SCOPE_SUFFIX}
${waydroid_note:+$waydroid_note}
EOF
[ "$AVAIL" -lt "$MIN_AVAIL" ] && echo "  🚫 below ${MIN_AVAIL} MiB floor — do NOT spawn; recover headroom first."
exit 0
