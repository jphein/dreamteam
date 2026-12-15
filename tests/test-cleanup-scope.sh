#!/usr/bin/env bash
# cleanup-marker.sh (SessionEnd) must never tear down a scope it does not own (2026-11-16 23:41): the guarded nightly
# runner exports DREAMTEAM_SCOPE_NAME=dreamteam-<run id> to its coordinator, tmux 3.6 had moved every pane process into
# its own tmux-spawn-*.scope, so the coordinator's SessionEnd saw no claude process in the night's scope, judged it
# empty and stopped it: the tmux server died, the runner got SIGHUP and the night ended with no FINISHED line.
#   • systemctl is PATH-stubbed: is-active → active; every `stop` is logged; nothing real is stopped.
#   • pgrep is PATH-stubbed to list no claude process (the night's state: every pane re-scoped by tmux).
set -uo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
TMP="$(mktemp -d -p "${TMPDIR:-$HOME/.cache/tmp}" 2>/dev/null || mktemp -d)"; trap 'rm -rf "$TMP"' EXIT
PASS=0; FAIL=0
pass(){ PASS=$((PASS+1)); echo "PASS: $*"; }
fail(){ FAIL=$((FAIL+1)); echo "FAIL: $*"; }
BIN="$TMP/bin"; mkdir -p "$BIN" "$TMP/state"
cat > "$BIN/systemctl" <<'S'
#!/bin/bash
case " $* " in
  *" is-active "*) exit 0;;
  *" stop "*) echo "stop ${@: -1}" >> "$STOP_LOG"; exit 0;;
esac
exit 0
S
printf '#!/bin/bash\nexit 1\n' > "$BIN/pgrep"
chmod +x "$BIN"/*
run(){ : > "$TMP/stop.log"; STOP_LOG="$TMP/stop.log" DREAMTEAM_TEST=1 DREAMTEAM_STATE="$TMP/state" CLAUDE_PLUGIN_ROOT="$ROOT" \
  PATH="$BIN:$PATH" "$@" bash "$ROOT/scripts/cleanup-marker.sh" </dev/null >/dev/null 2>&1; }

# positive control: an ordinary project scope with no agent left is still retired (existing behaviour)
run env DREAMTEAM_SCOPE_NAME=dreamteam-someproject
grep -qx 'stop dreamteam-someproject.scope' "$TMP/stop.log" && pass "an empty project scope is still stopped (control)" || fail "control: $(cat "$TMP/stop.log")"

# the night's scope is the runner's to end, never a SessionEnd's
run env DREAMTEAM_SCOPE_NAME=dreamteam-nightly-20261116-233001
! grep -q 'dreamteam-nightly-20261116-233001' "$TMP/stop.log" && pass "a guarded night's scope is never stopped by a coordinator's SessionEnd" || fail "night scope stopped: $(cat "$TMP/stop.log")"

# a runner-owned scope by marker too, whatever its name
run env DREAMTEAM_SCOPE_NAME=dreamteam-anything DREAMTEAM_SCOPE_OWNED=1
! grep -q 'dreamteam-anything' "$TMP/stop.log" && pass "DREAMTEAM_SCOPE_OWNED=1: the session does not own its scope, so it never stops it" || fail "owned scope stopped: $(cat "$TMP/stop.log")"


# ── xreview #420 r2: a process scan that did not complete is "occupancy unknown", never "empty" ──
mkdir -p "$TMP/pgbin"; cp "$BIN/systemctl" "$TMP/pgbin/systemctl"
printf '#!/bin/bash\nexit 124\n' > "$TMP/pgbin/pgrep"; chmod +x "$TMP/pgbin/"*
: > "$TMP/stop.log"; STOP_LOG="$TMP/stop.log" DREAMTEAM_TEST=1 DREAMTEAM_STATE="$TMP/state" CLAUDE_PLUGIN_ROOT="$ROOT" DREAMTEAM_SCOPE_NAME=dreamteam-scanfail \
  PATH="$TMP/pgbin:$PATH" bash "$ROOT/scripts/cleanup-marker.sh" </dev/null >/dev/null 2>&1
! grep -q 'dreamteam-scanfail' "$TMP/stop.log" && pass "a pgrep that timed out (124): the scope is NOT stopped (occupancy unknown)" || fail "scan timed out and the scope was stopped: $(cat "$TMP/stop.log")"
printf '#!/bin/bash\nexit 2\n' > "$TMP/pgbin/pgrep"
: > "$TMP/stop.log"; STOP_LOG="$TMP/stop.log" DREAMTEAM_TEST=1 DREAMTEAM_STATE="$TMP/state" CLAUDE_PLUGIN_ROOT="$ROOT" DREAMTEAM_SCOPE_NAME=dreamteam-scanfail \
  PATH="$TMP/pgbin:$PATH" bash "$ROOT/scripts/cleanup-marker.sh" </dev/null >/dev/null 2>&1
! grep -q 'dreamteam-scanfail' "$TMP/stop.log" && pass "a pgrep that errored (2): the scope is NOT stopped" || fail "scan errored and the scope was stopped"

# ── ROW ab30a809: a slow or unreachable palace must never keep the hook from its LOCAL work ─────────────────────────────
# The SessionEnd hook has a 5 s limit (hooks.json); palace-file.sh can take ~16 s against a daemon that answers nothing.
# The card used to be filed BEFORE the marker was cleared and the scope stopped, so the hook died (rc 124) with both
# undone: a false crash-audit at the next start and a `sleep infinity` anchor that stayed for days.
# The fixture is a STALLING daemon: a listening socket that never accepts, so a connect succeeds and every request waits.
cat > "$TMP/stall.py" <<'PY'
import socket, sys, time
s = socket.socket(); s.bind(("127.0.0.1", 0)); s.listen(16)
open(sys.argv[1], "w").write(str(s.getsockname()[1]))
time.sleep(120)
PY
python3 -I "$TMP/stall.py" "$TMP/stall.port" & STALL=$!
for _ in $(seq 50); do [ -s "$TMP/stall.port" ] && break; sleep 0.1; done
PORT=$(cat "$TMP/stall.port" 2>/dev/null)
printf 'PALACE_DAEMON_URL=http://127.0.0.1:%s\nPALACE_API_KEY=not-a-real-key\n' "$PORT" > "$TMP/palace.env"
mkdir -p "$TMP/state2"
# positive control: the stalling daemon really stalls the card writer (so the cases below cannot pass for want of a stall)
( DREAMTEAM_STATE="$TMP/state2" PALACE_ENV_FILE="$TMP/palace.env" CLAUDE_PLUGIN_ROOT="$ROOT" timeout 3 bash "$ROOT/scripts/palace-file.sh" --topic dreamteam "control" ) >/dev/null 2>&1; rc=$?
[ "$rc" = 124 ] && pass "control: palace-file.sh against the stalling daemon is still waiting after 3 s (rc 124)" || fail "control: the stall fixture does not stall (rc $rc)"
rm -f "$TMP/state2/palace-queue.jsonl"
slowrun(){   # the hook as the harness runs it: under timeout 5, a team marker present, the REAL palace writer (no DREAMTEAM_TEST)
  : > "$TMP/stop.log"; rm -f "$TMP/state2/palace-queue.jsonl"; printf '{"team":"t1"}\n' > "$TMP/state2/active"
  local t0=$SECONDS
  STOP_LOG="$TMP/stop.log" DREAMTEAM_STATE="$TMP/state2" PALACE_ENV_FILE="$TMP/palace.env" CLAUDE_PLUGIN_ROOT="$ROOT" \
    DREAMTEAM_SCOPE_NAME=dreamteam-slowpalace PATH="$BIN:$PATH" timeout 5 bash "$ROOT/scripts/cleanup-marker.sh" </dev/null >/dev/null 2>&1
  SLOWRC=$?; SLOWSECS=$((SECONDS - t0))
}
slowrun
[ "$SLOWRC" = 0 ] && [ "$SLOWSECS" -lt 4 ] && pass "a stalling palace: the hook returns 0 well inside its 5 s limit (${SLOWSECS} s)" || fail "stalling palace: rc $SLOWRC after $SLOWSECS s"
grep -qx 'stop dreamteam-slowpalace.scope' "$TMP/stop.log" && pass "a stalling palace: the empty scope is still stopped" || fail "stalling palace: scope not stopped: $(cat "$TMP/stop.log")"
[ ! -e "$TMP/state2/active" ] && pass "a stalling palace: the active marker is still cleared (no false crash-audit at the next start)" || fail "stalling palace: the marker was left"
# the card is not lost: the detached writer's request fails (8 s max-time, one retry) and it queues the card
q=""; for _ in $(seq 40); do q=$(grep -c 'clean shutdown — team t1' "$TMP/state2/palace-queue.jsonl" 2>/dev/null || true); [ "${q:-0}" -ge 1 ] && break; sleep 1; done
[ "${q:-0}" -ge 1 ] && pass "a stalling palace: the card is queued by the detached writer, not lost" || fail "stalling palace: no queued card after 40 s"
# no marker, no team ran: no card, and no writer at all
: > "$TMP/stop.log"; rm -f "$TMP/state2/active" "$TMP/state2/palace-queue.jsonl"
STOP_LOG="$TMP/stop.log" DREAMTEAM_STATE="$TMP/state2" PALACE_ENV_FILE="$TMP/palace.env" CLAUDE_PLUGIN_ROOT="$ROOT" DREAMTEAM_SCOPE_NAME=dreamteam-slowpalace PATH="$BIN:$PATH" \
  timeout 5 bash "$ROOT/scripts/cleanup-marker.sh" </dev/null >/dev/null 2>&1; sleep 1
[ ! -e "$TMP/state2/palace-queue.jsonl" ] && grep -qx 'stop dreamteam-slowpalace.scope' "$TMP/stop.log" && pass "no marker: no card, the scope is still stopped (control)" || fail "no-marker control: queue $(ls "$TMP/state2" | tr '\n' ' ')"
kill "$STALL" 2>/dev/null; wait "$STALL" 2>/dev/null
echo "SUMMARY: $PASS passed, $FAIL failed, $((PASS+FAIL)) total"
[ "$FAIL" -eq 0 ]
