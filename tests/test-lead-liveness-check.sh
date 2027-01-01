#!/usr/bin/env bash
# dreamteam — scripts/lead-liveness-check.sh (CHECK lead-output; TOOLING-FRICTION 2026-12-18 13:21, row e3aff1a).
# The lead took no turn for 18 h with a live process; this check reads its OUTPUT. Every outside call is a stub
# that records its argv (and curl its stdin): no case reaches gnome-speaks, Slack, the ask gateway or a real tmux.
# The fixed clock (LEAD_OUTPUT_NOW) is noon or 23:30 local today.
set -uo pipefail
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
ROOT="${LLC_ROOT:-$HERE}"
SCRIPT="$ROOT/scripts/lead-liveness-check.sh"
pass=0; fail=0
ok() { pass=$((pass+1)); }
bad() { fail=$((fail+1)); echo "  FAIL: $1"; }
t() { if "${@:2}"; then ok; else bad "$1"; fi; }

T=$(mktemp -d); trap 'rm -rf "$T"' EXIT
STUBS="$T/stubs"; CALLS="$T/calls"; mkdir -p "$STUBS" "$CALLS" "$T/tmux"
# A bot token shaped like a real one, built at run time (no key-like literal in the source).
TOKEN="xo""xb-$(printf '%s' 4242424242 4242424242 abcdefABCDEF)"

cat > "$STUBS/curl" <<'EOF'
#!/usr/bin/env bash
printf '%s\n' "$*" >> "$CALLS/curl.argv"
n=1; while [ -e "$CALLS/call.$n.argv" ]; do n=$((n+1)); done
printf '%s\n' "$*" > "$CALLS/call.$n.argv"
prev=""; for a in "$@"; do [ "$prev" = --data-binary ] && printf '%s' "$a" > "$CALLS/call.$n.data"; prev=$a; done
tee "$CALLS/call.$n.stdin" >> "$CALLS/curl.stdin"
printf -- '--\n' >> "$CALLS/curl.stdin"
case "$*" in
  *'%{http_code}'*) printf '%s' "${SPEAK_CODE:-200}" ;;
  *slack*) printf '{"ok":true,"ts":"1.2"}' ;;
  *) printf '{"queued":true}' ;;
esac
EOF
cat > "$STUBS/ask" <<'EOF'
#!/usr/bin/env bash
printf '%s\n' "$*" >> "$CALLS/ask.argv"
printf '%s %s\n' "${ASK_WHO-<unset>}" "$1" >> "$CALLS/ask.who"   # the asker name each call carries (F1)
# ask-refuse-first: the gateway refuses the first card of the run (a lint rule), takes the next
if [ -e "$ASK_REFUSE" ] && [ "$(wc -l < "$CALLS/ask.argv")" = 1 ]; then exit 1; fi
case "$1" in
  add) echo "${ASK_SAYS:-filed ab12cd34}" ;;
  withdraw) exit "${ASK_WITHDRAW_RC:-0}" ;;
esac
EOF
cat > "$STUBS/tmux" <<'EOF'
#!/usr/bin/env bash
printf '%s\n' "$*" >> "$CALLS/tmux.argv"
case "$*" in
  *list-panes*) cat "$TMUX_PANES_FILE" 2>/dev/null ;;   # "<session:win.pane> <pid>" per line, per socket file
  *capture-pane*) cat "$PANE_SCREEN" 2>/dev/null ;;     # what the pane shows (capture-pane -p -e shaped text)
  *) : ;;
esac
EOF
chmod +x "$STUBS/curl" "$STUBS/ask" "$STUBS/tmux"
: > "$T/tmux/default"                                   # one socket (a plain file is enough for the sweep)
printf 'spire:0.0 4242\nlanes:1.0 4343\n' > "$T/panes"
export PANE_SCREEN="$T/screen"
screen_empty() { printf '  ...transcript...\n──── @lead ──\n❯\n────\n  Fable 5.2\n' > "$PANE_SCREEN"; }
screen_empty

UUID=0a1b2c3d-1111-2222-3333-444455556666
printf 'session=%s\npane=spire:0.0\ncwd=%s\n' "$UUID" "$T" > "$T/lead.session"; chmod 600 "$T/lead.session"
printf 'SLACK_BOT_TOKEN=%s\n' "$TOKEN" > "$T/slack.env"; chmod 600 "$T/slack.env"
printf 'header = "Authorization: Bearer speak-test"\n' > "$T/speak.conf"; chmod 600 "$T/speak.conf"
# JP's Slack id comes from this host's overlay (config.<host>.json beside config.json), never from this public repo:
# a fake id here, and the cases below take it away
SLACK_ID=U0FAKE0001
mkdir -p "$T/cfg"; printf '{}\n' > "$T/cfg/config.json"
overlay() { printf '%s\n' "$1" > "$T/cfg/config.llc-test.json"; }
overlay "{\"leadOutput\":{\"slackUser\":\"$SLACK_ID\"}}"

NOON=$(date -d 'today 12:00' +%s); LATE=$(date -d 'today 23:30' +%s)
HB="$T/heartbeat"; LOG="$T/log.md"
# outputs <now> <heartbeat age min|none> <log age min|none>
outputs() {
  rm -f "$HB" "$LOG"
  [ "$2" != none ] && { TURN=$(( ${TURN:-0} + 1 )); printf '%s turn %s\n' "$(( $1 - $2 * 60 ))" "$TURN" > "$HB"; touch -d "@$(( $1 - $2 * 60 ))" "$HB"; }
  if [ "$3" != none ]; then
    printf '%s Sen: an older entry\n' "$(date -d "@$(( $1 - 300 * 60 ))" '+%Y-%m-%d %H:%M')" > "$LOG"
    printf '%s Sen: the latest entry\n  a continuation line with no stamp\n' "$(date -d "@$(( $1 - $3 * 60 ))" '+%Y-%m-%d %H:%M')" >> "$LOG"
  fi
}
reset_calls() { rm -f "$CALLS"/*; }
count() { if [ -f "$CALLS/$1" ]; then grep -c -- "$2" "$CALLS/$1"; else echo 0; fi; }   # grep -c prints 0 itself on no match
# run <now>: one tick; the line it printed is in $OUT
run() {
  OUT=$(env -u ASK_WHO PATH="$STUBS:$PATH" CALLS="$CALLS" TMUX_PANES_FILE="$T/panes" \
    ASK_REFUSE="$T/ask-refuse-first" LEAD_OUTPUT_NOW="$1" LEAD_OUTPUT_HEARTBEAT="$HB" LEAD_OUTPUT_LOG="${LOG_ENV-$LOG}" HOME="${RUN_HOME:-$HOME}" \
    LEAD_OUTPUT_STATE="$T/state" CHECKS_DIR="$T/checks" LEAD_OUTPUT_RECORD="$T/lead.session" \
    LEAD_OUTPUT_SPEAK_CONF="$T/speak.conf" LEAD_OUTPUT_SPEAK_URL="http://127.0.0.1:9/speak" \
    LEAD_OUTPUT_SLACK_ENV="$T/slack.env" LEAD_OUTPUT_SLACK_URL="https://slack.invalid/api/chat.postMessage" \
    DREAMTEAM_TMUX_DIR="$T/tmux" DREAMTEAM_PROC="$T/proc" \
    DREAMTEAM_CONFIG="$T/cfg/config.json" DREAMTEAM_HOST=llc-test LEAD_OUTPUT_SLACK_USER="${SLACK_ENV_ID:-}" \
    bash "$SCRIPT" 2>&1)
}
# run_split <now>: the same tick, stdout in $OUT and stderr in $T/stderr
run_split() {
  OUT=$(env -u ASK_WHO PATH="$STUBS:$PATH" CALLS="$CALLS" TMUX_PANES_FILE="$T/panes" \
    ASK_REFUSE="$T/ask-refuse-first" LEAD_OUTPUT_NOW="$1" LEAD_OUTPUT_HEARTBEAT="$HB" LEAD_OUTPUT_LOG="${LOG_ENV-$LOG}" HOME="${RUN_HOME:-$HOME}" \
    LEAD_OUTPUT_STATE="$T/state" CHECKS_DIR="$T/checks" LEAD_OUTPUT_RECORD="$T/lead.session" \
    LEAD_OUTPUT_SPEAK_CONF="$T/speak.conf" LEAD_OUTPUT_SPEAK_URL="http://127.0.0.1:9/speak" \
    LEAD_OUTPUT_SLACK_ENV="$T/slack.env" LEAD_OUTPUT_SLACK_URL="https://slack.invalid/api/chat.postMessage" \
    DREAMTEAM_TMUX_DIR="$T/tmux" DREAMTEAM_PROC="$T/proc" \
    DREAMTEAM_CONFIG="$T/cfg/config.json" DREAMTEAM_HOST=llc-test LEAD_OUTPUT_SLACK_USER="${SLACK_ENV_ID:-}" \
    bash "$SCRIPT" 2>"$T/stderr")
}
has() { case "$OUT" in *"$1"*) return 0;; *) return 1;; esac; }
no_alerts() { [ "$(count curl.argv .)" = 0 ] && [ "$(count ask.argv .)" = 0 ] && [ "$(count tmux.argv send-keys)" = 0 ]; }

# ── live ────────────────────────────────────────────────────────────────────────
reset_calls; outputs "$NOON" 5 120; run "$NOON"
t "fresh heartbeat, stale log: ok" has "CHECK lead-output ok"
t "fresh heartbeat: the line names both ages" bash -c 'case "$1" in *"heartbeat 5 min old (turn "*", log 120 min old (stamp "*) ;; *) exit 1 ;; esac' _ "$OUT"
t "fresh heartbeat: nothing sent" no_alerts

reset_calls; outputs "$NOON" 200 10; run "$NOON"
t "fresh log, stale heartbeat: ok" has "CHECK lead-output ok"
t "fresh log: nothing sent" no_alerts
reset_calls; outputs "$NOON" none 10; run "$NOON"
t "fresh log, heartbeat missing: still ok (either output is enough)" has "CHECK lead-output ok"

# ── the 45-min line, both sides (positive control: a stale fixture reads fail) ───
reset_calls; outputs "$NOON" 44 300; run "$NOON"
t "44 min: ok" has "CHECK lead-output ok"
rm -rf "$T/state"; reset_calls; outputs "$NOON" 46 300; run "$NOON"
t "46 min: fail (positive control)" has "CHECK lead-output fail"

# ── a stall inside the window: fail, ONE alert, ONE Enter ───────────────────────
rm -rf "$T/state"; reset_calls; outputs "$NOON" 120 90; run "$NOON"
t "both stale: fail" has "CHECK lead-output fail"
t "both stale: the line names both ages" bash -c 'case "$1" in *"heartbeat 120 min old (turn "*", log 90 min old (stamp "*) ;; *) exit 1 ;; esac' _ "$OUT"
t "both stale: speech sent once" test "$(count curl.argv 127.0.0.1:9/speak)" = 1
t "speech: through its curl.conf, never interrupt" bash -c "grep -q -- '-K $T/speak.conf' '$CALLS/curl.argv' && ! grep -q interrupt '$CALLS/curl.argv' '$CALLS/curl.stdin'"
t "both stale: one Slack DM to JP" test "$(count curl.argv slack.invalid)" = 1
t "Slack: to the id the host overlay names" grep -q "\"channel\":\"$SLACK_ID\"" "$CALLS/curl.argv"
t "Slack: the token is in no argv (all three call logs exist)" bash -c "test -s '$CALLS/curl.argv' && test -s '$CALLS/ask.argv' && test -s '$CALLS/tmux.argv' && ! grep -qF '$TOKEN' '$CALLS/curl.argv' '$CALLS/ask.argv' '$CALLS/tmux.argv'"
t "Slack: the token reached curl on stdin, as a header" grep -qF "Authorization: Bearer $TOKEN" "$CALLS/curl.stdin"
t "Slack: the token is not on the line" bash -c "! printf '%s' \"\$1\" | grep -qF '$TOKEN'" _ "$OUT"
t "both stale: one card filed" test "$(count ask.argv '^add ')" = 1
t "F1: the card is filed under the name it is withdrawn by (the unit sets no ASK_WHO)" grep -qx 'lead-output add' "$CALLS/ask.who"
t "card: keyed, merged on repeat" grep -q -- '--key dreamteam:lead-output' "$CALLS/ask.argv"
t "card: the quiet time is the fresher output's age" grep -q -- "--title Look at the fleet lead: no output for 90+ min" "$CALLS/ask.argv"
t "nothing is typed into the lead's pane" test "$(count tmux.argv send-keys)" = 0
t "the recorded pane was read" grep -qx -- "-S $T/tmux/default capture-pane -p -e -t spire:0.0" "$CALLS/tmux.argv"
t "no kill, no restart" bash -c "! grep -qE 'kill|respawn|restart' '$CALLS/tmux.argv'"
t "the line says what was sent, and what the pane shows" has "sent for this stall: speech, slack, card; its pane shows an empty input box"
t "the speech says what the pane shows" grep -qF "Its pane shows an empty input box." "$CALLS/curl.stdin"
t "the Slack DM says it" bash -c "grep slack.invalid '$CALLS/curl.argv' | grep -qF 'Its pane shows an empty input box.'"
t "the card says it" grep -qF "Its pane shows an empty input box." "$CALLS/ask.argv"
t "no channel claims an Enter" bash -c "! grep -qi 'enter was' '$CALLS/curl.stdin' '$CALLS/curl.argv' '$CALLS/ask.argv'"
t "e316: the card says that answering it starts nothing" grep -qF "Answering this card starts nothing by itself" "$CALLS/ask.argv"
t "e316: no choice promises to wake the lead" bash -c "! grep -qi 'wake the lead' '$CALLS/ask.argv' && grep -qF -- \"--choices I'll look at it*=go,Leave it=no\" '$CALLS/ask.argv'"

# ── the same stall, next tick: nothing again ────────────────────────────────────
reset_calls; run "$((NOON + 600))"
t "second tick: still fail" has "CHECK lead-output fail"
t "second tick: says JP was told already" has "nothing sent again"
t "second tick: no second alert" no_alerts

# ── recovery clears the stall; a new stall alerts again ─────────────────────────
reset_calls; outputs "$((NOON + 1200))" 1 130; run "$((NOON + 1200))"
t "recovery: ok" has "CHECK lead-output ok"
t "recovery: the stall is over" has "stall recorded earlier is over"
t "recovery: state cleared" test ! -e "$T/state/lead-output.stall"
t "e316: recovery withdraws the card that was filed, by its id, with why" bash -c "grep -qE -- '^withdraw ab12cd34 --who lead-output --why The lead takes turns again' '$CALLS/ask.argv'"
t "e316: ... and the line says so" has "card ab12cd34 withdrawn"
t "F1: the withdraw carries the same name" grep -qx 'lead-output withdraw' "$CALLS/ask.who"
reset_calls; run "$((NOON + 1500))"
t "e316: once withdrawn, never again" test "$(count ask.argv .)" = 0
reset_calls; outputs "$((NOON + 7200))" 60 60; run "$((NOON + 7200))"
t "a new stall alerts again (once)" test "$(count curl.argv 127.0.0.1:9/speak)" = 1

# ── outside the window ──────────────────────────────────────────────────────────
rm -rf "$T/state"; reset_calls; outputs "$LATE" 300 300; run "$LATE"
t "23:30, both stale: ok, not judged" has "CHECK lead-output ok · not judged"
t "outside the window: nothing sent" no_alerts
t "outside the window: no stall recorded" test ! -e "$T/state/lead-output.stall"

# ── missing or unreadable outputs fail closed ───────────────────────────────────
rm -rf "$T/state"; reset_calls; outputs "$NOON" none none; run "$NOON"
t "both missing: fail" has "CHECK lead-output fail"
t "both absent: each reason named" has "no heartbeat file (env path), no log file (env path)"
t "both missing: the card says the limit, never 0 min" grep -q -- "--title Look at the fleet lead: no output for 45+ min" "$CALLS/ask.argv"
rm -rf "$T/state"; reset_calls; outputs "$NOON" none 300; run "$NOON"
t "no heartbeat file, log stale: fail" has "no heartbeat file (env path), log 300 min old"
rm -rf "$T/state"; reset_calls; outputs "$NOON" 300 none; printf 'no stamps here\n' > "$LOG"; run "$NOON"
t "a log with no stamped line: fail, with its reason" has "log has no stamped line"
rm -rf "$T/state"; reset_calls; outputs "$NOON" 300 300; chmod 000 "$LOG"
if [ -r "$LOG" ]; then ok; else run "$NOON"; t "an unreadable log: fail, with its reason" has "log unreadable"; fi
chmod 600 "$LOG"

# ── a card the gateway refuses is filed again in plain words ─────────────────
rm -rf "$T/state"; reset_calls; outputs "$NOON" 300 300; touch "$T/ask-refuse-first"; run "$NOON"
t "refused card: filed again (two ask calls)" test "$(count ask.argv '^add ')" = 2
t "refused card: the second has the constant title" grep -q -- "--title Look at the fleet lead: it takes no turns" "$CALLS/ask.argv"
t "refused card: said on the line" has "card (plain words)"
t "refused card: the second says what the pane shows, too" bash -c "tail -n 1 '$CALLS/ask.argv' | grep -qF 'Its pane shows an empty input box.'"
rm -f "$T/ask-refuse-first"

# ── the pane is read only when exactly ONE is the recorded one ─────────────────────────────────────────
rm -rf "$T/state"; reset_calls; outputs "$NOON" 300 300; mv "$T/lead.session" "$T/lead.session.off"; run "$NOON"
t "no lead record: no pane is read" test "$(count tmux.argv capture-pane)" = 0
t "no lead record: the reason on the line" has "its pane was not read (there is no lead.session)"
t "no lead record: the other channels still go" test "$(count ask.argv '^add ')" = 1
pane_reason() {  # <reason>: speech, Slack and card each say "Its pane was not read (<reason>)"
  local slack; slack=$(grep slack.invalid "$CALLS/curl.argv" 2>/dev/null)
  grep -qF "Its pane was not read ($1)." "$CALLS/curl.stdin" && printf '%s' "$slack" | grep -qF "Its pane was not read ($1)." \
    && grep -qF "Its pane was not read ($1)." "$CALLS/ask.argv"
}
t "no lead record: speech, Slack and card give the reason" pane_reason "there is no lead.session"
rm -rf "$T/state"; reset_calls; touch "$T/ask-refuse-first"; run "$NOON"
t "no lead record, card refused: the plain-words card gives the reason too" pane_reason "there is no lead.session"
t "no lead record, card refused: it was the plain-words card" grep -q -- "--title Look at the fleet lead: it takes no turns" "$CALLS/ask.argv"
rm -f "$T/ask-refuse-first"
mv "$T/lead.session.off" "$T/lead.session"
rm -rf "$T/state"; reset_calls; : > "$T/tmux/dreamteam"; run "$NOON"
t "the pane on two sockets: none is read" test "$(count tmux.argv capture-pane)" = 0
t "the pane on two sockets: speech, Slack and card give the reason" pane_reason "2 panes named spire:0.0"
rm -f "$T/tmux/dreamteam"

# ── a token file open to others is not read ─────────────────────────────────────
rm -rf "$T/state"; reset_calls; chmod 644 "$T/slack.env"; run "$NOON"
t "token file mode 644: no Slack call" test "$(count curl.argv slack.invalid)" = 0
t "token file mode 644: said on the line" has "bot token file open to others"
chmod 600 "$T/slack.env"

# ── the line lands where CHECK lines land ───────────────────────────────────────
t "the line file is lead-output.line" test -s "$T/checks/lead-output.line"
t "never lead-liveness.line (the watchdog's)" test ! -e "$T/checks/lead-liveness.line"

# ── JP's Slack id: from the host overlay, never in this repo; none means no DM (fail closed) ───────────
t "the script names no Slack user id" bash -c "! grep -qE '\\bU0[0-9A-Z]{7,}\\b' '$SCRIPT'"
t "CHECKS.md names no Slack user id" bash -c "! grep -qE '\\bU0[0-9A-Z]{7,}\\b' '$ROOT/docs/CHECKS.md'"
no_id_case() {  # <label> <overlay text|ABSENT>: a stall with no usable id: no DM, said on the line and stderr; the rest still runs
  if [ "$2" = ABSENT ]; then rm -f "$T/cfg/config.llc-test.json"; else overlay "$2"; fi
  rm -rf "$T/state"; reset_calls; outputs "$NOON" 120 90; run_split "$NOON"
  t "$1: still fail" has "CHECK lead-output fail"
  t "$1: no Slack call at all" test "$(count curl.argv slack.invalid)" = 0
  t "$1: the line says the DM was not sent, and why" has "slack not sent (no Slack id for JP"
  t "$1: stderr says so too" grep -q "no Slack id for JP" "$T/stderr"
  t "$1: the speech still goes" test "$(count curl.argv 127.0.0.1:9/speak)" = 1
  t "$1: the card is still filed" test "$(count ask.argv '^add ')" = 1
  t "$1: the token is never read into a call" bash -c "! grep -qF '$TOKEN' '$CALLS/curl.stdin' 2>/dev/null"
}
no_id_case "no overlay" ABSENT
no_id_case "an overlay without the key" '{"lane":{}}'
no_id_case "an id that is not a Slack user id" '{"leadOutput":{"slackUser":"#general"}}'
no_id_case "an overlay that is not JSON" '{"leadOutput":'
no_id_case "the id as a number" '{"leadOutput":{"slackUser":12345678}}'
overlay '{"lane":{}}'; SLACK_ENV_ID=U0FAKE0002; rm -rf "$T/state"; reset_calls; outputs "$NOON" 120 90; run "$NOON"
t "LEAD_OUTPUT_SLACK_USER, when set, names the id" grep -q '"channel":"U0FAKE0002"' "$CALLS/curl.argv"
unset SLACK_ENV_ID; overlay "{\"leadOutput\":{\"slackUser\":\"$SLACK_ID\"}}"

# ── the log path: LEAD_OUTPUT_LOG, else the overlay's .leadOutput.logPath, else a generic default ────
HOSTLOG_RE="audit-fix-2026-12""-02|lu""cid-audit-fix"   # in pieces, so this file does not name it either
t "the script names no host's log path" bash -c '! grep -qE "$1" "$2"' _ "$HOSTLOG_RE" "$SCRIPT"
t "CHECKS.md names no host's log path" bash -c '! grep -qE "$1" "$2"' _ "$HOSTLOG_RE" "$ROOT/docs/CHECKS.md"
mklog() {  # <path> <now> <age min>: a log whose last stamped line is <age> min before <now>
  mkdir -p "$(dirname "$1")"
  printf '%s Sen: an entry\n  a continuation\n' "$(date -d "@$(( $2 - $3 * 60 ))" '+%Y-%m-%d %H:%M')" > "$1"
}
H2="$T/home2"; DEF="$H2/.local/state/dreamteam/lead-liveness.log"
logcase() {  # <label> <overlay json> <env log|""> <expected text on the line> [stderr text]
  overlay "$2"; LOG_ENV=$3; RUN_HOME=$H2; rm -rf "$T/state"; reset_calls; outputs "$LATE" 300 none; run_split "$LATE"
  t "$1" has "$4"
  [ -z "${5:-}" ] || t "$1: stderr says why" grep -qF -- "$5" "$T/stderr"
  unset LOG_ENV RUN_HOME
}
rm -rf "$H2"; mklog "$T/ovl.md" "$LATE" 10; mklog "$T/envlog.md" "$LATE" 120; mklog "$DEF" "$LATE" 30
logcase "the overlay's logPath is read" "{\"leadOutput\":{\"slackUser\":\"$SLACK_ID\",\"logPath\":\"$T/ovl.md\"}}" "" "log 10 min old"
logcase "LEAD_OUTPUT_LOG beats the overlay" "{\"leadOutput\":{\"slackUser\":\"$SLACK_ID\",\"logPath\":\"$T/ovl.md\"}}" "$T/envlog.md" "log 120 min old"
logcase "a relative logPath: the default applies" '{"leadOutput":{"logPath":"ovl.md"}}' "" "log 30 min old" "logPath is not an absolute path"
logcase "a logPath that is a number: the default applies" '{"leadOutput":{"logPath":5}}' "" "log 30 min old" "logPath is not a string"
logcase "a logPath that is a list: the default applies" "{\"leadOutput\":{\"logPath\":[\"$T/ovl.md\"]}}" "" "log 30 min old" "logPath is not a string"
logcase "no logPath: the generic default ~/.local/state/dreamteam/lead-liveness.log" '{"lane":{}}' "" "log 30 min old"
rm -f "$DEF"
logcase "no logPath and no default log: fail-closed reason kept" '{"lane":{}}' "" "no log file"
logcase "an overlay that is not JSON: the default applies" '{"leadOutput":' "" "no log file"
overlay "{\"leadOutput\":{\"slackUser\":\"$SLACK_ID\"}}"


# ── xreview r1 ──────────────────────────────────────────────────────────────────
call_of() { local f; for f in "$CALLS"/call.*.argv; do grep -q -- "$1" "$f" 2>/dev/null && { echo "${f%.argv}"; return 0; }; done; return 1; }
# r1 #1 (ruled a): the heartbeat is the lead's TURN evidence. A timer's heartbeat (sen-watch writes "<epoch> <pid>"
# every minute while its watch runs) proves nothing about turns: no evidence.
rm -rf "$T/state"; reset_calls; outputs "$NOON" none 300; printf '%s %s\n' "$NOON" 4242 > "$HB"; run "$NOON"
t "r1 #1a: a timer-shaped heartbeat, fresh: no evidence, fail" has "CHECK lead-output fail"
t "r1 #1a: its reason is named" has "heartbeat has no turn count"
# a heartbeat re-stamped with no new turn: its turn is as old as when that turn was first seen
rm -rf "$T/state"; reset_calls; outputs "$NOON" none 300; printf '%s turn 900\n' "$(( NOON - 300 ))" > "$HB"; run "$NOON"
t "r1 #1a: a turn 5 min ago: ok" has "CHECK lead-output ok"
reset_calls; printf '%s turn 900\n' "$(( NOON + 3000 ))" > "$HB"; touch -d "@$(( NOON + 3000 ))" "$HB"; run "$(( NOON + 3000 ))"
t "r1 #1a: re-stamped, the same turn 55 min later: fail" has "CHECK lead-output fail"
t "r1 #1a: re-stamped: the age is the turn's, not the stamp's" has "heartbeat 55 min old (turn 900"
reset_calls; printf '%s turn 901\n' "$(( NOON + 3590 ))" > "$HB"; touch -d "@$(( NOON + 3590 ))" "$HB"; run "$(( NOON + 3600 ))"
t "r1 #1a: a new turn: ok again" has "CHECK lead-output ok"
# r1 #1 (ruled b): the line names what it read and how old it is
rm -rf "$T/state"; reset_calls; outputs "$NOON" 5 120; run "$NOON"
t "r1 #1b: the heartbeat's age, turn and path kind" has "heartbeat 5 min old (turn $TURN; env path), log"
t "r1 #1b: the log's age, stamp and path kind" has "log 120 min old (stamp $(date -d "@$(( NOON - 7200 ))" '+%Y-%m-%d %H:%M'); env path)"
# the hook that writes it: on the LEAD's turns only (its session id from lead.session), never a timer
HW="$ROOT/scripts/lead-turn-heartbeat.sh"; HB2="$T/turn.hb"
hook() { printf '%s' "$1" | env LEAD_OUTPUT_RECORD="$T/lead.session" LEAD_OUTPUT_HEARTBEAT="$HB2" bash "$HW" >/dev/null 2>&1; }
rm -f "$HB2"; hook "{\"session_id\":\"$UUID\",\"hook_event_name\":\"Stop\"}"
t "r1 #1a hook: the lead's turn writes turn 1" grep -qxE '[0-9]+ turn 1' "$HB2"
hook "{\"session_id\":\"$UUID\",\"hook_event_name\":\"Stop\"}"
t "r1 #1a hook: the next turn writes turn 2" grep -qxE '[0-9]+ turn 2' "$HB2"
hook '{"session_id":"0a1b2c3d-9999-2222-3333-444455556666","hook_event_name":"Stop"}'
t "r1 #1a hook: another session's turn writes nothing" grep -qxE '[0-9]+ turn 2' "$HB2"
hook 'not json'
t "r1 #1a hook: unreadable input writes nothing" grep -qxE '[0-9]+ turn 2' "$HB2"
t "r1 #1a hook: wired on Stop in hooks.json" bash -c "jq -r '.hooks.Stop[].hooks[].command' '$ROOT/hooks/hooks.json' | grep -q 'scripts/lead-turn-heartbeat.sh'"

# r1 #2: the stall marker is "a stall was seen", not "JP was told": a run killed right after recording it
rm -rf "$T/state"; reset_calls; outputs "$(( NOON + 600 ))" 130 100; mkdir -p "$T/state"
printf 'since=%s\n' "$NOON" > "$T/state/lead-output.stall"; run "$(( NOON + 600 ))"
t "r1 #2: killed after the marker: the next tick still speaks" test "$(count curl.argv 127.0.0.1:9/speak)" = 1
t "r1 #2: ... and sends the DM" test "$(count curl.argv slack.invalid)" = 1
t "r1 #2: ... and files the card" test "$(count ask.argv '^add ')" = 1
t "r1 #2: it does not say JP was told before" bash -c 'case "$1" in *"JP was told at"*) exit 1 ;; *) exit 0 ;; esac' _ "$OUT"
reset_calls; run "$(( NOON + 1200 ))"
t "r1 #2: once delivered, the tick after sends nothing" no_alerts
t "r1 #2: and says JP was told" has "JP was told at"

# r1 #3: recovery BETWEEN ticks ends the old stall: a later stall alerts again
rm -rf "$T/state"; reset_calls; outputs "$NOON" 120 90; run "$NOON"
NEXT=$(( NOON + 86400 )); reset_calls; outputs "$NEXT" 1380 1380; run "$NEXT"
t "r1 #3: output after the recorded stall, stale again a day later: a new alert" test "$(count curl.argv 127.0.0.1:9/speak)" = 1
t "e316: still stalled: the card is filed again under its key, not withdrawn" bash -c "test \"$(count ask.argv '^add ')\" = 1 && ! grep -q '^withdraw' '$CALLS/ask.argv'"

# r1 #4: a time in the future is no evidence (beyond a 120 s skew)
rm -rf "$T/state"; reset_calls; outputs "$NOON" 120 90; run "$NOON"
reset_calls; printf '%s turn 77\n' "$(( NOON + 86400 ))" > "$HB"; touch -d "@$(( NOON + 86400 ))" "$HB"; run "$(( NOON + 600 ))"
t "r1 #4: a heartbeat stamped tomorrow: fail" has "CHECK lead-output fail"
t "r1 #4: its reason is named" has "heartbeat time is in the future"
t "r1 #4: the stall is kept" test -e "$T/state/lead-output.stall"
rm -rf "$T/state"; reset_calls; outputs "$NOON" 300 none; mklog "$LOG" "$NOON" -1440; run "$NOON"
t "r1 #4: a log stamped tomorrow: fail, named" has "log's last stamp is in the future"
rm -rf "$T/state"; reset_calls; outputs "$NOON" none 300; printf '%s turn 78\n' "$(( NOON + 60 ))" > "$HB"; touch -d "@$(( NOON + 60 ))" "$HB"; run "$NOON"
t "r1 #4: 60 s ahead is clock skew: ok, 0 min" has "heartbeat 0 min old (turn 78"

# r1 #5: the speech and Slack bodies are JSON whatever the words hold (quote, backslash, newline)
rm -rf "$T/copy"; mkdir -p "$T/copy/scripts"; cp "$SCRIPT" "$T/copy/scripts/"; cp -r "$ROOT/scripts/lib" "$T/copy/scripts/lib"
cat > "$T/copy/scripts/lib/lead-record.sh" <<'EOF'
lead_record_read() { LR_ERR=$'bad "q" \\ back\nline'; return 1; }
EOF
WANT=$'Its pane was not read (bad "q" \\ back\nline).'
rm -rf "$T/state"; reset_calls; outputs "$NOON" 120 90; SAVED=$SCRIPT; SCRIPT="$T/copy/scripts/lead-liveness-check.sh"; run "$NOON"; SCRIPT=$SAVED
sp=$(call_of 127.0.0.1:9/speak); sl=$(call_of slack.invalid)
t "r1 #5: the speech body is JSON holding the words as they are" jq -e --arg w "$WANT" '(.text | contains($w)) and .source == "lead-output"' "$sp.stdin"
t "r1 #5: the Slack body is JSON holding the words as they are" jq -e --arg w "$WANT" --arg c "$SLACK_ID" '(.text | contains($w)) and .channel == $c' "$sl.data"
t "r1 #5: the check line is still one line" test "$(wc -l < "$T/checks/lead-output.line")" = 1

# r1 #6: a speech call the server refuses is not delivered, and is tried again next tick
rm -rf "$T/state"; reset_calls; outputs "$NOON" 120 90; export SPEAK_CODE=500; run "$NOON"; unset SPEAK_CODE
t "r1 #6: HTTP 500: speech not sent, said with its status" has "speech not sent (HTTP 500)"
reset_calls; run "$(( NOON + 600 ))"
t "r1 #6: next tick: the speech is tried again" test "$(count curl.argv 127.0.0.1:9/speak)" = 1
t "r1 #6: next tick: nothing delivered is sent again" test "$(count curl.argv slack.invalid)" = 0
t "r1 #6: next tick: no second card" test "$(count ask.argv '^add ')" = 0

# r1 #7: a heartbeat that is a directory is no source
rm -rf "$T/state"; reset_calls; outputs "$NOON" none 300; mkdir "$HB"; run "$NOON"
t "r1 #7: a directory as the heartbeat: fail" has "CHECK lead-output fail"
t "r1 #7: its reason is named" has "heartbeat is not a regular file"
rmdir "$HB"

# ── b2c35c95: what the pane shows, in words of our own; nothing is ever typed into it ───────────────────────────────
screen_busy() { printf '  ...transcript...\n✻ Pondering… (3m 12s · ↓ 2.1k tokens · esc to interrupt)\n\n──── @lead ──\n❯\n────\n  Fable 5.2\n' > "$PANE_SCREEN"; }
for kind in dialog draft queued dialogbelow nobox; do
  case $kind in
    dialog)      printf ' Do you want to proceed?\n ❯ 1. Yes\n   2. No\n\n Enter to confirm · Esc to cancel\n' > "$PANE_SCREEN"; want="a dialog that waits for an answer" ;;
    draft)       printf '──── @lead ──\n❯ a half-written answer for JP\n────\n' > "$PANE_SCREEN"; want="typed words that were not sent" ;;
    queued)      printf '──── @lead ──\n❯ queued words\n────\n  Press up to edit queued messages\n' > "$PANE_SCREEN"; want="a queued message" ;;
    dialogbelow) printf '──── @lead ──\n❯\n────\n Do you want to proceed?\n ❯ 1. Yes\n   2. No\n Enter to confirm · Esc to cancel\n' > "$PANE_SCREEN"; want="a dialog that waits for an answer" ;;
    nobox)       : > "$PANE_SCREEN"; want="no input box" ;;
  esac
  rm -rf "$T/state"; reset_calls; outputs "$NOON" 120 90; run "$NOON"
  t "b2c3 $kind: the line says what the pane shows" has "its pane shows $want"
  t "b2c3 $kind: so do the speech and the card" bash -c "grep -qF 'Its pane shows $want.' '$CALLS/curl.stdin' && grep -qF 'Its pane shows $want.' '$CALLS/ask.argv'"
  t "b2c3 $kind: the pane's own text goes nowhere" bash -c "! grep -qE 'half-written|queued words|proceed' '$CALLS/curl.stdin' '$CALLS/curl.argv' '$CALLS/ask.argv' && case \"\$1\" in *half-written*|*proceed*) exit 1 ;; esac" _ "$OUT"
  t "b2c3 $kind: nothing is typed" test "$(count tmux.argv send-keys)" = 0
done
screen_empty
# a pane reader that crashes prints the whole pane and exits 0: none of it may reach a channel
cp "$ROOT/scripts/lib/lead-record.sh" "$T/copy/scripts/lib/lead-record.sh"
for mode in --state --busy; do
  printf 'import sys\nif sys.argv[1] == "%s":\n    sys.stdout.write("PANE SECRET line one\\nline two\\n" + sys.stdin.read())\nelse:\n    print("none")\n' "$mode" > "$T/copy/scripts/lib/pane_plain.py"
  rm -rf "$T/state"; reset_calls; outputs "$NOON" 120 90; SAVED=$SCRIPT; SCRIPT="$T/copy/scripts/lead-liveness-check.sh"; run "$NOON"; SCRIPT=$SAVED
  t "b2c3 crash in $mode: no pane text on the line or in a channel" bash -c "! grep -qE 'PANE SECRET|transcript' '$CALLS/curl.stdin' '$CALLS/curl.argv' '$CALLS/ask.argv' && case \"\$1\" in *SECRET*) exit 1 ;; esac" _ "$OUT"
  t "b2c3 crash in $mode: it is said to be unreadable, and the alert still goes" pane_reason "the pane reader gave no answer"
done

# ── 99143a75: one long turn is not a stall, until it is a very long one ─────────────────────────────────────────────
screen_busy; rm -rf "$T/state"; reset_calls; outputs "$NOON" 120 90; run "$NOON"
t "9914: a turn is running, quiet 90 min: warn, and why" has "CHECK lead-output warn · a turn is running in the lead's pane"
t "9914: nothing is sent" no_alerts
t "9914: no stall is recorded" test ! -e "$T/state/lead-output.stall"
rm -rf "$T/state"; reset_calls; outputs "$NOON" 179 300; run "$NOON"
t "9914: 179 min: still a warning" has "CHECK lead-output warn"
rm -rf "$T/state"; reset_calls; outputs "$NOON" 181 300; run "$NOON"
t "9914: 181 min: an alert, turn or not (the 18 h stall)" has "CHECK lead-output fail"
t "9914: ... and it says that a turn seems to run" grep -qF "Its pane shows a running turn." "$CALLS/curl.stdin"
rm -rf "$T/state"; reset_calls; outputs "$NOON" none none; run "$NOON"
t "9914: how long it has been quiet is unknown: an alert" has "CHECK lead-output fail"
screen_empty; rm -rf "$T/state"; reset_calls; outputs "$NOON" 120 90; run "$NOON"; screen_busy; reset_calls; run "$(( NOON + 600 ))"
t "9914: a stall JP was told about stays one" has "nothing sent again"
screen_empty

# ── e316a133: the card's life ───────────────────────────────────────────────────────────────────────────────────────
back() { reset_calls; outputs "$1" 1 130; run "$1"; }
stalled() { rm -rf "$T/state"; reset_calls; outputs "$NOON" 120 90; run "$NOON"; }
export ASK_SAYS="merged into 99ff00aa"; stalled; unset ASK_SAYS; back "$(( NOON + 1200 ))"
t "e316: a card merged into an open one: that id is withdrawn" grep -q '^withdraw 99ff00aa ' "$CALLS/ask.argv"
stalled; export ASK_WITHDRAW_RC=3; back "$(( NOON + 1200 ))"; unset ASK_WITHDRAW_RC
t "e316: the plan unreachable: ok, and the line says the card still stands" has "card ab12cd34 not withdrawn yet"
back "$(( NOON + 1800 ))"
t "e316: ... and the next tick withdraws it" grep -q '^withdraw ab12cd34 ' "$CALLS/ask.argv"
stalled; export ASK_WITHDRAW_RC=22; back "$(( NOON + 1200 ))"; unset ASK_WITHDRAW_RC
t "e316: the gateway refuses (he answered it): said once" has "card ab12cd34 left as it is (answered or closed)"
back "$(( NOON + 1800 ))"
t "e316: ... and not tried again" test "$(count ask.argv .)" = 0
export ASK_SAYS="filed ; rm -rf x"; stalled; unset ASK_SAYS
t "e316: an id that is not one: the card counts as filed, and the line says it cannot be withdrawn" has "card (no id read: it stays until someone closes it)"
back "$(( NOON + 1200 ))"
t "e316: ... and nothing is withdrawn" test "$(count ask.argv .)" = 0

# ── 45782e5d: how it is installed ───────────────────────────────────────────────────────────────────────────────────
ROW=$(grep '^| lead-output ' "$ROOT/docs/CHECKS.md")
t "4578: CHECKS.md links the units" bash -c 'case "$1" in *"systemctl --user link "*dreamteam-lead-liveness-check.service*) ;; *) exit 1 ;; esac' _ "$ROW"
t "4578: ... and no longer copies them" bash -c 'case "$1" in *COPIED*) exit 1 ;; esac' _ "$ROW"
t "4578: the timer is enabled only after the first turn line" bash -c 'case "$1" in *"only after"*"turn 1"*"enable --now dreamteam-lead-liveness-check.timer"*) ;; *) exit 1 ;; esac' _ "$ROW"

# ── r2 #1: the lead's log has been "- YYYY-MM-DD HH:MM ..." since 12-25 ────────────────────────────────────────
rm -rf "$T/state"; reset_calls; rm -f "$HB" "$LOG"
TURN=$(( ${TURN:-0} + 1 )); printf '%s turn %s\n' "$(( NOON - 120 * 60 ))" "$TURN" > "$HB"; touch -d "@$(( NOON - 120 * 60 ))" "$HB"
printf -- '- %s sen: dashed entry\n' "$(date -d "@$(( NOON - 300 * 60 ))" '+%Y-%m-%d %H:%M')" > "$LOG"
printf -- '- %s sen: the latest dashed entry\n  continuation\n' "$(date -d "@$(( NOON - 2 * 60 ))" '+%Y-%m-%d %H:%M')" >> "$LOG"
run "$NOON"
t "r2 #1: a dashed stamp 2 min old keeps the lead live" has "CHECK lead-output ok"
t "r2 #1: ... and nothing is sent" no_alerts
t "r2 #1: the line names the stamp" has "log 2 min old"
# ── the unit pair ───────────────────────────────────────────────────────────────
S="$ROOT/systemd/dreamteam-lead-liveness-check.service"; U="$ROOT/systemd/dreamteam-lead-liveness-check.timer"
t "service: oneshot" grep -qx 'Type=oneshot' "$S"
t "service: runs this script" grep -qx 'ExecStart=/usr/bin/bash %h/Projects/dreamteam/scripts/lead-liveness-check.sh' "$S"
t "service: no RemainAfterExit true" bash -c "! grep -qiE '^[[:space:]]*RemainAfterExit[[:space:]]*=[[:space:]]*(1|yes|y|true|t|on)[[:space:]]*$' '$S'"
t "service: a start timeout" grep -qE '^TimeoutStartSec=[0-9]' "$S"
t "timer: starts after boot" grep -qE '^OnBootSec=[0-9]' "$U"
t "timer: every 10 min" grep -qx 'OnUnitActiveSec=10min' "$U"
t "timer: installed under timers.target" grep -qx 'WantedBy=timers.target' "$U"

if [ "$fail" -eq 0 ]; then echo "ALL PASS ($pass)"; exit 0; fi
echo "$fail FAIL ($pass ok)"; exit 1
