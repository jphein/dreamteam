#!/usr/bin/env bash
# dreamteam — mem-budget.sh --json (issue 199: the verb lexicon lists mem-budget and the plan's Hearth › Lanes card reads
# it). One object on stdout for the same numbers the human summary prints; the human summary and --max are unchanged.
#
# HERMETIC: free, systemctl, pgrep, claude and waydroid are PATH stubs; the config is a temp file (DREAMTEAM_CONFIG), so
# the host's own memory, scopes, agents and overlay never reach a number.
#
# Run standalone:  bash tests/test-mem-budget-json.sh   (exit 0 = all pass, 1 = any fail)
set -uo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
MB="$ROOT/scripts/mem-budget.sh"
PASS=0; FAIL=0
pass(){ echo "PASS: $1"; PASS=$((PASS+1)); }
fail(){ echo "FAIL: $1"; FAIL=$((FAIL+1)); }

TMP="$(mktemp -d)"; trap 'rm -rf "$TMP"' EXIT
BIN="$TMP/bin"; mkdir -p "$BIN"
echo '{}' > "$TMP/config.json"   # every memory key at its default: per 400, host 6000, balloon 8000, floor 8000, max 30

# free -m: FAKE_AVAIL / FAKE_SWAP (MiB)
cat > "$BIN/free" <<'S'
#!/bin/bash
echo "              total        used        free      shared  buff/cache   available"
echo "Mem:          64000       20000       10000         100       30000    ${FAKE_AVAIL:-40000}"
echo "Swap:          8000    ${FAKE_SWAP:-100}        7900"
S
# systemctl --user: FAKE_LANES build-lane scopes of 3 GiB each; the team scope is active when FAKE_SCOPE=1
cat > "$BIN/systemctl" <<'S'
#!/bin/bash
args="$*"
case "$args" in
  *list-units*) i=0; while [ "$i" -lt "${FAKE_LANES:-0}" ]; do echo "dreamteam-lane$i.scope loaded active running lane"; i=$((i+1)); done; exit 0 ;;
  *is-active*) [ "${FAKE_SCOPE:-0}" = 1 ]; exit $? ;;
  *"show dreamteam-lane"*) echo 3221225472; exit 0 ;;
  *show*MemoryCurrent*) echo 5368709120; exit 0 ;;   # the team scope: 5120 MiB
esac
exit 0
S
# pgrep finds nothing; claude agents --json says FAKE_AGENTS live agents
printf '#!/bin/bash\necho 0\nexit 1\n' > "$BIN/pgrep"
cat > "$BIN/claude" <<'S'
#!/bin/bash
[ "${1:-}" = agents ] || exit 1
n=${FAKE_AGENTS:-3}; out="["; i=0; while [ "$i" -lt "$n" ]; do [ "$i" -gt 0 ] && out="$out,"; out="$out{\"state\":\"active\"}"; i=$((i+1)); done
echo "$out]"
S
chmod +x "$BIN"/*

# the team scope's name is pinned: unset, lib.sh derives it from the checkout's directory
mb(){ env DREAMTEAM_SCOPE_NAME=dreamteam-agents DREAMTEAM_CONFIG="$TMP/config.json" CLAUDE_PLUGIN_ROOT="$ROOT" PATH="$BIN:/usr/bin:/bin" bash "$MB" "$@"; }

echo "── mem-budget.sh --json ─────────────────────────────────────────"
# 40000 avail, 2 lanes (balloon 8000 x 2), 3 agents: budget (40000-6000-16000)/400 = 45, count room 30-3 = 27 → room 27
OUT=$(FAKE_LANES=2 mb --json 2>"$TMP/err"); RC=$?
n=$(printf '%s' "$OUT" | jq -s 'length' 2>/dev/null)
{ [ "$RC" -eq 0 ] && [ "$n" = 1 ]; } && pass "--json: exit 0 and exactly one JSON value on stdout" || fail "--json: rc $RC, $n value(s): $OUT"
printf '%s' "$OUT" | jq -e '.tool == "mem-budget" and .available_mib == 40000 and .swap_used_mib == 100 and .live_agents == 3
  and .per_agent_mib == 400 and .host_reserve_mib == 6000 and .balloon_mib == 16000 and .build_lanes == 2
  and .memory_budget == 45 and .count_room == 27 and .max_agents == 30 and .room == 27
  and .min_available_mib == 8000 and .below_floor == false and .local_reserve_mib == null' >/dev/null 2>&1 \
  && pass "--json: the numbers the summary prints (available, agents, reserves x lanes, budget, count room, room)" || fail "--json numbers: $OUT"
printf '%s' "$OUT" | jq -e '.scope == null and .waydroid_running == false' >/dev/null 2>&1 \
  && pass "--json: no team scope and no Waydroid read as null and false" || fail "--json scope/waydroid: $OUT"
[ ! -s "$TMP/err" ] && pass "--json: nothing on stderr" || fail "--json stderr: $(cat "$TMP/err")"

OUT=$(FAKE_LANES=0 FAKE_SCOPE=1 mb --json 2>/dev/null)
printf '%s' "$OUT" | jq -e '.scope.name == "dreamteam-agents" and .scope.current_mib == 5120 and .scope.high == "20G" and .scope.max == "24G" and .build_lanes == 0 and .balloon_mib == 8000' >/dev/null 2>&1 \
  && pass "--json: an active team scope gives its name, current MiB and caps" || fail "--json scope: $OUT"

OUT=$(FAKE_AVAIL=5000 mb --json 2>/dev/null); RC=$?
printf '%s' "$OUT" | jq -e '.room == 0 and .below_floor == true and .memory_budget == 0' >/dev/null 2>&1 && [ "$RC" -eq 0 ] \
  && pass "--json: below the floor → room 0, below_floor true, exit 0 (as the summary)" || fail "--json floor: rc $RC $OUT"

echo "── unchanged without --json ─────────────────────────────────────"
OUT=$(FAKE_LANES=2 mb 2>/dev/null); RC=$?
{ [ "$RC" -eq 0 ] && printf '%s' "$OUT" | grep -q '^dreamteam memory budget$' && printf '%s' "$OUT" | grep -q 'room this wave: 27 more' \
  && ! printf '%s' "$OUT" | jq -e . >/dev/null 2>&1; } && pass "no flag: the human summary, room 27" || fail "human summary: rc $RC $OUT"
[ "$(FAKE_LANES=2 mb --max 2>/dev/null)" = 27 ] && pass "--max: still the bare integer 27" || fail "--max: $(FAKE_LANES=2 mb --max 2>&1)"

echo "────────────────────────────────────────────────────────────────"
echo "SUMMARY: $PASS passed, $FAIL failed, $((PASS+FAIL)) total"
[ "$FAIL" -eq 0 ] || exit 1
exit 0
