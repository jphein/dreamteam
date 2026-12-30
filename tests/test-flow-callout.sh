#!/usr/bin/env bash
# dreamteam — regression tests for the FLOW CALLOUT (Stop hook).
#
#   • scripts/flow-callout.sh — Stop hook: a lane cannot end a turn while it holds an open Flow row it has not
#     spoken on since that row's last order (docs/MANAGEMENT.md practice 3, §5 item 1; Flow row 76b3ff47).
#
# THE RULE IT ENCODES. The Flow ledger (plan.realm.watch, FOR-AGENTS rule 27) holds one row per ordered item. A row
# is "silent" when it is open (ordered | in-progress | blocked | needs-jp) and its log has no event by this lane after
# its `ordered` event. A lead's checkpoint written on the lane's behalf counts when its note starts with "<lane>:"
# (the documented --who workaround, TOOLING-FRICTION 2026-11-17 18:58). The hook exits 2 naming each silent row and
# the verbs that end the silence; otherwise 0.
#
# SAFETY POSTURE — FAIL OPEN, with one logged line. No identity, the lead, stop_hook_active (the harness already
# continued once), the kill switch, no key, the plan server unreachable or answering nonsense: exit 0, and (for the
# outage cases) ONE line in the callout log saying why nothing was checked.
#
# ISOLATION: curl and tmux are PATH stubs that serve fixture files and record what the hook asked for. Identity
# through ASK_WHO / DREAMTEAM_AGENT_ID; the key through ASK_KEY; the log through DREAMTEAM_FLOW_LOG; the kill switch
# through DREAMTEAM_CONFIG. No network, no real ledger.
#
# Run standalone:  bash tests/test-flow-callout.sh
set -uo pipefail

# HERMETIC IDENTITY (friction 2026-12-15 15:49, nebula-excelsior-road). With DREAMTEAM_AGENT_ID empty, lib/agent-id.sh walks the
# hook's ANCESTORS for an `--agent-id` flag, so a suite started from inside a teammate's shell saw that teammate: 22 of 99 checks
# failed with mine=<the caller>, while the same suite under systemd-run passed 99/99 for the same reason. The suite therefore
# re-runs ITSELF once, detached (`setsid -f`, parent init): every hook it starts then has an ancestor chain that ends at init and
# carries no flag, exactly the systemd-run condition. Output and exit status come back through files. FLOW_CALLOUT_DETACHED marks the
# inner run (and a perturbation runner may set it to 1 to keep its own process tree).
if [ -z "${FLOW_CALLOUT_DETACHED:-}" ]; then
  W="$(mktemp -d "${TMPDIR:-/tmp}/flowcallout-detach.XXXXXX")" || exit 1
  trap 'rm -rf "$W"' EXIT
  FLOW_CALLOUT_DETACHED=1 setsid -f bash -c 'bash "$0" > "$1/out" 2>&1; echo $? > "$1/rc.tmp"; mv "$1/rc.tmp" "$1/rc"' "$0" "$W" < /dev/null > /dev/null 2>&1
  n=0; while [ ! -f "$W/rc" ] && [ "$n" -lt 24000 ]; do sleep 0.05; n=$((n + 1)); done
  [ -f "$W/rc" ] || { echo "FAIL: the detached run did not finish in 20 min"; exit 124; }
  cat "$W/out"; exit "$(cat "$W/rc")"
fi

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
HOOK="${FLOW_CALLOUT_HOOK:-$ROOT/scripts/flow-callout.sh}"   # tests/perturb-flow-callout.sh points this at a mutated copy

PASS=0; FAIL=0
pass() { echo "PASS: $1"; PASS=$((PASS+1)); }
fail() { echo "FAIL: $1"; FAIL=$((FAIL+1)); }

TMP="$(mktemp -d)"; trap 'rm -rf "$TMP"' EXIT
FIX="$TMP/fix"; mkdir -p "$FIX" "$TMP/bin"
printf '%s\n' '{"flow":{"enforce":true}}'  > "$TMP/on.json"
printf '%s\n' '{"flow":{"enforce":false}}' > "$TMP/off.json"

# ── stubs ─────────────────────────────────────────────────────────────────────
# curl: the first http(s) argument is the URL; /api/flow?… → list.json, /api/flow/<id> → show-<id>.json. Every call
# is logged with its headers. $FIX/rc forces an exit code (7 = could not connect, 22 = HTTP error with -f).
cat > "$TMP/bin/curl" <<'EOF'
#!/usr/bin/env bash
url=""; hdrs=""
printf '%s\n' "$*" >> "$FIX/argv.log"     # what any process on the host can read from /proc/<pid>/cmdline
while [ $# -gt 0 ]; do
  case "$1" in
    -H) if [ "$2" = "@-" ]; then hdrs="$hdrs|$(tr '\n' '|' < /dev/stdin)"; else hdrs="$hdrs|$2"; fi; shift ;;
    http://*|https://*) url="$1" ;;
  esac
  shift
done
printf '%s\t%s\n' "$url" "$hdrs" >> "$FIX/curl.log"
[ -f "$FIX/delay" ] && sleep "$(cat "$FIX/delay")"     # a slow server, for the budget cases
[ -f "$FIX/rc" ] && exit "$(cat "$FIX/rc")"
case "$url" in
  */api/flow\?*) cat "$FIX/list.json" ;;
  */api/flow/*)  id="${url##*/api/flow/}"; id="${id%%\?*}"; cat "$FIX/show-$id.json" 2>/dev/null || exit 22 ;;
  *) exit 22 ;;
esac
EOF
# tmux: the session name, so a lane with no ASK_WHO is still named
printf '#!/usr/bin/env bash\necho "%s"\n' "example-lane" > "$TMP/bin/tmux"
chmod +x "$TMP/bin/curl" "$TMP/bin/tmux"

row() { # row <id> <lane> <state> <ordered_at> <last_checkpoint_at|null>
  printf '{"id":"%s","lane":"%s","what":"Example item %s","ordered_by":"sen","ordered_at":%s,"expected_by":%s,"state":"%s","state_at":%s,"last_checkpoint_at":%s,"last_line":"","parent":null,"updated_at":%s,"stuck":null}' \
    "$1" "$2" "$1" "$4" "$(( ${4%.*} + 14400 ))" "$3" "$4" "$5" "$4"
}
list() { printf '{"count":%d,"rows":[%s]}\n' "$#" "$(IFS=,; echo "$*")" > "$FIX/list.json"; }
show() { # show <id> <row-json> <log-json-array>
  printf '{%s,"log":%s}\n' "$(printf '%s' "$2" | sed 's/^{//; s/}$//')" "$3" > "$FIX/show-$1.json"
}
# head: on EXTRA_PATH for the 6l cases only; sleeps 30 s when its arguments name SLOW_PATH (a stalled mount), else the
# real head (6l, xreview #237 r5)
mkdir -p "$TMP/slow"
printf '#!/usr/bin/env bash\ncase "$*" in *"${SLOW_PATH:-/none/}"*) sleep 30 ;; esac\nexec %s "$@"\n' "$(command -v head)" > "$TMP/slow/head"
chmod +x "$TMP/slow/head"
reset() { rm -f "$FIX"/*; printf '{"count":0,"rows":[]}\n' > "$FIX/list.json"; : > "$TMP/callout.log"; }

RC=0; ELAPSED=0
# run [stdin-json] — the hook with the test seams; env overrides come before the call.
# KEY ISOLATION (xreview #237 r1): the key is always the fake one or empty, and the key FILE seam points at a path
# that does not exist, so no case can fall through to the real ~/Projects/plan.realm.watch/data/ask.key.
FAKEKEY="k0000000000000000000000000000000000000000"
run() {
  RC=0; local t0 t0ns; t0=$(date +%s); t0ns=$(date +%s%N)
  printf '%s' "${1:-{\"hook_event_name\":\"Stop\",\"stop_hook_active\":false\}}" \
    | PATH="${ONLY_PATH:-${EXTRA_PATH:+$EXTRA_PATH:}$TMP/bin:$PATH}" FIX="$FIX" ASK_URL="${ASKURL-http://plan.test}" PLAN_URL_FILE="${PLANURLFILE-$TMP/no-plan-url}" ASK_KEY="${ASK_KEY-$FAKEKEY}" DREAMTEAM_ASK_KEY_FILE="${KEYFILE-$TMP/no-such-key}" DREAMTEAM_LANE_KEY_DIR="${LANEDIR-$TMP/no-lane-keys}" \
      ASK_WHO="${ASK_WHO-example-lane}" DREAMTEAM_AGENT_ID="${DREAMTEAM_AGENT_ID-}" DREAMTEAM_CONFIG="${CFG:-$TMP/on.json}" \
      TMUX="${TMUXV-/stub/tmux-socket,1,0}" DREAMTEAM_FLOW_BUDGET="${BUDGET-9}" DREAMTEAM_FLOW_MAX_LOGS="${MAXLOGS-8}" DREAMTEAM_FLOW_MAX_ROWS="${MAXROWS-200}" \
      DREAMTEAM_FLOW_LOG="${LOGV-$TMP/callout.log}" DREAMTEAM_FLOW_PROC="${PROCV-/proc}" BASH_XTRACEFD="${TRACEFD-}" PS4="${PS4X-+ }" bash ${TRACE:+-x} "$HOOK" >"$TMP/out" 2>"$TMP/err" 7>"$TMP/trace" || RC=$?
  ELAPSED=$(( $(date +%s) - t0 )); ELAPSED_MS=$(( ($(date +%s%N) - t0ns) / 1000000 ))
}
# LOAD SLACK (row 08e941f): the whole-second wall bounds below (`ELAPSED -le 3`, `-le 4`) pin "the hook is back inside its
# budget, not after the stand-in's 8 or 20 s". They are wall time of a bash + jq process, so a loaded host (load 10)
# reads 4 s where an idle one reads 2 and the fixed `-le 3` failed ("child-only timeout: elapsed=4s"). Each bound is
# its old value plus ls_ = half the 1-minute load average, whole seconds (0 on an idle host, 5 at load 10): a hook
# that really waits out the stand-in's sleep (8 or 20 s) is still red by a wide margin.
ls_() { local l; l=$(cut -d. -f1 /proc/loadavg 2>/dev/null); case "$l" in ''|*[!0-9]*) l=0 ;; esac; echo $(( l / 2 )); }
blocked() { [ "$RC" -eq 2 ] && grep -q 'FLOW CALLOUT' "$TMP/err"; }
allowed() { [ "$RC" -eq 0 ]; }
one_line() { [ "$(grep -c 'tmux fallback' "$TMP/callout.log")" -eq 1 ]; }      # EXACTLY one outcome line of the clean-up
loglines() { wc -l < "$TMP/callout.log" | tr -d ' '; }
calls() { if [ -f "$FIX/curl.log" ]; then wc -l < "$FIX/curl.log" | tr -d ' '; else echo 0; fi; }
# what a failure may print: URLs only, never a header line (a key must never reach the transcript, even a fake one)
urls() { if [ -f "$FIX/curl.log" ]; then cut -f1 "$FIX/curl.log" | tr '\n' ' '; fi; }

T0=1763430000   # an epoch in 2026-11

# HERMETIC CONTROL (identity leak): with a fake teammate ancestor (argv carries --agent-id leaky-mate@team) the walk DOES resolve it
# (the leak that used to fail 22 checks), and this suite's own ancestry resolves no teammate (it runs detached, see the top).
printf '#!/usr/bin/env bash\n. "%s/scripts/lib/agent-id.sh"; dt_agent_id; echo\n' "$ROOT" > "$TMP/idprobe.sh"
leak_direct=$(IDP="$TMP/idprobe.sh" env -u DREAMTEAM_AGENT_ID bash -c 'bash "$IDP"; true' x --agent-id leaky-mate@team 2>/dev/null | tr -d '\n')
own_id=$(env -u DREAMTEAM_AGENT_ID bash "$TMP/idprobe.sh" 2>/dev/null | tr -d '\n')
[ "$leak_direct" = "leaky-mate@team" ] && pass "CONTROL: under a teammate ancestor the walk resolves that teammate (the leak exists)" || fail "control: the walk gave '$leak_direct' (expected leaky-mate@team): the fixture cannot see the leak"
[ -z "$own_id" ] && pass "this suite's own ancestry resolves no teammate: the caller's identity cannot leak into a check" || fail "the suite runs under teammate '$own_id': the detached re-run did not take"

echo "── flow-callout.sh (Stop hook: say where your open rows stand) ──────────"

# 0) static
[ -f "$HOOK" ] && pass "hook script exists" || fail "hook script missing: $HOOK"
bash -n "$HOOK" 2>/dev/null && pass "hook parses" || fail "hook has a syntax error"
if command -v jq >/dev/null 2>&1; then
  jq -e '.hooks.Stop[]?.hooks[]? | select(.command | test("flow-callout.sh"))' "$ROOT/hooks/hooks.json" >/dev/null 2>&1 \
    && pass "hooks.json wires flow-callout.sh as a Stop hook" || fail "hooks.json has no Stop entry for flow-callout.sh"
  t=$(jq -r '[.hooks.Stop[]?.hooks[]? | select(.command | test("flow-callout.sh")) | .timeout] | first // 0' "$ROOT/hooks/hooks.json" 2>/dev/null)
  [ "${t:-0}" -ge 5 ] && [ "${t:-0}" -le 15 ] && pass "the Stop hook's timeout is in seconds (5–15)" || fail "Stop hook timeout $t (seconds, not ms)"
fi

# 1) POSITIVE CONTROL: an ordered row of mine with no word → blocked, the id and the verbs named
reset; A=$(row aaaa0001 example-lane ordered $T0 null); list "$A"
run
blocked && grep -q 'aaaa0001' "$TMP/err" && grep -q 'flow checkpoint aaaa0001' "$TMP/err" \
  && pass "ordered row, no word → blocked, names the id and the checkpoint verb" || fail "ordered row: rc=$RC $(cat "$TMP/err")"
grep -q 'mine=' "$FIX/curl.log" && grep -q 'open=1' "$FIX/curl.log" && pass "asks the ledger for MY open rows (mine=, open=1)" || fail "list query: $(urls)"
grep -q "X-Ask-Key: $FAKEKEY" "$FIX/curl.log" && pass "sends the ask key" || fail "no X-Ask-Key header reached curl (headers redacted)"
! grep -q "$FAKEKEY" "$FIX/argv.log" && pass "the key never rides in curl's argv (readable from /proc by any process of this uid)" || fail "the key appeared in curl's argv (redacted)"
grep -q 'X-Ask-Who: example-lane' "$FIX/curl.log" && pass "sends who it is" || fail "no X-Ask-Who (headers redacted)"
[ "$(loglines)" -eq 0 ] && pass "a block writes no outage line" || fail "block logged: $(cat "$TMP/callout.log")"

# 2) in-progress with my own checkpoint after the order → allowed
reset; B=$(row bbbb0002 example-lane in-progress $T0 $((T0+600))); list "$B"
show bbbb0002 "$B" "[{\"ts\":$T0,\"who\":\"sen\",\"event\":\"ordered\",\"note\":\"Example\"},{\"ts\":$((T0+600)),\"who\":\"example-lane\",\"event\":\"checkpoint\",\"note\":\"started\"}]"
run; allowed && pass "my checkpoint after the order → allowed" || fail "my checkpoint: rc=$RC $(cat "$TMP/err")"

# 3) in-progress only because the LEAD wrote on it (no prefix) → still silent → blocked
reset; C=$(row cccc0003 example-lane in-progress $T0 $((T0+600))); list "$C"
show cccc0003 "$C" "[{\"ts\":$T0,\"who\":\"sen\",\"event\":\"ordered\",\"note\":\"Example\"},{\"ts\":$((T0+600)),\"who\":\"sen\",\"event\":\"checkpoint\",\"note\":\"assigned to example-lane\"}]"
run; blocked && grep -q cccc0003 "$TMP/err" && pass "the lead's own note is not the lane's word → blocked" || fail "lead note: rc=$RC $(cat "$TMP/err")"
# 3b) …but the lead's note with the lane's prefix IS the lane's word (the --who workaround) → allowed
show cccc0003 "$C" "[{\"ts\":$T0,\"who\":\"sen\",\"event\":\"ordered\",\"note\":\"Example\"},{\"ts\":$((T0+600)),\"who\":\"sen\",\"event\":\"checkpoint\",\"note\":\"example-lane: order read back\"}]"
run; allowed && pass "a lead note prefixed '<lane>:' counts as the lane's word → allowed" || fail "prefixed note: rc=$RC $(cat "$TMP/err")"
# 3c) my word BEFORE the order does not count (the order is the last one)
show cccc0003 "$C" "[{\"ts\":$((T0-600)),\"who\":\"example-lane\",\"event\":\"checkpoint\",\"note\":\"old\"},{\"ts\":$T0,\"who\":\"sen\",\"event\":\"ordered\",\"note\":\"Example\"}]"
run; blocked && pass "a word before the order is not a word since it → blocked" || fail "pre-order word: rc=$RC"
# 3d) a block or a needs-jp by me is a word too
show cccc0003 "$C" "[{\"ts\":$T0,\"who\":\"sen\",\"event\":\"ordered\",\"note\":\"Example\"},{\"ts\":$((T0+60)),\"who\":\"example-lane\",\"event\":\"blocked\",\"note\":\"waiting on x\"}]"
run; allowed && pass "my block is a word → allowed" || fail "my block: rc=$RC"
# 3e) my session suffix counts as me (example-lane-8f ↔ example-lane)
show cccc0003 "$C" "[{\"ts\":$T0,\"who\":\"sen\",\"event\":\"ordered\",\"note\":\"Example\"},{\"ts\":$((T0+60)),\"who\":\"example-lane-8f\",\"event\":\"checkpoint\",\"note\":\"moving\"}]"
run; allowed && pass "another session of my lane spoke → allowed" || fail "lane family: rc=$RC"

# 4) two silent rows → both named; a done row in the answer is ignored
reset; D1=$(row dddd0004 example-lane ordered $T0 null); D2=$(row dddd0005 example-lane ordered $T0 null); D3=$(row dddd0006 example-lane done $T0 $((T0+9)))
list "$D1" "$D2" "$D3"; run
blocked && grep -q dddd0004 "$TMP/err" && grep -q dddd0005 "$TMP/err" && ! grep -q dddd0006 "$TMP/err" \
  && pass "every silent row is named; a closed row is not" || fail "two rows: rc=$RC $(cat "$TMP/err")"

# 5) nothing open → allowed, no log line, exactly one request
reset; run; allowed && [ "$(loglines)" -eq 0 ] && [ "$(calls)" -eq 1 ] && pass "no open rows → allowed with one request" || fail "empty: rc=$RC calls=$(calls)"

# 6) FAIL OPEN with ONE logged line: the server unreachable
reset; echo 7 > "$FIX/rc"; run
allowed && [ "$(loglines)" -eq 1 ] && grep -qi 'unreach\|could not\|no answer\|outage' "$TMP/callout.log" \
  && pass "plan unreachable → allowed, one logged line" || fail "outage: rc=$RC log=[$(cat "$TMP/callout.log")]"
# 6b) an HTTP error (401 with -f → 22)
reset; echo 22 > "$FIX/rc"; run
allowed && [ "$(loglines)" -eq 1 ] && pass "an HTTP error → allowed, one logged line" || fail "http error: rc=$RC log=[$(cat "$TMP/callout.log")]"
# 6c) nonsense instead of JSON
reset; echo "<html>sorry</html>" > "$FIX/list.json"; run
allowed && [ "$(loglines)" -eq 1 ] && pass "a non-JSON answer → allowed, one logged line" || fail "non-json: rc=$RC log=[$(cat "$TMP/callout.log")]"
# 6d) the show call fails for one row → that row is treated as unchecked (allowed), logged once; a silent ordered row still blocks
reset; E1=$(row eeee0007 example-lane in-progress $T0 $((T0+5))); list "$E1"; run
allowed && [ "$(loglines)" -eq 1 ] && pass "an unreadable row log → that row unchecked, one logged line" || fail "show fail: rc=$RC log=[$(cat "$TMP/callout.log")]"
reset; list "$E1" "$(row eeee0008 example-lane ordered $T0 null)"; run
blocked && grep -q eeee0008 "$TMP/err" && pass "…while a plainly silent row still blocks" || fail "mixed: rc=$RC"

# 6e) xreview #237 r1: a MALFORMED row detail is not proof of silence: HTML, invalid JSON, {} (no log), a log that
#     is not an array, or another row's detail → that row unchecked (allowed), one logged line
G=$(row 99990001 example-lane in-progress $T0 $((T0+5)))
TWO_DETAILS='{"id":"99990001","log":[{"ts":1,"who":"example-lane","event":"checkpoint","note":"ok"}]}
{"id":"99990001","log":[]}'
BAD_TS='{"id":"99990001","log":[{"ts":"1","who":"sen","event":"ordered","note":"x"},{"ts":"2","who":"other","event":"checkpoint","note":"y"}]}'
BAD_WHO='{"id":"99990001","log":[{"ts":1,"who":"sen","event":"ordered","note":"x"},{"ts":2,"who":42,"event":"checkpoint","note":"y"}]}'
BAD_ENTRY='{"id":"99990001","log":[{"ts":1,"who":"sen","event":"ordered","note":"x"},"not an entry"]}'
for shape in '<html>sorry</html>' '{' '{}' '{"id":"99990001","log":"nope"}' '{"id":"other000","log":[]}' '[]' '' "$TWO_DETAILS" "$BAD_TS" "$BAD_WHO" "$BAD_ENTRY"; do
  reset; list "$G"; printf '%s\n' "$shape" > "$FIX/show-99990001.json"; run
  allowed && [ "$(loglines)" -eq 1 ] && pass "malformed row detail ${shape:0:12} → unchecked, allowed, one logged line" \
    || fail "malformed detail ${shape:0:12}: rc=$RC log=[$(cat "$TMP/callout.log")]"
done

# 6f) xreview #237 r1: the whole stop fits one budget. A slow server (1 s per call) with a 2 s budget: the list and
#     at most one row log are read, the rest are reported as unchecked, and the hook returns within the budget.
reset; H1=$(row 88880001 example-lane in-progress $((T0+3)) $((T0+9))); H2=$(row 88880002 example-lane in-progress $((T0+2)) $((T0+9))); H3=$(row 88880003 example-lane in-progress $((T0+1)) $((T0+9)))
SPOKE="[{\"ts\":$T0,\"who\":\"sen\",\"event\":\"ordered\",\"note\":\"x\"},{\"ts\":$((T0+9)),\"who\":\"example-lane\",\"event\":\"checkpoint\",\"note\":\"ok\"}]"
list "$H1" "$H2" "$H3"; show 88880001 "$H1" "$SPOKE"; show 88880002 "$H2" "$SPOKE"; show 88880003 "$H3" "$SPOKE"; echo 1 > "$FIX/delay"
BUDGET=2 run
allowed && [ "$ELAPSED" -le "$(( 4 + $(ls_) ))" ] && [ "$(calls)" -le 2 ] && [ "$(loglines)" -eq 1 ] && grep -q 'budget' "$TMP/callout.log" \
  && pass "a slow ledger: stops at the budget (${ELAPSED}s, $(calls) calls), the unchecked rows logged once" \
  || fail "budget: rc=$RC elapsed=${ELAPSED}s calls=$(calls) log=[$(cat "$TMP/callout.log")]"
rm -f "$FIX/delay"
# 6f2) xreview #237 r2: the clock starts before ANY external command, the tmux fallback included. A tmux that takes
#      1.5 s and a server that takes 4.6 s, under a 6 s budget: the list is read, the row log is not (budget). With the
#      clock started after tmux the row log would be read. The first jq takes 1 s here, a slow start on purpose: under
#      load on 2026-12-27 the start-up alone spent the 0.8 s a 3 s budget left, and the list was never asked for. These
#      numbers leave over 2 s on top of that slow start.
reset; printf '#!/usr/bin/env bash\nsleep 1.5; echo example-lane\n' > "$TMP/bin/tmux"
mkdir -p "$TMP/slowjq"; rm -f "$TMP/slowjq/began"
printf '#!/usr/bin/env bash\n[ -e "%s" ] || { : > "%s"; sleep 1; }\nexec "%s" "$@"\n' "$TMP/slowjq/began" "$TMP/slowjq/began" "$(command -v jq)" > "$TMP/slowjq/jq"; chmod +x "$TMP/slowjq/jq"
list "$H1"; show 88880001 "$H1" "$SPOKE"; echo 4.6 > "$FIX/delay"
ASK_WHO="" BUDGET=6 EXTRA_PATH="$TMP/slowjq" run
[ -e "$TMP/slowjq/began" ] && pass "the slow start was in this run" || fail "the slow start never ran: the next check says less than it claims"
allowed && [ "$ELAPSED" -le "$(( 8 + $(ls_) ))" ] && [ "$(calls)" -eq 1 ] && grep -q 'budget' "$TMP/callout.log" \
  && pass "a slow tmux fallback spends the same budget: list only (${ELAPSED}s, $(calls) call), the row logged as past the budget" \
  || fail "tmux on the clock: rc=$RC elapsed=${ELAPSED}s calls=$(calls) log=[$(cat "$TMP/callout.log")]"
rm -f "$FIX/delay"; printf '#!/usr/bin/env bash\necho "%s"\n' "example-lane" > "$TMP/bin/tmux"
# 6f3) xreview #237 r3: a tmux that ignores TERM is killed after the grace period; the hook returns within the budget
#      plus that grace (BUDGET 2: the tmux call gets at most 2 s, then -k 1), with no identity → allowed
reset; printf '#!/usr/bin/env bash\necho $$ > "%s"\ntrap "" TERM\nsleep 20\n' "$TMP/tmux.pid" > "$TMP/bin/tmux"; rm -f "$TMP/tmux.pid"; list "$(row ffff0022 example-lane ordered $T0 null)"
ASK_WHO="" BUDGET=2 run
allowed && [ "$ELAPSED" -le "$(( 3 + $(ls_) ))" ] && [ "$(calls)" -eq 0 ] && pass "a TERM-ignoring tmux does not hold the hook: back in ${ELAPSED}s, nothing asked" || fail "TERM-ignoring tmux: rc=$RC elapsed=${ELAPSED}s calls=$(calls)"
#      …and it is KILLED by the hook itself before the hook returns: checked the moment the hook is back, no waiting
if [ -s "$TMP/tmux.pid" ] && ! kill -0 "$(cat "$TMP/tmux.pid")" 2>/dev/null; then pass "the TERM-ignoring tmux is gone when the hook returns"; else fail "the TERM-ignoring tmux is still alive when the hook returns (pid $(cat "$TMP/tmux.pid" 2>/dev/null))"; fi
one_line && grep -q 'tmux fallback overran its bound: .* signalled (TERM, then KILL after [0-9]* ms); none left' "$TMP/callout.log" && pass "…and the outcome is one logged line: what was signalled, and that none is left" || fail "no clean-up outcome in the log: [$(cat "$TMP/callout.log")]"
# 6f4) 2026-11-24, CHECK dreamteam-audit red on familiar since 11-22: a timeout that signals ONLY its direct child,
#      never the process group. That is uutils coreutils 0.10.0 (Ubuntu 26.04; measured on familiar: a forked
#      grandchild outlived `timeout -k 1 2` and held the caller's $( ) for its whole life, 7.0 s against 3.0 s with
#      GNU 9.4). The stand-in below is that behaviour on any host; the tmux here forks, as a wrapper script does.
mkdir -p "$TMP/uu"; cat > "$TMP/uu/timeout" <<'S'
#!/usr/bin/env bash
k=0; [ "$1" = -k ] && { k=$2; shift 2; }; s=$1; shift
"$@" & c=$!
( sleep "$s"; kill -TERM "$c" 2>/dev/null; sleep "$k"; kill -KILL "$c" 2>/dev/null ) > /dev/null 2>&1 &
w=$!; wait "$c"; rc=$?; kill "$w" 2>/dev/null; exit "$rc"
S
chmod +x "$TMP/uu/timeout"
#      The wrapper AND the child it forks are both recorded (pid and start time) and both must be gone when the hook
#      returns: the hook's own clean-up, by session, does that; it no longer rests on what any timeout kills.
ident() { local st f; st=$(cat "/proc/$1/stat" 2>/dev/null) || return 0; st=${st##*) }; read -r -a f <<< "$st"; printf '%s' "${f[19]:-}"; }
reset; rm -f "$TMP"/w.id "$TMP"/c.id
cat > "$TMP/bin/tmux" <<S
#!/usr/bin/env bash
trap "" TERM
sleep 8 &
echo "\$\$" > "$TMP/w.id"; echo "\$!" > "$TMP/c.id"
wait
echo late-name
S
list "$(row ffff0023 example-lane ordered $T0 null)"
EXTRA_PATH="$TMP/uu" ASK_WHO="" BUDGET=2 run
allowed && [ "$ELAPSED" -le "$(( 3 + $(ls_) ))" ] && [ "$(calls)" -eq 0 ] && pass "a timeout that kills only its child (uutils): a tmux whose forked child keeps the pipe does not hold the hook (${ELAPSED}s)" || fail "child-only timeout: rc=$RC elapsed=${ELAPSED}s calls=$(calls)"
w=$(cat "$TMP/w.id" 2>/dev/null); c=$(cat "$TMP/c.id" 2>/dev/null)
if [ -n "$w" ] && [ -n "$c" ] && [ "$w" != "$c" ] && ! kill -0 "$w" 2>/dev/null && ! kill -0 "$c" 2>/dev/null; then pass "…and BOTH the wrapper and its forked child are gone when the hook returns (recorded pids $w and $c)"
else fail "left behind after the hook returned: wrapper ${w:-?} $(kill -0 "$w" 2>/dev/null && echo ALIVE || echo gone), forked child ${c:-?} $(kill -0 "$c" 2>/dev/null && echo ALIVE || echo gone)"; fi
one_line && grep -q 'tmux fallback overran its bound: 2 process(es) of its pid tree (root [0-9]*) signalled (TERM, then KILL after [0-9]* ms); none left' "$TMP/callout.log" && pass "…reported: 2 processes of its session signalled, TERM then KILL, none left" || fail "clean-up outcome not reported: [$(cat "$TMP/callout.log")]"
#      a child that takes TERM: no KILL is needed, and the line says so
reset; printf '#!/usr/bin/env bash\nsleep 8\n' > "$TMP/bin/tmux"; list "$(row ffff0026 example-lane ordered $T0 null)"
ASK_WHO="" BUDGET=2 run
allowed && one_line && grep -q 'signalled (TERM); none left' "$TMP/callout.log" && pass "a slow tmux that takes TERM: ended with TERM alone, reported, no KILL" || fail "TERM-only clean-up: rc=$RC log=[$(cat "$TMP/callout.log")]"
reset; printf '#!/usr/bin/env bash\necho "%s"\n' "example-lane" > "$TMP/bin/tmux"; list "$(row ffff0024 example-lane ordered $T0 null)"; show ffff0024 "$(row ffff0024 example-lane ordered $T0 null)" "[]"
EXTRA_PATH="$TMP/uu" ASK_WHO="" BUDGET=9 run
blocked && pass "under that timeout the tmux fallback still names the lane (the silent row blocks)" || fail "child-only timeout, fallback identity: rc=$RC err=[$(head -c 200 "$TMP/err")]"
one_line && grep -q 'tmux fallback: nothing left of its process tree (pid [0-9]*): nothing signalled$' "$TMP/callout.log" && pass "a tmux that answered and exited: ONE outcome line all the same (nothing left of its process tree, nothing signalled)" || fail "clean exit, outcome line: [$(cat "$TMP/callout.log")]"
#      The lead's ruling on #292 (comment 7227928426), four points, each red against the round-3 hook.
REALSLEEP="$(command -v sleep)"; REALSETSID="$(command -v setsid)"
#      (A) the grace is min(1 s, what is left of the budget), and the hook is back inside budget + confirmation
reset; printf '#!/usr/bin/env bash\ntrap "" TERM\nsleep 20\n' > "$TMP/bin/tmux"; list "$(row ffff0028 example-lane ordered $T0 null)"
#      LOAD-PROOF BOUND (row 08e941f): the hook's budget and grace are read from ITS clock and stay exact, but the wall
#      time of the whole process (bash start-up, jq, the clean-up's /proc walk) is not: a loaded host (load 7 to 9) took
#      3561 ms where an idle one takes ~2100 against the old fixed 2600. What the bound pins is "back inside budget +
#      grace + confirmation, never the stand-in's 20 s", so the allowance is the fixed 600 ms plus FOUR times the
#      hook's own measured overhead on a trivial answer, taken just before and just after (the larger counts). A hook
#      that waited out the 20 s sleep still fails by a wide margin (perturbation: 'hook-slow-after-cleanup').
ovh() { reset; printf '#!/usr/bin/env bash\necho "%s"\n' "example-lane" > "$TMP/bin/tmux"; list "$(row ffff0e01 example-lane ordered $T0 null)"; show ffff0e01 "$(row ffff0e01 example-lane ordered $T0 null)" "[]"; ASK_WHO="" BUDGET=9 run; }
ovh; o1=$ELAPSED_MS
reset; printf '#!/usr/bin/env bash\ntrap "" TERM\nsleep 20\n' > "$TMP/bin/tmux"; list "$(row ffff0028 example-lane ordered $T0 null)"
ASK_WHO="" BUDGET=2 run; t_hook=$ELAPSED_MS; g=$(sed -n 's/.*then KILL after \([0-9]*\) ms.*/\1/p' "$TMP/callout.log"); rc_g=$RC; log_g=$(cat "$TMP/callout.log")
ovh; o2=$ELAPSED_MS; [ "$o2" -gt "$o1" ] && o1=$o2; hook_max=$(( 2000 + 600 + 4 * o1 ))
RC=$rc_g; printf '%s\n' "$log_g" > "$TMP/callout.log"
g=$(sed -n 's/.*then KILL after \([0-9]*\) ms.*/\1/p' "$TMP/callout.log")
allowed && one_line && [ -n "$g" ] && [ "$g" -le 1000 ] && [ "$t_hook" -le "$hook_max" ] && pass "budget 2 s, a TERM-ignoring tmux: grace ${g} ms (at most what was left), the hook back in ${t_hook} ms (bound ${hook_max}: 2600 + 4 x the measured ${o1} ms overhead)" || fail "grace from the budget: g=${g:-none} hook=${t_hook}ms bound=${hook_max}ms rc=$RC log=[$(cat "$TMP/callout.log")]"
#      (B) the budget is SPENT before TERM: no grace at all, and no wait once the budget is gone. The budget is spent
#          through the hook's CLOCK, not through real time (#309): a stand-in `date` answers the one form the hook
#          reads its clock with (+%s%N) an hour ahead once the stand-in tmux has answered (clock.jump), so the budget is
#          gone by the time the clean-up starts whatever the host's load. The old way, one slow `sleep` inside the
#          clean-up's first 150 ms wait, failed whenever a loaded host used up those 150 ms before the hook slept:
#          the budget was then NOT spent at TERM and the case read "KILL after 1000 ms". Any `sleep` the hook calls
#          is still recorded (and slow): with the budget spent there must be none.
REALDATE="$(command -v date)"
mkdir -p "$TMP/slowsleep"; printf '#!/bin/sh\necho x >> "%s/sleep.calls"\nexec "%s" 2.5\n' "$TMP" "$REALSLEEP" > "$TMP/slowsleep/sleep"
printf '#!/bin/sh\nif [ "$1" = "+%%s%%N" ] && [ -e "%s/clock.jump" ]; then echo $(( $("%s" +%%s%%N) + 3600000000000 )); else exec "%s" "$@"; fi\n' "$TMP" "$REALDATE" "$REALDATE" > "$TMP/slowsleep/date"; chmod +x "$TMP/slowsleep/sleep" "$TMP/slowsleep/date"
reset; rm -f "$TMP/sleep.calls" "$TMP/ch.pid" "$TMP/clock.jump"; printf '#!/usr/bin/env bash\n(trap "" TERM; echo $BASHPID > "%s/ch.pid"; exec "%s" 20) &\n: > "%s/clock.jump"\necho example-lane\nwait\n' "$TMP" "$REALSLEEP" "$TMP" > "$TMP/bin/tmux"; list "$(row ffff0027 example-lane ordered $T0 null)"
EXTRA_PATH="$TMP/slowsleep" ASK_WHO="" BUDGET=2 run
g=$(sed -n 's/.*then KILL after \([0-9]*\) ms.*/\1/p' "$TMP/callout.log"); "$REALSLEEP" 0.3; ch=$(cat "$TMP/ch.pid" 2>/dev/null)
one_line && [ -e "$TMP/clock.jump" ] && [ "$g" = 0 ] && [ ! -s "$TMP/sleep.calls" ] && [ -n "$ch" ] && ! kill -0 "$ch" 2>/dev/null && pass "budget spent before TERM: grace 0 ms (not raised), KILL at once, no wait after the budget is gone (no sleep at all), the TERM-ignoring child gone" || fail "spent budget: g=${g:-none} sleeps=$(grep -c x "$TMP/sleep.calls" 2>/dev/null) child=${ch:-?} log=[$(cat "$TMP/callout.log")]"
rm -f "$TMP/clock.jump"
#      (C) a process table that cannot be READ is a failed clean-up, never "nothing left": exit 1, one line
mkdir -p "$TMP/noproc"
reset; printf '#!/usr/bin/env bash\nexec "%s" 4\n' "$REALSLEEP" > "$TMP/bin/tmux"; list "$(row ffff0029 example-lane ordered $T0 null)"
PROCV="$TMP/noproc" ASK_WHO="" BUDGET=2 run
[ "$RC" -eq 1 ] && one_line && grep -q "the process table ($TMP/noproc) could not be read: what the call left behind (pid [0-9]*) was NOT CHECKED" "$TMP/callout.log" && grep -q 'could not be cleaned up or checked' "$TMP/err" && pass "an unreadable process table: the clean-up FAILED: exit 1, one line saying so, the reason on stderr" || fail "unreadable table: rc=$RC log=[$(cat "$TMP/callout.log")] err=[$(head -c 160 "$TMP/err")]"
#          …and a block is still a block (exit 2 wins over exit 1); the failure is in the log
reset; printf '#!/usr/bin/env bash\necho "%s"\n' "example-lane" > "$TMP/bin/tmux"; list "$(row ffff002b example-lane ordered $T0 null)"; show ffff002b "$(row ffff002b example-lane ordered $T0 null)" "[]"
PROCV="$TMP/noproc" ASK_WHO="" BUDGET=9 run
blocked && one_line && grep -q 'NOT CHECKED' "$TMP/callout.log" && pass "a silent row still blocks (exit 2) when the clean-up could not be checked; the log has the line" || fail "block with failed clean-up: rc=$RC log=[$(cat "$TMP/callout.log")]"
#      (D) STILL ALIVE: the table the hook reads is a FROZEN copy (entries are added, never removed), so what the hook
#          signalled still shows after KILL: exit 1, one line naming it.
#          Nothing copies the table from outside: each bash of the case writes its OWN entry before its first command
#          (BASH_ENV), so the hook is in the table before it can read it, and the call it starts is there before it
#          prints or sleeps. A background loop that copied /proc lagged behind on a loaded host (load 28 to 42, 12-27:
#          a pass took 0.5 to 4.7 s), the hook did not find itself, and the case read "could not be read".
FP="$TMP/fproc"; mkdir -p "$FP"
printf 'if mkdir "%s/$$" 2>/dev/null; then IFS= read -r FP_ST < "/proc/$$/stat" && printf "%%s\\n" "$FP_ST" > "%s/$$/stat"; unset FP_ST; fi\n' "$FP" "$FP" > "$TMP/selfentry"
reset; printf '#!/usr/bin/env bash\nexec "%s" 6\n' "$REALSLEEP" > "$TMP/bin/tmux"; list "$(row ffff002d example-lane ordered $T0 null)"
BASH_ENV="$TMP/selfentry" PROCV="$FP" ASK_WHO="" BUDGET=4 run
[ "$RC" -eq 1 ] && one_line && grep -q 'tmux fallback overran its bound: 1 process(es) of its pid tree (root [0-9]*) signalled (TERM, then KILL after [0-9]* ms); STILL ALIVE: [0-9]' "$TMP/callout.log" && grep -q 'could not be cleaned up or checked' "$TMP/err" && pass "a process the table still shows after KILL: STILL ALIVE, exit 1, exactly one outcome line" || fail "still alive: rc=$RC log=[$(cat "$TMP/callout.log")] err=[$(head -c 120 "$TMP/err")]"
#          …and on the same frozen table with the budget SPENT before TERM (the clock seam of (B)): nothing is waited
#          for after KILL either. No sleep at all; with a wait that ignored the budget there would be one.
#          The stand-in tmux is in the table by its own entry; it writes its child's (a subshell reads no BASH_ENV)
#          BEFORE it jumps the clock and answers, so the hook's first reading holds the whole tree.
cat > "$TMP/bin/tmux" <<EOF
#!/usr/bin/env bash
(trap "" TERM; exec "$REALSLEEP" 20) & c=\$!
mkdir -p "$FP/\$c"; cat "/proc/\$c/stat" > "$FP/\$c/stat"
: > "$TMP/clock.jump"
echo example-lane
wait
EOF
reset; rm -f "$TMP/sleep.calls" "$TMP/clock.jump"; list "$(row ffff002e example-lane ordered $T0 null)"
BASH_ENV="$TMP/selfentry" EXTRA_PATH="$TMP/slowsleep" PROCV="$FP" ASK_WHO="" BUDGET=4 run
one_line && [ -e "$TMP/clock.jump" ] && grep -q 'signalled (TERM, then KILL after 0 ms); STILL ALIVE: [0-9]' "$TMP/callout.log" && [ ! -s "$TMP/sleep.calls" ] && [ "$RC" -ne 0 ] && pass "budget spent and the table still showing the tree after KILL: no confirmation wait (no sleep at all), STILL ALIVE, a non-zero exit" || fail "spent budget on the frozen table: rc=$RC sleeps=$(grep -c x "$TMP/sleep.calls" 2>/dev/null) log=[$(cat "$TMP/callout.log")]"
rm -f "$TMP/clock.jump"
#      (E) a STALE SESSION ID: the id the call prints belongs to a process outside the tree the hook started (a
#          session leader of its own). It is never signalled; the hook's own child is. The stand-in setsid prints
#          the bystander's id and then lingers without a name.
"$REALSETSID" "$REALSLEEP" 30 & BY=$!; "$REALSLEEP" 0.2
[ "$(ps -o sid= -p "$BY" 2>/dev/null | tr -d ' ')" = "$BY" ] && pass "fixture: the bystander ($BY) leads a session of its own" || fail "fixture: the bystander is not a session leader"
reset; rm -f "$TMP/ss.pid"; printf '#!/usr/bin/env bash\necho $$ > "%s"\necho %s\nexec "%s" 20\n' "$TMP/ss.pid" "$BY" "$REALSLEEP" > "$TMP/bin/setsid"; chmod +x "$TMP/bin/setsid"; list "$(row ffff002c example-lane ordered $T0 null)"
ASK_WHO="" BUDGET=2 run; rm -f "$TMP/bin/setsid"
sp=$(cat "$TMP/ss.pid" 2>/dev/null)
allowed && kill -0 "$BY" 2>/dev/null && one_line && grep -q "tmux fallback overran its bound: 1 process(es) of its pid tree (root $sp) signalled (TERM); none left" "$TMP/callout.log" && [ -n "$sp" ] && ! kill -0 "$sp" 2>/dev/null && pass "a printed session id that belongs to a process outside the tree: that process is never signalled; the hook's own child ($sp) is ended" || fail "stale session id: rc=$RC bystander $(kill -0 "$BY" 2>/dev/null && echo alive || echo KILLED) child ${sp:-?} $(kill -0 "$sp" 2>/dev/null && echo ALIVE || echo gone) log=[$(cat "$TMP/callout.log")]"
kill "$BY" 2>/dev/null; wait "$BY" 2>/dev/null
#      a name that did not arrive WHOLE before the bound (no newline) is no identity: a truncated name could be
#      another lane's. The row below belongs to the truncated name; it is never asked for.
reset; printf '#!/usr/bin/env bash\nprintf "example-la"\nsleep 4\n' > "$TMP/bin/tmux"; list "$(row ffff0025 example-la ordered $T0 null)"; show ffff0025 "$(row ffff0025 example-la ordered $T0 null)" "[]"
ASK_WHO="" BUDGET=2 run
allowed && [ "$(calls)" -eq 0 ] && pass "a tmux line that did not arrive whole is no identity: nothing asked, the stop allowed" || fail "partial tmux line: rc=$RC calls=$(calls) err=[$(head -c 160 "$TMP/err")]"
printf '#!/usr/bin/env bash\necho "%s"\n' "example-lane" > "$TMP/bin/tmux"

# 6h) xreview #237 r2: a malformed LIST reply allows with the promised log line, shape by shape (like 6e)
TWO_DOCS='{"rows":[{"id":"aaaa0001","state":"ordered","what":"x"}]}
{"rows":[]}'
for shape in '<html>sorry</html>' '{' '{}' '[]' '{"rows":"nope"}' '{"count":1}' '{"rows":[1,2]}' 'null' '' "$TWO_DOCS"; do
  reset; printf '%s\n' "$shape" > "$FIX/list.json"; run
  allowed && [ "$(loglines)" -eq 1 ] && [ "$(calls)" -eq 1 ] && pass "malformed list ${shape:0:12} → allowed, one logged line" \
    || fail "malformed list ${shape:0:12}: rc=$RC calls=$(calls) log=[$(cat "$TMP/callout.log")]"
done

# 6j) xreview #237 r4: a row the ledger returns under another lane's name is not this lane's to answer for: it is
#     filtered out before counting (the ledger's own family rule: the name itself, or the same lane under another
#     session suffix); a row of this lane's family still counts
reset; list "$(row 5555000a other-lane ordered $T0 null)"; run
allowed && [ "$(loglines)" -eq 0 ] && pass "a row owned by another lane is ignored" || fail "other lane's row: rc=$RC $(cat "$TMP/err" | head -2)"
reset; list "$(row 5555000b example-lane-8f ordered $T0 null)"; run
blocked && grep -q 5555000b "$TMP/err" && pass "a row of this lane under another session suffix still counts" || fail "lane family row: rc=$RC"
reset; list "$(row 5555000c example-lane ordered $T0 null)" "$(row 5555000d other-lane ordered $T0 null)"; run
blocked && grep -q 5555000c "$TMP/err" && ! grep -q 5555000d "$TMP/err" && pass "mixed owners: only this lane's row is named" || fail "mixed owners: rc=$RC $(grep -c '^  5555' "$TMP/err")"

# 6k) xreview #237 r4: nothing the hook touches may hang it: a FIFO where the key file should be, or where the log
#     should be (no reader), and the hook is back within the budget
reset; mkfifo "$TMP/key.fifo"; list "$(row 5555000e example-lane ordered $T0 null)"
ASK_KEY="" KEYFILE="$TMP/key.fifo" BUDGET=2 run
allowed && [ "$ELAPSED" -le "$(( 4 + $(ls_) ))" ] && [ "$(calls)" -eq 0 ] && pass "a FIFO at the key path: no hang (${ELAPSED}s), no key, allowed" || fail "key fifo: rc=$RC elapsed=${ELAPSED}s calls=$(calls)"
rm -f "$TMP/key.fifo"
# a SYMLINK at the key path pointing at a real key file: the regular-file-and-not-a-link rule refuses it (no key, the
# hook steps aside) even though the read itself would succeed. This pins the type check on its own now that the 1 s
# timeout also cuts a FIFO read short (r5: key-path-type-unchecked had gone green).
printf '%s' "$FAKEKEY" > "$TMP/key.real"; ln -sf "$TMP/key.real" "$TMP/key.link"
reset; list "$(row 55550013 example-lane ordered $T0 null)"
ASK_KEY="" KEYFILE="$TMP/key.link" run
allowed && [ "$(calls)" -eq 0 ] && [ "$(loglines)" -eq 1 ] && pass "a symlink at the key path is never read: no key, allowed, said" || fail "key symlink: rc=$RC calls=$(calls) log=[$(cat "$TMP/callout.log")]"
# r6 item 3: the 1 s read bounds honour a smaller remaining budget: min(1 s, what is left), floored at 0.1 s. A budget
# of 0 (nothing left from the first line) and a stalled config read: the read is cut at the floor and the hook is
# back in well under a second, said, allowed (a fixed 1 s read keeps it a full second); measured in ms. This case
# does not depend on identity (the tmux fallback is skipped when the runner's own agent id is found, note above).
reset; list "$(row 55550014 example-lane ordered $T0 null)"
EXTRA_PATH="$TMP/slow" SLOW_PATH="$TMP/on.json" BUDGET=0 run
allowed && [ "$ELAPSED_MS" -le "$(( 600 + $(ls_) * 500 ))" ] && [ "$(calls)" -eq 0 ] && grep -q "timed out" "$TMP/callout.log" && pass "a stalled read with no budget left is cut at the 0.1 s floor (${ELAPSED_MS} ms), not a full second" || fail "budget-capped read: rc=$RC elapsed=${ELAPSED_MS}ms calls=$(calls) log=[$(cat "$TMP/callout.log")]"

# 6l) xreview #237 r5: the reads are TIME-bounded too, not only byte-bounded: a stalled mount at the key path or at the
#     config (the head stub on EXTRA_PATH sleeps 30 s when its arguments name SLOW_PATH, else runs the real head), and
#     a FIFO at the config. Each: back within the budget, said in the log, allowed (fail open).
printf '%s' "$FAKEKEY" > "$TMP/key.ok"
reset; list "$(row 5555000f example-lane ordered $T0 null)"
EXTRA_PATH="$TMP/slow" SLOW_PATH="$TMP/key.ok" ASK_KEY="" KEYFILE="$TMP/key.ok" BUDGET=2 run
allowed && [ "$ELAPSED" -le "$(( 4 + $(ls_) ))" ] && [ "$(calls)" -eq 0 ] && pass "a stalled key read is cut at 1 s (${ELAPSED}s): no key, allowed" || fail "stalled key: rc=$RC elapsed=${ELAPSED}s calls=$(calls)"
reset; list "$(row 55550010 example-lane ordered $T0 null)"
EXTRA_PATH="$TMP/slow" SLOW_PATH="$TMP/on.json" BUDGET=2 run
allowed && [ "$ELAPSED" -le "$(( 4 + $(ls_) ))" ] && [ "$(calls)" -eq 0 ] && grep -q "timed out" "$TMP/callout.log" && pass "a stalled config read is cut at 1 s (${ELAPSED}s): said, allowed" || fail "stalled config: rc=$RC elapsed=${ELAPSED}s calls=$(calls) log=[$(cat "$TMP/callout.log")]"
reset; mkfifo "$TMP/cfg.fifo"; list "$(row 55550011 example-lane ordered $T0 null)"
CFG="$TMP/cfg.fifo" BUDGET=2 run
allowed && [ "$ELAPSED" -le "$(( 4 + $(ls_) ))" ] && [ "$(calls)" -eq 0 ] && grep -q "not a regular file" "$TMP/callout.log" && pass "a FIFO at the config is never opened: said, allowed" || fail "config fifo: rc=$RC elapsed=${ELAPSED}s log=[$(cat "$TMP/callout.log")]"
rm -f "$TMP/cfg.fifo"
reset; list "$(row 55550012 example-lane ordered $T0 null)"
EXTRA_PATH="$TMP/slow" SLOW_PATH="$TMP/unrelated" run
blocked && grep -q 55550012 "$TMP/err" && pass "the slow head stub on an unrelated path changes nothing: the row still blocks (control)" || fail "slow stub control: rc=$RC"
reset; mkfifo "$TMP/log.fifo"; echo 7 > "$FIX/rc"
: > "$TMP/callout.log"; LOGV="$TMP/log.fifo" BUDGET=2 run; rm -f "$FIX/rc"
allowed && [ "$ELAPSED" -le "$(( 4 + $(ls_) ))" ] && pass "a FIFO at the log path: the outage note does not hang (${ELAPSED}s), allowed" || fail "log fifo: rc=$RC elapsed=${ELAPSED}s"
rm -f "$TMP/log.fifo"

# 6i) xreview #237 r3: ordered rows cost no request, but a flood of them must not run past the deadline either: at
#     most MAX_ROWS rows (newest first) are judged at all, the rest reported, and the whole thing stays quick
reset; flood=(); for i in $(seq 1000 1299); do flood+=("$(row "6666$i" example-lane ordered $((T0+i)) null)"); done
list "${flood[@]}"; MAXROWS=50 run
blocked && [ "$ELAPSED" -le "$(( 4 + $(ls_) ))" ] && [ "$(loglines)" -eq 1 ] && grep -q 'row cap' "$TMP/callout.log" && grep -q '66661299' "$TMP/err" && ! grep -q '66661000' "$TMP/err" \
  && pass "300 ordered rows, row cap 50: blocked on the newest 50 in ${ELAPSED}s, 250 reported past the row cap" \
  || fail "ordered flood: rc=$RC elapsed=${ELAPSED}s log=[$(cat "$TMP/callout.log")] named=$(grep -c '^  6666' "$TMP/err")"

# 6g) xreview #237 r1: the row-log cap is visible, newest rows first. Nine in-progress rows, the OLDEST silent: with
#     the cap at 8 the oldest is not read and the log says so; with the cap at 9 it is read and blocks.
reset; rows9=(); for i in 1 2 3 4 5 6 7 8 9; do r=$(row 7777000$i example-lane in-progress $((T0+100-i)) $((T0+200))); rows9+=("$r"); show 7777000$i "$r" "$SPOKE"; done
show 77770009 "${rows9[8]}" "[{\"ts\":$((T0+91)),\"who\":\"sen\",\"event\":\"ordered\",\"note\":\"x\"}]"   # the oldest: silent
list "${rows9[@]}"; run
allowed && [ "$(loglines)" -eq 1 ] && grep -q 'cap' "$TMP/callout.log" && grep -q '77770001' "$FIX/curl.log" && ! grep -q '77770009' "$FIX/curl.log" \
  && pass "9 rows, cap 8: the newest 8 are read, the oldest is reported unchecked" || fail "cap: rc=$RC log=[$(cat "$TMP/callout.log")] $(urls)"
rm -f "$FIX/curl.log" "$FIX/argv.log"; : > "$TMP/callout.log"; MAXLOGS=9 run     # same fixtures, a wider cap
blocked && grep -q 77770009 "$TMP/err" && [ "$(loglines)" -eq 0 ] && pass "cap 9: the oldest row is read and blocks, nothing unchecked" || fail "cap 9: rc=$RC log=[$(cat "$TMP/callout.log")]"

# 7) no key → allowed, one logged line, no request
reset; ASK_KEY="" run; allowed && [ "$(loglines)" -eq 1 ] && [ "$(calls)" -eq 0 ] && pass "no ask key → allowed, logged, nothing asked" || fail "no key: rc=$RC calls=$(calls) log=[$(cat "$TMP/callout.log")]"
# 7b) the key FILE seam is honoured (a file the test owns, never the real one), and its content never reaches argv
reset; printf '%s\n' "$FAKEKEY" > "$TMP/own.key"; list "$(row ffff0020 example-lane ordered $T0 null)"
ASK_KEY="" KEYFILE="$TMP/own.key" run
blocked && grep -q "X-Ask-Key: $FAKEKEY" "$FIX/curl.log" && ! grep -q "$FAKEKEY" "$FIX/argv.log" \
  && pass "the key file seam is read, sent as a header, never in argv" || fail "key file seam: rc=$RC calls=$(calls)"

# 7c) a host with lane keys: the lane's own key is sent as X-Lane-Key, and the ask key is never sent there, whatever holds it
LK="lk1.example-lane.$(printf '1%.0s' $(seq 64))"; mkdir -p "$TMP/lk" "$TMP/lk-other" "$TMP/lk-empty"
(umask 077; printf '%s\n' "$LK" > "$TMP/lk/example-lane.key"; printf '%s\n' "$LK" > "$TMP/lk-other/other-lane.key")
reset; list "$(row ffff0021 example-lane ordered $T0 null)"; KEYFILE="$TMP/own.key" LANEDIR="$TMP/lk" run
blocked && grep -q "X-Lane-Key: $LK" "$FIX/curl.log" && ! grep -q "X-Ask-Key" "$FIX/curl.log" && ! grep -q "$LK" "$FIX/argv.log" \
  && pass "a host with lane keys: the lane's own key is sent, never the ask key, never in argv" || fail "lane key: rc=$RC calls=$(calls)"
reset; list "$(row ffff0022 example-lane ordered $T0 null)"; ASK_WHO="Example-Lane" LANEDIR="$TMP/lk" run
grep -q "X-Lane-Key: $LK" "$FIX/curl.log" 2>/dev/null && pass "the lane's name is matched in lower case, as the plan's own CLI does" || fail "lane key case: rc=$RC calls=$(calls)"
# 7d) other lanes have keys here and this one has none: nothing is asked, one line says so, the ask key stays home
reset; list "$(row ffff0023 example-lane ordered $T0 null)"; KEYFILE="$TMP/own.key" LANEDIR="$TMP/lk-other" run
allowed && [ "$(calls)" -eq 0 ] && [ "$(loglines)" -eq 1 ] && grep -q "no lane key" "$TMP/callout.log" \
  && pass "no key of its own on a host with lane keys: allowed, logged, the ask key not sent" || fail "missing lane key: rc=$RC calls=$(calls) lines=$(loglines)"
# 7e) a lane key others can read, or a symlink to one, is not used, and nothing else is used in its place
for how in mode link; do
  rm -rf "$TMP/lk-bad"; mkdir "$TMP/lk-bad"
  if [ "$how" = mode ]; then cp "$TMP/lk/example-lane.key" "$TMP/lk-bad/"; chmod 644 "$TMP/lk-bad/example-lane.key"; else ln -s "$TMP/lk/example-lane.key" "$TMP/lk-bad/example-lane.key"; fi
  reset; list "$(row ffff0024 example-lane ordered $T0 null)"; LANEDIR="$TMP/lk-bad" run
  allowed && [ "$(calls)" -eq 0 ] && [ "$(loglines)" -eq 1 ] && pass "an unsafe lane key file ($how): allowed, logged, nothing sent" || fail "unsafe lane key ($how): rc=$RC calls=$(calls)"
done
# 7f) an empty lane key folder is a host without lane keys: the ask key, as before
reset; list "$(row ffff0025 example-lane ordered $T0 null)"; LANEDIR="$TMP/lk-empty" run
blocked && grep -q "X-Ask-Key: $FAKEKEY" "$FIX/curl.log" && pass "an empty lane key folder: the ask key, as before" || fail "empty lane key folder: rc=$RC calls=$(calls)"

# 7f2) lane keys that cannot be listed, or only a dotfile: never "no lane keys", so the ask key stays home (review r1 of
#      #863: each of these sent it). The control is 7c: the same folder, readable, sends the lane key.
if [ "$(id -u)" = 0 ]; then echo "SKIP: the unreadable-folder cases need a user who is not root"; else
for how in unreadable search-only not-a-folder parent-closed dangling-link dotfile; do
  chmod -R u+rwx "$TMP/lk-c" 2>/dev/null; rm -rf "$TMP/lk-c"; mkdir -p "$TMP/lk-c/keys"; cp -p "$TMP/lk/example-lane.key" "$TMP/lk-c/keys/"
  want="cannot list the lane keys"
  case "$how" in
    unreadable)    chmod 300 "$TMP/lk-c/keys" ;;
    search-only)   chmod 100 "$TMP/lk-c/keys" ;;
    not-a-folder)  rm -r "$TMP/lk-c/keys"; echo x > "$TMP/lk-c/keys" ;;
    parent-closed) chmod 000 "$TMP/lk-c" ;;
    dangling-link) rm -r "$TMP/lk-c/keys"; ln -s "$TMP/nowhere" "$TMP/lk-c/keys" ;;
    dotfile)       mv "$TMP/lk-c/keys/example-lane.key" "$TMP/lk-c/keys/.example-lane.key"; want="no lane key of" ;;
  esac
  reset; list "$(row ffff0027 example-lane ordered $T0 null)"; KEYFILE="$TMP/own.key" LANEDIR="$TMP/lk-c/keys" run
  allowed && [ "$(calls)" -eq 0 ] && [ "$(loglines)" -eq 1 ] && grep -q "$want" "$TMP/callout.log" \
    && pass "lane keys, $how: allowed, logged, nothing sent" || fail "lane keys, $how: rc=$RC calls=$(calls) log=[$(cat "$TMP/callout.log")]"
done
chmod -R u+rwx "$TMP/lk-c"; fi
# 7f4) the listing's surroundings (review r2 of #863: each of these sent the ask key past a lane key on some host)
for q in c shell-always escape; do
  reset; list "$(row ffff0030 example-lane ordered $T0 null)"; QUOTING_STYLE="$q" KEYFILE="$TMP/own.key" LANEDIR="$TMP/lk" run
  grep -q "X-Lane-Key: $LK" "$FIX/curl.log" 2>/dev/null && ! grep -q "X-Ask-Key" "$FIX/curl.log" \
    && pass "QUOTING_STYLE=$q: the lane key is still seen and sent" || fail "QUOTING_STYLE=$q: rc=$RC calls=$(calls) log=[$(cat "$TMP/callout.log")]"
done
# no ls on PATH: timeout's own "failed to run command" also ends in "No such file or directory" on some hosts
mkdir -p "$TMP/nols" "$TMP/lsbad"; for f in /usr/bin/* /bin/*; do b="${f##*/}"; [ "$b" = ls ] || [ -e "$TMP/nols/$b" ] || ln -s "$f" "$TMP/nols/$b"; done
reset; list "$(row ffff0031 example-lane ordered $T0 null)"; ONLY_PATH="$TMP/bin:$TMP/nols" KEYFILE="$TMP/own.key" LANEDIR="$TMP/lk" run
! PATH="$TMP/bin:$TMP/nols" command -v ls >/dev/null && allowed && [ "$(calls)" -eq 0 ] && grep -q "cannot list the lane keys" "$TMP/callout.log" \
  && pass "no ls on PATH: allowed, logged, nothing sent" || fail "no ls: rc=$RC calls=$(calls) log=[$(cat "$TMP/callout.log")]"
# an error that only looks like ls's "no such folder": the wrong exit code, another program's words, or a second line
for how in exit-code other-program two-lines; do
  case "$how" in
    exit-code)     b='echo "ls: cannot access x: No such file or directory" >&2; exit 1' ;;
    other-program) b='echo "x: No such file or directory" >&2; exit 2' ;;
    two-lines)     b='printf "ls: reading y: Input/output error\nls: cannot access x: No such file or directory\n" >&2; exit 2' ;;
  esac
  printf '#!/bin/sh\n%s\n' "$b" > "$TMP/lsbad/ls"; chmod +x "$TMP/lsbad/ls"
  reset; list "$(row ffff0032 example-lane ordered $T0 null)"; EXTRA_PATH="$TMP/lsbad" KEYFILE="$TMP/own.key" LANEDIR="$TMP/lk" run
  allowed && [ "$(calls)" -eq 0 ] && grep -q "cannot list the lane keys" "$TMP/callout.log" \
    && pass "a listing error that only looks like no folder ($how): nothing sent" || fail "look-alike error ($how): rc=$RC calls=$(calls)"
done
# 7f3) two names, only the second has a key: the request goes out in the name whose key it carries
reset; list "$(row ffff0028 example-lane ordered $T0 null)"; ASK_WHO="first-name" LANEDIR="$TMP/lk" DREAMTEAM_AGENT_ID="example-lane@team" run
grep -q "X-Lane-Key: $LK" "$FIX/curl.log" && grep -q "X-Ask-Who: example-lane" "$FIX/curl.log" "$FIX/argv.log" && ! grep -q "X-Ask-Who: first-name" "$FIX/curl.log" "$FIX/argv.log" \
  && pass "two names, one key: X-Ask-Who is the name whose key was sent" || fail "two names: rc=$RC calls=$(calls)"

# 7g) a debug trace (bash -x) never prints a key, whichever key it is: traces land in shared temp folders. The control:
#     the trace is there (a line of it before the key is read, one after), and the key did reach curl.
#     "fd": the trace goes to its own file (BASH_XTRACEFD), where the requests' own 2>/dev/null does not hide it.
for how in lane env file fd; do
  reset; list "$(row ffff0026 example-lane ordered $T0 null)"; k="$FAKEKEY"
  case "$how" in
    lane) k="$LK"; TRACE=1 LANEDIR="$TMP/lk" run ;;
    env)  TRACE=1 run ;;
    file) TRACE=1 ASK_KEY="" KEYFILE="$TMP/own.key" run ;;
    fd)   TRACE=1 TRACEFD=7 run ;;
  esac
  cat "$TMP/err" "$TMP/trace" > "$TMP/both"; grep -q '^+* WHO=example-lane' "$TMP/both" && grep -q '^+* MINE=' "$TMP/both" \
    && grep -qF "$k" "$FIX/curl.log" && ! grep -qF "$k" "$TMP/both" "$TMP/out" "$TMP/callout.log" \
    && pass "bash -x prints no key ($how)" || fail "bash -x and the key ($how): rc=$RC calls=$(calls) lines with the key: $(grep -cF "$k" "$TMP/both")"
done
# 7g2) PS4 from the environment naming the key: at most the trace line of the hook's first command, before it can act
for how in key ask; do
  reset; list "$(row ffff0029 example-lane ordered $T0 null)"
  case "$how" in
    key) k="$LK"; PS4X='+[$KEY] ' TRACE=1 LANEDIR="$TMP/lk" run; most=0 ;;
    ask) k="$FAKEKEY"; PS4X='+[$ASK_KEY] ' TRACE=1 run; most=1 ;;
  esac
  n="$(grep -cF "$k" "$TMP/err")"; grep -q '^+* MINE=' "$TMP/err" && grep -q "+\[" "$TMP/err" && [ "$n" -le "$most" ] && [ "$n" = "$(head -n 1 "$TMP/err" | grep -cF "$k")" ] \
    && pass "bash -x with a PS4 that names the $how: $n line(s) with it" || fail "PS4 names the $how: $n lines with it, at most $most wanted"
done

# 8) stop_hook_active → allowed without a request (the harness already continued once; never loop)
reset; list "$(row ffff0009 example-lane ordered $T0 null)"
run '{"hook_event_name":"Stop","stop_hook_active":true}'
allowed && [ "$(calls)" -eq 0 ] && pass "stop_hook_active → allowed, nothing asked" || fail "stop_hook_active: rc=$RC calls=$(calls)"

# 9) kill switch
reset; list "$(row ffff0010 example-lane ordered $T0 null)"; CFG="$TMP/off.json" run
allowed && [ "$(calls)" -eq 0 ] && pass "flow.enforce=false → allowed, nothing asked" || fail "kill switch: rc=$RC"
# 9b) a missing config still ENFORCES
reset; list "$(row ffff0011 example-lane ordered $T0 null)"; CFG="$TMP/none.json" run
blocked && pass "a missing config file still enforces" || fail "missing config: rc=$RC"

# 10) the lead is never blocked
reset; list "$(row ffff0012 sen ordered $T0 null)"; ASK_WHO=sen run
allowed && [ "$(calls)" -eq 0 ] && pass "the lead (sen) → allowed, nothing asked" || fail "lead: rc=$RC"

# 11) identity: no ASK_WHO → the tmux session names the lane; a teammate id adds its name; none at all → allowed
reset; list "$(row ffff0013 example-lane ordered $T0 null)"; ASK_WHO="" run
blocked && grep -q 'mine=example-lane' "$FIX/curl.log" && pass "no ASK_WHO, no teammate id → the tmux session is the lane (the fallback)" || fail "tmux name: rc=$RC $(urls)"
# 11a) xreview #237 r1: a teammate IS its --agent-id, never the tmux session that hosts it. The session name is only
#      the fallback when there is no ASK_WHO and no teammate id.
reset; list "$(row ffff0014 morpheus-x ordered $T0 null)"; ASK_WHO="" DREAMTEAM_AGENT_ID="morpheus-x@team" run
blocked && urls | grep -q 'mine=morpheus-x ' && ! grep -q 'example-lane' "$FIX/curl.log" \
  && pass "a teammate id is the identity; the hosting tmux session is not added" || fail "agent id: rc=$RC $(urls)"
reset; list "$(row ffff0018 example-lane ordered $T0 null)"; DREAMTEAM_AGENT_ID="morpheus-x@team" run
grep -q 'mine=example-lane,morpheus-x\|mine=morpheus-x,example-lane' "$FIX/curl.log" && ! grep -q 'X-Ask-Who: morpheus' "$FIX/curl.log" \
  && pass "ASK_WHO and a teammate id are both the lane's names; tmux is not consulted" || fail "who+id: $(urls)"
# 11c) a teammate hosted in the LEAD's tmux session is still checked: the session name never makes it the lead
reset; printf '#!/usr/bin/env bash\necho sen\n' > "$TMP/bin/tmux"; list "$(row ffff0019 morpheus-x ordered $T0 null)"
ASK_WHO="" DREAMTEAM_AGENT_ID="morpheus-x@team" run
blocked && ! grep -q 'sen' "$FIX/curl.log" && pass "a teammate inside the lead's tmux session is not the lead → still checked" || fail "teammate in lead tmux: rc=$RC $(urls)"
# 11d) …and a session with NO identity of its own, hosted in a tmux session named like the lead, is neither the lead
#      nor a lane: allowed, nothing asked (a mutation showed a separate guard here is unobservable: step (d) exempts
#      the same name, so the hook keeps one rule, not two)
reset; list "$(row ffff0021 sen ordered $T0 null)"; ASK_WHO="" run
allowed && [ "$(calls)" -eq 0 ] && pass "a tmux fallback name equal to the lead's is no identity → allowed, nothing asked" || fail "lead-named tmux fallback: rc=$RC calls=$(calls)"
printf '#!/usr/bin/env bash\necho "%s"\n' "example-lane" > "$TMP/bin/tmux"
# (the tmux stub answers nothing here, as tmux does outside any server; a real tmux on PATH must not leak the
#  runner's own session name into this case, so the stub stays first on PATH and fails)
reset; printf '#!/usr/bin/env bash\nexit 1\n' > "$TMP/bin/tmux"; list "$(row ffff0015 example-lane ordered $T0 null)"; ASK_WHO="" run
printf '#!/usr/bin/env bash\necho "%s"\n' "example-lane" > "$TMP/bin/tmux"
allowed && [ "$(calls)" -eq 0 ] && pass "no identity at all → allowed, nothing asked" || fail "no identity: rc=$RC calls=$(calls)"
# 11b) OUTSIDE tmux ($TMUX unset) the tmux name is never consulted: `tmux display-message` then answers with the
#      host's most recent session, which is somebody else's lane (measured on familiar 2026-11-17 20:09: "spire")
reset; list "$(row ffff0017 example-lane ordered $T0 null)"; ASK_WHO="" TMUXV="" run
allowed && [ "$(calls)" -eq 0 ] && pass "outside tmux the session name is not used → no identity → allowed" || fail "outside tmux: rc=$RC calls=$(calls) $(urls)"

# 12) malformed stdin → allowed
reset; run 'not json'; allowed && pass "malformed stdin → allowed" || fail "malformed: rc=$RC"

# 13) the block message says what to do, in the ledger's own verbs
reset; list "$(row ffff0016 example-lane ordered $T0 null)"; run
grep -q 'flow checkpoint ffff0016' "$TMP/err" && grep -q 'flow block ffff0016' "$TMP/err" && grep -q 'flow done ffff0016 --evidence' "$TMP/err" \
  && pass "the block names checkpoint, block and done --evidence" || fail "verbs: $(cat "$TMP/err")"

# 14) the plan's address after its host move (2026-11-27, plan-62 row d18b3d4a): ASK_URL, else the one https line in
#     ~/.config/plan-realm-watch/plan-url (PLAN_URL_FILE seam), else loopback; anything else in the file is ignored
printf 'https://plan.realm.watch\n' > "$TMP/plan-url"
reset; list "$(row ffff0018 example-lane ordered $T0 null)"; ASKURL="" PLANURLFILE="$TMP/plan-url" run
case "$(urls)" in https://plan.realm.watch/api/flow\?*) pass "no ASK_URL → the move's plan-url file" ;; *) fail "plan-url file: $(urls)" ;; esac
reset; list "$(row ffff0018 example-lane ordered $T0 null)"; ASKURL="http://plan.test" PLANURLFILE="$TMP/plan-url" run
case "$(urls)" in http://plan.test/api/flow\?*) pass "ASK_URL wins over the plan-url file" ;; *) fail "env over file: $(urls)" ;; esac
for bad in 'http://plan.realm.watch' 'https://plan.realm.watch/api' 'https://evil.test?x=1' 'https://a.test:99999'; do
  printf '%s\n' "$bad" > "$TMP/bad-url"
  reset; list "$(row ffff0018 example-lane ordered $T0 null)"; ASKURL="" PLANURLFILE="$TMP/bad-url" run
  case "$(urls)" in http://127.0.0.1:7810/api/flow\?*) pass "a bad plan-url file ($bad) → loopback" ;; *) fail "bad file $bad: $(urls)" ;; esac
done

echo ""
echo "flow-callout: $PASS passed, $FAIL failed"
[ "$FAIL" -eq 0 ]
