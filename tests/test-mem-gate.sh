#!/usr/bin/env bash
# dreamteam - tests/test-mem-gate.sh: every BLOCK message of scripts/mem-gate.sh carries a real agent count.
#   The RAM blocks (floor, swap floor, budget) fire before the gate's own count (`claude agents --json`, up to 4 s,
#   inside a 5 s hook timeout), so the block path takes the instant process count (pgrep) plus the outstanding
#   reservations and says so; it never waits on the CLI, and never prints `?` or a made-up 0.
#   (TOOLING-FRICTION row 2026-11-10 11:0x; the earlier fix #133 replaced `agents=?` with "not counted".)
#   Also: a late host lock and the count spend one budget, so in the timed cases below the block lands under the hook's
#   5 s limit (a budget for those two steps, not an end-to-end bound), and the two admission changes that budget makes.
# Hermetic: free/pgrep/systemctl/claude are stubs on PATH, config + state + reservations + host lock are temp files.
#   Case 18 runs the REAL pgrep and timeout, pointed by the needle seam at a token only this suite puts into an argv.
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
# systemctl: FAKE_SYSTEMCTL_SLEEP delays the scope listing (time the gate spends before it reaches the host lock)
cat > "$BIN/systemctl" <<'STUB'
#!/bin/bash
case "$*" in *show*MemoryCurrent*) echo 0 ;; *list-units*) [ -n "${FAKE_SYSTEMCTL_SLEEP:-}" ] && sleep "$FAKE_SYSTEMCTL_SLEEP"; exit 0 ;; *) exit 0 ;; esac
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

CFG="$TMP/config.json"; CFG_SWAP="$TMP/config-swap.json"; CFG_LOW="$TMP/config-low.json"
printf '%s\n' '{"memory":{"perAgentMB":400,"hostReserveMB":0,"balloonReserveMB":0,"minAvailableMB":8000,"maxAgents":30}}' > "$CFG_LOW"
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
# 9) a pgrep that ignores TERM: the block still lands in under 4 s here, as unreadable. An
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

echo "── the reservation MB is read as decimal too (it changes the decision, not only the message) ──"
# 17) no host or balloon reserve, floor 8000: 8500 - 800 reserved = 7700 is under the floor. "0800" is not valid octal: read
#     as written it is an arithmetic error that leaves the available RAM unreduced, and the spawn is admitted
DREAMTEAM_CONFIG="$CFG_LOW" FAKE_RESV_OUT="800 0" FAKE_PGREP_COUNT=1 FAKE_AVAIL=8500 sgate
[ "$GRC" -eq 2 ] && has "avail=7700MiB (after 800MiB" && pass "control: 800 MB reserved takes 8500 to 7700, under the floor" || fail "resv 800: rc=$GRC $(head -2 "$TMP/err")"
DREAMTEAM_CONFIG="$CFG_LOW" FAKE_RESV_OUT="0800 0" FAKE_PGREP_COUNT=1 FAKE_AVAIL=8500 sgate
[ "$GRC" -eq 2 ] && has "avail=7700MiB (after 800MiB" && pass "a reservation of 0800 MB reads as 800 and blocks (7700 < 8000)" || fail "resv 0800: rc=$GRC $(head -2 "$TMP/err")"
DREAMTEAM_CONFIG="$CFG_LOW" FAKE_RESV_OUT="0100 0" FAKE_PGREP_COUNT=1 FAKE_AVAIL=8050 sgate
[ "$GRC" -eq 2 ] && has "avail=7950MiB (after 100MiB" && pass "a reservation of 0100 MB reads as 100, not octal 64 (8050 - 100 = 7950)" || fail "resv 0100: rc=$GRC $(head -2 "$TMP/err")"

echo "── the real pgrep: the count's own timeout wrapper is not a session ──"
# 18) real pgrep and timeout (free, systemctl and claude stay stubbed). The needle seam DREAMTEAM_MEMGATE_COUNT_NEEDLE
#     points the count at a token that only this test puts into an argv, so live sessions on the runner cannot move it.
#     `timeout -k 0.5 1 pgrep -fc <pattern>` keeps running while pgrep reads /proc, and its argv holds the pattern: a
#     pattern that matches its own text counts that parent.
RBIN="$TMP/binreal"; mkdir -p "$RBIN"; cp "$BIN/free" "$BIN/systemctl" "$BIN/claude" "$RBIN/"
RPATH="$RBIN:$ORIG_PATH"; TOK="mgtok$$x$RANDOM$RANDOM"
rpg=$(PATH="$RPATH" command -v pgrep || true)
if [ -z "$rpg" ] || [ "$rpg" = "$BIN/pgrep" ]; then fail "no real pgrep on the runner's PATH ('$rpg')"; else
  n0=$(PATH="$RPATH" pgrep -fc "$TOK"); [ "${n0:-x}" = 0 ] && pass "precondition: no process carries the token" || fail "precondition: $n0 processes carry the token"
  PATH="$RPATH" DREAMTEAM_MEMGATE_COUNT_NEEDLE="$TOK" FAKE_AVAIL=2000 gate
  [ "$GRC" -eq 2 ] && has "agents=0 " && pass "real pgrep, nothing carries the token: agents=0 (the timeout parent is not counted)" || fail "real pgrep, zero: rc=$GRC $(line)"
  ( exec -a "$TOK-holder" sleep 30 ) & HPID=$!
  for _ in $(seq 60); do tr '\0' ' ' < "/proc/$HPID/cmdline" 2>/dev/null | grep -qF "$TOK" && break; sleep 0.05; done
  PATH="$RPATH" DREAMTEAM_MEMGATE_COUNT_NEEDLE="$TOK" FAKE_AVAIL=2000 gate
  [ "$GRC" -eq 2 ] && has "agents=1 " && pass "positive control: one process carries the token, agents=1" || fail "real pgrep, one holder: rc=$GRC $(line)"
  kill "$HPID" 2>/dev/null; wait "$HPID" 2>/dev/null
  # negative control for the bracket: a wrapper whose argv holds the needle itself (as sh -c '... claude/versions/...'
  # would) IS counted. The bracket drops only the count's own supervisor; this is a process count, not a session count.
  # The wrapper's child (sleep) does not carry the token; both are killed by pid
  sh -c "sleep 30; : /x/$TOK/y" & WPID=$!
  for _ in $(seq 60); do tr '\0' ' ' < "/proc/$WPID/cmdline" 2>/dev/null | grep -qF "$TOK" && [ -n "$(PATH="$RPATH" pgrep -P "$WPID")" ] && break; sleep 0.05; done
  PATH="$RPATH" DREAMTEAM_MEMGATE_COUNT_NEEDLE="$TOK" FAKE_AVAIL=2000 gate
  [ "$GRC" -eq 2 ] && has "agents=1 " && pass "negative control: a wrapper whose argv holds the needle is counted, agents=1" || fail "real pgrep, wrapper: rc=$GRC $(line)"
  for c in $(PATH="$RPATH" pgrep -P "$WPID"); do kill "$c" 2>/dev/null; done; kill "$WPID" 2>/dev/null; wait "$WPID" 2>/dev/null
fi
# a needle outside [A-Za-z0-9/_-] (a regex) is not counted with
DREAMTEAM_MEMGATE_COUNT_NEEDLE='.*' FAKE_PGREP_COUNT=3 FAKE_AVAIL=2000 gate
[ "$GRC" -eq 2 ] && has "agents=unreadable" && pass "a needle that is a regex (.*) is unreadable, still blocks" || fail "regex needle: rc=$GRC $(line)"

echo "── a late host lock: the lock wait and the count spend one budget (not an end-to-end bound) ──"
# 19) the gate's budget is the hook timeout hooks.json gives it
hj=$(jq -r '[.. | objects | select((.command? // "") | test("mem-gate[.]sh")) | .timeout] | first // empty' "$ROOT/hooks/hooks.json" 2>/dev/null)
glim=$(grep -m1 -oE '^HOOK_MS=[0-9]+' "$GATE" | cut -d= -f2)
[ -n "$hj" ] && [ -n "$glim" ] && [ "$((hj * 1000))" -eq "$glim" ] && pass "the gate's budget (${glim} ms) is the hook timeout in hooks.json (${hj} s)" || fail "budget '${glim:-}' ms vs hooks.json '${hj:-}' s"
# a holder takes the host lock and keeps it for $1 s; its argv carries the token (for the sweep), LPID is its pid
hold_lock() {
  ( exec 8>>"$TMP/host.lock"; flock 8; exec -a "$TOK-lock" sleep "$1" ) & LPID=$!
  for _ in $(seq 60); do flock -n "$TMP/host.lock" true 2>/dev/null || break; sleep 0.05; done
}
# timed gate: an outer 8 s watchdog stands in for the hook timeout; MS is the wall time
tgate() { : > "$TMP/pgrep.pids"; local t0; t0=$(date +%s%N); GRC=0
  printf '%s' "$AGENT" | FAKE_PGREP_PIDS="$TMP/pgrep.pids" timeout -k 1 8 bash "$GATE" >"$TMP/out" 2>"$TMP/err" || GRC=$?
  MS=$(( ($(date +%s%N) - t0) / 1000000 )); while read -r p; do [ -n "$p" ] && kill -KILL "$p" 2>/dev/null; done < "$TMP/pgrep.pids"; }
# lock released at 4 s, a TERM-resistant pgrep: the count (up to 1.5 s) no longer fits, so it is skipped and said so
hold_lock 4; FAKE_PGREP_MODE=hang FAKE_AVAIL=2000 tgate; kill "$LPID" 2>/dev/null; wait "$LPID" 2>/dev/null
[ "$GRC" -eq 2 ] && [ "$MS" -lt 5000 ] && has "agents=unread (time" && pass "lock released at 4 s: the block lands in ${MS} ms, the count skipped as unread (time)" || fail "late lock: rc=$GRC ${MS} ms $(line)"
# lock held past the 5 s wait: the wait is cut to what the hook has left, so the lock block itself lands under 5 s here
hold_lock 7; FAKE_AVAIL=2000 tgate; kill "$LPID" 2>/dev/null; wait "$LPID" 2>/dev/null
[ "$GRC" -eq 2 ] && [ "$MS" -lt 5000 ] && grep -q 'host lock' "$TMP/err" && pass "lock held 7 s: the lock block lands in ${MS} ms, under 5 s" || fail "held lock: rc=$GRC ${MS} ms $(head -1 "$TMP/err")"
# time spent before the lock counts too: a scope listing that takes 3.5 s leaves too little for the count
FAKE_SYSTEMCTL_SLEEP=3.5 FAKE_PGREP_MODE=hang FAKE_AVAIL=2000 tgate
[ "$GRC" -eq 2 ] && [ "$MS" -lt 5000 ] && has "agents=unread (time" && pass "3.5 s spent before the lock: the block lands in ${MS} ms, the count skipped" || fail "slow start: rc=$GRC ${MS} ms $(line)"
# control: a lock released at 1 s leaves time, and the count runs
hold_lock 1; FAKE_PGREP_COUNT=3 FAKE_AVAIL=2000 tgate; kill "$LPID" 2>/dev/null; wait "$LPID" 2>/dev/null
[ "$GRC" -eq 2 ] && has "agents=3 " && pass "control: lock released at 1 s, the count still runs (agents=3, ${MS} ms)" || fail "early lock: rc=$GRC ${MS} ms $(line)"
# a lock wait that is not seconds is a block that names it
DREAMTEAM_HOST_LOCK_WAIT=abc FAKE_AVAIL=2000 gate
[ "$GRC" -eq 2 ] && grep -q 'DREAMTEAM_HOST_LOCK_WAIT' "$TMP/err" && pass "a lock wait of 'abc' blocks and names DREAMTEAM_HOST_LOCK_WAIT" || fail "bad wait: rc=$GRC $(head -1 "$TMP/err")"
rm -rf "$TMP/resv"

echo "── admission changes of the lock budget, pinned (the gate before round 3 admitted each refused case here) ──"
# the lock-wait forms flock -w takes as plain decimals are read, not refused: .5 on a free lock with room admits
rm -rf "$TMP/resv"; DREAMTEAM_HOST_LOCK_WAIT=.5 FAKE_AVAIL=60000 FAKE_PGREP_COUNT=0 gate
[ "$GRC" -eq 0 ] && pass "a lock wait of .5 (flock -w takes it) admits a spawn with room on a free lock" || fail "wait .5: rc=$GRC $(head -1 "$TMP/err")"
rm -rf "$TMP/resv"; DREAMTEAM_HOST_LOCK_WAIT=0.5 FAKE_AVAIL=60000 FAKE_PGREP_COUNT=0 gate
[ "$GRC" -eq 0 ] && pass "control: a lock wait of 0.5 admits the same spawn" || fail "wait 0.5: rc=$GRC $(head -1 "$TMP/err")"
# still refused: a form flock -w also takes (1e0) but that is not plain seconds. Admitted before round 3, a block now
rm -rf "$TMP/resv"; DREAMTEAM_HOST_LOCK_WAIT=1e0 FAKE_AVAIL=60000 FAKE_PGREP_COUNT=0 gate
[ "$GRC" -eq 2 ] && grep -q 'DREAMTEAM_HOST_LOCK_WAIT' "$TMP/err" && pass "a lock wait of 1e0 (old: admitted) blocks and names DREAMTEAM_HOST_LOCK_WAIT" || fail "wait 1e0: rc=$GRC $(head -1 "$TMP/err")"
# every other plain form flock takes is read and admits on a free lock with room (r4 F3: each pinned, not only .5)
for w in 5. 0 0.0 000000005 0000000005 0.0005 999999999; do
  rm -rf "$TMP/resv"; DREAMTEAM_HOST_LOCK_WAIT=$w FAKE_AVAIL=60000 FAKE_PGREP_COUNT=0 gate
  [ "$GRC" -eq 0 ] && pass "a lock wait of '$w' (plain, flock takes it) admits a spawn with room on a free lock" || fail "wait '$w': rc=$GRC $(head -1 "$TMP/err")"
done
# refused, a block naming the seam: sign, hex and leading space (flock takes each; main admitted them)
for w in +1 0x1 " 1"; do
  rm -rf "$TMP/resv"; DREAMTEAM_HOST_LOCK_WAIT=$w FAKE_AVAIL=60000 FAKE_PGREP_COUNT=0 gate
  [ "$GRC" -eq 2 ] && grep -q 'DREAMTEAM_HOST_LOCK_WAIT' "$TMP/err" && pass "a lock wait of '$w' (old: admitted) blocks and names DREAMTEAM_HOST_LOCK_WAIT" || fail "wait '$w': rc=$GRC $(head -1 "$TMP/err")"
done
# the fraction is waited on: a lock held 0.8 s and a wait of 0.95 admits (a wait read as 0 s would be a lock block)
rm -rf "$TMP/resv"; hold_lock 0.8; DREAMTEAM_HOST_LOCK_WAIT=0.95 FAKE_AVAIL=60000 FAKE_PGREP_COUNT=0 tgate; kill "$LPID" 2>/dev/null; wait "$LPID" 2>/dev/null
[ "$GRC" -eq 0 ] && pass "a lock held 0.8 s and a wait of 0.95: the fraction is waited on, admitted in ${MS} ms" || fail "fraction wait: rc=$GRC ${MS} ms $(head -1 "$TMP/err")"
# r4 F1: an integer part over 9 digits is refused, never cut to a long wait. 400 nines: flock rejects it, so main blocks;
# the gate at round 4 read it as a long wait, cut it to the time left, and admitted. 10 digits: the same refusal
n400=$(printf '9%.0s' $(seq 400))
for w in "$n400" 1000000000 0001000000000.5; do
  rm -rf "$TMP/resv"; DREAMTEAM_HOST_LOCK_WAIT=$w FAKE_AVAIL=60000 FAKE_PGREP_COUNT=0 gate
  [ "$GRC" -eq 2 ] && grep -q 'DREAMTEAM_HOST_LOCK_WAIT has an integer part of' "$TMP/err" && pass "a lock wait with a ${#w}-char value over 9 integer digits blocks and names the seam" || fail "wait of ${#w} chars: rc=$GRC $(head -1 "$TMP/err" | cut -c1-120)"
done
# the cut wait: a lock that frees at 4.5 s, with room for the spawn, is a lock block now (old: the 5 s wait took the
# lock and admitted). The wait ends about 1 s before the hook limit, so the lock comes free too late
rm -rf "$TMP/resv"; hold_lock 4.5; FAKE_AVAIL=60000 FAKE_PGREP_COUNT=0 tgate; kill "$LPID" 2>/dev/null; wait "$LPID" 2>/dev/null
[ "$GRC" -eq 2 ] && grep -q 'host lock .* not taken within' "$TMP/err" && pass "lock freed at 4.5 s, room for the spawn: a lock block in ${MS} ms (old: admitted)" || fail "lock at 4.5 s: rc=$GRC ${MS} ms $(head -1 "$TMP/err")"
rm -rf "$TMP/resv"

echo "── the admit path's CLI count spends from the same budget (TOOLING-FRICTION 2026-12-24 12:28) ──"
# Three spawns in a row timed out on a loaded host: the count's CLI half (count_agents: \`claude agents --json\`) had
# its own 4 s on top of whatever the gate had already spent, so a slow start plus a slow CLI ran past the hook's 5 s
# and the spawn was dropped. lib.sh present, the CLI hangs, room for the spawn. Case 16 is the control: with time
# left the CLI count is still taken.
# 2 s spent before the lock: the CLI gets what is left, and the admit lands under the hook limit
rm -rf "$TMP/resv"; : > "$TMP/claude.log"
CLAUDE_PLUGIN_ROOT="$TMP/libroot" FAKE_CLAUDE_LOG="$TMP/claude.log" FAKE_SYSTEMCTL_SLEEP=2 FAKE_AVAIL=60000 FAKE_PGREP_COUNT=0 tgate
[ "$GRC" -eq 0 ] && [ "$MS" -lt "$glim" ] && pass "2 s before the lock, a hanging CLI: admitted in ${MS} ms, under the ${glim} ms hook limit" || fail "slow start + hanging CLI: rc=$GRC ${MS} ms (limit ${glim}) $(head -1 "$TMP/err")"
[ -s "$TMP/claude.log" ] && pass "control: with 3 s left the CLI is still asked" || fail "with 3 s left the CLI was never asked"
# 3.6 s spent before the lock: too little left for the CLI, so it is not asked and the process count decides
rm -rf "$TMP/resv"; : > "$TMP/claude.log"
CLAUDE_PLUGIN_ROOT="$TMP/libroot" FAKE_CLAUDE_LOG="$TMP/claude.log" FAKE_SYSTEMCTL_SLEEP=3.6 FAKE_AVAIL=60000 FAKE_PGREP_COUNT=0 tgate
[ "$GRC" -eq 0 ] && [ "$MS" -lt "$glim" ] && [ ! -s "$TMP/claude.log" ] && pass "3.6 s before the lock: the CLI is skipped, admitted on the process count in ${MS} ms" || fail "3.6 s + CLI: rc=$GRC ${MS} ms, CLI calls=$(wc -l < "$TMP/claude.log") $(head -1 "$TMP/err")"
rm -rf "$TMP/resv"
echo "── the agent count from count_agents is validated before any arithmetic (fail closed) ──"
# 19) a count_agents stub (lib.sh in its own plugin root) answers FAKE_COUNT_AGENTS verbatim and exits FAKE_COUNT_RC.
#     A plain decimal in 0..100000 is read as decimal (08 is 8, 010 is 10 - not octal). Anything else is a block that
#     names the count, never an arithmetic error that falls through, a re-read as octal, or an overflow.
mkdir -p "$TMP/cntroot/scripts"
cat > "$TMP/cntroot/scripts/lib.sh" <<'STUB'
count_agents() { printf '%s\n' "${FAKE_COUNT_AGENTS-}"; return "${FAKE_COUNT_RC:-0}"; }
STUB
CFG_CAP10="$TMP/config-cap10.json"
printf '%s\n' '{"memory":{"perAgentMB":400,"hostReserveMB":6000,"balloonReserveMB":8000,"minAvailableMB":8000,"maxAgents":10}}' > "$CFG_CAP10"
cgate() { rm -rf "$TMP/resv"; CLAUDE_PLUGIN_ROOT="$TMP/cntroot" FAKE_AVAIL=60000 gate; }
nresv() { find "$TMP/resv" -type f 2>/dev/null | wc -l; }
for c in 08 09 0008 7; do
  FAKE_COUNT_AGENTS=$c cgate
  [ "$GRC" -eq 0 ] && pass "count_agents '$c' is read as decimal and admits (under the cap)" || fail "count '$c': rc=$GRC $(head -1 "$TMP/err")"
done
DREAMTEAM_CONFIG="$CFG_CAP10" FAKE_COUNT_AGENTS=010 cgate
[ "$GRC" -eq 2 ] && grep -q 'cap 10' "$TMP/err" && has "agents=10 " && pass "count_agents '010' is 10 (not octal 8): blocked at cap 10" || fail "count 010: rc=$GRC $(line)"
DREAMTEAM_CONFIG="$CFG_CAP10" FAKE_COUNT_AGENTS=9 cgate
[ "$GRC" -eq 0 ] && pass "control: count 9 under cap 10 admits" || fail "count 9 cap 10: rc=$GRC $(head -1 "$TMP/err")"
n400b=$(printf '9%.0s' $(seq 400))
for c in "" abc -1 +1 1e3 0x10 "5 6" " 5" 1.5 100001 1000000000 99999999999999999999 "$n400b" $'5\n6'; do
  FAKE_COUNT_AGENTS=$c cgate
  [ "$GRC" -eq 2 ] && grep -q 'spawn blocked: .*agent count' "$TMP/err" && [ "$(nresv)" -eq 0 ] \
    && pass "an agent count of '${c:0:24}' (${#c} chars) is a block, no reservation written" || fail "count '${c:0:24}': rc=$GRC $(head -1 "$TMP/err" | cut -c1-160)"
done
FAKE_COUNT_AGENTS=3 FAKE_COUNT_RC=1 cgate
[ "$GRC" -eq 2 ] && grep -q 'agent count' "$TMP/err" && pass "a count_agents that fails (exit 1) is a block even with a number written" || fail "count_agents rc 1: rc=$GRC $(head -1 "$TMP/err")"
rm -rf "$TMP/resv"
stray=$(PATH="$RPATH" pgrep -f "$TOK" || true)
[ -z "$stray" ] && pass "sweep: no process with the token is left" || { fail "sweep: processes with the token left: $(echo $stray)"
  for p in $stray; do kill -KILL "$p" 2>/dev/null; done; }

echo "── one jq pass for the tunables (Flow 45ac2fc5) ──"
# A jq that costs 0.3 s a call, as on a loaded lane host (load 40-60 on 8 cores); each call is logged. The old reader ran two
# jq per tunable (raw read + numeric check) for ten tunables, which put the gate past its 5 s hook timeout, and the harness
# dropped every spawn ("the hook's new input was read after its timeout").
SLOWJQ="$TMP/slowjq"; mkdir -p "$SLOWJQ"; RJQ=$(command -v jq)
printf '#!/usr/bin/env bash\necho x >> "$SLOWJQ_LOG"\nsleep 0.3\nexec %q "$@"\n' "$RJQ" > "$SLOWJQ/jq"; chmod +x "$SLOWJQ/jq"
# the same admitting run with the real jq first: the slow run's extra time is what the gate spends in jq, a number that
# does not move with the host's load or a nice level the way the whole run's time does
rm -rf "$TMP/resv"; t0=$(date +%s%N); FAKE_AVAIL=60000 gate; fast=$(( ($(date +%s%N) - t0) / 1000000 ))
rm -rf "$TMP/resv"; : > "$TMP/jq.log"
t0=$(date +%s%N); PATH="$SLOWJQ:$PATH" SLOWJQ_LOG="$TMP/jq.log" FAKE_AVAIL=60000 gate; ms=$(( ($(date +%s%N) - t0) / 1000000 ))
njq=$(wc -l < "$TMP/jq.log")
[ "$GRC" -eq 0 ] && pass "control: the slow-jq run admits (rc 0)" || fail "slow-jq admit: rc=$GRC $(head -2 "$TMP/err")"
[ "$njq" -le 2 ] && pass "an admitting gate run makes $njq jq calls (at most 2: one over the hook input, one over the config)" || fail "an admitting gate run makes $njq jq calls (more than 2)"
[ "$ms" -lt 5000 ] && pass "with jq at 0.3 s a call the gate answers in $ms ms, under its 5 s hook timeout" || fail "with jq at 0.3 s a call the gate took $ms ms (hook timeout 5 s)"
[ $(( ms - fast )) -lt 1500 ] && pass "with jq at 0.3 s a call the gate spends $(( ms - fast )) ms more than with the real jq (under 1.5 s)" || fail "with jq at 0.3 s a call the gate spends $(( ms - fast )) ms more than with the real jq ($ms vs $fast; 1.5 s or more)"
grep -qE '^\{"hookSpecificOutput":\{"hookEventName":"PreToolUse","updatedInput":\{"prompt":"\[dreamteam reservation [0-9a-f]{32}\]\\nx","subagent_type":"luna"\}\}\}$' "$TMP/out" \
  && pass "the one input pass still stamps the reservation id into the spawn's prompt" || fail "stamp: $(head -c 200 "$TMP/out")"
# the readers still judge each key: an invalid key in each pass, and its reason, reached with the slow jq too
rm -rf "$TMP/resv"; printf '%s\n' '{"memory":{"perAgentMB":400,"maxAgents":"30"}}' > "$TMP/cfg-bad1.json"
PATH="$SLOWJQ:$PATH" SLOWJQ_LOG="$TMP/jq.log" DREAMTEAM_CONFIG="$TMP/cfg-bad1.json" FAKE_AVAIL=60000 gate
[ "$GRC" -eq 2 ] && grep -qF "memory.maxAgents is '\"30\"', not an integer 0..10000000" "$TMP/err" && [ "$(nresv)" -eq 0 ] \
  && pass "first pass: a string maxAgents is a block with its reason, no reservation" || fail "bad maxAgents: rc=$GRC $(head -1 "$TMP/err")"
printf '%s\n' '{"memory":{"perAgentMB":400},"local":{"enabled":true,"reserveMB":-5}}' > "$TMP/cfg-bad2.json"
PATH="$SLOWJQ:$PATH" SLOWJQ_LOG="$TMP/jq.log" DREAMTEAM_CONFIG="$TMP/cfg-bad2.json" FAKE_AVAIL=60000 gate
[ "$GRC" -eq 2 ] && grep -qF "local.reserveMB is '-5', not an integer 0..10000000" "$TMP/err" && [ "$(nresv)" -eq 0 ] \
  && pass "second pass: a negative local.reserveMB is a block with its reason, no reservation" || fail "bad reserveMB: rc=$GRC $(head -1 "$TMP/err")"
printf '%s\n' '{"memory":{"perAgentMB":0,"scopeToDreamteam":"yes"}}' > "$TMP/cfg-bad3.json"
PATH="$SLOWJQ:$PATH" SLOWJQ_LOG="$TMP/jq.log" DREAMTEAM_CONFIG="$TMP/cfg-bad3.json" FAKE_AVAIL=60000 gate
[ "$GRC" -eq 2 ] && grep -qF "memory.perAgentMB is 0" "$TMP/err" \
  && pass "order kept: perAgentMB 0 is judged before scopeToDreamteam (the first reason wins, as before)" || fail "order: rc=$GRC $(head -1 "$TMP/err")"
printf '%s\n' '{"memory":"x"}' > "$TMP/cfg-bad4.json"
PATH="$SLOWJQ:$PATH" SLOWJQ_LOG="$TMP/jq.log" DREAMTEAM_CONFIG="$TMP/cfg-bad4.json" FAKE_AVAIL=60000 gate
[ "$GRC" -eq 2 ] && grep -qF "memory is not an object" "$TMP/err" && pass "a memory section that is not an object is a block with its reason" || fail "bad section: rc=$GRC $(head -1 "$TMP/err")"
printf '%s\n' '{"memory":{"perAgentMB":400,"hostReserveMB":"x","maxAgents":"y"}}' > "$TMP/cfg-bad5.json"
PATH="$SLOWJQ:$PATH" SLOWJQ_LOG="$TMP/jq.log" DREAMTEAM_CONFIG="$TMP/cfg-bad5.json" FAKE_AVAIL=60000 gate
[ "$GRC" -eq 2 ] && grep -qF "memory.hostReserveMB is '\"x\"'" "$TMP/err" && ! grep -qF "maxAgents" "$TMP/err" \
  && pass "two invalid keys in one pass: the first in key order is the reason (hostReserveMB, not maxAgents)" || fail "two bad: rc=$GRC $(head -1 "$TMP/err")"
printf '%s\n' '{"memory":{"perAgentMB":0,"hostReserveMB":"x"}}' > "$TMP/cfg-bad6.json"
PATH="$SLOWJQ:$PATH" SLOWJQ_LOG="$TMP/jq.log" DREAMTEAM_CONFIG="$TMP/cfg-bad6.json" FAKE_AVAIL=60000 gate
[ "$GRC" -eq 2 ] && grep -qF "memory.hostReserveMB is '\"x\"'" "$TMP/err" && ! grep -qF "is 0" "$TMP/err" \
  && pass "order kept: a bad integer is judged before perAgentMB 0 (as before: the integers, then perAgentMB >= 1)" || fail "order int/pos: rc=$GRC $(head -1 "$TMP/err")"
# the hook input, read in one pass: one bad field never hides the others, and input that is not one JSON value stands aside
AGENT='{"tool_name":"Agent","session_id":"s1","tool_input":"x"}' FAKE_AVAIL=60000 gate
[ "$GRC" -eq 2 ] && grep -qF "cannot stamp the reservation id" "$TMP/err" \
  && pass "an Agent call whose tool_input is not an object is a block (the stamp cannot be built), as before" || fail "string tool_input: rc=$GRC $(head -1 "$TMP/err")"
# input that is not exactly one readable JSON value is a block, never a stand-aside (xreview #665 r1 items 1-2): the matcher
# is Agent|Task, so it is a spawn; each case with room to admit, so only the input rule can block it
for c in 'agent+empty|{"tool_name":"Agent","session_id":"s1","tool_input":{"prompt":"p"}} {}' \
         'agent+trunc|{"tool_name":"Agent","session_id":"s1","tool_input":{"prompt":"p"}} [' \
         'two-agents|{"tool_name":"Agent"}{"tool_name":"Agent"}' 'nothing|' 'not-json|Agent'; do
  rm -rf "$TMP/resv"; AGENT="${c#*|}" FAKE_AVAIL=60000 gate
  [ "$GRC" -eq 2 ] && grep -qF "not exactly one readable JSON value" "$TMP/err" && [ ! -s "$TMP/out" ] && [ "$(nresv)" -eq 0 ] \
    && pass "input ${c%%|*}: a block (not one JSON value), no stamp, no reservation" || fail "input ${c%%|*}: rc=$GRC $(head -1 "$TMP/err")"
done
# a jq that fails on the input pass (and works for every other call) is a block, never an admit: the read did not come back whole
FAILJQ="$TMP/failjq"; mkdir -p "$FAILJQ"
printf '#!/usr/bin/env bash\ncase " $* " in *" -nj "*) exit 5 ;; esac\nexec %q "$@"\n' "$RJQ" > "$FAILJQ/jq"; chmod +x "$FAILJQ/jq"
rm -rf "$TMP/resv"; PATH="$FAILJQ:$PATH" FAKE_AVAIL=60000 gate
[ "$GRC" -eq 2 ] && grep -qF "not exactly one readable JSON value" "$TMP/err" && [ "$(nresv)" -eq 0 ] \
  && pass "a jq that fails on the input pass: a block, no reservation" || fail "failing input jq: rc=$GRC $(head -1 "$TMP/err")"
# a jq that dies part way through the input pass (status and tool written, no END): a block before any reservation
printf '#!/usr/bin/env bash\ncase " $* " in *" -nj "*) printf "one\\0Agent\\0s1\\0"; exit 0 ;; esac\nexec %q "$@"\n' "$RJQ" > "$FAILJQ/jq"
rm -rf "$TMP/resv"; PATH="$FAILJQ:$PATH" FAKE_AVAIL=60000 gate
[ "$GRC" -eq 2 ] && grep -qF "not exactly one readable JSON value" "$TMP/err" && [ "$(nresv)" -eq 0 ] \
  && pass "a jq that dies part way through the input pass (no END): a block before any reservation" || fail "truncated input jq: rc=$GRC $(head -1 "$TMP/err") resv=$(nresv)"
AGENT='{"tool_name":"Read","tool_input":{}}' FAKE_AVAIL=60000 gate
[ "$GRC" -eq 0 ] && [ ! -s "$TMP/out" ] && pass "control: a tool that is not Agent or Task is passed through" || fail "non-agent: rc=$GRC"
rm -rf "$TMP/resv"; AGENT='{"tool_name":"Agent","session_id":5,"tool_input":{"prompt":"p","subagent_type":7}}' FAKE_AVAIL=60000 gate
[ "$GRC" -eq 0 ] && grep -q '"subagent_type":7' "$TMP/out" && [ "$(nresv)" -eq 1 ] \
  && pass "non-string session id and type read as their JSON text (5, 7), as jq -r gave them" || fail "non-string fields: rc=$GRC $(head -1 "$TMP/err")"
# the one-pass reader itself (scripts/lib/config.sh; the gate is its only caller)
LIBOUT=$( . "$ROOT/scripts/lib/config.sh"; dreamteam_cfg_many '[1,2]' memory.perAgentMB:int:400 2>/dev/null; echo "rc=$?")
[ "$LIBOUT" = "rc=3" ] && pass "lib: a config that is not one JSON object is rc 3, with nothing on stdout" || fail "lib not-object: '$LIBOUT'"
LIBOUT=$( . "$ROOT/scripts/lib/config.sh"; dreamteam_cfg_many '{"memory":{"perAgentMB":0}}' memory.perAgentMB:int:400 memory.perAgentMB:pos:400 2>&1; echo "rc=$?")
[ "$LIBOUT" = "memory.perAgentMB is 0
rc=2" ] && pass "lib: a pos key of 0 is its own reason, rc 2" || fail "lib pos 0: '$LIBOUT'"
LIBOUT=$( . "$ROOT/scripts/lib/config.sh"; dreamteam_cfg_many '{}' memory.x:pos:0 2>&1 >/dev/null; echo "rc=$?")
[[ "$LIBOUT" == *"bad spec"*"rc=2" ]] && pass "lib: a pos default of 0 is a bad spec (rc 2), never a value" || fail "lib pos default: '$LIBOUT'"
LIBOUT=$( . "$ROOT/scripts/lib/config.sh"; dreamteam_cfg_many '{}' memory.x:int:10000001 2>&1 >/dev/null; echo "rc=$?")
[[ "$LIBOUT" == *"bad spec"*"at most 10000000"*"rc=2" ]] && pass "lib: a default above 10^7 is a bad spec (rc 2; the one deliberate difference from dreamteam_int)" || fail "lib big default: '$LIBOUT'"
LIBOUT=$( . "$ROOT/scripts/lib/config.sh"; dreamteam_cfg_many '{}' memory.x:int:10000000 2>&1; echo "rc=$?")
[ "$LIBOUT" = "10000000
rc=0" ] && pass "lib: control: a default of exactly 10^7 is a value" || fail "lib 10^7 default: '$LIBOUT'"
LIBOUT=$( . "$ROOT/scripts/lib/config.sh"; dreamteam_cfg_many '{"memory":{"a":7.0},"local":{"b":true}}' memory.a:int:1 local.b:bool:false memory.c:pos:5 local.d:bool:true 2>&1; echo "rc=$?")
[ "$LIBOUT" = "7
true
5
true
rc=0" ] && pass "lib: values in spec order (7.0 as 7, a bool, two defaults)" || fail "lib values: '$LIBOUT'"
rm -rf "$TMP/resv"

echo "---"; echo "mem-gate: $PASS passed, $FAIL failed"
[ "$FAIL" -eq 0 ]
