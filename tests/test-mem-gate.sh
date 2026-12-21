#!/usr/bin/env bash
# dreamteam - tests/test-mem-gate.sh: every BLOCK message of scripts/mem-gate.sh carries a real agent count.
#   The RAM blocks (floor, swap floor, budget) fire before the gate's own count (`claude agents --json`, up to 4 s,
#   inside a 5 s hook timeout), so the block path takes the instant process count (pgrep) plus the outstanding
#   reservations and says so; it never waits on the CLI, and never prints `?` or a made-up 0.
#   (TOOLING-FRICTION row 2026-11-10 11:0x; the earlier fix #133 replaced `agents=?` with "not counted".)
# Hermetic: free/pgrep/systemctl/claude are stubs on PATH, config + state + reservations + host lock are temp files.
# Run standalone:  bash tests/test-mem-gate.sh   (exit 0 = all pass)
set -uo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
GATE="$ROOT/scripts/mem-gate.sh"
PASS=0; FAIL=0
pass() { echo "PASS: $1"; PASS=$((PASS+1)); }
fail() { echo "FAIL: $1"; FAIL=$((FAIL+1)); }
TMP="$(mktemp -d)"; trap 'rm -rf "$TMP"' EXIT
BIN="$TMP/bin"; EMPTY="$TMP/emptyroot"; mkdir -p "$BIN" "$EMPTY"

cat > "$BIN/free" <<'STUB'
#!/usr/bin/env bash
printf '%s\n' "              total        used        free      shared  buff/cache   available"
printf 'Mem:          64000        2000        1000           0        1000       %s\n' "${FAKE_AVAIL:-16000}"
printf 'Swap:          8191        %s        %s\n' "${FAKE_SWAP_USED:-500}" "${FAKE_SWAP_FREE:-7614}"
STUB
cat > "$BIN/systemctl" <<'STUB'
#!/bin/bash
case "$*" in *show*MemoryCurrent*) echo 0 ;; *) exit 0 ;; esac
STUB
# pgrep: count mode (-fc) answers FAKE_PGREP_COUNT, or fails with no output when FAKE_PGREP_FAIL=1; -af lists nothing.
# FAKE_PGREP_MODE: rc = print the count, exit FAKE_PGREP_RC; slow = print the count, then sleep 10 s (a timeout gives
# exit 124 with a number already written); hang = ignore TERM and never answer (its life is bounded at 12 s so a gate
# without a kill bound leaves nothing running for long; its pid goes to FAKE_PGREP_PIDS for the sweep)
cat > "$BIN/pgrep" <<'STUB'
#!/usr/bin/env bash
[ "${FAKE_PGREP_FAIL:-0}" = 1 ] && exit 3
if [[ "${1:-}" == *c* ]]; then
  case "${FAKE_PGREP_MODE:-}" in
    rc)   echo "${FAKE_PGREP_COUNT:-0}"; exit "${FAKE_PGREP_RC:-0}" ;;
    slow) echo "${FAKE_PGREP_COUNT:-0}"; exec sleep 10 ;;
    hang) [ -n "${FAKE_PGREP_PIDS:-}" ] && echo "$$" >> "$FAKE_PGREP_PIDS"
          trap '' TERM; end=$((SECONDS + 12)); while [ "$SECONDS" -lt "$end" ]; do sleep 1; done; echo 9; exit 0 ;;
  esac
  echo "${FAKE_PGREP_COUNT:-0}"; exit 0
fi
exit 1
STUB
# claude: a CLI that hangs (so a block path that waits on it is measured); it records each call. FAKE_CLAUDE_JSON set:
# it answers that at once instead (a CLI count that differs from the process count)
cat > "$BIN/claude" <<'STUB'
#!/usr/bin/env bash
echo called >> "${FAKE_CLAUDE_LOG:-/dev/null}"
if [ -n "${FAKE_CLAUDE_JSON:-}" ]; then printf '%s\n' "$FAKE_CLAUDE_JSON"; exit 0; fi
sleep 10; echo '[]'
STUB
chmod +x "$BIN"/*

CFG="$TMP/config.json"; CFG_SWAP="$TMP/config-swap.json"
printf '%s\n' '{"memory":{"perAgentMB":400,"hostReserveMB":6000,"balloonReserveMB":8000,"minAvailableMB":8000,"maxAgents":30}}' > "$CFG"
printf '%s\n' '{"memory":{"perAgentMB":400,"hostReserveMB":6000,"balloonReserveMB":8000,"minAvailableMB":8000,"maxAgents":30,"minSwapFreeMB":4000}}' > "$CFG_SWAP"

ORIG_PATH="$PATH"
export PATH="$BIN:$PATH" CLAUDE_PLUGIN_ROOT="$EMPTY" DREAMTEAM_CONFIG="$CFG"
export DREAMTEAM_RESERVATIONS="$TMP/resv" DREAMTEAM_HOST_LOCK="$TMP/host.lock" DREAMTEAM_STATE="$TMP/state"
unset FAKE_PGREP_FAIL
AGENT='{"tool_name":"Agent","session_id":"s1","tool_input":{"prompt":"x","subagent_type":"luna"}}'
GRC=0
gate() { GRC=0; printf '%s' "$AGENT" | bash "$GATE" >"$TMP/out" 2>"$TMP/err" || GRC=$?; }
line() { grep -m1 'avail=' "$TMP/err"; }
has() { line | grep -qF -- "$1"; }

echo "── mem-gate block messages carry the agent count ──"
# 1) floor block: 7 live, nothing reserved
rm -rf "$TMP/resv"; FAKE_AVAIL=2000 FAKE_PGREP_COUNT=7 gate
[ "$GRC" -eq 2 ] && has "agents=7 " && pass "floor block names agents=7 (7 live, 0 reserved)" || fail "floor block: rc=$GRC $(line)"
line | grep -qE 'agents=(\?|not counted)' && fail "floor block still prints ? or 'not counted'" || pass "floor block prints no ? and no 'not counted'"
has "process count" && pass "the floor block says the count is the process count" || fail "no 'process count' wording: $(line)"
# 2) budget block (above the floor, no budget: 10000-6000-8000 < 0)
FAKE_AVAIL=10000 FAKE_PGREP_COUNT=4 gate
[ "$GRC" -eq 2 ] && grep -q 'no budget' "$TMP/err" && has "agents=4 " && pass "budget block names agents=4" || fail "budget block: rc=$GRC $(line)"
# 3) swap-floor block
DREAMTEAM_CONFIG="$CFG_SWAP" FAKE_AVAIL=60000 FAKE_SWAP_FREE=1000 FAKE_PGREP_COUNT=3 gate
[ "$GRC" -eq 2 ] && grep -q 'swap floor' "$TMP/err" && has "agents=3 " && pass "swap-floor block names agents=3" || fail "swap block: rc=$GRC $(line)"
# 4) reservations count: one admitted spawn (reserved, not yet running) + 5 live = 6
rm -rf "$TMP/resv"; FAKE_AVAIL=60000 FAKE_PGREP_COUNT=0 gate
[ "$GRC" -eq 0 ] && pass "control: a spawn with room is admitted (and reserves one slot)" || fail "admit control: rc=$GRC $(head -2 "$TMP/err")"
FAKE_AVAIL=2000 FAKE_PGREP_COUNT=5 gate
[ "$GRC" -eq 2 ] && has "agents=6 " && pass "floor block counts the outstanding reservation: agents=6 (5 live + 1 reserved)" || fail "reserved count: rc=$GRC $(line)"
rm -rf "$TMP/resv"
# 5) a process count that cannot be read is said so, never a made-up 0
FAKE_AVAIL=2000 FAKE_PGREP_FAIL=1 gate
[ "$GRC" -eq 2 ] && has "agents=unreadable" && pass "an unreadable process count prints agents=unreadable, still blocks" || fail "unreadable count: rc=$GRC $(line)"
# 6) the block path never waits on the CLI: lib.sh present (count_agents defined), claude hangs 10 s
mkdir -p "$TMP/libroot/scripts"; cp "$ROOT/scripts/lib.sh" "$TMP/libroot/scripts/"
: > "$TMP/claude.log"; t0=$(date +%s%N)
CLAUDE_PLUGIN_ROOT="$TMP/libroot" FAKE_CLAUDE_LOG="$TMP/claude.log" FAKE_AVAIL=2000 FAKE_PGREP_COUNT=2 gate
ms=$(( ($(date +%s%N) - t0) / 1000000 ))
[ "$GRC" -eq 2 ] && [ ! -s "$TMP/claude.log" ] && [ "$ms" -lt 2500 ] && pass "a RAM block never calls the CLI (${ms} ms, CLI calls: 0)" || fail "RAM block waited on the CLI: rc=$GRC ${ms} ms, calls=$(wc -l < "$TMP/claude.log")"
# 7) control: the count-cap block keeps the gate's own full count (99 live >= cap 30)
FAKE_AVAIL=60000 FAKE_PGREP_COUNT=99 gate
[ "$GRC" -eq 2 ] && grep -q 'cap 30' "$TMP/err" && has "agents=99 " && ! has "process count" && pass "control: count-cap block names its own full count agents=99 (not the process count)" || fail "cap block: rc=$GRC $(line)"
# 8) a process count with a leading zero is read as decimal (08 is not octal)
FAKE_AVAIL=2000 FAKE_PGREP_COUNT=08 gate
[ "$GRC" -eq 2 ] && has "agents=8 " && pass "a count of 08 reads as 8" || fail "leading-zero count: rc=$GRC $(line)"
rm -rf "$TMP/resv"

echo "── the process count is bounded, and only a successful count is believed ──"
# 9) a pgrep that ignores TERM: the block still lands inside the hook's 5 s limit (under 4 s here), as unreadable. An
#    outer watchdog (8 s) stands in for the hook timeout, so a gate that waits on the count fails here instead of hanging
: > "$TMP/pgrep.pids"; t0=$(date +%s%N); GRC=0
printf '%s' "$AGENT" | FAKE_PGREP_MODE=hang FAKE_PGREP_PIDS="$TMP/pgrep.pids" FAKE_AVAIL=2000 timeout -k 1 8 bash "$GATE" >"$TMP/out" 2>"$TMP/err" || GRC=$?
ms=$(( ($(date +%s%N) - t0) / 1000000 ))
[ "$GRC" -eq 2 ] && [ "$ms" -lt 4000 ] && has "agents=unreadable" && pass "a TERM-resistant pgrep is killed: the block lands in ${ms} ms as unreadable" || fail "TERM-resistant pgrep: rc=$GRC ${ms} ms $(line)"
while read -r p; do [ -n "$p" ] && kill -KILL "$p" 2>/dev/null; done < "$TMP/pgrep.pids"     # the sweep (a gate without the bound leaves it)
# 10) a number written before the timeout (exit 124) is not a count
FAKE_PGREP_MODE=slow FAKE_PGREP_COUNT=7 FAKE_AVAIL=2000 gate
[ "$GRC" -eq 2 ] && has "agents=unreadable" && has "exit 124" && pass "numeric output with exit 124 (timed out) is unreadable, and says exit 124" || fail "exit 124 with 7: rc=$GRC $(line)"
# 11) a number with a failing exit (3: pgrep's own error) is not a count
FAKE_PGREP_MODE=rc FAKE_PGREP_RC=3 FAKE_PGREP_COUNT=5 FAKE_AVAIL=2000 gate
[ "$GRC" -eq 2 ] && has "agents=unreadable" && pass "numeric output with exit 3 is unreadable" || fail "exit 3 with 5: rc=$GRC $(line)"
# 12) exit 1 is pgrep's no-match: believed only with a count of 0
FAKE_PGREP_MODE=rc FAKE_PGREP_RC=1 FAKE_PGREP_COUNT=4 FAKE_AVAIL=2000 gate
[ "$GRC" -eq 2 ] && has "agents=unreadable" && pass "a count of 4 with exit 1 is unreadable" || fail "exit 1 with 4: rc=$GRC $(line)"
FAKE_PGREP_MODE=rc FAKE_PGREP_RC=1 FAKE_PGREP_COUNT=0 FAKE_AVAIL=2000 gate
[ "$GRC" -eq 2 ] && has "agents=0 " && has "process count" && pass "control: 0 with exit 1 (no match) is a count of 0" || fail "exit 1 with 0: rc=$GRC $(line)"
# 13) a count past the bound (100000) is unreadable
FAKE_PGREP_COUNT=100001 FAKE_AVAIL=2000 gate
[ "$GRC" -eq 2 ] && has "agents=unreadable" && pass "an oversized count (100001) is unreadable" || fail "oversized count: rc=$GRC $(line)"
# 14) no pgrep on PATH at all: unreadable, still blocks. The PATH is a mirror of this one without pgrep and without
#     the pgrep stub (positive control: pgrep really is not found through it)
mkdir -p "$TMP/nopg" "$TMP/bin2"; cp "$BIN/free" "$BIN/systemctl" "$BIN/claude" "$TMP/bin2/"
IFS=: read -r -a dirs <<<"$ORIG_PATH"
for d in "${dirs[@]}"; do [ -d "$d" ] || continue
  for f in "$d"/*; do b=${f##*/}; [ "$b" = pgrep ] && continue; [ -x "$f" ] && [ ! -e "$TMP/nopg/$b" ] && ln -s "$f" "$TMP/nopg/$b"; done
done
if PATH="$TMP/bin2:$TMP/nopg" command -v pgrep >/dev/null 2>&1; then fail "positive control: pgrep is still found through the mirror PATH"; else
  PATH="$TMP/bin2:$TMP/nopg" FAKE_AVAIL=2000 gate
  [ "$GRC" -eq 2 ] && has "agents=unreadable" && has "exit 127" && pass "a missing pgrep is unreadable (exit 127), still blocks" || fail "missing pgrep: rc=$GRC $(line)"
fi
rm -rf "$TMP/resv"

echo "── the reservation count is read as decimal ──"
# 15) a copy of the gate beside a stub reservation helper that answers FAKE_RESV_OUT ("<mb> <count>")
SROOT="$TMP/stubroot"; mkdir -p "$SROOT/scripts"; cp "$GATE" "$SROOT/scripts/"; cp -r "$ROOT/scripts/lib" "$SROOT/scripts/"
cat > "$SROOT/scripts/reservation.sh" <<'STUB'
#!/usr/bin/env bash
case "${1:-}" in outstanding) echo "${FAKE_RESV_OUT:-0 0}" ;; esac
exit 0
STUB
sgate() { GRC=0; printf '%s' "$AGENT" | bash "$SROOT/scripts/mem-gate.sh" >"$TMP/out" 2>"$TMP/err" || GRC=$?; }
FAKE_RESV_OUT="400 08" FAKE_PGREP_COUNT=5 FAKE_AVAIL=2000 sgate
[ "$GRC" -eq 2 ] && has "agents=13 " && pass "a reservation count of 08 reads as 8 (5 live + 8 = 13)" || fail "reserved 08: rc=$GRC $(line)"
FAKE_RESV_OUT="400 010" FAKE_PGREP_COUNT=5 FAKE_AVAIL=2000 sgate
[ "$GRC" -eq 2 ] && has "agents=15 " && pass "a reservation count of 010 reads as 10, not octal 8 (5 + 10 = 15)" || fail "reserved 010: rc=$GRC $(line)"
FAKE_RESV_OUT="0 08" FAKE_PGREP_COUNT=25 FAKE_AVAIL=60000 sgate
[ "$GRC" -eq 2 ] && grep -q 'cap 30' "$TMP/err" && has "agents=33 " && pass "the count cap reads a reservation count of 08 as 8 and blocks (25 + 8 = 33)" || fail "cap with reserved 08: rc=$GRC $(head -2 "$TMP/err")"
FAKE_RESV_OUT="0 0" FAKE_PGREP_COUNT=0 FAKE_AVAIL=60000 sgate
[ "$GRC" -eq 0 ] && pass "control: the stub helper admits a spawn with room" || fail "stub admit control: rc=$GRC $(head -2 "$TMP/err")"

echo "── the count-cap block keeps the full count when it differs from the process count ──"
# 16) lib.sh present, the CLI answers 31 live agents at once, pgrep counts 2: the cap block names 31
J=$(printf '{"state":"active"},%.0s' $(seq 31)); J="[${J%,}]"
CLAUDE_PLUGIN_ROOT="$TMP/libroot" FAKE_CLAUDE_JSON="$J" FAKE_PGREP_COUNT=2 FAKE_AVAIL=60000 gate
[ "$GRC" -eq 2 ] && grep -q 'cap 30' "$TMP/err" && has "agents=31 " && ! has "process count" && pass "control: the cap block names the CLI count 31, not the process count 2" || fail "CLI cap: rc=$GRC $(line)"
rm -rf "$TMP/resv"

echo "---"; echo "mem-gate: $PASS passed, $FAIL failed"
[ "$FAIL" -eq 0 ]
