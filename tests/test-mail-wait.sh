#!/usr/bin/env bash
# scripts/mail-wait.sh against a temp mailbox (AGENT_MAIL_DIR) and temp step logs (MAIL_WAIT_DIR); never a real one.
# Covers: mail landing mid-step ends the wait at once and the step runs on (own session) until --attach sees it end;
# a step ending 0 and non-zero; mail winning over a finished step; a timeout; --seen; bad input.
set -uo pipefail
R="$(cd "$(dirname "$0")/.." && pwd)"; S="$R/scripts/mail-wait.sh"
pass=0; fail=0
ok()  { echo "PASS: $*"; pass=$((pass + 1)); }
bad() { echo "FAIL: $*"; fail=$((fail + 1)); }
T=$(mktemp -d "${XDG_RUNTIME_DIR:-$HOME/.cache}/test-mail-wait.XXXXXX") || { echo "FAIL: mktemp"; exit 1; }
pids=()
cleanup() { for p in "${pids[@]}"; do kill "$p" 2>/dev/null; done; rm -rf -- "$T"; }
trap cleanup EXIT
export AGENT_MAIL_DIR="$T/mail" MAIL_WAIT_DIR="$T/logs"; mkdir -p "$AGENT_MAIL_DIR"
box="$AGENT_MAIL_DIR/lane-a.md"; printf 'old 1\nold 2\n' > "$box"

# 1. mail mid-step: back within a few seconds, MAIL 3, the step still running in its own session
( sleep 1; echo "2026-12-09T10:14:46 from=sen: take (b)" >> "$box" ) &
t0=$(date +%s); o=$(bash "$S" --every 0.1 --timeout 20 --out "$T/step1.log" lane-a -- bash -c 'sleep 3; echo built') ; rc=$?
el=$(( $(date +%s) - t0 ))
pid=$(cat "$T/step1.log.pid" 2>/dev/null); [ -n "$pid" ] && pids+=("$pid")
[ "$rc" = 3 ] && ok "mail mid-step exits 3" || bad "mail mid-step exit $rc (want 3): $o"
[ "$el" -le 2 ] && ok "back in ${el}s, before the 3 s step ends" || bad "took ${el}s: the wait did not end on mail"
grep -qx 'MAIL 3: 2026-12-09T10:14:46 from=sen: take (b)' <<<"$o" && ok "names the new line" || bad "no MAIL 3 line: $o"
grep -q "^RUNNING $T/step1.log pid [0-9]" <<<"$o" && ok "says the step runs on" || bad "no RUNNING line: $o"
[ "$(ps -o sid= -p "$pid" 2>/dev/null | tr -d ' ')" = "$pid" ] && ok "the step leads its own session" || bad "step $pid is not a session leader"
o=$(bash "$S" --every 0.1 --timeout 10 lane-a --attach "$T/step1.log"); rc=$?
[ "$rc" = 0 ] && grep -qx "DONE 0 $T/step1.log" <<<"$o" && ok "--attach sees the step end 0" || bad "attach: exit $rc: $o"
[ "$(cat "$T/step1.log")" = built ] && ok "the step's output is in its log" || bad "log holds: $(cat "$T/step1.log")"

# 2. a failing step: exit 1 with its code; default log under MAIL_WAIT_DIR
o=$(bash "$S" --every 0.1 --timeout 10 lane-a -- bash -c 'exit 7'); rc=$?
[ "$rc" = 1 ] && grep -q "^DONE 7 $T/logs/lane-a-" <<<"$o" && ok "a step ending 7 exits 1, says DONE 7" || bad "exit $rc: $o"

# 3. mail wins over a step that already ended. The step is run to its end first (--seen 3: no unread mail), then
# attached with --seen 2, so it has ended before any pass (Flow 74ef276b: with mail unread from the start, the first
# pass reports the step as it stands, and `true` was not always done yet under load)
o=$(bash "$S" --every 0.1 --timeout 10 --seen 3 --out "$T/step3.log" lane-a -- bash -c 'sleep 0.3'); rc=$?
[ "$rc" = 0 ] && grep -qx "DONE 0 $T/step3.log" <<<"$o" && ok "--seen 3 (no unread mail): the step ends, DONE 0" || bad "step3 run: exit $rc: $o"
o=$(bash "$S" --every 0.1 --timeout 10 --seen 2 lane-a --attach "$T/step3.log"); rc=$?
[ "$rc" = 3 ] && grep -qx 'MAIL 3: 2026-12-09T10:14:46 from=sen: take (b)' <<<"$o" && grep -q '^DONE 0 ' <<<"$o" \
  && ok "--seen 2: unread mail wins, the DONE line follows" || bad "exit $rc: $o"

# 4. timeout: exit 4, the step runs on
o=$(bash "$S" --every 0.1 --timeout 1 --out "$T/step4.log" lane-a -- sleep 30); rc=$?
pid=$(cat "$T/step4.log.pid" 2>/dev/null); [ -n "$pid" ] && pids+=("$pid")
[ "$rc" = 4 ] && grep -q "^RUNNING $T/step4.log pid " <<<"$o" && kill -0 "$pid" 2>/dev/null && ok "timeout exits 4, the step still runs" || bad "exit $rc: $o"

# 5. bad input: 2, and nothing started
for args in "bad/name -- true" "lane-a" "--seen -1 lane-a -- true" "--every 0 lane-a -- true" "lane-a --attach $T/nothing"; do
  bash "$S" $args >/dev/null 2>&1; rc=$?
  [ "$rc" = 2 ] && ok "bad input exits 2: $args" || bad "exit $rc for: $args"
done

echo "mail-wait: $pass passed, $fail failed"
[ "$fail" -eq 0 ]
