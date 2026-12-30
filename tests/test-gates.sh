#!/usr/bin/env bash
# dreamteam — regression tests for the two PreToolUse SAFETY gates.
#
#   • scripts/mem-gate.sh    — blocks agent spawns when RAM headroom is short
#                              (THE 2026-06-30 OOM prevention)
#   • scripts/reuse-gate.sh  — blocks a fresh spawn when an idle teammate can
#                              take the task (reuse = zero new RAM + warm context)
#
# ISOLATION STRATEGY — zero edits to production scripts:
#   Both gates observe the world only through (a) external commands `free` and
#   `pgrep`, and (b) env-overridable paths (DREAMTEAM_CONFIG, DREAMTEAM_TEAMS_DIR,
#   CLAUDE_PLUGIN_ROOT). We shadow `free`/`pgrep` with fakes on a temp PATH and
#   feed fixtures via those env seams. The REAL gate logic runs unmodified.
#
#   Liveness for the reuse block-path is simulated via the SAME pgrep seam that
#   idle-agents.sh uses (`pgrep -f "agent-id <id>"`, checked by return code) —
#   NOT by fabricating a real OS process. Stubbing the liveness oracle is the
#   legitimate, transparent way to drive that path deterministically.
#
# Run standalone:  bash tests/test-gates.sh   (exit 0 = all pass, 1 = any fail)
set -uo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
CONFIG="$ROOT/config.json"        # real config → deterministic defaults (400/6000/8000/8000/30)
MEM_GATE="$ROOT/scripts/mem-gate.sh"
REUSE_GATE="$ROOT/scripts/reuse-gate.sh"

PASS=0; FAIL=0
pass() { echo "PASS: $1"; PASS=$((PASS+1)); }
fail() { echo "FAIL: $1"; FAIL=$((FAIL+1)); }

# ── temp sandbox: fake bin dir + fixtures, cleaned on exit ──────────────────
TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT
BIN="$TMP/bin"; EMPTY_ROOT="$TMP/emptyroot"
mkdir -p "$BIN" "$EMPTY_ROOT"

# fake `free -m` — Mem: $7 = available, Swap: $3 = used (matches the awk fields
# the gates parse). Values controlled by env at call time.
cat > "$BIN/free" <<'STUB'
#!/usr/bin/env bash
printf '%s\n' "              total        used        free      shared  buff/cache   available"
printf 'Mem:          64000        2000        1000           0        1000       %s\n' "${FAKE_AVAIL:-16000}"
printf 'Swap:          8191        %s        %s\n' "${FAKE_SWAP_USED:-500}" "${FAKE_SWAP_FREE:-7614}"
STUB
chmod +x "$BIN/free"
# fake `systemctl` -- mem-gate scales its balloon reserve by LIVE dreamteam-*.scope
# units over 2 GiB (2026-08-15 lesson). Unstubbed, this host's real scopes doubled
# the balloon inside the fixture and 4b read "need 400+16000MiB" (2026-09-18).
cat > "$BIN/systemctl" <<'STUB'
#!/bin/bash
case "$*" in *show*MemoryCurrent*) echo 0 ;; *) exit 0 ;; esac
STUB
chmod +x "$BIN/systemctl"

# fake `pgrep` — dual role:
#   count mode  (flag contains 'c', e.g. `pgrep -fc claude/versions`) → echo FAKE_PGREP_COUNT
#   match mode  (`pgrep -f "agent-id <id>"`)                          → exit 0 iff last arg
#                                                                        contains FAKE_ALIVE_MATCH
cat > "$BIN/pgrep" <<'STUB'
#!/usr/bin/env bash
if [[ "${1:-}" == *c* ]]; then
  echo "${FAKE_PGREP_COUNT:-0}"
  exit 0
fi
pat="${@: -1}"
if [ -n "${FAKE_ALIVE_MATCH:-}" ] && [[ "$pat" == *"$FAKE_ALIVE_MATCH"* ]]; then
  echo 4242; exit 0
fi
exit 1
STUB
chmod +x "$BIN/pgrep"

# reuse-gate block-path fixture: one member, alive (via pgrep stub) + isActive:false = reusable
mkdir -p "$TMP/teams/faketeam"
cat > "$TMP/teams/faketeam/config.json" <<'JSON'
{"members":[
  {"name":"warm","agentType":"lucid","isActive":false,"agentId":"fakeagent001",
   "cwd":"/tmp/warmcwd","prompt":"task: earlier dashboard-data work"}
]}
JSON

# run_gate <script> <stdin-json> — env vars (PATH, FAKE_*, DREAMTEAM_*, CLAUDE_PLUGIN_ROOT)
# are set by the caller via a leading `env`. Captures exit code in GRC, stderr in $TMP/err.
GRC=0
run_gate() {
  GRC=0
  rm -rf "$TMP/resv-default"          # each run starts without the previous admit's reservation in the seam dir
  printf '%s' "$2" | bash "$1" >"$TMP/gate.out" 2>"$TMP/err" || GRC=$?
}

echo "── mem-gate.sh (memory safety gate) ─────────────────────────────"

# 1) BLOCK when available RAM is below the floor. avail=2000 < minAvailable=8000.
export PATH="$BIN:$PATH" CLAUDE_PLUGIN_ROOT="$EMPTY_ROOT" DREAMTEAM_CONFIG="$CONFIG"
export DREAMTEAM_RESERVATIONS="$TMP/resv-default" DREAMTEAM_HOST_LOCK="$TMP/host.lock"   # never the runner's real state (#256 r3)
# A hand run (no tests/run.sh) must not merge the runner host's real overlay into the gate cases: on the lead host its
# per-agent and reserve figures change the over-admit arithmetic below and gate B is admitted (2026-12-20). run.sh pins
# the same name; a case that wants an overlay sets DREAMTEAM_HOST itself.
export DREAMTEAM_HOST="${DREAMTEAM_HOST:-dreamteam-test}"
FAKE_AVAIL=2000 FAKE_SWAP_USED=500 \
  run_gate "$MEM_GATE" '{"tool_name":"Agent","tool_input":{"prompt":"x"}}'
if [ "$GRC" -eq 2 ] && grep -qi 'MEMORY GATE' "$TMP/err"; then
  pass "mem-gate BLOCKS (exit 2 + gate message) when avail 2000MiB < 8000MiB floor"
else
  fail "mem-gate should block on low avail — got exit $GRC; stderr: $(head -1 "$TMP/err")"
fi

# 1b) the HOST LOCK (dreamteam #256 r1 item 3): the gate's measurement and a GPU claim's probe-to-record window share
#     one lock on the host (~/.local/state/dreamteam/host.lock; seams DREAMTEAM_HOST_LOCK, DREAMTEAM_HOST_LOCK_WAIT).
#     Held elsewhere → the gate BLOCKS after its wait (fail closed); free → taken, and the usual decision follows.
HLOCK="$TMP/host.lock"
flock "$HLOCK" sleep 30 & HOLDER=$!
sleep 0.3
FAKE_AVAIL=2000 FAKE_SWAP_USED=500 DREAMTEAM_HOST_LOCK="$HLOCK" DREAMTEAM_HOST_LOCK_WAIT=1 \
  run_gate "$MEM_GATE" '{"tool_name":"Agent","tool_input":{"prompt":"x"}}'
if [ "$GRC" -eq 2 ] && grep -qi 'host lock' "$TMP/err"; then
  pass "mem-gate BLOCKS on a held host lock (a claim's probe-to-record window), fail closed after 1 s"
else
  fail "host lock held: exit $GRC; stderr: $(head -1 "$TMP/err")"
fi
pkill -P "$HOLDER" 2>/dev/null; kill "$HOLDER" 2>/dev/null; wait "$HOLDER" 2>/dev/null   # flock AND the sleep it forked hold the fd
FAKE_AVAIL=2000 FAKE_SWAP_USED=500 DREAMTEAM_HOST_LOCK="$HLOCK" DREAMTEAM_HOST_LOCK_WAIT=1 \
  run_gate "$MEM_GATE" '{"tool_name":"Agent","tool_input":{"prompt":"x"}}'
if [ "$GRC" -eq 2 ] && grep -qi 'MEMORY GATE' "$TMP/err" && ! grep -qi 'host lock' "$TMP/err"; then
  pass "mem-gate takes a free host lock and goes on to its own decision (control: the floor block, not the lock)"
else
  fail "host lock free: exit $GRC; stderr: $(head -1 "$TMP/err")"
fi

# 2) ALLOW when RAM is plentiful and agent count is under the cap.
FAKE_AVAIL=60000 FAKE_SWAP_USED=0 FAKE_PGREP_COUNT=1 \
  run_gate "$MEM_GATE" '{"tool_name":"Agent","tool_input":{"prompt":"x"}}'
if [ "$GRC" -eq 0 ]; then
  pass "mem-gate ALLOWS (exit 0) when avail 60000MiB and 1 agent live (< cap 30)"
else
  fail "mem-gate should allow with plenty of RAM — got exit $GRC; stderr: $(head -1 "$TMP/err")"
fi

# 2b) the RESERVATION (dreamteam #256 r2): the gate's lock is released when it exits, BEFORE the caller starts the
#     lane, so an ADMITTED spawn, still under the lock, writes $DREAMTEAM_RESERVATIONS/<gate pid>-<ts> holding
#     "<perAgentMB> <now+90>" for the GPU sampler; the lane's SessionStart consumes it. A blocked spawn writes none.
RESV="$TMP/resv"; rm -rf "$RESV"
FAKE_AVAIL=60000 FAKE_SWAP_USED=0 FAKE_PGREP_COUNT=1 DREAMTEAM_RESERVATIONS="$RESV" \
  run_gate "$MEM_GATE" '{"tool_name":"Agent","tool_input":{"prompt":"x"}}'
rf=$(ls "$RESV" 2>/dev/null | head -1); nowg=$(date +%s); rmb=""; rexp=0
[ -n "$rf" ] && read -r rmb rexp _rest < "$RESV/$rf"
if [ "$GRC" -eq 0 ] && [ -n "$rf" ] && [ "${rmb:-0}" -gt 0 ] && [ "$rexp" -ge $((nowg + 85)) ] && [ "$rexp" -le $((nowg + 95)) ]; then
  pass "an admitted spawn leaves a reservation (${rmb} MB, expires in ~90 s) for the GPU sampler"
else
  fail "reservation after admit: rc=$GRC file=[$rf] content=[$(cat "$RESV/$rf" 2>/dev/null)]"
fi
rm -rf "$RESV"
FAKE_AVAIL=2000 FAKE_SWAP_USED=500 DREAMTEAM_RESERVATIONS="$RESV" \
  run_gate "$MEM_GATE" '{"tool_name":"Agent","tool_input":{"prompt":"x"}}'
if [ "$GRC" -eq 2 ] && [ -z "$(ls "$RESV" 2>/dev/null)" ]; then
  pass "a blocked spawn reserves nothing"
else
  fail "reservation after block: rc=$GRC files=[$(ls "$RESV" 2>/dev/null | tr '\n' ' ')]"
fi

# 2c) xreview #256 r3 item 1: the gate SUBTRACTS outstanding reservations from its own budget, under the lock. With the
#     real config (perAgent 300, hostReserve 6000, balloon 4000, floor 8000, cap 36), avail 10400 leaves headroom 400
#     = one agent: gate A admits and reserves 300; gate B, before A's lane exists, sees 10400 - 300 reserved =
#     headroom 100 → blocked, naming the reservation. Reserved agents count toward the cap too: 35 live + 1 reserved
#     = 36 → blocked.
rm -rf "$RESV"
FAKE_AVAIL=10400 FAKE_SWAP_USED=0 FAKE_PGREP_COUNT=1 DREAMTEAM_RESERVATIONS="$RESV" \
  run_gate "$MEM_GATE" '{"session_id":"s-a","tool_name":"Agent","tool_input":{"prompt":"x","subagent_type":"morpheus"}}'
[ "$GRC" -eq 0 ] && pass "over-admit (r3 item 1): gate A admits with headroom for exactly one agent" || fail "gate A: rc=$GRC $(head -1 "$TMP/err")"
FAKE_AVAIL=10400 FAKE_SWAP_USED=0 FAKE_PGREP_COUNT=1 DREAMTEAM_RESERVATIONS="$RESV" \
  run_gate "$MEM_GATE" '{"session_id":"s-a","tool_name":"Agent","tool_input":{"prompt":"x","subagent_type":"morpheus"}}'
if [ "$GRC" -eq 2 ] && grep -qi 'reserved' "$TMP/err"; then
  pass "over-admit (r3 item 1): gate B is BLOCKED by A's outstanding reservation, named in the message"
else
  fail "gate B should block on the reservation: rc=$GRC $(head -1 "$TMP/err")"
fi
[ "$(ls "$RESV" | wc -l)" -eq 1 ] && pass "a blocked gate B reserved nothing more (one file)" || fail "reservations after B: $(ls "$RESV" | tr '\n' ' ')"
FAKE_AVAIL=60000 FAKE_SWAP_USED=0 FAKE_PGREP_COUNT=35 DREAMTEAM_RESERVATIONS="$RESV" \
  run_gate "$MEM_GATE" '{"session_id":"s-a","tool_name":"Agent","tool_input":{"prompt":"x","subagent_type":"morpheus"}}'
if [ "$GRC" -eq 2 ] && grep -qi 'reserved' "$TMP/err" && grep -qi 'cap' "$TMP/err"; then
  pass "the agent cap counts reserved agents (35 live + 1 reserved = cap 36)"
else
  fail "cap with a reservation: rc=$GRC $(head -1 "$TMP/err")"
fi

# 2d) xreview #256 r3 items 2–4: the reservation carries a TOKEN (session + subagent type) and `start` runs under the
#     host lock. start marks the oldest unexpired, unstarted reservation of that session and type (the lane's own);
#     another session's or type's cannot be taken (exit 3, nothing changed); the lock held → exit 4, nothing changed;
#     an expired match is pruned, logged as a late start and exit 5 (item 4: a SubagentStart hook cannot cancel a
#     start, so the late start is on record). A started reservation counts until SubagentStop releases it (never by time), so the
#     live sampler never undercounts the handoff (item 2).
RS="$ROOT/scripts/reservation.sh"; rm -rf "$RESV"
tok=$(DREAMTEAM_RESERVATIONS="$RESV" bash "$RS" add 400 90 s-a morpheus)
r=$(DREAMTEAM_RESERVATIONS="$RESV" DREAMTEAM_HOST_LOCK="$HLOCK" DREAMTEAM_HOST_LOCK_WAIT=1 bash "$RS" start s-b morpheus >/dev/null 2>&1; echo $?)
[ "$r" -eq 3 ] && [ "$(awk '{print $5}' "$tok")" = 0 ] && pass "start: another session's token is not taken (exit 3, unstarted)" || fail "start other session: rc=$r $(cat "$tok")"
r=$(DREAMTEAM_RESERVATIONS="$RESV" DREAMTEAM_HOST_LOCK="$HLOCK" DREAMTEAM_HOST_LOCK_WAIT=1 bash "$RS" start s-a luna >/dev/null 2>&1; echo $?)
[ "$r" -eq 3 ] && pass "start: another type's token is not taken (exit 3)" || fail "start other type: rc=$r"
flock "$HLOCK" sleep 30 & HOLDER=$!; sleep 0.3
r=$(DREAMTEAM_RESERVATIONS="$RESV" DREAMTEAM_HOST_LOCK="$HLOCK" DREAMTEAM_HOST_LOCK_WAIT=1 bash "$RS" start s-a morpheus >/dev/null 2>&1; echo $?)
[ "$r" -eq 4 ] && [ "$(awk '{print $5}' "$tok")" = 0 ] && pass "start under a held host lock: exit 4 after 1 s, nothing changed (item 2)" || fail "start with lock held: rc=$r $(cat "$tok")"
pkill -P "$HOLDER" 2>/dev/null; kill "$HOLDER" 2>/dev/null; wait "$HOLDER" 2>/dev/null
r=$(DREAMTEAM_RESERVATIONS="$RESV" DREAMTEAM_HOST_LOCK="$HLOCK" DREAMTEAM_HOST_LOCK_WAIT=1 bash "$RS" start s-a morpheus >/dev/null 2>&1; echo $?)
[ "$r" -eq 0 ] && [ "$(awk '{print $5}' "$tok")" != 0 ] && pass "start: the lane's own token is marked started (lock free)" || fail "start own: rc=$r $(cat "$tok")"
[ "$(DREAMTEAM_RESERVATIONS="$RESV" bash "$RS" live)" -eq 400 ] && pass "a started reservation counts until SubagentStop releases it, never by time (no deletion: no undercount window)" || fail "live after start: $(DREAMTEAM_RESERVATIONS="$RESV" bash "$RS" live)"
r=$(DREAMTEAM_RESERVATIONS="$RESV" DREAMTEAM_HOST_LOCK="$HLOCK" DREAMTEAM_HOST_LOCK_WAIT=1 bash "$RS" start s-a morpheus >/dev/null 2>&1; echo $?)
[ "$r" -eq 3 ] && pass "start twice: the started token is not taken again (exit 3)" || fail "start twice: rc=$r"
printf '400 %s s-a morpheus 0\n' "$(( $(date +%s) - 1 ))" > "$RESV/9-9-9"
r=$(DREAMTEAM_RESERVATIONS="$RESV" DREAMTEAM_HOST_LOCK="$HLOCK" DREAMTEAM_HOST_LOCK_WAIT=1 bash "$RS" start s-a morpheus >/dev/null 2>&1; echo $?)
[ "$r" -eq 5 ] && [ ! -e "$RESV/9-9-9" ] && grep -q "s-a morpheus" "$RESV/../late-starts.log" 2>/dev/null && pass "start on an expired token: pruned, logged as a late start, exit 5 (item 4)" || fail "late start: rc=$r exists=$([ -e "$RESV/9-9-9" ] && echo y || echo n) log=[$(cat "$RESV/../late-starts.log" 2>/dev/null)]"
# #280 r1 (and #256 r5 item 4b): the tombstone is deleted only AFTER its late-start line appended; an append that
# cannot succeed (the log path is a directory) keeps the tombstone and is exit 1, not 5
printf '400 %s s-a morpheus 0\n' "$(( $(date +%s) - 1 ))" > "$RESV/8-8-8"
DREAMTEAM_RESERVATIONS="$RESV" DREAMTEAM_HOST_LOCK="$HLOCK" DREAMTEAM_HOST_LOCK_WAIT=1 bash "$RS" live >/dev/null 2>&1   # tombstoned by the scan
rm -f "$RESV/../late-starts.log"; mkdir -p "$RESV/../late-starts.log"
r=$(DREAMTEAM_RESERVATIONS="$RESV" DREAMTEAM_HOST_LOCK="$HLOCK" DREAMTEAM_HOST_LOCK_WAIT=1 bash "$RS" start s-a morpheus >/dev/null 2>&1; echo $?)
[ "$r" -eq 1 ] && [ -e "$RESV/8-8-8.expired" ] && pass "a late start whose log append fails keeps the tombstone (exit 1, not 5)" || fail "append failure: rc=$r tomb=$([ -e "$RESV/8-8-8.expired" ] && echo y || echo n) files=[$(ls "$RESV" | tr '\n' ' ')]"
rm -rf "$RESV/../late-starts.log"
r=$(DREAMTEAM_RESERVATIONS="$RESV" DREAMTEAM_HOST_LOCK="$HLOCK" DREAMTEAM_HOST_LOCK_WAIT=1 bash "$RS" start s-a morpheus >/dev/null 2>&1; echo $?)
[ "$r" -eq 5 ] && [ ! -e "$RESV/8-8-8.expired" ] && grep -q "s-a morpheus" "$RESV/../late-starts.log" && pass "with the append possible the late start is logged, then the tombstone deleted (exit 5)" || fail "late start after repair: rc=$r"
# #280 r1 item 3: a digit string with a leading zero is octal to shell arithmetic ("0400" = 256): malformed, exit 1
rm -rf "$RESV"; mkdir -p "$RESV"; printf '0400 %s s-a morpheus 0\n' "$(( $(date +%s) + 60 ))" > "$RESV/7-7-7"
out=$(DREAMTEAM_RESERVATIONS="$RESV" DREAMTEAM_HOST_LOCK="$HLOCK" DREAMTEAM_HOST_LOCK_WAIT=1 bash "$RS" outstanding 2>&1); r=$?
[ "$r" -ne 0 ] && [ -e "$RESV/7-7-7" ] && pass "a leading-zero MB is malformed (exit $r), never read as octal, the file kept" || fail "leading zero: rc=$r out=[$out]"
# #280 r1 item 7: a scan is all-or-nothing: with one malformed file, an expired unstarted record beside it is NOT
# tombstoned (nothing renamed or deleted before the error)
rm -rf "$RESV"; mkdir -p "$RESV"; printf '300 %s s-a morpheus 0\n' "$(( $(date +%s) - 1 ))" > "$RESV/6-6-6"; echo garbage > "$RESV/6-6-7"
r=$(DREAMTEAM_RESERVATIONS="$RESV" DREAMTEAM_HOST_LOCK="$HLOCK" DREAMTEAM_HOST_LOCK_WAIT=1 bash "$RS" live >/dev/null 2>&1; echo $?)
[ "$r" -ne 0 ] && [ -e "$RESV/6-6-6" ] && [ ! -e "$RESV/6-6-6.expired" ] && pass "a scan that meets an error renames and deletes nothing (the expired record is still a plain file)" || fail "all-or-nothing: rc=$r files=[$(ls "$RESV" | tr '\n' ' ')]"
# #280 r2 item 3: every numeric read goes through parse(): a tombstone with a leading-zero expiry is malformed, so a
# start that meets it is an error (exit 1) and the tombstone is kept, never arithmetic on "0795…"
rm -rf "$RESV"; mkdir -p "$RESV"; printf '300 0%s s-a morpheus 0\n' "$(( $(date +%s) - 1 ))" > "$RESV/4-4-4.expired"
r=$(DREAMTEAM_RESERVATIONS="$RESV" DREAMTEAM_HOST_LOCK="$HLOCK" DREAMTEAM_HOST_LOCK_WAIT=1 bash "$RS" start s-a morpheus >/dev/null 2>&1; echo $?)
[ "$r" -eq 1 ] && [ -e "$RESV/4-4-4.expired" ] && pass "a malformed tombstone (leading-zero expiry) is an error for start (exit 1), kept, no octal arithmetic" || fail "unparsed tombstone: rc=$r kept=$([ -e "$RESV/4-4-4.expired" ] && echo y || echo n)"
# #280 r3 ruling (2): start validates the tombstones BEFORE any prune: a malformed tombstone beside a valid live record
# is exit 1 and leaves both exactly as they were (the live record is not tombstoned, the tombstone is kept)
rm -rf "$RESV"; mkdir -p "$RESV"; echo garbage > "$RESV/2-2-2.expired"; printf '300 %s s-a morpheus 0\n' "$(( $(date +%s) - 1 ))" > "$RESV/2-2-3"
r=$(DREAMTEAM_RESERVATIONS="$RESV" DREAMTEAM_HOST_LOCK="$HLOCK" DREAMTEAM_HOST_LOCK_WAIT=1 bash "$RS" start s-a morpheus >/dev/null 2>&1; echo $?)
[ "$r" -eq 1 ] && [ -f "$RESV/2-2-2.expired" ] && [ -f "$RESV/2-2-3" ] && [ ! -e "$RESV/2-2-3.expired" ] && pass "start validates tombstones before any prune: a malformed tombstone beside a valid expired record leaves both untouched (exit 1)" || fail "tombstones before prune: rc=$r files=[$(ls "$RESV" | tr '\n' ' ')]"
# #280 r2 items 1+2: the prune step is the only writer and runs only after a clean scan: with a malformed file present,
# live is exit 1 and an expired record beside it stays a plain file; once the malformed file is gone, live prunes it
rm -rf "$RESV"; mkdir -p "$RESV"; printf '300 %s s-a morpheus 0\n' "$(( $(date +%s) - 1 ))" > "$RESV/3-3-3"; echo garbage > "$RESV/3-3-4"
DREAMTEAM_RESERVATIONS="$RESV" DREAMTEAM_HOST_LOCK="$HLOCK" DREAMTEAM_HOST_LOCK_WAIT=1 bash "$RS" live >/dev/null 2>&1
[ -f "$RESV/3-3-3" ] && rm -f "$RESV/3-3-4" && DREAMTEAM_RESERVATIONS="$RESV" DREAMTEAM_HOST_LOCK="$HLOCK" DREAMTEAM_HOST_LOCK_WAIT=1 bash "$RS" live >/dev/null 2>&1 && [ -e "$RESV/3-3-3.expired" ] && pass "prune runs only after a clean scan: untouched beside a malformed file, tombstoned once the scan is clean" || fail "prune order: files=[$(ls "$RESV" | tr '\n' ' ')]"

# 2h) PR B of the #256 split (Sen 2026-11-21 23:07), one red case per item:
#   B1 per-spawn id end to end: the gate mints it, writes it into the reservation (field 6) and prefixes the Agent prompt
#      with "[dreamteam reservation <id>]" through PreToolUse updatedInput, WITHOUT a permissionDecision (the security
#      review on 10d4aa7a: the gate must not auto-approve). The hooks reference (read 2026-11-21) gives SubagentStart
#      only session_id, agent_id and agent_type (no env, no prompt) and SubagentStop agent_id + agent_transcript_path,
#      so start binds the class match to agent_id (field 7) and stop releases by the id read from the subagent
#      transcript (exact), else by agent_id (exact), else by class.
#   B2 start reads its token's tombstones BEFORE any scan or prune, so a tombstone prune would remove (older than a
#      day) is still a late start, not "no reservation".
#   B3 a reservations path that cannot be reached for a reason other than ENOENT (EACCES on a parent) is an error.
fresh_resv() { rm -rf "$RESV" "$(dirname "$RESV")/released-ids" "$(dirname "$RESV")/sessions"; }   # a seen-set outlives a record: every case starts clean
RESV="$TMP/resvB"; HL="$TMP/hostB.lock"; fresh_resv
RB() { DREAMTEAM_RESERVATIONS="$RESV" DREAMTEAM_HOST_LOCK="$HL" DREAMTEAM_HOST_LOCK_WAIT=1 bash "$RS" "$@"; }
FAKE_AVAIL=60000 FAKE_SWAP_USED=0 FAKE_PGREP_COUNT=1 DREAMTEAM_RESERVATIONS="$RESV" DREAMTEAM_HOST_LOCK="$HL" \
  run_gate "$MEM_GATE" '{"session_id":"s-a","tool_name":"Agent","tool_input":{"prompt":"do the thing","subagent_type":"morpheus"}}'
rid=$(awk '{print $6}' "$RESV"/* 2>/dev/null | head -1); gout=$(cat "$TMP/gate.out" 2>/dev/null)
if [ "$GRC" -eq 0 ] && [ -n "$rid" ] && [ "$rid" != - ] && printf '%s' "$gout" | jq -e --arg id "$rid" '.hookSpecificOutput.updatedInput.prompt | startswith("[dreamteam reservation " + $id + "]")' >/dev/null 2>&1 \
   && ! printf '%s' "$gout" | jq -e '.hookSpecificOutput.permissionDecision' >/dev/null 2>&1; then
  pass "B1: the gate mints a per-spawn id, writes it into the reservation and prefixes the prompt (updatedInput), with no permissionDecision"
else
  fail "B1 mint: rc=$GRC id=[$rid] stdout=[$(printf '%s' "$gout" | head -c 200)]"
fi
fresh_resv; a=$(RB add 300 90 s-a morpheus --id aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa); b=$(RB add 300 90 s-a morpheus --id bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb)
RB start s-a morpheus --agent ag-1 >/dev/null 2>&1; RB start s-a morpheus --agent ag-2 >/dev/null 2>&1
r=$(RB stop s-a morpheus --id bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb >/dev/null 2>&1; echo $?)
[ "$r" -eq 0 ] && [ ! -e "$b" ] && [ -e "$a" ] && pass "B1: stop --id releases exactly that reservation, the other of the class stays" || fail "stop --id: rc=$r A=$([ -e "$a" ] && echo y || echo n) B=$([ -e "$b" ] && echo y || echo n)"
r=$(RB stop s-a morpheus --agent ag-1 >/dev/null 2>&1; echo $?)
[ "$r" -eq 0 ] && [ ! -e "$a" ] && pass "B1: stop --agent releases the reservation start bound to that agent_id" || fail "stop --agent: rc=$r A=$([ -e "$a" ] && echo y || echo n)"
# TOOLING-FRICTION 2026-12-25 20:06 (mem-gate budget 0): an agent resumed twice holds three records (each resume's
# SubagentStart binds another; a lane host had agents with 2 and 3). Its end releases every one of them; another
# agent's record stays.
fresh_resv; a=$(RB add 300 90 s-a morpheus --id 1111111111111111111111111111111a); RB start s-a morpheus --agent ag-r >/dev/null 2>&1
b=$(RB add 300 90 s-a morpheus --id 1111111111111111111111111111111b); RB start s-a morpheus --agent ag-r >/dev/null 2>&1
c=$(RB add 300 90 s-a morpheus --id 1111111111111111111111111111111c); RB start s-a morpheus --agent ag-r >/dev/null 2>&1
o=$(RB add 300 90 s-a morpheus --id 1111111111111111111111111111111d); RB start s-a morpheus --agent ag-o >/dev/null 2>&1
r=$(RB stop s-a morpheus --agent ag-r >/dev/null 2>&1; echo $?)
if [ "$r" -eq 0 ] && [ ! -e "$a" ] && [ ! -e "$b" ] && [ ! -e "$c" ] && [ -e "$o" ] \
   && grep -q '^1111111111111111111111111111111a ' "$(dirname "$RESV")/released-ids" && grep -q '^1111111111111111111111111111111c ' "$(dirname "$RESV")/released-ids"; then
  pass "stop --agent releases every record bound to that agent (a resumed agent's three), each id into the seen-set; another agent's stays"
else
  fail "stop --agent, resumed agent: rc=$r a=$([ -e "$a" ] && echo y || echo n) b=$([ -e "$b" ] && echo y || echo n) c=$([ -e "$c" ] && echo y || echo n) other=$([ -e "$o" ] && echo y || echo n)"
fi
# (the transcript read itself is pinned in 2i: the session's own path is read, a symlink and an outside path are not)
fresh_resv; mkdir -p "$RESV"; printf '300 %s s-a morpheus 0 - -\n' "$(( $(date +%s) - 200000 ))" > "$RESV/5-5-5.expired"; touch -d '2 days ago' "$RESV/5-5-5.expired"
r=$(RB start s-a morpheus >/dev/null 2>&1; echo $?)
[ "$r" -eq 5 ] && grep -q "s-a morpheus" "$RESV/../late-starts.log" 2>/dev/null && pass "B2: a tombstone prune would remove (older than a day) is read by start first: a late start (exit 5), logged" || fail "tombstone before scan: rc=$r log=[$(tail -1 "$RESV/../late-starts.log" 2>/dev/null)]"
mkdir -p "$TMP/noaccessB/resv"; printf '300 %s s-a morpheus 0 - -\n' "$(( $(date +%s) + 60 ))" > "$TMP/noaccessB/resv/1-1-1"; chmod 000 "$TMP/noaccessB"
out=$(DREAMTEAM_RESERVATIONS="$TMP/noaccessB/resv" DREAMTEAM_HOST_LOCK="$HL" DREAMTEAM_HOST_LOCK_WAIT=1 bash "$RS" outstanding 2>&1); r=$?; chmod 700 "$TMP/noaccessB"
[ "$r" -ne 0 ] && pass "B3: a reservations directory behind an unreadable parent (EACCES, not ENOENT) is an error (exit $r), never 0 0" || fail "EACCES parent: rc=$r out=[$out]"

# 2i) #289 round 1 (Sen 2026-11-24 07:23, comment 7135798440), one red case per finding:
#   1  the per-spawn id is a random 128-bit token (32 hex) the gate mints, and the ledger refuses a repeat
#   2  the stop hook reads only the session's own subagent transcript: <dir of transcript_path>/<session_id>/subagents/
#      agent-<agent_id>.jsonl, a regular file, never a symlink, one bounded field; anything else → release by agent_id
#   3  one validation pass over every record and tombstone before every scan or prune, in every verb
#   4  nothing fails open: an unreadable record, a dir that cannot be made, a dir_ok error in stop, a failed rm
#   5  parse and the probe validate the same seven fields (the shared loop in test-gpu.sh feeds both id/agent shapes)
fresh_resv
FAKE_AVAIL=60000 FAKE_SWAP_USED=0 FAKE_PGREP_COUNT=1 DREAMTEAM_RESERVATIONS="$RESV" DREAMTEAM_HOST_LOCK="$HL" \
  run_gate "$MEM_GATE" '{"session_id":"s-a","tool_name":"Agent","tool_input":{"prompt":"x","subagent_type":"morpheus"}}'
rid=$(awk '{print $6}' "$RESV"/* 2>/dev/null | head -1)
case "$rid" in [0-9a-f][0-9a-f][0-9a-f][0-9a-f][0-9a-f][0-9a-f][0-9a-f][0-9a-f][0-9a-f][0-9a-f][0-9a-f][0-9a-f][0-9a-f][0-9a-f][0-9a-f][0-9a-f][0-9a-f][0-9a-f][0-9a-f][0-9a-f][0-9a-f][0-9a-f][0-9a-f][0-9a-f][0-9a-f][0-9a-f][0-9a-f][0-9a-f][0-9a-f][0-9a-f][0-9a-f][0-9a-f]) pass "r1 (1): the gate mints a 128-bit random id (32 hex)" ;; *) fail "r1 (1): id=[$rid]" ;; esac
fresh_resv; RB add 300 90 s-a morpheus --id 0123456789abcdef0123456789abcdef >/dev/null
r=$(RB add 300 90 s-a morpheus --id 0123456789abcdef0123456789abcdef >/dev/null 2>&1; echo $?)
[ "$r" -ne 0 ] && [ "$(ls "$RESV" | wc -l)" -eq 1 ] && pass "r1 (1): the ledger refuses a repeated id (exit $r), one file" || fail "repeat id: rc=$r files=$(ls "$RESV" | wc -l)"
r=$(RB add 300 90 s-a morpheus --id short >/dev/null 2>&1; echo $?)
[ "$r" -ne 0 ] && pass "r1 (1): an id that is not 32 hex is refused" || fail "short id accepted"
# (2) the transcript reader
sdir="$TMP/sess"; mkdir -p "$sdir/s-a/subagents"; tr_ok="$sdir/s-a/subagents/agent-ag-9.jsonl"
printf '{"type":"user","message":{"content":"[dreamteam reservation 0123456789abcdef0123456789abcdef]\\nx"}}\n' > "$tr_ok"
hook_in() { printf '{"hook_event_name":"SubagentStop","session_id":"s-a","transcript_path":"%s/s-a.jsonl","agent_id":"ag-9","agent_type":"morpheus","agent_transcript_path":"%s"}' "$sdir" "$1"; }
fresh_resv; a=$(RB add 300 90 s-a morpheus --id 0123456789abcdef0123456789abcdef); b=$(RB add 300 90 s-a morpheus --id fedcba9876543210fedcba9876543210)
RB start s-a morpheus --agent ag-9 >/dev/null 2>&1   # binds the OLDEST unstarted (a) to ag-9
hook_in "$tr_ok" | RB stop-hook >/dev/null 2>&1
[ ! -e "$a" ] && [ -e "$b" ] && pass "r1 (2): the session's own subagent transcript is read and its id releases exactly that file" || fail "own transcript: a=$([ -e "$a" ] && echo y || echo n) b=$([ -e "$b" ] && echo y || echo n)"
fresh_resv; a=$(RB add 300 90 s-a morpheus --id 0123456789abcdef0123456789abcdef); b=$(RB add 300 90 s-a morpheus --id fedcba9876543210fedcba9876543210)
RB start s-a morpheus --agent ag-9 >/dev/null 2>&1; RB start s-a morpheus --agent ag-8 >/dev/null 2>&1   # a→ag-9, b→ag-8
ln -sf "$tr_ok" "$sdir/s-a/subagents/agent-ag-8.jsonl"
printf '{"hook_event_name":"SubagentStop","session_id":"s-a","transcript_path":"%s/s-a.jsonl","agent_id":"ag-8","agent_type":"morpheus","agent_transcript_path":"%s/s-a/subagents/agent-ag-8.jsonl"}' "$sdir" "$sdir" | RB stop-hook >/dev/null 2>&1
[ -e "$a" ] && [ ! -e "$b" ] && pass "r1 (2): a symlinked transcript is not read: the release falls back to agent_id (b, bound to ag-8), a stays" || fail "symlink transcript: a=$([ -e "$a" ] && echo y || echo n) b=$([ -e "$b" ] && echo y || echo n)"
rm -f "$sdir/s-a/subagents/agent-ag-8.jsonl"
fresh_resv; a=$(RB add 300 90 s-a morpheus --id 0123456789abcdef0123456789abcdef); b=$(RB add 300 90 s-a morpheus --id fedcba9876543210fedcba9876543210)
RB start s-a morpheus --agent ag-9 >/dev/null 2>&1; RB start s-a morpheus --agent ag-8 >/dev/null 2>&1
cp "$tr_ok" "$TMP/elsewhere.jsonl"
printf '{"hook_event_name":"SubagentStop","session_id":"s-a","transcript_path":"%s/s-a.jsonl","agent_id":"ag-8","agent_type":"morpheus","agent_transcript_path":"%s/elsewhere.jsonl"}' "$sdir" "$TMP" | RB stop-hook >/dev/null 2>&1
[ -e "$a" ] && [ ! -e "$b" ] && pass "r1 (2): a transcript path outside the session's subagents dir is not read: release by agent_id" || fail "outside transcript: a=$([ -e "$a" ] && echo y || echo n) b=$([ -e "$b" ] && echo y || echo n)"
printf '{"type":"user","message":{"content":"[dreamteam reservation 0123456789abcdef0123456789abcdefZZZZ]\\nx"}}\n' > "$tr_ok"
fresh_resv; a=$(RB add 300 90 s-a morpheus --id 0123456789abcdef0123456789abcdef); RB start s-a morpheus --agent ag-9 >/dev/null 2>&1
hook_in "$tr_ok" | RB stop-hook >/dev/null 2>&1
[ ! -e "$a" ] && pass "r1 (2): a marker whose id is not exactly 32 hex is not an id: release by agent_id (a, bound to ag-9)" || fail "bad marker: a still there"
# TOOLING-FRICTION 2026-12-25 20:06 (mem-gate budget 0): a RESUMED agent. Spawned under id A, stopped (A released,
# in the seen-set), resumed: SubagentStart binds a new reservation B to the same agent_id. Its next SubagentStop reads
# A again from the transcript's first message; stop --id A is refused as a replay. B, bound to the ended agent, must
# still be released (by agent_id); C, bound to another agent, stays.
tr_res="$sdir/s-a/subagents/agent-ag-9.jsonl"
printf '{"type":"user","message":{"content":"[dreamteam reservation 0123456789abcdef0123456789abcdef]\\nx"}}\n' > "$tr_res"
fresh_resv; RB record-session s-a "$sdir" >/dev/null 2>&1
a=$(RB add 300 90 s-a morpheus --id 0123456789abcdef0123456789abcdef); RB start s-a morpheus --agent ag-9 >/dev/null 2>&1
hook_in "$tr_res" | RB stop-hook >/dev/null 2>&1
b=$(RB add 300 90 s-a morpheus --id bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb); RB start s-a morpheus --agent ag-9 >/dev/null 2>&1
c=$(RB add 300 90 s-a morpheus --id cccccccccccccccccccccccccccccccc); RB start s-a morpheus --agent ag-8 >/dev/null 2>&1
bound=$(awk '{print $7}' "$b" 2>/dev/null)
hook_in "$tr_res" | RB stop-hook >/dev/null 2>&1
if [ ! -e "$a" ] && [ "$bound" = ag-9 ] && [ ! -e "$b" ] && [ -e "$c" ]; then
  pass "resumed agent: its first stop releases the spawn's id; the reservation its resume bound is released at its next stop (the replayed id is refused, agent_id releases it); another agent's stays"
else
  fail "resumed agent: a=$([ -e "$a" ] && echo y || echo n) b-bound=[$bound] b=$([ -e "$b" ] && echo still-counting || echo released) c=$([ -e "$c" ] && echo y || echo n)"
fi
# (3) validation before every scan or prune, in every verb
fresh_resv; mkdir -p "$RESV"; echo garbage > "$RESV/1-1-1.expired"; printf '300 %s s-a morpheus 0 - -\n' "$(( $(date +%s) + 60 ))" > "$RESV/1-1-2"
r=$(RB live >/dev/null 2>&1; echo $?); [ "$r" -eq 1 ] && pass "r1 (3): a malformed tombstone is an error for live (exit 1): one validation pass before any scan" || fail "live with a malformed tombstone: rc=$r"
r=$(RB stop s-a morpheus >/dev/null 2>&1; echo $?); [ "$r" -eq 1 ] && pass "r1 (3): a malformed tombstone is an error for stop too" || fail "stop with a malformed tombstone: rc=$r"
# (4) fail closed everywhere
ro="$TMP/ro"; mkdir -p "$ro"; chmod 555 "$ro"
r=$(DREAMTEAM_RESERVATIONS="$ro/resv" DREAMTEAM_HOST_LOCK="$HL" DREAMTEAM_HOST_LOCK_WAIT=1 bash "$RS" start s-a morpheus >/dev/null 2>&1; echo $?)
[ "$r" -eq 1 ] && pass "r1 (4): a reservations dir that cannot be created is an error for start (exit 1), not silence" || fail "mkdir fails: rc=$r"
chmod 755 "$ro"; fresh_resv; mkdir -p "$RESV"; chmod 000 "$RESV"
r=$(RB stop s-a morpheus >/dev/null 2>&1; echo $?); chmod 700 "$RESV"
[ "$r" -eq 1 ] && pass "r1 (4): a dir_ok error is an error for stop (exit 1), not 'no started reservation'" || fail "stop on an unreadable dir: rc=$r"
fresh_resv; a=$(RB add 300 90 s-a morpheus --id 0123456789abcdef0123456789abcdef); RB start s-a morpheus --agent ag-9 >/dev/null 2>&1; chmod 555 "$RESV"
r=$(RB stop s-a morpheus --agent ag-9 >/dev/null 2>&1; echo $?); chmod 755 "$RESV"
[ "$r" -eq 1 ] && [ -e "$a" ] && pass "r1 (4): a release whose rm fails is an error (exit 1), the file still there, never a silent exit 0" || fail "rm fails: rc=$r file=$([ -e "$a" ] && echo y || echo n)"
fresh_resv; mkdir -p "$RESV"; printf '300 %s s-a morpheus 0 - -\n' "$(( $(date +%s) + 60 ))" > "$RESV/2-2-2"; chmod 000 "$RESV/2-2-2"
r=$(RB live >/dev/null 2>&1; echo $?); chmod 600 "$RESV/2-2-2"
[ "$r" -eq 1 ] && pass "r1 (4): an unreadable record is an error for live (exit 1), never skipped" || fail "unreadable record: rc=$r"

# 2j) #289 round 2 (Sen 2026-11-24 09:52, comment 7139819797), one red case per residual, named against its guard:
#   r2-1 replay: a released id stays in a seen-set (<dir>/../released-ids, 7 days); add refuses it and stop --id
#        refuses it (never falls back to the class)                        guard: seen_has / seen_add in reservation.sh
#   r2-2 transcript: the root is the session dir the GATE recorded at spawn (<dir>/../sessions/<session_id>), both
#        sides realpath'ed, prefix required; one bounded field from one line  guard: the Python reader in stop-hook
#   r2-3 enumeration: entries is collected with its status checked; a failed enumeration fails the verb with
#        "cannot stat", before any parse message                             guard: entries + ENT in reservation.sh
#   r2-4 entropy and writes: od's own status (pipefail), 32 hex, mkdir and the appends checked  guard: mem-gate RID
#   r2-5 one validity rule: tombstones validated by the probe too, 12-digit epochs, 128-char tokens  (test-gpu.sh loop)
RESV="$TMP/resvC"; fresh_resv; HL="$TMP/hostC.lock"
RC() { DREAMTEAM_RESERVATIONS="$RESV" DREAMTEAM_HOST_LOCK="$HL" DREAMTEAM_HOST_LOCK_WAIT=1 bash "$RS" "$@"; }
A=aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa; B=bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb
a=$(RC add 300 90 s-a morpheus --id $A); RC start s-a morpheus --agent ag-1 >/dev/null 2>&1; RC stop s-a morpheus --id $A >/dev/null 2>&1
r=$(RC add 300 90 s-a morpheus --id $A >/dev/null 2>&1; echo $?)
[ "$r" -eq 2 ] && [ -z "$(ls "$RESV" 2>/dev/null)" ] && pass "r2-1: a released id is refused on add (exit 2): the seen-set outlives the record" || fail "r2-1 add after release: rc=$r files=[$(ls "$RESV" | tr '\n' ' ')]"
b=$(RC add 300 90 s-a morpheus --id $B); RC start s-a morpheus --agent ag-2 >/dev/null 2>&1
r=$(RC stop s-a morpheus --id $A >/dev/null 2>&1; echo $?)
[ "$r" -eq 2 ] && [ -e "$b" ] && pass "r2-1: a replayed stop --id is refused (exit 2) and never falls back to the class: the other started reservation stays" || fail "r2-1 replayed stop: rc=$r b=$([ -e "$b" ] && echo y || echo n)"
# r2-2
sdir="$TMP/sessC"; mkdir -p "$sdir/s-c/subagents"; fresh_resv
FAKE_AVAIL=60000 FAKE_SWAP_USED=0 FAKE_PGREP_COUNT=1 DREAMTEAM_RESERVATIONS="$RESV" DREAMTEAM_HOST_LOCK="$HL" \
  run_gate "$MEM_GATE" "$(printf '{"session_id":"s-c","transcript_path":"%s/s-c.jsonl","tool_name":"Agent","tool_input":{"prompt":"x","subagent_type":"morpheus"}}' "$sdir")"
rid=$(awk '{print $6}' "$RESV"/* 2>/dev/null | head -1); [ -f "$RESV/../sessions/s-c" ] && [ "$(cat "$RESV/../sessions/s-c")" = "$(realpath "$sdir")" ] && pass "r2-2: the gate records the session's transcript dir at spawn (realpath)" || fail "r2-2 session dir not recorded: [$(cat "$RESV/../sessions/s-c" 2>/dev/null)]"
# In each r2-2 case the id names the GATE's file (afile, bound to ag-z) and agent ag-c is bound to a second file (b):
# a read marker releases afile; a refused read releases b by agent_id. The two outcomes differ.
r2_2_setup() { # r2_2_setup: the gate's file started as ag-z, b added and started as ag-c; sets afile b rid
  afile=$(ls "$RESV"/* | head -1); rid=$(awk '{print $6}' "$afile")
  RC start s-c morpheus --agent ag-z >/dev/null 2>&1
  b=$(RC add 300 90 s-c morpheus --id $B); RC start s-c morpheus --agent ag-c >/dev/null 2>&1
}
r2_2_setup
mkdir -p "$TMP/elsewhereC/s-c/subagents"; printf '{"type":"user","message":{"content":"[dreamteam reservation %s]\\nx"}}\n' "$rid" > "$TMP/elsewhereC/s-c/subagents/agent-ag-c.jsonl"
printf '{"hook_event_name":"SubagentStop","session_id":"s-c","transcript_path":"%s/elsewhereC/s-c.jsonl","agent_id":"ag-c","agent_type":"morpheus","agent_transcript_path":"%s/elsewhereC/s-c/subagents/agent-ag-c.jsonl"}' "$TMP" "$TMP" | RC stop-hook >/dev/null 2>&1
[ -e "$afile" ] && [ ! -e "$b" ] && pass "r2-2: a transcript root taken from the hook input, not the recorded session dir, is not read: the release went by agent_id (b), the id's file stays" || fail "r2-2 root from hook input: afile=$([ -e "$afile" ] && echo y || echo n) b=$([ -e "$b" ] && echo y || echo n)"
fresh_resv; rm -rf "$sdir"; mkdir -p "$sdir/s-c"; ln -s "$TMP/elsewhereC/s-c/subagents" "$sdir/s-c/subagents"
FAKE_AVAIL=60000 FAKE_SWAP_USED=0 FAKE_PGREP_COUNT=1 DREAMTEAM_RESERVATIONS="$RESV" DREAMTEAM_HOST_LOCK="$HL" \
  run_gate "$MEM_GATE" "$(printf '{"session_id":"s-c","transcript_path":"%s/s-c.jsonl","tool_name":"Agent","tool_input":{"prompt":"x","subagent_type":"morpheus"}}' "$sdir")"
r2_2_setup
printf '{"type":"user","message":{"content":"[dreamteam reservation %s]\\nx"}}\n' "$rid" > "$TMP/elsewhereC/s-c/subagents/agent-ag-c.jsonl"
printf '{"hook_event_name":"SubagentStop","session_id":"s-c","transcript_path":"%s/s-c.jsonl","agent_id":"ag-c","agent_type":"morpheus","agent_transcript_path":"%s/s-c/subagents/agent-ag-c.jsonl"}' "$sdir" "$sdir" | RC stop-hook >/dev/null 2>&1
[ -e "$afile" ] && [ ! -e "$b" ] && pass "r2-2: a symlinked PARENT dir (subagents → elsewhere) is not followed (realpath prefix): release by agent_id (b), the id's file stays" || fail "r2-2 symlinked parent: afile=$([ -e "$afile" ] && echo y || echo n) b=$([ -e "$b" ] && echo y || echo n)"
fresh_resv; rm -rf "$sdir"; mkdir -p "$sdir/s-c/subagents"
FAKE_AVAIL=60000 FAKE_SWAP_USED=0 FAKE_PGREP_COUNT=1 DREAMTEAM_RESERVATIONS="$RESV" DREAMTEAM_HOST_LOCK="$HL" \
  run_gate "$MEM_GATE" "$(printf '{"session_id":"s-c","transcript_path":"%s/s-c.jsonl","tool_name":"Agent","tool_input":{"prompt":"x","subagent_type":"morpheus"}}' "$sdir")"
r2_2_setup
pre=$(printf '{"type":"user","message":{"role":"user","content":"[dreamteam reservation %s]\\n' "$rid"); post='"}}'
pad=$(( 65537 - 1 - ${#pre} - ${#post} ))   # a VALID user line of exactly 65537 bytes: one past the bound, so only the bound refuses it
{ printf '%s' "$pre"; head -c "$pad" /dev/zero | tr '\0' 'x'; printf '%s\n' "$post"; } > "$sdir/s-c/subagents/agent-ag-c.jsonl"
[ "$(wc -c < "$sdir/s-c/subagents/agent-ag-c.jsonl")" -eq 65537 ] || fail "line-bound fixture is not 65537 bytes"
printf '{"hook_event_name":"SubagentStop","session_id":"s-c","transcript_path":"%s/s-c.jsonl","agent_id":"ag-c","agent_type":"morpheus","agent_transcript_path":"%s/s-c/subagents/agent-ag-c.jsonl"}' "$sdir" "$sdir" | RC stop-hook >/dev/null 2>&1
[ -e "$afile" ] && [ ! -e "$b" ] && pass "r2-2: the field is parsed from one bounded line: a marker past the 64 KiB line bound is not read (release by agent_id, b)" || fail "r2-2 bounded line: afile=$([ -e "$afile" ] && echo y || echo n) b=$([ -e "$b" ] && echo y || echo n)"
fresh_resv; rm -rf "$sdir"; mkdir -p "$sdir/s-c/subagents"
FAKE_AVAIL=60000 FAKE_SWAP_USED=0 FAKE_PGREP_COUNT=1 DREAMTEAM_RESERVATIONS="$RESV" DREAMTEAM_HOST_LOCK="$HL" \
  run_gate "$MEM_GATE" "$(printf '{"session_id":"s-c","transcript_path":"%s/s-c.jsonl","tool_name":"Agent","tool_input":{"prompt":"x","subagent_type":"morpheus"}}' "$sdir")"
r2_2_setup
printf '{"type":"user","message":{"content":"[dreamteam reservation %s]\\nx"}}\n' "$rid" > "$sdir/s-c/subagents/agent-ag-c.jsonl"
printf '{"hook_event_name":"SubagentStop","session_id":"s-c","transcript_path":"%s/s-c.jsonl","agent_id":"ag-c","agent_type":"morpheus","agent_transcript_path":"%s/s-c/subagents/agent-ag-c.jsonl"}' "$sdir" "$sdir" | RC stop-hook >/dev/null 2>&1
[ ! -e "$afile" ] && [ -e "$b" ] && pass "r2-2: the recorded session dir, a real file, one bounded line: the id is read and its file released, b stays (control)" || fail "r2-2 control: afile=$([ -e "$afile" ] && echo y || echo n) b=$([ -e "$b" ] && echo y || echo n)"
# r2-3
fresh_resv; mkdir -p "$RESV"; printf '300 %s s-a morpheus 0 - -\n' "$(( $(date +%s) + 60 ))" > "$RESV/1-1-1"; ln -s /nonexistent/never "$RESV/9-9-9.expired"
err=$(RC live 2>&1 >/dev/null); r=$?
[ "$r" -eq 1 ] && printf '%s' "$err" | grep -q "cannot stat" && pass "r2-3: an entry the enumeration cannot stat fails the verb with 'cannot stat' (exit 1), before any parse" || fail "r2-3 enumeration: rc=$r err=[$(printf '%s' "$err" | head -c 120)]"
# r2-4
mkdir -p "$TMP/badod"; printf '#!/usr/bin/env bash\nprintf " 00 11 22 33 44 55 66 77 88 99 aa bb cc dd ee ff\\n"; exit 1\n' > "$TMP/badod/od"; chmod +x "$TMP/badod/od"
fresh_resv
PATH="$TMP/badod:$PATH" FAKE_AVAIL=60000 FAKE_SWAP_USED=0 FAKE_PGREP_COUNT=1 DREAMTEAM_RESERVATIONS="$RESV" DREAMTEAM_HOST_LOCK="$HL" \
  run_gate "$MEM_GATE" '{"session_id":"s-a","tool_name":"Agent","tool_input":{"prompt":"x","subagent_type":"morpheus"}}'
[ "$GRC" -eq 2 ] && grep -qi "reservation id" "$TMP/err" && pass "r2-4: an od that fails behind a 32-char output is caught (pipefail): the gate blocks" || fail "r2-4 entropy: rc=$GRC $(head -1 "$TMP/err")"
mkdir -p "$TMP/shortod"; printf '#!/usr/bin/env bash\nprintf " 00 11 22 33 44\\n"\n' > "$TMP/shortod/od"; chmod +x "$TMP/shortod/od"
rm -rf "$RESV"
PATH="$TMP/shortod:$PATH" FAKE_AVAIL=60000 FAKE_SWAP_USED=0 FAKE_PGREP_COUNT=1 DREAMTEAM_RESERVATIONS="$RESV" DREAMTEAM_HOST_LOCK="$HL" \
  run_gate "$MEM_GATE" '{"session_id":"s-a","tool_name":"Agent","tool_input":{"prompt":"x","subagent_type":"morpheus"}}'
[ "$GRC" -eq 2 ] && grep -qi "not 32 hex" "$TMP/err" && pass "r2-4: an od that succeeds with too few bytes is caught by the length check: the gate blocks" || fail "r2-4 short id: rc=$GRC $(head -1 "$TMP/err")"
fresh_resv; mkdir -p "$TMP/roC"; chmod 555 "$TMP/roC"
FAKE_AVAIL=60000 FAKE_SWAP_USED=0 FAKE_PGREP_COUNT=1 DREAMTEAM_RESERVATIONS="$TMP/roC/resv" DREAMTEAM_HOST_LOCK="$HL" \
  run_gate "$MEM_GATE" '{"session_id":"s-a","tool_name":"Agent","tool_input":{"prompt":"x","subagent_type":"morpheus"}}'
chmod 755 "$TMP/roC"
[ "$GRC" -eq 2 ] && pass "r2-4: a reservations dir the gate cannot create is a block, never a silent admit" || fail "r2-4 mkdir: rc=$GRC $(head -1 "$TMP/err")"

# 2k) #289 round 3 ruling (Sen 2026-11-24 11:15, comments 7141808028 + 7141844194), one red case per item, named
#     against its guard:
#   r3-1 no fallback from an explicit --id or --agent: a stop that names an id or an agent releases that one or
#        nothing (exit 3); only a stop with neither falls to the class                guard: stop's pick/byclass gate
#   r3-2 the id is remembered BEFORE the rm: a release whose rm fails has already put the id in the seen-set
#        guard: seen_add before rm in stop
#   r3-4 the marker is read from ONE structured JSON field (the first user message's content prefix), never a byte
#        search: a marker in another field, or past the prefix, is not an id        guard: the Python reader
#   r3-7 transcript tests that cannot pass without reading: the control reads, the negatives refuse (2j, 2k)
C=cccccccccccccccccccccccccccccccc; D=dddddddddddddddddddddddddddddddd
fresh_resv; a=$(RC add 300 90 s-a morpheus --id $C); RC start s-a morpheus --agent ag-1 >/dev/null 2>&1
r=$(RC stop s-a morpheus --id $D >/dev/null 2>&1; echo $?)
[ "$r" -eq 3 ] && [ -e "$a" ] && pass "r3-1: stop --id of an id not on the ledger releases nothing (exit 3): no fallback to the class" || fail "r3-1 --id fallback: rc=$r a=$([ -e "$a" ] && echo y || echo n)"
r=$(RC stop s-a morpheus --agent ag-9 >/dev/null 2>&1; echo $?)
[ "$r" -eq 3 ] && [ -e "$a" ] && pass "r3-1: stop --agent of an agent bound to nothing releases nothing (exit 3): no fallback to the class" || fail "r3-1 --agent fallback: rc=$r a=$([ -e "$a" ] && echo y || echo n)"
r=$(RC stop s-a morpheus >/dev/null 2>&1; echo $?)
[ "$r" -eq 0 ] && [ ! -e "$a" ] && pass "r3-1: a stop with neither id nor agent releases one started reservation of the class (control)" || fail "r3-1 class stop: rc=$r"
fresh_resv; a=$(RC add 300 90 s-a morpheus --id $C); RC start s-a morpheus --agent ag-1 >/dev/null 2>&1; chmod 555 "$RESV"
r=$(RC stop s-a morpheus --id $C >/dev/null 2>&1; echo $?); chmod 755 "$RESV"
[ "$r" -eq 1 ] && [ -e "$a" ] && grep -q "^$C " "$(dirname "$RESV")/released-ids" && pass "r3-2: a release whose rm fails has already remembered the id (seen-set written before the rm), file kept, exit 1" || fail "r3-2 id before rm: rc=$r seen=$(grep -c "^$C " "$(dirname "$RESV")/released-ids" 2>/dev/null)"
# r3-4: the structured read
sdir="$TMP/sessK"; fresh_resv; mkdir -p "$sdir/s-k/subagents"
FAKE_AVAIL=60000 FAKE_SWAP_USED=0 FAKE_PGREP_COUNT=1 DREAMTEAM_RESERVATIONS="$RESV" DREAMTEAM_HOST_LOCK="$HL" \
  run_gate "$MEM_GATE" "$(printf '{"session_id":"s-k","transcript_path":"%s/s-k.jsonl","tool_name":"Agent","tool_input":{"prompt":"x","subagent_type":"morpheus"}}' "$sdir")"
afile=$(ls "$RESV"/* | head -1); rid=$(awk '{print $6}' "$afile"); RC start s-k morpheus --agent ag-z >/dev/null 2>&1
b=$(RC add 300 90 s-k morpheus --id eeeeeeeeeeeeeeeeeeeeeeeeeeeeeeee); RC start s-k morpheus --agent ag-k >/dev/null 2>&1
tr_k="$sdir/s-k/subagents/agent-ag-k.jsonl"
printf '{"type":"user","message":{"role":"user","content":"hello"},"note":"[dreamteam reservation %s]"}\n' "$rid" > "$tr_k"   # the marker in ANOTHER field
printf '{"hook_event_name":"SubagentStop","session_id":"s-k","transcript_path":"%s/s-k.jsonl","agent_id":"ag-k","agent_type":"morpheus","agent_transcript_path":"%s"}' "$sdir" "$tr_k" | RC stop-hook >/dev/null 2>&1
[ -e "$afile" ] && [ ! -e "$b" ] && pass "r3-4: a marker in another JSON field is not an id (release by agent_id, b): the read is structured, not a byte search" || fail "r3-4 other field: afile=$([ -e "$afile" ] && echo y || echo n) b=$([ -e "$b" ] && echo y || echo n)"
b=$(RC add 300 90 s-k morpheus --id dddddddddddddddddddddddddddddddd); RC start s-k morpheus --agent ag-k >/dev/null 2>&1
printf '{"type":"user","message":{"role":"user","content":"hello [dreamteam reservation %s]"}}\n' "$rid" > "$tr_k"   # the marker not at the prefix
printf '{"hook_event_name":"SubagentStop","session_id":"s-k","transcript_path":"%s/s-k.jsonl","agent_id":"ag-k","agent_type":"morpheus","agent_transcript_path":"%s"}' "$sdir" "$tr_k" | RC stop-hook >/dev/null 2>&1
[ -e "$afile" ] && [ ! -e "$b" ] && pass "r3-4: a marker that is not the content's prefix is not an id (release by agent_id)" || fail "r3-4 not prefix: afile=$([ -e "$afile" ] && echo y || echo n) b=$([ -e "$b" ] && echo y || echo n)"
b=$(RC add 300 90 s-k morpheus --id ffffffffffffffffffffffffffffffff); RC start s-k morpheus --agent ag-k >/dev/null 2>&1
printf '{"type":"user","message":{"role":"user","content":[{"type":"text","text":"[dreamteam reservation %s]\\nx"}]}}\n' "$rid" > "$tr_k"   # content as blocks
printf '{"hook_event_name":"SubagentStop","session_id":"s-k","transcript_path":"%s/s-k.jsonl","agent_id":"ag-k","agent_type":"morpheus","agent_transcript_path":"%s"}' "$sdir" "$tr_k" | RC stop-hook >/dev/null 2>&1
[ ! -e "$afile" ] && [ -e "$b" ] && pass "r3-4 + r3-7: the marker as the prefix of the first user message's content (block form) is read: the id's file released, b stays" || fail "r3-4 blocks: afile=$([ -e "$afile" ] && echo y || echo n) b=$([ -e "$b" ] && echo y || echo n)"

# 2e) xreview #256 r4 (Sen 2026-11-18 20:58), one red case per item:
#   1  scan errors are nonzero and delete nothing: an unreadable directory, a malformed file (evidence kept); a
#      missing directory is "0 0" (never reserved), an unreadable one is an error the gate turns into a block
#   2  a STARTED reservation never expires on its own (SubagentStart is not proof the RSS is there yet): it is
#      released by the lane's SubagentStop (stop <session> <type>); an unstarted one past expiry is tombstoned
#   3  one token class per reservation, not one token: parallel same-type spawns in one session hold equal-size
#      reservations, so start/stop count per class; a third start with none unstarted is exit 3, said
#   4  the tombstone (<file>.expired) survives a scan, so a late start is still recognised after live/outstanding
#      pruned the live file; a start-hook without ids logs that too
#   7  every helper read runs under the host lock (--locked = the caller already holds it, the gate), writes are
#      tmp + rename; live under a held lock is exit 4
RESV="$TMP/resv4"; fresh_resv; HL="$TMP/host4.lock"
R4() { DREAMTEAM_RESERVATIONS="$RESV" DREAMTEAM_HOST_LOCK="$HL" DREAMTEAM_HOST_LOCK_WAIT=1 bash "$RS" "$@"; }
out=$(R4 outstanding 2>&1); r=$?; [ "$r" -eq 0 ] && [ "$out" = "0 0" ] && pass "r4 item 1: a directory that never existed is 0 0, exit 0" || fail "missing dir: rc=$r out=[$out]"
R4 add 300 90 s-a morpheus >/dev/null; printf '400\n' > "$RESV/bad-1-1"
out=$(R4 outstanding 2>&1); r=$?; [ "$r" -ne 0 ] && [ -e "$RESV/bad-1-1" ] && pass "r4 item 1: a malformed file is a scan ERROR (exit $r), the file kept as evidence" || fail "malformed: rc=$r out=[$out] kept=$([ -e "$RESV/bad-1-1" ] && echo y || echo n)"
rm -f "$RESV/bad-1-1"; chmod 000 "$RESV"
out=$(R4 outstanding 2>&1); r=$?; chmod 700 "$RESV"
[ "$r" -ne 0 ] && pass "r4 item 1: an unreadable directory is a scan ERROR (exit $r), not 0 0" || fail "unreadable dir: rc=$r out=[$out]"
chmod 000 "$RESV"
FAKE_AVAIL=60000 FAKE_SWAP_USED=0 FAKE_PGREP_COUNT=1 DREAMTEAM_RESERVATIONS="$RESV" DREAMTEAM_HOST_LOCK="$HL" \
  run_gate "$MEM_GATE" '{"session_id":"s-a","tool_name":"Agent","tool_input":{"prompt":"x","subagent_type":"morpheus"}}'
chmod 700 "$RESV"
[ "$GRC" -eq 2 ] && grep -qi 'reservation' "$TMP/err" && pass "r4 item 1: the gate BLOCKS when the reservations cannot be read" || fail "gate on unreadable reservations: rc=$GRC $(head -1 "$TMP/err")"
fresh_resv; R4 add 300 90 s-a morpheus >/dev/null; f=$(ls "$RESV"/* | head -1)
R4 start s-a morpheus >/dev/null 2>&1; sed -i "s/^300 [0-9]*/300 $(( $(date +%s) - 1 ))/" "$f"
[ "$(R4 live)" = 300 ] && [ -e "$f" ] && pass "r4 item 2: a STARTED reservation past its expiry still counts (released by stop, not by time)" || fail "started past expiry: live=$(R4 live) exists=$([ -e "$f" ] && echo y || echo n)"
r=$(R4 stop s-a morpheus >/dev/null 2>&1; echo $?); [ "$r" -eq 0 ] && [ "$(R4 live)" = 0 ] && pass "r4 item 2: SubagentStop releases the started reservation (stop <session> <type>)" || fail "stop: rc=$r live=$(R4 live)"
r=$(R4 stop s-a morpheus >/dev/null 2>&1; echo $?); [ "$r" -eq 3 ] && pass "r4 item 2: a second stop finds nothing (exit 3)" || fail "second stop: rc=$r"
fresh_resv; R4 add 300 90 s-a morpheus >/dev/null; R4 add 300 90 s-a morpheus >/dev/null
r1=$(R4 start s-a morpheus >/dev/null 2>&1; echo $?); r2=$(R4 start s-a morpheus >/dev/null 2>&1; echo $?); r3=$(R4 start s-a morpheus >/dev/null 2>&1; echo $?)
[ "$r1$r2$r3" = "003" ] && [ "$(R4 live)" = 600 ] && pass "r4 item 3: two parallel same-type spawns: two starts mark two reservations, a third is exit 3; both still count (equal sizes per class, said in the script)" || fail "same-type pair: rc=$r1,$r2,$r3 live=$(R4 live)"
fresh_resv; R4 add 300 90 s-a morpheus >/dev/null; f=$(ls "$RESV"/* | head -1); sed -i "s/^300 [0-9]*/300 $(( $(date +%s) - 1 ))/" "$f"
[ "$(R4 live)" = 0 ] && [ ! -e "$f" ] && [ -e "$f.expired" ] && pass "r4 item 4: live prunes an expired UNSTARTED reservation to a tombstone (<file>.expired), not to nothing" || fail "tombstone: live=$(R4 live) file=$([ -e "$f" ] && echo y || echo n) tomb=$([ -e "$f.expired" ] && echo y || echo n)"
r=$(R4 start s-a morpheus >/dev/null 2>&1; echo $?)
[ "$r" -eq 5 ] && grep -q "s-a morpheus" "$RESV/../late-starts.log" && [ ! -e "$f.expired" ] && pass "r4 item 4: a late start is still recognised from the tombstone after the scan (exit 5, logged, tombstone consumed)" || fail "late start via tombstone: rc=$r tomb=$([ -e "$f.expired" ] && echo y || echo n) log=[$(tail -1 "$RESV/../late-starts.log" 2>/dev/null)]"
printf '{"hook_event_name":"SubagentStart"}' | R4 start-hook >/dev/null 2>&1
grep -q "no session_id or agent_type" "$RESV/../start-hook.log" 2>/dev/null && pass "r4 item 4: a start-hook without ids is logged, not silently skipped" || fail "start-hook without ids: log=[$(cat "$RESV/../start-hook.log" 2>/dev/null | tail -1)]"
fresh_resv; R4 add 300 90 s-a morpheus >/dev/null
[ -z "$(ls "$RESV" | grep '\.tmp$')" ] && [ "$(ls "$RESV" | wc -l)" -eq 1 ] && pass "r4 item 7: add leaves one complete file and no .tmp (tmp + rename)" || fail "add files: $(ls "$RESV" | tr '\n' ' ')"
flock "$HL" sleep 30 & HOLDER=$!; sleep 0.3
r=$(R4 live >/dev/null 2>&1; echo $?); [ "$r" -eq 4 ] && pass "r4 item 7: live under a held host lock is exit 4 (every read is serialized)" || fail "live with lock held: rc=$r"
out=$(R4 live --locked 2>&1); r=$?; [ "$r" -eq 0 ] && [ "$out" = 300 ] && pass "r4 item 7: live --locked (the caller holds the lock, as the gate does) reads without taking it again" || fail "live --locked: rc=$r out=[$out]"
pkill -P "$HOLDER" 2>/dev/null; kill "$HOLDER" 2>/dev/null; wait "$HOLDER" 2>/dev/null
# 2f) security review on 445fbf1e: a token field with a space (an Agent call's name as the type) would write a record
#     no scan can parse, and under item 1 that one file blocks the gate until an operator moves it. The token fields
#     are sanitised at add, start and stop alike ([A-Za-z0-9._:-], at most 128, else _), so the hook-side raw values
#     still match and a scan never meets a self-inflicted malformed record. Mutant: san returns its input (red here).
fresh_resv; f=$(R4 add 300 90 "s a/b" "my type!" 2>/dev/null)
out=$(R4 outstanding 2>&1); r=$?
[ "$r" -eq 0 ] && [ "$out" = "300 1" ] && grep -q "s_a_b my_type_ 0 " "$f" && pass "a token with spaces and punctuation is sanitised at add: the record parses (300 1)" || fail "sanitised add: rc=$r out=[$out] rec=[$(cat "$f" 2>/dev/null)]"
r=$(R4 start "s a/b" "my type!" >/dev/null 2>&1; echo $?); [ "$r" -eq 0 ] && pass "start with the same raw token matches the sanitised record" || fail "sanitised start: rc=$r"
r=$(R4 stop "s a/b" "my type!" >/dev/null 2>&1; echo $?); [ "$r" -eq 0 ] && [ "$(R4 live)" = 0 ] && pass "stop with the same raw token releases it" || fail "sanitised stop: rc=$r live=$(R4 live)"

# 3) Non-Agent tools pass through untouched (gate only guards Agent|Task).
FAKE_AVAIL=2000 \
  run_gate "$MEM_GATE" '{"tool_name":"Bash","tool_input":{"command":"ls"}}'
if [ "$GRC" -eq 0 ]; then
  pass "mem-gate passes through non-Agent tool (Bash) with exit 0 even at low RAM"
else
  fail "mem-gate should ignore non-Agent tools — got exit $GRC"
fi

# 4) BLOCK on the count cap even when RAM is fine (99 live >= cap 30).
FAKE_AVAIL=60000 FAKE_PGREP_COUNT=99 \
  run_gate "$MEM_GATE" '{"tool_name":"Agent","tool_input":{"prompt":"x"}}'
if [ "$GRC" -eq 2 ] && grep -qi 'cap' "$TMP/err"; then
  pass "mem-gate BLOCKS (exit 2) on count cap: 99 agents live >= cap 30, RAM fine"
else
  fail "mem-gate should block on count cap — got exit $GRC; stderr: $(head -1 "$TMP/err")"
fi

# ── local-model lane reserve (#37) ───────────────────────────────────────────
# Standalone fixtures (no .memory) → baked defaults (perAgent 400, host 6000,
# balloon 8000, floor 8000). avail=20000 is ABOVE the floor and leaves budget when
# the ollama lane is OFF, but the +9000 armed reserve zeroes it → a matched pair
# where ONLY .local.enabled flips the decision (proves the block isn't vacuous).
LOCAL_OFF="$TMP/local-off.json"; printf '%s' '{"local":{"enabled":false,"reserveMB":9000}}' > "$LOCAL_OFF"
LOCAL_ON="$TMP/local-on.json";   printf '%s' '{"local":{"enabled":true,"reserveMB":9000}}'  > "$LOCAL_ON"

# 4b) lane OFF at avail 20000 → ALLOW (reserve not applied)
DREAMTEAM_CONFIG="$LOCAL_OFF" FAKE_AVAIL=20000 FAKE_PGREP_COUNT=1 \
  run_gate "$MEM_GATE" '{"tool_name":"Agent","tool_input":{"prompt":"x"}}'
if [ "$GRC" -eq 0 ]; then
  pass "mem-gate ALLOWS (exit 0) at avail 20000MiB when the ollama lane is OFF (no reserve)"
else
  fail "lane-off control should allow — got exit $GRC; stderr: $(head -1 "$TMP/err")"
fi

# 4c) lane ARMED at the SAME 20000 → BLOCK, and the message names local_reserve
DREAMTEAM_CONFIG="$LOCAL_ON" FAKE_AVAIL=20000 FAKE_PGREP_COUNT=1 \
  run_gate "$MEM_GATE" '{"tool_name":"Agent","tool_input":{"prompt":"x"}}'
if [ "$GRC" -eq 2 ] && grep -qi 'no budget' "$TMP/err" && grep -qi 'local_reserve' "$TMP/err"; then
  pass "mem-gate BLOCKS (exit 2, msg shows local_reserve) at 20000MiB when the lane is ARMED (#37, non-vacuous vs 4b)"
else
  fail "lane-armed should block w/ local_reserve note — got exit $GRC; stderr: $(head -2 "$TMP/err")"
fi

# 4d) armed is a SUBTRACTION, not a kill-switch — ample RAM (40000) still admits
DREAMTEAM_CONFIG="$LOCAL_ON" FAKE_AVAIL=40000 FAKE_PGREP_COUNT=1 \
  run_gate "$MEM_GATE" '{"tool_name":"Agent","tool_input":{"prompt":"x"}}'
if [ "$GRC" -eq 0 ]; then
  pass "mem-gate ALLOWS (exit 0) lane-armed at 40000MiB — reserve subtracts headroom, doesn't hard-block"
else
  fail "lane-armed w/ ample RAM should allow — got exit $GRC; stderr: $(head -1 "$TMP/err")"
fi

# ── per-session sub-agent cap (memory.maxPerSession; the lead, 2026-12-19: 1 on the fleet host) ───────────────────────────
# A session's sub-agents = max(its teammate processes, its STARTED reservations) + its UNSTARTED reservations. The
# processes are read from a fake proc root (DREAMTEAM_PROC_ROOT): `--parent-session-id <id>` as two arguments, the
# form Claude Code starts a teammate with. RAM is plentiful throughout, so only the cap can block.
SC_PROC="$TMP/sc-proc"; SC_RESV="$TMP/sc-resv"; SC_ME=11111111-aaaa-4aaa-8aaa-111111111111; SC_OTHER=22222222-bbbb-4bbb-8bbb-222222222222
SC_CAP1="$TMP/sc-cap1.json"; printf '%s' '{"memory":{"maxPerSession":1}}' > "$SC_CAP1"
SC_CAP2="$TMP/sc-cap2.json"; printf '%s' '{"memory":{"maxPerSession":2}}' > "$SC_CAP2"
SC_BAD="$TMP/sc-bad.json";   printf '%s' '{"memory":{"maxPerSession":"1"}}' > "$SC_BAD"
sc_reset() { rm -rf "$SC_PROC" "$SC_RESV" "$TMP/released-ids" "$TMP/sessions"; mkdir -p "$SC_PROC/1"; printf 'init\0' > "$SC_PROC/1/cmdline"; }
sc_proc() {   # sc_proc <pid> <arg>…: a fake process with that argument list
  mkdir -p "$SC_PROC/$1"; local p=$1; shift; printf '%s\0' "$@" > "$SC_PROC/$p/cmdline"
}
sc_gate() {   # sc_gate <config> [session]: the gate for an Agent call of that session
  local in; in=$(jq -nc --arg s "${2-$SC_ME}" '{tool_name:"Agent", tool_input:{prompt:"x"}} + (if $s == "" then {} else {session_id:$s} end)')
  GRC=0; printf '%s' "$in" | DREAMTEAM_CONFIG="$1" DREAMTEAM_PROC_ROOT="$SC_PROC" DREAMTEAM_RESERVATIONS="$SC_RESV" \
    FAKE_AVAIL=60000 FAKE_SWAP_USED=0 FAKE_PGREP_COUNT=1 bash "$MEM_GATE" >"$TMP/gate.out" 2>"$TMP/err" || GRC=$?
}
SC_CLI=(/x/claude/versions/2.1.346 --agent-id luna-x@team --agent-name luna-x --team-name team --parent-session-id)
sc_reset; sc_gate "$SC_CAP1"
[ "$GRC" -eq 0 ] && pass "session cap 1: no sub-agent of this session yet → ALLOW" || fail "session cap 1, none: exit $GRC; $(head -1 "$TMP/err")"
sc_reset; sc_proc 4100 "${SC_CLI[@]}" "$SC_ME"; sc_gate "$SC_CAP1"
if [ "$GRC" -eq 2 ] && grep -q 'per-session' "$TMP/err" && grep -q '1 teammate process' "$TMP/err"; then
  pass "session cap 1: one teammate process of this session → BLOCK, naming the per-session cap and the count"
else fail "session cap 1, one teammate: exit $GRC; $(head -2 "$TMP/err")"; fi
sc_reset; sc_proc 4100 "${SC_CLI[@]}" "$SC_OTHER"; sc_gate "$SC_CAP1"
[ "$GRC" -eq 0 ] && pass "session cap 1: a teammate of ANOTHER session does not count (control: same fixture, other id)" || fail "session cap, other session's teammate: exit $GRC; $(head -1 "$TMP/err")"
sc_reset; sc_proc 4100 /x/claude --note "--parent-session-id $SC_ME"; sc_proc 4101 /x/claude "--parent-session-id=$SC_ME"; sc_proc 4102 /x/claude --resume "$SC_ME"
sc_proc 4103 /x/claude --parent-session-id "${SC_ME}0"; sc_gate "$SC_CAP1"
[ "$GRC" -eq 0 ] && pass "session cap 1: the id in one argument, after another flag, or as a prefix of a longer id does not count" || fail "session cap, look-alike args: exit $GRC; $(head -1 "$TMP/err")"
sc_reset; DREAMTEAM_RESERVATIONS="$SC_RESV" bash "$ROOT/scripts/reservation.sh" add 400 90 "$SC_ME" luna >/dev/null; sc_gate "$SC_CAP1"
if [ "$GRC" -eq 2 ] && grep -q '1 unstarted' "$TMP/err"; then pass "session cap 1: an UNSTARTED reservation of this session (a spawn in flight) → BLOCK"
else fail "session cap, unstarted reservation: exit $GRC; $(head -2 "$TMP/err")"; fi
sc_reset; DREAMTEAM_RESERVATIONS="$SC_RESV" bash "$ROOT/scripts/reservation.sh" add 400 90 "$SC_ME" luna >/dev/null
DREAMTEAM_RESERVATIONS="$SC_RESV" bash "$ROOT/scripts/reservation.sh" start "$SC_ME" luna >/dev/null 2>&1; sc_gate "$SC_CAP1"
if [ "$GRC" -eq 2 ] && grep -q '1 started' "$TMP/err"; then pass "session cap 1: a STARTED reservation with no process (an in-process sub-agent) → BLOCK"
else fail "session cap, started reservation: exit $GRC; $(head -2 "$TMP/err")"; fi
sc_proc 4100 "${SC_CLI[@]}" "$SC_ME"; sc_gate "$SC_CAP2"
# xreview r1 F2: max(processes, started) is no upper bound: a teammate with no reservation beside a DIFFERENT in-process
# sub-agent with a started one are two, and max says 1. The count is the sum; a teammate WITH its own started reservation
# then counts twice, an over-count (fail closed) that changes nothing at cap 1
if [ "$GRC" -eq 2 ] && grep -q 'already has 2 sub-agent' "$TMP/err"; then pass "session cap 2: a teammate process beside a started reservation counts as two (the sum, an upper bound) → BLOCK"
else fail "session cap 2, process + a started reservation: exit $GRC; $(head -1 "$TMP/err")"; fi
sc_reset; DREAMTEAM_RESERVATIONS="$SC_RESV" bash "$ROOT/scripts/reservation.sh" add 400 90 "$SC_OTHER" luna >/dev/null; sc_gate "$SC_CAP1"
[ "$GRC" -eq 0 ] && pass "session cap 1: another session's reservation does not count" || fail "session cap, other session's reservation: exit $GRC; $(head -1 "$TMP/err")"
sc_reset; sc_proc 4100 "${SC_CLI[@]}" "$SC_ME"; sc_proc 4101 "${SC_CLI[@]}" "$SC_ME"; sc_gate "$CONFIG"
[ "$GRC" -eq 0 ] && pass "no maxPerSession (the base config): two teammates of this session do not block (the cap is off)" || fail "cap off: exit $GRC; $(head -1 "$TMP/err")"
sc_reset; sc_gate "$SC_CAP1" ""
if [ "$GRC" -eq 2 ] && grep -q 'session id' "$TMP/err"; then pass "session cap on, no session_id in the hook input → BLOCK (cannot be counted, fail closed)"
else fail "session cap, no session id: exit $GRC; $(head -2 "$TMP/err")"; fi
sc_reset; sc_gate "$SC_CAP1" 'a b/c'
[ "$GRC" -eq 2 ] && pass "session cap on, a session id that is not a plain token → BLOCK" || fail "session cap, odd session id: exit $GRC"
sc_reset; rm -rf "$SC_PROC"; sc_gate "$SC_CAP1"
if [ "$GRC" -eq 2 ] && grep -q 'cannot count' "$TMP/err"; then pass "session cap on, a proc root that cannot be read → BLOCK (an unread table is never zero)"
else fail "session cap, unreadable proc root: exit $GRC; $(head -2 "$TMP/err")"; fi
sc_reset; sc_gate "$SC_BAD"
[ "$GRC" -eq 2 ] && grep -q 'maxPerSession' "$TMP/err" && pass "maxPerSession \"1\" (a string) is an invalid config → BLOCK" || fail "bad maxPerSession: exit $GRC; $(head -1 "$TMP/err")"
sc_reset; r=$(DREAMTEAM_RESERVATIONS="$SC_RESV" bash "$ROOT/scripts/reservation.sh" session "$SC_ME"); [ "$r" = "0 0" ] && pass "reservation.sh session: an empty ledger is \"0 0\"" || fail "reservation session empty: '$r'"
# xreview r1 (#529). F1: one process whose cmdline cannot be read (EACCES) is not proof it is gone: the count is unread
sc_reset; sc_proc 4100 "${SC_CLI[@]}" "$SC_ME"; chmod 000 "$SC_PROC/4100/cmdline"; sc_gate "$SC_CAP1"; chmod 644 "$SC_PROC/4100/cmdline"
if [ "$GRC" -eq 2 ] && grep -q 'cannot count' "$TMP/err" && grep -q 'cannot read 4100/cmdline' "$TMP/err"; then pass "session cap 1: one process whose cmdline cannot be read (EACCES) → BLOCK (never skipped as gone)"
else fail "session cap, unreadable cmdline: exit $GRC; $(head -2 "$TMP/err")"; fi
sc_reset; mkdir -p "$SC_PROC/4200"; sc_gate "$SC_CAP1"
[ "$GRC" -eq 0 ] && pass "session cap 1: a process that ended between the listing and the read (no cmdline) is skipped (control)" || fail "session cap, vanished process: exit $GRC; $(head -1 "$TMP/err")"
# a blocked cap decision writes no reservation
sc_reset; sc_proc 4100 "${SC_CLI[@]}" "$SC_ME"; sc_gate "$SC_CAP1"; r=$(DREAMTEAM_RESERVATIONS="$SC_RESV" bash "$ROOT/scripts/reservation.sh" session "$SC_ME" 2>/dev/null)
[ "$GRC" -eq 2 ] && [ "$r" = "0 0" ] && pass "session cap 1: a blocked spawn writes no reservation" || fail "session cap block wrote a reservation: exit $GRC, '$r'"
# F3: the session id is checked on the hook's JSON value itself: a number, a boolean, or a string with a newline blocks
sc_raw() { GRC=0; printf '%s' "$2" | DREAMTEAM_CONFIG="$1" DREAMTEAM_PROC_ROOT="$SC_PROC" DREAMTEAM_RESERVATIONS="$SC_RESV" \
    FAKE_AVAIL=60000 FAKE_SWAP_USED=0 FAKE_PGREP_COUNT=1 bash "$MEM_GATE" >"$TMP/gate.out" 2>"$TMP/err" || GRC=$?; }
for v in 123 true '"abc\n"'; do
  sc_reset; sc_raw "$SC_CAP1" '{"tool_name":"Agent","tool_input":{"prompt":"x"},"session_id":'"$v"'}'
  if [ "$GRC" -eq 2 ] && grep -q 'not a plain token' "$TMP/err"; then pass "session cap on, session_id $v in the hook JSON → BLOCK (checked before any text step)"
  else fail "session cap, session_id $v: exit $GRC; $(head -1 "$TMP/err")"; fi
done
# F6: a reservation file is exactly one record line: a second line (even a valid record of this session) or trailing
# garbage is malformed, and an unread ledger blocks
for extra in "400 9999999999 $SC_ME luna 0 - -" "garbage"; do
  sc_reset; f=$(DREAMTEAM_RESERVATIONS="$SC_RESV" bash "$ROOT/scripts/reservation.sh" add 400 90 "$SC_OTHER" luna); printf '%s\n' "$extra" >> "$f"
  r=$(DREAMTEAM_RESERVATIONS="$SC_RESV" bash "$ROOT/scripts/reservation.sh" session "$SC_ME" 2>"$TMP/rerr"); rc=$?
  [ "$rc" -eq 1 ] && grep -q 'malformed' "$TMP/rerr" && pass "reservation.sh session: a record file with a second line ($extra) is malformed (exit 1)" || fail "reservation session, second line '$extra': rc $rc '$r'"
  sc_gate "$SC_CAP1"
  [ "$GRC" -eq 2 ] && pass "session cap 1: a reservation file with a second line ($extra) → BLOCK" || fail "session cap, second record line '$extra': exit $GRC; $(head -1 "$TMP/err")"
done
# xreview r2 (#529) #1: a LATE start (its unstarted reservation expired before SubagentStart) must leave a STARTED record
# for its session, type and agent that counts, in `session` and in the MB sums, until its SubagentStop releases it; it
# is still logged as a late start and the start hook still exits 0. Two ways in: the record expired but not yet
# tombstoned (start prunes it), and already tombstoned by a scan. Then a second Agent call at cap 1 must BLOCK.
SC_RS="$ROOT/scripts/reservation.sh"
SCR() { DREAMTEAM_RESERVATIONS="$SC_RESV" bash "$SC_RS" "$@"; }
for how in expired tombstoned; do
  sc_reset; rm -f "$TMP/late-starts.log"; f=$(SCR add 400 90 "$SC_ME" luna --id cccccccccccccccccccccccccccccccc); sed -i "s/^400 [0-9]*/400 $(( $(date +%s) - 1 ))/" "$f"
  [ "$how" = tombstoned ] && SCR live >/dev/null 2>&1
  printf '{"hook_event_name":"SubagentStart","session_id":"%s","agent_type":"luna","agent_id":"ag-late"}' "$SC_ME" | SCR start-hook >/dev/null 2>&1; hrc=$?
  ses=$(SCR session "$SC_ME" 2>/dev/null); mb=$(SCR live 2>/dev/null)
  sc_gate "$SC_CAP1"
  if [ "$hrc" -eq 0 ] && grep -q "late start: $SC_ME luna id cccccccccccccccccccccccccccccccc agent ag-late" "$SC_RESV/../late-starts.log" 2>/dev/null \
     && [ "$ses" = "1 0" ] && [ "$mb" = 400 ] && [ "$GRC" -eq 2 ] && grep -q '1 started' "$TMP/err"; then
    pass "session cap 1: a late start ($how reservation) leaves a started record (session 1 0, 400 MB counted), logged; a second Agent call → BLOCK"
  else fail "session cap, late start ($how): hook rc $hrc, session '$ses', live '$mb', gate exit $GRC; $(head -1 "$TMP/err"); files=[$(ls "$SC_RESV" | tr '\n' ' ')]"; fi
  # its SubagentStop (no transcript: released by agent_id) releases it, and the next call is admitted
  printf '{"hook_event_name":"SubagentStop","session_id":"%s","agent_type":"luna","agent_id":"ag-late"}' "$SC_ME" | SCR stop-hook >/dev/null 2>&1
  ses=$(SCR session "$SC_ME" 2>/dev/null); sc_gate "$SC_CAP1"
  [ "$ses" = "0 0" ] && [ "$GRC" -eq 0 ] && pass "session cap 1: the late start's SubagentStop releases its record → ALLOW ($how)" || fail "session cap, late start released ($how): session '$ses', gate exit $GRC; $(head -1 "$TMP/err")"
done
# the late record is the tombstone's own: a start that dies after writing it and is replayed does not count it twice
sc_reset; f=$(SCR add 400 90 "$SC_ME" luna); sed -i "s/^400 [0-9]*/400 $(( $(date +%s) - 1 ))/" "$f"; SCR live >/dev/null 2>&1
cp "$f.expired" "$TMP/tomb.keep"; SCR start "$SC_ME" luna --agent ag-1 >/dev/null 2>&1; r1=$?; cp "$TMP/tomb.keep" "$f.expired"
SCR start "$SC_ME" luna --agent ag-1 >/dev/null 2>&1; r2=$?; ses=$(SCR session "$SC_ME" 2>/dev/null)
[ "$r1$r2" = 55 ] && [ "$ses" = "1 0" ] && [ ! -e "$f.expired" ] && pass "reservation.sh start: a late start replayed over its restored tombstone still leaves ONE started record (exit 5 twice)" \
  || fail "late start replayed: rc $r1,$r2 session '$ses' files=[$(ls "$SC_RESV" | tr '\n' ' ')]"
# #2: a cmdline longer than the scanner's old 1 MiB read: ten 120000-byte arguments, then the flag and this session's id.
# The whole list is read (the reviewer's fixture counts 1 → BLOCK); one past the hard bound (16 MiB) is exit 1, naming
# the pid, never a silent zero
big=$(head -c 120000 /dev/zero | tr '\0' a)
sc_reset; sc_proc 4100 /x/claude "$big" "$big" "$big" "$big" "$big" "$big" "$big" "$big" "$big" "$big" --parent-session-id "$SC_ME"
n=$(DREAMTEAM_PROC_ROOT="$SC_PROC" python3 -I "$ROOT/scripts/lib/session_children.py" "$SC_ME" 2>/dev/null); sc_gate "$SC_CAP1"
[ "$n" = 1 ] && [ "$GRC" -eq 2 ] && grep -q '1 teammate process' "$TMP/err" && pass "session cap 1: a 1.2 MB argument list with the flag at its end is read whole (count 1) → BLOCK" \
  || fail "session cap, 1.2 MB cmdline: scanner '$n', gate exit $GRC; $(head -1 "$TMP/err")"
sc_reset; mkdir -p "$SC_PROC/4300"; { head -c $(( 16 * 1024 * 1024 )) /dev/zero | tr '\0' a; printf '\0--parent-session-id\0%s\0' "$SC_ME"; } > "$SC_PROC/4300/cmdline"
DREAMTEAM_PROC_ROOT="$SC_PROC" python3 -I "$ROOT/scripts/lib/session_children.py" "$SC_ME" >"$TMP/sco" 2>"$TMP/sce"; src=$?; sc_gate "$SC_CAP1"
[ "$src" -eq 1 ] && [ ! -s "$TMP/sco" ] && grep -q '4300' "$TMP/sce" && [ "$GRC" -eq 2 ] && grep -q 'cannot count' "$TMP/err" \
  && pass "session cap 1: an argument list past the 16 MiB bound is exit 1 naming the pid (no number) → BLOCK" \
  || fail "session cap, over-bound cmdline: scanner rc $src out '$(cat "$TMP/sco")' err '$(head -c 120 "$TMP/sce")', gate exit $GRC; $(head -1 "$TMP/err")"
sc_reset; rm -rf "$SC_PROC/4300"; sc_proc 4100 /x/claude "$big" "$big" --parent-session-id "$SC_OTHER"; sc_gate "$SC_CAP1"
[ "$GRC" -eq 0 ] && pass "session cap 1: a long argument list of ANOTHER session does not count (control)" || fail "session cap, long cmdline other session: exit $GRC; $(head -1 "$TMP/err")"
unset FAKE_AVAIL FAKE_SWAP_USED FAKE_PGREP_COUNT

echo "── reuse-gate.sh (reuse-before-spawn gate) ──────────────────────"

# Point ROOT at the repo so reuse-gate can find scripts/idle-agents.sh; feed the
# fixture team dir. Config (real) has reuse.enforce=true, so the gate is armed.
export CLAUDE_PLUGIN_ROOT="$ROOT" DREAMTEAM_TEAMS_DIR="$TMP/teams" DREAMTEAM_CONFIG="$CONFIG"

# 5) ALLOW when the prompt carries the conscious override FRESH-SPAWN (even with a
#    reusable teammate present — override short-circuits before the oracle).
run_gate "$REUSE_GATE" '{"tool_name":"Agent","tool_input":{"prompt":"do work FRESH-SPAWN: independent parallel task","team_name":"faketeam"}}'
if [ "$GRC" -eq 0 ]; then
  pass "reuse-gate ALLOWS (exit 0) on FRESH-SPAWN override"
else
  fail "reuse-gate should allow FRESH-SPAWN — got exit $GRC; stderr: $(head -1 "$TMP/err")"
fi

# 6) ALLOW when there is no team_name (nothing to reuse from — SendMessage needs a teammate).
run_gate "$REUSE_GATE" '{"tool_name":"Agent","tool_input":{"prompt":"do work"}}'
if [ "$GRC" -eq 0 ]; then
  pass "reuse-gate ALLOWS (exit 0) when no team_name is present"
else
  fail "reuse-gate should allow with no team — got exit $GRC; stderr: $(head -1 "$TMP/err")"
fi

# 7) Non-Agent tools pass through untouched.
run_gate "$REUSE_GATE" '{"tool_name":"Bash","tool_input":{"command":"ls"}}'
if [ "$GRC" -eq 0 ]; then
  pass "reuse-gate passes through non-Agent tool (Bash) with exit 0"
else
  fail "reuse-gate should ignore non-Agent tools — got exit $GRC"
fi

# 8) BLOCK when a reusable idle teammate exists. Liveness of the fixture member is
#    simulated through the pgrep seam (FAKE_ALIVE_MATCH matches its agentId) — the
#    same oracle idle-agents.sh consults; no real process is fabricated.
FAKE_ALIVE_MATCH="fakeagent001" \
  run_gate "$REUSE_GATE" '{"tool_name":"Agent","tool_input":{"prompt":"pick up the dashboard-data work","team_name":"faketeam"}}'
if [ "$GRC" -eq 2 ] && grep -qi 'REUSE GATE' "$TMP/err"; then
  pass "reuse-gate BLOCKS (exit 2 + reuse message) when a live idle teammate can take the task"
else
  fail "reuse-gate should block when a reusable idle agent exists — got exit $GRC; stderr: $(head -1 "$TMP/err")"
fi

echo "─────────────────────────────────────────────────────────────────"
echo "── per-host overlay (config.<host>.json deep-merged over config.json; Sen 2026-11-17) ──"
# A fixture root: the real config.json plus a familiar overlay with the accepted floors. katana has none.
OV="$TMP/ovroot"; mkdir -p "$OV"; cp "$ROOT/config.json" "$OV/config.json"
cat > "$OV/config.familiar.json" <<'J'
{"memory":{"minAvailableMB":3000,"minSwapFreeMB":2048,"perAgentMB":750,"hostReserveMB":2048}}
J
# 7000 MiB available, 8.7 GB swap free: the base floor (8000) blocks; familiar's overlay admits one (2048 host + 4000
# balloon + 750 = 6798 needed; at its 6700 idle the BUDGET, not the 3000 floor, is what binds)
DREAMTEAM_CONFIG="$OV/config.json" DREAMTEAM_HOST=familiar FAKE_AVAIL=7000 FAKE_SWAP_FREE=8700 FAKE_PGREP_COUNT=1 \
  run_gate "$MEM_GATE" '{"tool_name":"Agent","tool_input":{"prompt":"x"}}'
[ "$GRC" -eq 0 ] && pass "overlay: familiar at 7000 MiB is ADMITTED under config.familiar.json" || fail "overlay familiar: exit $GRC $(head -2 "$TMP/err")"
DREAMTEAM_CONFIG="$OV/config.json" DREAMTEAM_HOST=katana FAKE_AVAIL=7000 FAKE_SWAP_FREE=8700 FAKE_PGREP_COUNT=1 \
  run_gate "$MEM_GATE" '{"tool_name":"Agent","tool_input":{"prompt":"x"}}'
[ "$GRC" -eq 2 ] && grep -q '< 8000MiB floor' "$TMP/err" && pass "overlay: katana (no overlay) keeps the base verdict: blocked under the 8000 floor" || fail "no overlay changed katana: exit $GRC $(head -1 "$TMP/err")"
# the swap floor is the overlay's: familiar with RAM to spare but swap nearly gone is blocked; katana (default 0) is not
DREAMTEAM_CONFIG="$OV/config.json" DREAMTEAM_HOST=familiar FAKE_AVAIL=12000 FAKE_SWAP_FREE=900 FAKE_PGREP_COUNT=1 \
  run_gate "$MEM_GATE" '{"tool_name":"Agent","tool_input":{"prompt":"x"}}'
[ "$GRC" -eq 2 ] && grep -q 'swap free' "$TMP/err" && pass "overlay: familiar with 900 MiB swap free is blocked (minSwapFreeMB 2048)" || fail "swap floor: exit $GRC $(head -1 "$TMP/err")"
DREAMTEAM_CONFIG="$OV/config.json" DREAMTEAM_HOST=katana FAKE_AVAIL=20000 FAKE_SWAP_FREE=900 FAKE_PGREP_COUNT=1 \
  run_gate "$MEM_GATE" '{"tool_name":"Agent","tool_input":{"prompt":"x"}}'
[ "$GRC" -eq 0 ] && pass "overlay: katana has no swap floor (default 0), so the same swap does not block it" || fail "katana swap: exit $GRC $(head -1 "$TMP/err")"
# a deep merge, not a replacement: the overlay's .memory keeps the base's other keys (balloonReserveMB 4000 stays)
DREAMTEAM_CONFIG="$OV/config.json" DREAMTEAM_HOST=familiar FAKE_AVAIL=6700 FAKE_SWAP_FREE=8700 FAKE_PGREP_COUNT=1 \
  run_gate "$MEM_GATE" '{"tool_name":"Agent","tool_input":{"prompt":"x"}}'
[ "$GRC" -eq 2 ] && grep -q 'no budget for another agent (need 750+4000MiB' "$TMP/err" && pass "overlay: familiar at its 6700 idle is blocked by the BUDGET (2048+4000+750 = 6798), not the 3000 floor" || fail "6700 budget: exit $GRC $(head -1 "$TMP/err")"
DREAMTEAM_CONFIG="$OV/config.json" DREAMTEAM_HOST=familiar FAKE_AVAIL=4000 FAKE_SWAP_FREE=8700 FAKE_PGREP_COUNT=1 \
  run_gate "$MEM_GATE" '{"tool_name":"Agent","tool_input":{"prompt":"x"}}'
[ "$GRC" -eq 2 ] && grep -q 'balloon_reserve=4000' "$TMP/err" && grep -q 'per_agent=750' "$TMP/err" && grep -q 'host_reserve=2048' "$TMP/err" \
  && pass "overlay: deep merge (per_agent 750 and host_reserve 2048 from the overlay, balloon 4000 kept from the base)" || fail "deep merge: $(sed -n 3p "$TMP/err")"
# a broken overlay is ignored for the STRICTER base, never half-read
printf '{"memory":' > "$OV/config.broken.json"
DREAMTEAM_CONFIG="$OV/config.json" DREAMTEAM_HOST=broken FAKE_AVAIL=6700 FAKE_SWAP_FREE=8700 FAKE_PGREP_COUNT=1 \
  run_gate "$MEM_GATE" '{"tool_name":"Agent","tool_input":{"prompt":"x"}}'
[ "$GRC" -eq 2 ] && grep -q "config.broken.json exists but is not one readable JSON object" "$TMP/err" && pass "overlay: an unreadable overlay BLOCKS (its floors may be the only ones), never a fall-back or a half-read" || fail "broken overlay: exit $GRC $(head -1 "$TMP/err")"

# xreview #230 r1: what the gate must never admit on
g(){ GRC=0; printf '%s' '{"tool_name":"Agent","tool_input":{"prompt":"x"}}' | env "$@" FAKE_PGREP_COUNT=1 bash "$MEM_GATE" 2>"$TMP/err" || GRC=$?; }
g DREAMTEAM_CONFIG="$OV/config.json" DREAMTEAM_HOST=fami_liar FAKE_AVAIL=7000 FAKE_SWAP_FREE=8700
[ "$GRC" -eq 2 ] && grep -q '< 8000MiB floor' "$TMP/err" && pass "host: 'fami_liar' is invalid and never cleaned into 'familiar' (base floor applies)" || fail "host normalize: exit $GRC $(head -1 "$TMP/err")"
printf '%s\n%s\n' '{"memory":{"minAvailableMB":100}}' '{"memory":{"minAvailableMB":100}}' > "$OV/config.twodoc.json"
g DREAMTEAM_CONFIG="$OV/config.json" DREAMTEAM_HOST=twodoc FAKE_AVAIL=7000 FAKE_SWAP_FREE=8700
[ "$GRC" -eq 2 ] && grep -q "config.twodoc.json exists but is not one readable JSON object" "$TMP/err" && pass "overlay: a file with two JSON documents is not one object → blocks" || fail "two docs: exit $GRC $(head -1 "$TMP/err")"
for c in 'minAvailableMB|"bad"' 'minAvailableMB|-5' 'hostReserveMB|-9000' 'perAgentMB|0' 'minSwapFreeMB|"2e3"' 'minSwapFreeMB|2048.5' 'minAvailableMB|99999999999'; do
  k=${c%%|*}; v=${c#*|}; printf '{"memory":{"%s":%s}}\n' "$k" "$v" > "$OV/config.badnum.json"
  g DREAMTEAM_CONFIG="$OV/config.json" DREAMTEAM_HOST=badnum FAKE_AVAIL=30000 FAKE_SWAP_FREE=8700
  [ "$GRC" -eq 2 ] && grep -qi "memory.$k" "$TMP/err" && pass "invalid number blocks (exit 2, names it): $k=$v" || fail "invalid $k=$v: exit $GRC $(head -1 "$TMP/err")"
done
# xreview #230 r2: a present false/null/"" is invalid, never "absent → default 0"; a boolean has its own reader
for v in false null '""' '"3000"'; do
  printf '{"memory":{"minSwapFreeMB":%s}}\n' "$v" > "$OV/config.badnum.json"
  g DREAMTEAM_CONFIG="$OV/config.json" DREAMTEAM_HOST=badnum FAKE_AVAIL=30000 FAKE_SWAP_FREE=8700
  [ "$GRC" -eq 2 ] && grep -q "memory.minSwapFreeMB is '$v'" "$TMP/err" && pass "a present $v is invalid (exit 2), not the default 0" || fail "present $v: exit $GRC $(head -1 "$TMP/err")"
done
for v in true false; do
  printf '{"memory":{"scopeToDreamteam":%s}}\n' "$v" > "$OV/config.scope.json"
  g DREAMTEAM_CONFIG="$OV/config.json" DREAMTEAM_HOST=scope DREAMTEAM_STATE="$TMP/nostate" FAKE_AVAIL=1000 FAKE_SWAP_FREE=8700
  if [ $v = true ]; then [ "$GRC" -eq 0 ] && [ ! -s "$TMP/err" ] && pass "scopeToDreamteam true with no active team: the gate stands aside (exit 0, no message)" || fail "scope true: exit $GRC $(head -1 "$TMP/err")"
  else [ "$GRC" -eq 2 ] && grep -q '< 8000MiB floor' "$TMP/err" && pass "scopeToDreamteam false: the gate judges (blocks at 1000 MiB)" || fail "scope false: exit $GRC $(head -1 "$TMP/err")"; fi
done
printf '{"memory":{"scopeToDreamteam":"yes"}}\n' > "$OV/config.scope.json"
g DREAMTEAM_CONFIG="$OV/config.json" DREAMTEAM_HOST=scope FAKE_AVAIL=30000 FAKE_SWAP_FREE=8700
[ "$GRC" -eq 2 ] && grep -q 'not true/false' "$TMP/err" && pass "scopeToDreamteam 'yes' is invalid (exit 2)" || fail "scope yes: exit $GRC"
for v in '"1e4"' 9000.5 -1 99999999999; do
  printf '{"local":{"enabled":true,"reserveMB":%s}}\n' "$v" > "$OV/config.local.json"
  g DREAMTEAM_CONFIG="$OV/config.json" DREAMTEAM_HOST=local FAKE_AVAIL=30000 FAKE_SWAP_FREE=8700
  [ "$GRC" -eq 2 ] && grep -q 'local.reserveMB' "$TMP/err" && pass "local.reserveMB $v with the lane armed is invalid (exit 2)" || fail "local reserve $v: exit $GRC $(head -1 "$TMP/err")"
done
printf '{"memory":{"minSwapFreeMB":2048}}\n' > "$OV/config.swapread.json"
g DREAMTEAM_CONFIG="$OV/config.json" DREAMTEAM_HOST=swapread FAKE_AVAIL=30000 FAKE_SWAP_FREE=junk
[ "$GRC" -eq 2 ] && grep -q 'no readable swap free' "$TMP/err" && pass "an unreadable swap measurement under a swap floor blocks" || fail "swap read: exit $GRC $(head -1 "$TMP/err")"
g DREAMTEAM_CONFIG="$OV/config.json" DREAMTEAM_HOST=katana FAKE_AVAIL=junk FAKE_SWAP_FREE=8700
[ "$GRC" -eq 2 ] && grep -q 'no readable available memory' "$TMP/err" && pass "an unreadable MemAvailable blocks (never a comparison error that falls through)" || fail "avail read: exit $GRC"
mkdir -p "$TMP/nolib/scripts"; cp "$MEM_GATE" "$TMP/nolib/scripts/mem-gate.sh"
GRC=0; printf '%s' '{"tool_name":"Agent"}' | FAKE_AVAIL=30000 bash "$TMP/nolib/scripts/mem-gate.sh" 2>"$TMP/err" || GRC=$?
[ "$GRC" -eq 2 ] && grep -q 'did not load' "$TMP/err" && pass "the overlay helper missing → block (exit 2), not empty settings" || fail "nolib: exit $GRC $(head -1 "$TMP/err")"

# lane-check.sh: the lane-start floor (familiar 6800/4096; no overlay = no floor)
printf '%s\n' '{"lane":{"minAvailableMB":6800,"minSwapFreeMB":4096}}' > "$OV/config.familiar.json"
o=$(DREAMTEAM_CONFIG="$OV/config.json" DREAMTEAM_HOST=familiar FAKE_AVAIL=6700 FAKE_SWAP_FREE=8700 bash "$ROOT/scripts/lane-check.sh"); rc=$?
[ $rc = 1 ] && [[ "$o" == "lane-check held: 6700 MiB available < 6800 (familiar)" ]] && pass "lane-check: familiar at 6700 is held under 6800" || fail "lane-check familiar: $rc '$o'"
o=$(DREAMTEAM_CONFIG="$OV/config.json" DREAMTEAM_HOST=familiar FAKE_AVAIL=9000 FAKE_SWAP_FREE=3000 bash "$ROOT/scripts/lane-check.sh"); rc=$?
[ $rc = 1 ] && [[ "$o" == *"3000 MiB swap free < 4096"* ]] && pass "lane-check: familiar with 3000 swap free is held under 4096" || fail "lane-check swap: $rc '$o'"
o=$(DREAMTEAM_CONFIG="$OV/config.json" DREAMTEAM_HOST=katana FAKE_AVAIL=1000 FAKE_SWAP_FREE=0 bash "$ROOT/scripts/lane-check.sh"); rc=$?
[ $rc = 0 ] && pass "lane-check: katana (no overlay) is never held" || fail "lane-check katana: $rc '$o'"
printf '%s\n' '{"lane":{"minAvailableMB":"6800MB"}}' > "$OV/config.badlane.json"
o=$(DREAMTEAM_CONFIG="$OV/config.json" DREAMTEAM_HOST=badlane FAKE_AVAIL=30000 FAKE_SWAP_FREE=8700 bash "$ROOT/scripts/lane-check.sh"); rc=$?
[ $rc = 1 ] && [[ "$o" == *"lane.minAvailableMB is '\"6800MB\"', not an integer"* ]] && pass "lane-check: an invalid floor is held, never 'no floor'" || fail "lane-check badlane: $rc '$o'"
printf '%s\n' '{"lane":{"minSwapFreeMB":false}}' > "$OV/config.badlane.json"
o=$(DREAMTEAM_CONFIG="$OV/config.json" DREAMTEAM_HOST=badlane FAKE_AVAIL=30000 FAKE_SWAP_FREE=8700 bash "$ROOT/scripts/lane-check.sh"); rc=$?
[ $rc = 1 ] && [[ "$o" == *"lane.minSwapFreeMB is 'false'"* ]] && pass "lane-check: a present false is held, not 'no floor'" || fail "lane-check false: $rc '$o'"
o=$(DREAMTEAM_CONFIG="$OV/config.json" DREAMTEAM_HOST=katana FAKE_AVAIL=junk FAKE_SWAP_FREE=8700 bash "$ROOT/scripts/lane-check.sh"); rc=$?
[ $rc = 1 ] && [[ "$o" == *"no readable available memory"* ]] && pass "lane-check: an unreadable MemAvailable is held" || fail "lane-check junk: $rc '$o'"
printf '{"lane":' > "$OV/config.trunc.json"
o=$(DREAMTEAM_CONFIG="$OV/config.json" DREAMTEAM_HOST=trunc FAKE_AVAIL=1000 FAKE_SWAP_FREE=0 bash "$ROOT/scripts/lane-check.sh"); rc=$?
[ $rc = 1 ] && [[ "$o" == *"overlay exists but is not one readable"* ]] && pass "lane-check: a truncated overlay holds (never the base's 'no floor')" || fail "lane-check trunc: $rc '$o'"
g DREAMTEAM_CONFIG="$OV/config.json" DREAMTEAM_HOST=trunc FAKE_AVAIL=30000 FAKE_SWAP_FREE=0
[ "$GRC" -eq 2 ] && pass "gate: a truncated overlay with plenty of RAM and no swap still blocks (its swap floor is unknowable)" || fail "gate trunc: exit $GRC"
# familiar's overlay is host data (untracked; it lives in the synced tree): when present here it carries the accepted
# numbers (balloon stays the base's); a clean clone has none, and the check says so
# The check is on the FLOORS. .overnight is a section other features add keys to: on 2026-11-21 familiar's overlay
# gained prune_quarantine / prune_keep_days / prune_min_free_pct (#255), and the exact comparison that stood here
# turned CHECK dreamteam-audit red on 11-22 with every floor still as accepted.
# perAgentMB 800 since 2026-12-19 (was 750): the measured teammate maximum is 0.79 GB (docs/MEMORY-BUDGET.md).
# .memory.maxPerSession (the lead, 2026-12-19: 1 on the fleet host) is the one other .memory key allowed: absent (before the deploy)
# or a whole number from the base policy CAP_BASE (1) up to CAP_CEIL (4). Sen 2026-12-27 08:2x: overlays are host data by design,
# and the fleet host's lanes run an Oracle and a lucid at once, so its overlay keeps 4; 0 (the cap off), over 4, a fraction or null
# is refused like a lowered floor (Flow b948ed04)
CAP_BASE=1; CAP_CEIL=4
floors_ok() { jq -e --argjson lo "$CAP_BASE" --argjson hi "$CAP_CEIL" '(.memory | del(.maxPerSession)) == {"minAvailableMB":3000,"minSwapFreeMB":2048,"perAgentMB":800,"hostReserveMB":2048}
         and ((.memory | has("maxPerSession") | not) or (.memory.maxPerSession | type == "number" and . == floor and . >= $lo and . <= $hi)) and .lane == {"minAvailableMB":6800,"minSwapFreeMB":4096}
         and (.overnight | type == "object" and .min_available_mb == 5500 and .min_swap_free_mb == 4096) and (.memory | has("balloonReserveMB") | not)' "$1" >/dev/null 2>&1; }
FL='"memory":{"minAvailableMB":3000,"minSwapFreeMB":2048,"perAgentMB":800,"hostReserveMB":2048},"lane":{"minAvailableMB":6800,"minSwapFreeMB":4096}'
printf '{%s,"overnight":{"min_available_mb":5500,"min_swap_free_mb":4096,"prune_quarantine":"/srv/q","prune_keep_days":14,"prune_min_free_pct":10}}\n' "$FL" > "$TMP/fl-more.json"
floors_ok "$TMP/fl-more.json" && pass "overlay floors: other keys in .overnight (the prune settings) do not fail the check" || fail "overlay floors: extra .overnight keys were refused"
FLC='"memory":{"minAvailableMB":3000,"minSwapFreeMB":2048,"perAgentMB":800,"hostReserveMB":2048,"maxPerSession":%s},"lane":{"minAvailableMB":6800,"minSwapFreeMB":4096},"overnight":{"min_available_mb":5500,"min_swap_free_mb":4096}'
# shellcheck disable=SC2059  # the format is the fixture
printf "{$FLC}\n" 1 > "$TMP/fl-cap1.json"; floors_ok "$TMP/fl-cap1.json" && pass "overlay floors: maxPerSession 1 beside the floors passes" || fail "overlay floors: maxPerSession 1 was refused"
# shellcheck disable=SC2059
printf "{$FLC}\n" 3 > "$TMP/fl-cap3.json"; floors_ok "$TMP/fl-cap3.json" && pass "overlay floors: maxPerSession 3 (under the ceiling of 4) passes" || fail "overlay floors: maxPerSession 3 was refused under the ceiling"
# shellcheck disable=SC2059
printf "{$FLC}\n" 4 > "$TMP/fl-cap4.json"; floors_ok "$TMP/fl-cap4.json" && pass "overlay floors: maxPerSession 4 (the ceiling) passes" || fail "overlay floors: maxPerSession 4 (the ceiling) was refused"
# shellcheck disable=SC2059
printf "{$FLC}\n" 5 > "$TMP/fl-cap5.json"; floors_ok "$TMP/fl-cap5.json" && fail "overlay floors: maxPerSession 5 (over the ceiling) passed" || pass "overlay floors: maxPerSession 5 (over the ceiling of 4) is refused"
# shellcheck disable=SC2059
printf "{$FLC}\n" 0 > "$TMP/fl-cap0.json"; floors_ok "$TMP/fl-cap0.json" && fail "overlay floors: maxPerSession 0 (cap off) passed" || pass "overlay floors: maxPerSession 0 (the cap off) is refused"
# shellcheck disable=SC2059
printf "{$FLC}\n" 2.5 > "$TMP/fl-capfrac.json"; floors_ok "$TMP/fl-capfrac.json" && fail "overlay floors: maxPerSession 2.5 passed" || pass "overlay floors: maxPerSession 2.5 (not a whole number) is refused"
# shellcheck disable=SC2059
printf "{$FLC}\n" null > "$TMP/fl-capnull.json"; floors_ok "$TMP/fl-capnull.json" && fail "overlay floors: maxPerSession null passed (the gate refuses it)" || pass "overlay floors: maxPerSession null is refused, as the gate refuses it"
printf '{%s,"overnight":{"min_available_mb":5400,"min_swap_free_mb":4096}}\n' "$FL" > "$TMP/fl-low.json"
floors_ok "$TMP/fl-low.json" && fail "overlay floors: a lowered overnight floor (5400) passed" || pass "overlay floors: a lowered overnight floor is still refused"
printf '{%s}\n' "$FL" > "$TMP/fl-none.json"
floors_ok "$TMP/fl-none.json" && fail "overlay floors: no .overnight section passed" || pass "overlay floors: a missing .overnight section is refused"
# the base policy and the ceiling are pinned where the config documents them
grep -qF "base 1, a host overlay may raise it to a ceiling of 4" "$ROOT/config.json" \
  && pass "config.json documents maxPerSession's base policy (1) and ceiling (4), as floors_ok checks them" \
  || fail "config.json does not document maxPerSession's base 1 and ceiling 4"
if [ -f "$ROOT/config.familiar.json" ]; then
  floors_ok "$ROOT/config.familiar.json" \
    && pass "config.familiar.json (synced tree): the accepted floors, balloonReserveMB left to the base" || fail "config.familiar.json content"
else
  pass "config.familiar.json is not in this tree (host data, untracked): nothing to check"
fi

# ── a STARTED reservation expires with its process (Flow 8b609761, Sen 2026-12-29 09:29) ─────────────────────────
# A started record had no expiry, and the file name's pid is the gate hook's own (gone at once): serialhub refused every
# spawn on 12-29 over 18 started records of 12-24/12-25 (13500 MiB). `start --pid P` records P and P's start time
# (/proc/P/stat field 22); the next gate run (outstanding → prune) reaps a started record whose pid is gone, or whose
# start time differs (a reused pid), one log line each in <dir>/../reaped.log. Unknown or unreadable: kept, counted,
# reported, never a silent zero. DREAMTEAM_RESV_PROC is the /proc seam.
RESV="$TMP/resvP"; fresh_resv; rm -f "$TMP/reaped.log" "$TMP/kept.log"; HL="$TMP/hostP.lock"; FP="$TMP/fakeproc"; rm -rf "$FP"
RP() { DREAMTEAM_RESERVATIONS="$RESV" DREAMTEAM_HOST_LOCK="$HL" DREAMTEAM_HOST_LOCK_WAIT=1 bash "$RS" "$@"; }
RPF() { DREAMTEAM_RESV_PROC="$FP" DREAMTEAM_RESERVATIONS="$RESV" DREAMTEAM_HOST_LOCK="$HL" DREAMTEAM_HOST_LOCK_WAIT=1 bash "$RS" "$@"; }
st22() { local s; s=$(cat "/proc/$1/stat" 2>/dev/null) || return 1; s=${s##*) }; set -- $s; printf '%s' "${20}"; }   # field 22 = the 20th after "comm) "
fakestat() { mkdir -p "$FP/$1"; printf '%s (claude x) S 1 1 1 0 -1 4194560 1 0 0 0 0 0 0 0 20 0 1 0 %s 1000 100 18446744073709551615\n' "$1" "$2" > "$FP/$1/stat"; }
sleep 600 & LIVE=$!; sleep 600 & DEAD=$!
# P1 start --pid records the pid and its start time as fields 8 and 9
a=$(RP add 300 90 s-p luna --id a1a1a1a1a1a1a1a1a1a1a1a1a1a1a1a1); RP start s-p luna --agent ag-p1 --pid "$LIVE" >/dev/null 2>&1
read -r _m _e _s _t pst _i _a ppid pstart pextra < "$a" 2>/dev/null
[ "${pst:-0}" != 0 ] && [ "${ppid:-}" = "$LIVE" ] && [ -n "${pstart:-}" ] && [ "$pstart" = "$(st22 "$LIVE")" ] && [ -z "${pextra:-}" ] \
  && pass "P1: start --pid records the agent's pid and its start time (/proc stat field 22) as fields 8 and 9" || fail "P1 record: [$(cat "$a" 2>/dev/null)] live=$LIVE st=$(st22 "$LIVE")"
# P2 a live process: kept and counted by the next gate read
o=$(RP outstanding 2>/dev/null); [ -e "$a" ] && [ "$o" = "300 1" ] && pass "P2: a started record of a live process is kept and counts ($o)" || fail "P2 live: out=[$o] file=$([ -e "$a" ] && echo y || echo n)"
# P3 the process ends: the next gate read reaps it, says so in one log line, and counts nothing
b=$(RP add 200 90 s-p luna --id b2b2b2b2b2b2b2b2b2b2b2b2b2b2b2b2); RP start s-p luna --agent ag-p3 --pid "$DEAD" >/dev/null 2>&1
kill "$DEAD" 2>/dev/null; wait "$DEAD" 2>/dev/null
o=$(RP outstanding 2>/dev/null); n=$(grep -c "$(basename "$b")" "$TMP/reaped.log" 2>/dev/null)
[ ! -e "$b" ] && [ -e "$a" ] && [ "$o" = "300 1" ] && [ "$n" = 1 ] && grep -q "pid $DEAD.*gone" "$TMP/reaped.log" \
  && pass "P3: a started record whose process is gone is reaped by the next gate read, with one log line naming it" || fail "P3 dead: out=[$o] file=$([ -e "$b" ] && echo y || echo n) lines=$n log=[$(tail -2 "$TMP/reaped.log" 2>/dev/null)]"
o=$(RP outstanding 2>/dev/null); n=$(grep -c "$(basename "$b")" "$TMP/reaped.log" 2>/dev/null)
[ "$n" = 1 ] && pass "P3b: one line per reaped record (a second read adds none)" || fail "P3b lines=$n"
RP add 200 90 s-p luna --id b2b2b2b2b2b2b2b2b2b2b2b2b2b2b2b2 >/dev/null 2>&1 && fail "P3c: a reaped record's id should not be added again" || pass "P3c: a reaped record's id goes into the seen-set, like a release (a replayed add is refused)"
kill "$LIVE" 2>/dev/null; wait "$LIVE" 2>/dev/null
# P4 a pid reused by another process (a different start time): reaped, the reason named
fresh_resv; rm -f "$TMP/reaped.log"; fakestat 4242 777777
c=$(RPF add 250 90 s-p luna --id c3c3c3c3c3c3c3c3c3c3c3c3c3c3c3c3); RPF start s-p luna --agent ag-p4 --pid 4242 >/dev/null 2>&1
read -r _m _e _s _t _st _i _a cpid cstart _x < "$c" 2>/dev/null
fakestat 4242 888888
o=$(RPF outstanding 2>/dev/null)
[ "${cpid:-}" = 4242 ] && [ "${cstart:-}" = 777777 ] && [ ! -e "$c" ] && [ "$o" = "0 0" ] && grep -q "pid 4242.*start time" "$TMP/reaped.log" \
  && pass "P4: a pid reused by another process (start time 888888, recorded 777777) is reaped, the reason named" || fail "P4 reuse: rec=[$cpid $cstart] out=[$o] log=[$(tail -1 "$TMP/reaped.log" 2>/dev/null)]"
# P5 the same pid and start time in the fake proc: kept
fresh_resv; fakestat 4343 5555
d=$(RPF add 250 90 s-p luna --id d4d4d4d4d4d4d4d4d4d4d4d4d4d4d4d4); RPF start s-p luna --agent ag-p5 --pid 4343 >/dev/null 2>&1
o=$(RPF outstanding 2>/dev/null); [ -e "$d" ] && [ "$o" = "250 1" ] && pass "P5: the same pid with the same start time is kept" || fail "P5: out=[$o]"
# P5b a comm holding ") " cannot shift the fields: the start time is read after the LAST ")"
fakestat 4646 3141; printf '4646 (a) b) S 1 1 1 0 -1 4194560 1 0 0 0 0 0 0 0 20 0 1 0 3141 1000 100 18446744073709551615\n' > "$FP/4646/stat"
k=$(RPF add 250 90 s-p nyx --id 9a9a9a9a9a9a9a9a9a9a9a9a9a9a9a9a); RPF start s-p nyx --agent ag-p5b --pid 4646 >/dev/null 2>&1
read -r _m _e _s _t _st _i _a kpid kstart _x < "$k" 2>/dev/null; RPF outstanding >/dev/null 2>&1
[ "${kstart:-}" = 3141 ] && [ -e "$k" ] && pass "P5b: a comm with \") \" in it: the start time is read after the last \")\" (3141), the record kept" || fail "P5b comm: rec=[$kpid $kstart] file=$([ -e "$k" ] && echo y || echo n)"
RPF stop s-p nyx --agent ag-p5b >/dev/null 2>&1
# P6 an unreadable stat (the pid's entry is there, its stat cannot be read): kept, counted, reported
chmod 000 "$FP/4343/stat"; rm -f "$TMP/kept.log"
if [ "$(id -u)" != 0 ]; then
  o=$(RPF outstanding 2>"$TMP/p6.err"); rc=$?
  [ "$rc" = 0 ] && [ -e "$d" ] && [ "$o" = "250 1" ] && grep -q "$(basename "$d").*kept" "$TMP/kept.log" 2>/dev/null \
    && pass "P6: an unreadable stat keeps the record, counts it and reports it (never a silent zero)" || fail "P6: rc=$rc out=[$o] kept=[$(cat "$TMP/kept.log" 2>/dev/null)]"
fi
chmod 644 "$FP/4343/stat"
# P7 legacy records: 5 fields (PR A) and 7 fields (no pid), started: kept, counted, reported once
fresh_resv; rm -f "$TMP/kept.log"; mkdir -p "$RESV"; e5=$(( $(date +%s) - 400000 ))
printf '300 %s s-old luna %s\n' "$e5" "$e5" > "$RESV/111-1-1"; printf '400 %s s-old luna %s - ag-old\n' "$e5" "$e5" > "$RESV/222-2-2"
o=$(RP outstanding 2>/dev/null); rc=$?
[ "$rc" = 0 ] && [ "$o" = "700 2" ] && [ -e "$RESV/111-1-1" ] && [ -e "$RESV/222-2-2" ] \
  && pass "P7: legacy started records (5 and 7 fields, no pid) are read, kept and counted" || fail "P7 legacy: rc=$rc out=[$o]"
grep -q "111-1-1.*no pid" "$TMP/kept.log" 2>/dev/null && grep -q "222-2-2.*no pid" "$TMP/kept.log" 2>/dev/null \
  && pass "P7b: each legacy started record is reported (no pid recorded: kept, release by hand)" || fail "P7b report: [$(cat "$TMP/kept.log" 2>/dev/null)]"
RP outstanding >/dev/null 2>&1; [ "$(grep -c '111-1-1' "$TMP/kept.log" 2>/dev/null)" = 1 ] && pass "P7c: reported once per record, not on every read" || fail "P7c lines=$(grep -c '111-1-1' "$TMP/kept.log" 2>/dev/null)"
# P8 a 9-field record is a record everywhere: session, start, stop read it; a malformed pid field is malformed
fresh_resv; fakestat 4444 99
f=$(RPF add 100 90 s-q luna --id e5e5e5e5e5e5e5e5e5e5e5e5e5e5e5e5); RPF start s-q luna --agent ag-p8 --pid 4444 >/dev/null 2>&1
[ "$(RPF session s-q 2>/dev/null)" = "1 0" ] && RPF stop s-q luna --agent ag-p8 >/dev/null 2>&1 && [ ! -e "$f" ] \
  && pass "P8: a 9-field record is counted by session and released by stop" || fail "P8 9-field verbs"
fresh_resv; mkdir -p "$RESV"; printf '100 %s s-q luna %s - ag x1 5\n' "$(date +%s)" "$(date +%s)" > "$RESV/333-3-3"
RP outstanding >/dev/null 2>&1 && fail "P8b: a non-numeric pid field should fail the read" || pass "P8b: a non-numeric pid field is malformed (the read fails, nothing counted)"
fresh_resv; mkdir -p "$RESV"; printf '100 %s s-q luna %s - ag 77 -\n' "$(date +%s)" "$(date +%s)" > "$RESV/444-4-4"
RP outstanding >/dev/null 2>&1 && fail "P8c: a pid without its start time should fail the read" || pass "P8c: a pid without its start time is malformed"
# P9 start-hook records the agent process: the nearest claude ancestor of the hook (seam DREAMTEAM_RESV_AGENT_PID)
fresh_resv; fakestat 4545 1234
g=$(RPF add 100 90 s-h luna --id f6f6f6f6f6f6f6f6f6f6f6f6f6f6f6f6)
printf '{"hook_event_name":"SubagentStart","session_id":"s-h","agent_type":"luna","agent_id":"ag-h"}' | DREAMTEAM_RESV_AGENT_PID=4545 RPF start-hook >/dev/null 2>&1
read -r _m _e _s _t gst _i gag gpid gstart _x < "$g" 2>/dev/null
[ "${gst:-0}" != 0 ] && [ "${gag:-}" = ag-h ] && [ "${gpid:-}" = 4545 ] && [ "${gstart:-}" = 1234 ] \
  && pass "P9: start-hook records the agent process's pid and start time" || fail "P9 hook: [$(cat "$g" 2>/dev/null)]"
# P10 the mem-gate run is the reaper: a dead started record no longer holds the session at its cap
fresh_resv; rm -f "$TMP/reaped.log"; sleep 600 & GONE=$!
h=$(RP add 300 90 s-g morpheus --id 0a0a0a0a0a0a0a0a0a0a0a0a0a0a0a0a); RP start s-g morpheus --agent ag-g --pid "$GONE" >/dev/null 2>&1
kill "$GONE" 2>/dev/null; wait "$GONE" 2>/dev/null
FAKE_AVAIL=60000 FAKE_SWAP_USED=0 FAKE_PGREP_COUNT=0 DREAMTEAM_RESERVATIONS="$RESV" DREAMTEAM_HOST_LOCK="$HL" \
  run_gate "$MEM_GATE" '{"session_id":"s-g","tool_name":"Agent","tool_input":{"prompt":"next","subagent_type":"morpheus"}}'
[ "$GRC" -eq 0 ] && [ ! -e "$h" ] && grep -q "$(basename "$h")" "$TMP/reaped.log" 2>/dev/null \
  && pass "P10: the next mem-gate run reaps the dead lane's started record and admits the session's next spawn" || fail "P10 gate: rc=$GRC file=$([ -e "$h" ] && echo y || echo n) err=[$(head -c 200 "$TMP/err")]"
# P11 the real walk, NO seam (#857 Oracle r1): a process named claude above the hook (a copy of bash, through /bin/sh -c)
# is the one recorded, and when it ends the next gate read reaps the record. A walk that never matches leaves every
# real record without a pid, so nothing would ever expire.
fresh_resv; rm -f "$TMP/reaped.log"; cp /bin/bash "$TMP/claude"
w=$(RP add 100 90 s-w luna --id 1b1b1b1b1b1b1b1b1b1b1b1b1b1b1b1b)
printf '{"hook_event_name":"SubagentStart","session_id":"s-w","agent_type":"luna","agent_id":"ag-w"}' > "$TMP/p11.json"
env -u DREAMTEAM_RESV_AGENT_PID -u DREAMTEAM_RESV_PROC DREAMTEAM_RESERVATIONS="$RESV" DREAMTEAM_HOST_LOCK="$HL" DREAMTEAM_HOST_LOCK_WAIT=1 \
  "$TMP/claude" -c '/bin/sh -c "bash \"\$0\" start-hook < \"\$1\"" "$0" "$1"; exec sleep 600' "$RS" "$TMP/p11.json" >/dev/null 2>&1 &
CL=$!; wst=0
for _ in $(seq 1 100); do read -r _m _e _s _t wst _i _a _p _q _x < "$w" 2>/dev/null; [ "${wst:-0}" != 0 ] && break; sleep 0.1; done
read -r _m _e _s _t wst _i wag wpid wstart _x < "$w" 2>/dev/null
[ "${wst:-0}" != 0 ] && [ "${wag:-}" = ag-w ] && [ "${wpid:-}" = "$CL" ] && [ -n "${wstart:-}" ] && [ "$wstart" = "$(st22 "$CL")" ] \
  && pass "P11: start-hook with no seam walks to the claude process above it and records that pid and its start time" || fail "P11 walk: [$(cat "$w" 2>/dev/null)] claude=$CL st=$(st22 "$CL")"
kill "$CL" 2>/dev/null; wait "$CL" 2>/dev/null
o=$(RP outstanding 2>/dev/null)
[ ! -e "$w" ] && [ "$o" = "0 0" ] && grep -q "pid $CL is gone" "$TMP/reaped.log" 2>/dev/null \
  && pass "P11b: that claude process ends: the next gate read reaps its record" || fail "P11b: out=[$o] file=$([ -e "$w" ] && echo y || echo n) log=[$(tail -1 "$TMP/reaped.log" 2>/dev/null)]"
# P12 inside a reap the id goes into the seen-set BEFORE the rm (#857 Oracle r1): a reap whose rm fails (the records
# directory read-only) has already remembered the id; with the two lines the other way round a crash between them
# would lose it
if [ "$(id -u)" != 0 ]; then
  fresh_resv; rm -f "$TMP/reaped.log"; sleep 600 & GONE2=$!
  x=$(RP add 100 90 s-x luna --id 2c2c2c2c2c2c2c2c2c2c2c2c2c2c2c2c); RP start s-x luna --agent ag-x --pid "$GONE2" >/dev/null 2>&1
  kill "$GONE2" 2>/dev/null; wait "$GONE2" 2>/dev/null
  chmod 555 "$RESV"; RP outstanding >/dev/null 2>&1; rc=$?; chmod 755 "$RESV"
  [ "$rc" != 0 ] && [ -e "$x" ] && grep -q '^2c2c2c2c2c2c2c2c2c2c2c2c2c2c2c2c ' "$TMP/released-ids" 2>/dev/null \
    && pass "P12: a reap whose rm fails has already put the id into the seen-set (the id first, then the rm)" || fail "P12 order: rc=$rc file=$([ -e "$x" ] && echo y || echo n) seen=[$(cat "$TMP/released-ids" 2>/dev/null)]"
fi
# P13 release-legacy <epoch> (#857 Oracle r1): records written before this change carry no pid, so the rule above KEEPS
# them, and the 18 stuck records of 12-24/12-25 would go on refusing spawns after the deploy. One verb, run by hand once
# at the deploy, releases STARTED records with no pid that started before the given time: one line each in reaped.log,
# the id into the seen-set, then the rm. Never a record with a pid, an unstarted one, a tombstone, or one started at or
# after the time; a time in the future, a missing or malformed time is refused (2) and nothing changes.
fresh_resv; rm -f "$TMP/reaped.log"; mkdir -p "$RESV"; nowP=$(date +%s); old=$(( nowP - 400000 )); cut=$(( nowP - 60 )); sleep 600 & LIVE2=$!
printf '300 %s s-old luna %s\n' "$old" "$old" > "$RESV/111-1-1"
printf '400 %s s-old luna %s 3d3d3d3d3d3d3d3d3d3d3d3d3d3d3d3d ag-old\n' "$old" "$old" > "$RESV/222-2-2"
printf '500 %s s-new luna %s - ag-new\n' "$old" "$(( nowP - 5 ))" > "$RESV/333-3-3"
printf '600 %s s-pid luna %s - ag-pid %s %s\n' "$old" "$old" "$LIVE2" "$(st22 "$LIVE2")" > "$RESV/444-4-4"
printf '700 %s s-un luna 0 -\n' "$(( nowP + 90 ))" > "$RESV/555-5-5"
keep4() { [ -e "$RESV/333-3-3" ] && [ -e "$RESV/444-4-4" ] && [ -e "$RESV/555-5-5" ]; }
d=$(RP release-legacy "$cut" --dry-run 2>/dev/null); rc=$?
[ "$rc" = 0 ] && [ -e "$RESV/111-1-1" ] && [ -e "$RESV/222-2-2" ] && keep4 && printf '%s\n' "$d" | grep -q '111-1-1' && printf '%s\n' "$d" | grep -q '222-2-2' \
  && ! printf '%s\n' "$d" | grep -qE '333-3-3|444-4-4|555-5-5' && [ ! -s "$TMP/reaped.log" ] \
  && pass "P13: release-legacy --dry-run names the two old pid-less started records and changes nothing" || fail "P13 dry: rc=$rc out=[$d]"
r=$(RP release-legacy "$cut" 2>"$TMP/p13.err"); rc=$?
[ "$rc" = 0 ] && [ ! -e "$RESV/111-1-1" ] && [ ! -e "$RESV/222-2-2" ] && keep4 \
  && [ "$(grep -c 'release-legacy' "$TMP/reaped.log" 2>/dev/null)" = 2 ] && grep -q '111-1-1.*no pid' "$TMP/reaped.log" \
  && grep -q '^3d3d3d3d3d3d3d3d3d3d3d3d3d3d3d3d ' "$TMP/released-ids" 2>/dev/null \
  && pass "P13b: release-legacy releases ONLY started records with no pid that started before the time: one reaped.log line each, the id into the seen-set" || fail "P13b: rc=$rc out=[$r] err=[$(head -c 200 "$TMP/p13.err")] log=[$(cat "$TMP/reaped.log" 2>/dev/null)] left=[$(ls "$RESV")]"
r=$(RP release-legacy "$cut" 2>/dev/null); rc=$?
[ "$rc" = 0 ] && keep4 && [ "$(grep -c 'release-legacy' "$TMP/reaped.log")" = 2 ] && pass "P13c: a second run releases nothing more" || fail "P13c: rc=$rc out=[$r]"
o=$(RP outstanding 2>/dev/null); [ "$o" = "1800 3" ] && pass "P13d: afterwards the gate counts the three it kept ($o)" || fail "P13d: out=[$o]"
for bad in "$(( nowP + 3600 ))" "" "12x" "-5"; do
  RP release-legacy $bad >/dev/null 2>&1; rc=$?
  [ "$rc" = 2 ] && keep4 && pass "P13e: release-legacy refuses the time [$bad] (2), nothing released" || fail "P13e [$bad]: rc=$rc"
done
kill "$LIVE2" 2>/dev/null; wait "$LIVE2" 2>/dev/null

grep -q 'DREAMTEAM_HOST=dreamteam-test' "$ROOT/tests/run.sh" && pass "tests/run.sh pins DREAMTEAM_HOST, so no real host's overlay reaches a suite" || fail "run.sh does not pin DREAMTEAM_HOST"
echo "SUMMARY: $PASS passed, $FAIL failed, $((PASS+FAIL)) total"
[ "$FAIL" -eq 0 ] || exit 1
exit 0
