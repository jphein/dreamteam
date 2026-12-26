#!/usr/bin/env bash
# dreamteam tests — scripts/lane-type.sh (Sen 2026-12-17 15:1x; TOOLING-FRICTION 888589a and 2026-12-17 09:19: a typed
# line whose Enter was swallowed as part of a paste). Hermetic: a STUB tmux on PATH records every send-keys in order and
# serves a scripted screen per scenario (the box holds the text until the Nth Enter, then the transcript shows the new
# prompt and/or "esc to interrupt" / "Compacting"); a STUB sleep records each pause and returns at once (the clock).
# No real tmux server, session or pane is ever touched. LANE_TYPE_UNDER_TEST runs these cases against another copy
# (tests/perturb-lane-type.sh).
set -uo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
LT="${LANE_TYPE_UNDER_TEST:-$ROOT/scripts/lane-type.sh}"
TMP="$(mktemp -d)"; trap 'rm -rf "$TMP"' EXIT
export LANE_TYPE_LOG="$TMP/lane-type.log"   # never the real use log (row a842ef11)
PASS=0; FAIL=0
ok()  { PASS=$((PASS+1)); echo "PASS: $1"; }
bad() { FAIL=$((FAIL+1)); echo "FAIL: $1"; }
S="$TMP/state"; mkdir -p "$TMP/bin" "$S"

cat > "$TMP/bin/tmux" <<'EOF'
#!/bin/bash
S="$LT_STATE"; sub=""; t=""; lit=0; key=""; args=()
while [ $# -gt 0 ]; do
  if [ -z "$sub" ]; then case "$1" in -L) shift;; display-message|send-keys|capture-pane) sub=$1;; esac
  else case "$1" in -t) t=$2; shift;; -l) lit=1;; -p|-e|--) ;; *) args+=("$1");; esac; fi
  shift
done
mode=$(cat "$S/mode"); fk=$(cat "$S/failkey" 2>/dev/null)
case "$sub" in
  display-message)
    echo "RESOLVE $t" >> "$S/keys.log"
    [ "$fk" = resolve ] && exit 1
    echo "%7"; exit 0 ;;
  send-keys)
    [ "$t" = "%7" ] || { echo "WRONG-TARGET $t" >> "$S/keys.log"; exit 1; }
    if [ "$lit" = 1 ]; then echo "LIT ${args[*]}" >> "$S/keys.log"; [ "$fk" = type ] && exit 1; echo typed > "$S/box"
    elif [ "${args[0]}" = C-u ]; then echo "CU" >> "$S/keys.log"; [ "$fk" = C-u ] && exit 1; [ "$mode" = lagclear ] || : > "$S/box"
    elif [ "${args[0]}" = Enter ]; then
      echo "ENTER" >> "$S/keys.log"; n=$(( $(cat "$S/enters" 2>/dev/null || echo 0) + 1 )); echo $n > "$S/enters"
      [ "$fk" = "Enter$n" ] && exit 1
    else echo "KEYS ${args[*]}" >> "$S/keys.log"; fi
    exit 0 ;;
  capture-pane)
    echo "CAPTURE $t" >> "$S/keys.log"
    [ "$fk" = capture ] && exit 1
    [ "$fk" = hang ] && { ps -o pgid= -p $$ | tr -d ' ' > "$S/hung.tmp"; mv "$S/hung.tmp" "$S/hung"; exec /bin/sleep 20; }   # a stuck run: killed by the test
    n=$(cat "$S/enters" 2>/dev/null || echo 0); thr=$(cat "$S/threshold"); txt=$(cat "$S/text")
    box=""; [ -s "$S/box" ] && box=$txt
    [ "$mode" = lagclear ] && [ "$n" = 0 ] && box=$txt          # C-u not yet drawn: the old line still shows in the box
    echoes=""; foot="  Opus 5.5 · ctx 40%"
    if [ "$n" -ge "$thr" ]; then
      box=""
      case "$mode" in
        sent)       echoes="❯ $txt"; foot="  ✻ Thinking… (esc to interrupt)" ;;
        echoonly|lagclear) echoes="❯ $txt" ;;
        silent)     ;;
        compact)    echoes="❯ /compact"; foot="  ✻ Compacting conversation… (esc to interrupt)" ;;
        nocompact)  foot="  ✻ Thinking… (esc to interrupt)" ;;
        latecompact) c=$(awk '/^ENTER/{e=1} e && /^CAPTURE/{c++} END{print c+0}' "$S/keys.log")
                    [ "$c" -ge "$(cat "$S/late")" ] && { echoes="❯ /compact"; foot="  ✻ Compacting conversation… (esc to interrupt)"; } ;;
        emptynocompact) ;;
        other)      box="someone else typed this" ;;
      esac
    fi
    printf '  earlier output\n%s\n──────── lane ──\n❯ %s\n────────\n%s\n' "$echoes" "$box" "$foot"
    exit 0 ;;
esac
exit 0
EOF
cat > "$TMP/bin/sleep" <<'EOF'
#!/bin/bash
echo "SLEEP $1" >> "$LT_STATE/keys.log"
EOF
chmod +x "$TMP/bin/tmux" "$TMP/bin/sleep"

# scenario <mode> <threshold> [text] [failkey]
scenario() { rm -f "$S"/*; echo "$1" > "$S/mode"; echo "$2" > "$S/threshold"; printf '%s' "${3:-please re-arm your watches now}" > "$S/text"; [ -n "${4:-}" ] && echo "$4" > "$S/failkey"; : > "$S/keys.log"; }
run() { LT_STATE="$S" PATH="$TMP/bin:$PATH" CLAUDE_PLUGIN_ROOT="$ROOT" LANE_TYPE_WAIT=1 LANE_TYPE_STEP=0.5 LANE_TYPE_COMPACT_WAIT=2 bash "$LT" "$@" > "$TMP/out" 2> "$TMP/err"; echo $? > "$TMP/rc"; }
rc() { cat "$TMP/rc"; }
enters() { grep -c '^ENTER$' "$S/keys.log"; }
keyseq() { grep -E '^(CU|LIT|SLEEP|ENTER)' "$S/keys.log" | sed -E 's/^(LIT|SLEEP).*/\1/' | tr '\n' ' '; }
TEXT="please re-arm your watches now"

bash -n "$LT" && ok "bash -n" || bad "bash -n"
grep -vE '^[[:space:]]*#' "$LT" | grep -qE 'kill-(pane|session|server|window)' && bad "lane-type.sh holds a tmux kill verb" || ok "no tmux kill verb (it types, never kills)"

# typed-then-sent: the first Enter submits
scenario sent 1; run lane1 "$TEXT"
[ "$(rc)" = 0 ] && ok "typed-then-sent: exit 0" || bad "typed-then-sent: rc $(rc) $(cat "$TMP/err")"
[ "$(enters)" = 1 ] && ok "typed-then-sent: exactly one Enter" || bad "typed-then-sent: $(enters) Enters"
grep -q "submitted: $TEXT" "$TMP/out" && ok "typed-then-sent: says submitted" || bad "typed-then-sent out: $(cat "$TMP/out")"
# the order: C-u, the text (-l), the pause, Enter as its own command; the text byte for byte; every key to the resolved pane
case "$(keyseq)" in "CU LIT SLEEP ENTER "*) ok "order: C-u, then the -l text, then the pause, then Enter";; *) bad "order: $(keyseq)";; esac
grep -qx "LIT $TEXT" "$S/keys.log" && ok "the text is typed with -l, byte for byte" || bad "text: $(grep '^LIT' "$S/keys.log")"
awk '/^LIT/{l=1; next} l && /^SLEEP/{print; exit}' "$S/keys.log" | grep -qx 'SLEEP 1' && ok "the pause before Enter is LANE_TYPE_PAUSE's default, 1 s" || bad "pause: $(cat "$S/keys.log" | tr '\n' ' ')"
grep -q 'WRONG-TARGET' "$S/keys.log" && bad "a key went to a pane other than the resolved one" || ok "every key goes to the pane resolved once (%7)"
grep -qx 'RESOLVE =lane1:' "$S/keys.log" && ok "the session is resolved by its exact name (=lane1:)" || bad "resolve: $(grep RESOLVE "$S/keys.log")"

# typed-then-stuck: the text stays after the first Enter; the second Enter submits
scenario sent 2; run lane1 "$TEXT"
[ "$(rc)" = 0 ] && ok "typed-then-stuck: exit 0 after the second Enter" || bad "typed-then-stuck: rc $(rc) $(cat "$TMP/err")"
[ "$(enters)" = 2 ] && ok "typed-then-stuck: exactly two Enters" || bad "typed-then-stuck: $(enters) Enters"
n1=$(awk '/^ENTER/{e++} e==1 && /^CAPTURE/{c++} END{print c+0}' "$S/keys.log")
[ "$n1" -ge 2 ] && ok "typed-then-stuck: the box was read for the whole wait before the second Enter ($n1 reads)" || bad "typed-then-stuck: $n1 reads before Enter 2"

# never-sent: the text stays; exit 3, NOT submitted and the box text, never a third Enter
scenario sent 99; run lane1 "$TEXT"
[ "$(rc)" = 3 ] && ok "never-sent: exit 3" || bad "never-sent: rc $(rc)"
[ "$(enters)" = 2 ] && ok "never-sent: two Enters, never a third" || bad "never-sent: $(enters) Enters"
grep -q 'NOT submitted' "$TMP/err" && grep -qF "box: $TEXT" "$TMP/err" && ok "never-sent: stderr says NOT submitted and shows the box text" || bad "never-sent err: $(cat "$TMP/err")"
[ -s "$TMP/out" ] && bad "never-sent: something on stdout ($(cat "$TMP/out"))" || ok "never-sent: no success line"

# the box empties but nothing shows the turn: not confirmed, 3 (one Enter: the text is not in the box, no blind retry)
scenario silent 1; run lane1 "$TEXT"
[ "$(rc)" = 3 ] && grep -q 'NOT submitted (unconfirmed)' "$TMP/err" && ok "box empty, no running turn and no new prompt: exit 3, unconfirmed" || bad "silent: rc $(rc) $(cat "$TMP/err")"
[ "$(enters)" = 1 ] && ok "…and no second Enter into an empty box" || bad "silent: $(enters) Enters"
# the new prompt line alone is enough (no 'esc to interrupt' on screen)
scenario echoonly 1; run lane1 "$TEXT"
[ "$(rc)" = 0 ] && ok "a new prompt line with the text in the transcript is a submission" || bad "echoonly: rc $(rc) $(cat "$TMP/err")"
# the same text left typed in the box by an earlier, swallowed send is the BOX, not a turn: it is not counted as an echo
scenario lagclear 1; run lane1 "$TEXT"
[ "$(rc)" = 0 ] && ok "text already typed in the box (an earlier swallowed send) is not counted as a prompt line: the new one is seen" || bad "lagclear: rc $(rc) $(cat "$TMP/err")"
# someone else's text in the box afterwards: our text left it, but the box is not empty: 3
scenario other 1; run lane1 "$TEXT"
[ "$(rc)" = 3 ] && [ "$(enters)" = 1 ] && ok "the box holds other text after Enter: exit 3, no second Enter" || bad "other: rc $(rc) enters $(enters)"

# --compact: types /compact; needs a new 'Compacting' line
scenario compact 1 /compact; run --compact lane1
[ "$(rc)" = 0 ] && ok "--compact with 'Compacting' on screen: exit 0" || bad "compact: rc $(rc) $(cat "$TMP/err")"
grep -qx 'LIT /compact' "$S/keys.log" && ok "--compact types /compact" || bad "compact text: $(grep LIT "$S/keys.log")"
scenario nocompact 1 /compact; run --compact lane1
[ "$(rc)" = 3 ] && grep -q "no 'Compacting'" "$TMP/err" && ok "--compact without 'Compacting' (even with a running turn): exit 3" || bad "nocompact: rc $(rc) $(cat "$TMP/err")"

# tmux failing, at each step: 3, the step named
for st in resolve C-u type Enter1 capture; do
  scenario sent 1 "$TEXT" "$st"; run lane1 "$TEXT"
  case $st in resolve) w=resolve;; C-u) w=C-u;; type) w='type';; Enter1) w='Enter 1';; capture) w=baseline;; esac
  [ "$(rc)" = 3 ] && grep -q "step: $w" "$TMP/err" && ok "tmux failing at $st: exit 3, the step named" || bad "fail $st: rc $(rc) $(cat "$TMP/err")"
done
scenario sent 1 "$TEXT" resolve; run lane1 "$TEXT"
grep -qE '^(CU|LIT|ENTER)' "$S/keys.log" && bad "no session: a key was sent" || ok "no session: not one key sent"
scenario sent 1 "$TEXT" C-u; run lane1 "$TEXT"
grep -qE '^(LIT|ENTER)' "$S/keys.log" && bad "C-u failed: typed anyway" || ok "C-u failing: nothing typed after it"

# usage: 22 with nothing sent
u22() { local why=$1; shift; scenario sent 1; run "$@"
  [ "$(rc)" = 22 ] && ! grep -qE '^(RESOLVE|CU|LIT|ENTER)' "$S/keys.log" && ok "usage ($why): 22, nothing sent" || bad "usage ($why): rc $(rc)"; }
u22 "no arguments"; u22 "a session and no text" lane1; u22 "--compact alone" --compact; u22 "--compact with text" --compact lane1 extra
u22 "a session name that is not plain" 'bad;name' hi; u22 "an empty text" lane1 ""
# the default wait is 8 s (Sen 15:3x: poke measured a 400-char line still drawn ~3 s after a good Enter, dreamteam 350):
# with LANE_TYPE_WAIT unset and a 1 s step, the box is read 8 times before the second Enter
scenario sent 2
env -u LANE_TYPE_WAIT LT_STATE="$S" PATH="$TMP/bin:$PATH" CLAUDE_PLUGIN_ROOT="$ROOT" LANE_TYPE_STEP=1 bash "$LT" lane1 "$TEXT" > "$TMP/out" 2> "$TMP/err"; echo $? > "$TMP/rc"
n8=$(awk '/^ENTER/{e++} e==1 && /^CAPTURE/{c++} END{print c+0}' "$S/keys.log")
[ "$(rc)" = 0 ] && [ "$n8" = 8 ] && ok "the default wait is 8 s: 8 reads at a 1 s step before the second Enter" || bad "default wait: rc $(rc), $n8 reads before Enter 2 (want 8)"
# --compact waits up to 25 s for the confirmation (Sen 16:3x, serialhub: 'NOT submitted' at 8 s, 'Compacting' a few seconds
# later, the compact had taken). Defaults (LANE_TYPE_WAIT and LANE_TYPE_COMPACT_WAIT unset), a 1 s step: one read a second.
rund() { env -u LANE_TYPE_WAIT -u LANE_TYPE_COMPACT_WAIT LT_STATE="$S" PATH="$TMP/bin:$PATH" CLAUDE_PLUGIN_ROOT="$ROOT" LANE_TYPE_STEP=1 bash "$LT" "$@" > "$TMP/out" 2> "$TMP/err"; echo $? > "$TMP/rc"; }
reads_after() { awk -v k="$1" '/^ENTER/{e++} e>=k && /^CAPTURE/{c++} END{print c+0}' "$S/keys.log"; }
scenario latecompact 1 /compact; echo 12 > "$S/late"; rund --compact lane1
[ "$(rc)" = 0 ] && [ "$(enters)" = 1 ] && [ "$(reads_after 1)" = 12 ] && ok "--compact: 'Compacting' first drawn 12 s after Enter is confirmed (exit 0, one Enter, 12 reads)" \
  || bad "--compact late 'Compacting': rc $(rc), $(enters) Enters, $(reads_after 1) reads; $(cat "$TMP/err")"
scenario emptynocompact 1 /compact; rund --compact lane1
[ "$(rc)" = 3 ] && [ "$(reads_after 1)" = 25 ] && grep -q "no 'Compacting' on screen" "$TMP/err" && ok "--compact default wait is 25 s: 25 reads at a 1 s step, then exit 3 unconfirmed" \
  || bad "--compact default wait: rc $(rc), $(reads_after 1) reads (want 25); $(cat "$TMP/err")"
[ "$(enters)" = 1 ] && ok "…and an empty box gets no second Enter while it waits for 'Compacting'" || bad "--compact empty box: $(enters) Enters (want 1)"
scenario nocompact 2 /compact; rund --compact lane1
n_b=$(awk '/^ENTER/{e++} e==1 && /^CAPTURE/{c++} END{print c+0}' "$S/keys.log")
[ "$(rc)" = 3 ] && [ "$(enters)" = 2 ] && [ "$n_b" = 8 ] && [ "$(reads_after 2)" = 25 ] && ok "--compact stuck in the box: the second Enter still comes at 8 s, then up to 25 s for 'Compacting', never a third Enter" \
  || bad "--compact stuck then none: rc $(rc), $(enters) Enters, $n_b reads before Enter 2 (want 8), $(reads_after 2) after (want 25)"
scenario emptynocompact 1 /compact; LANE_TYPE_COMPACT_WAIT=5 LT_STATE="$S" PATH="$TMP/bin:$PATH" CLAUDE_PLUGIN_ROOT="$ROOT" LANE_TYPE_STEP=1 LANE_TYPE_WAIT=3 bash "$LT" --compact lane1 > "$TMP/out" 2> "$TMP/err"; echo $? > "$TMP/rc"
[ "$(rc)" = 3 ] && [ "$(reads_after 1)" = 5 ] && ok "LANE_TYPE_COMPACT_WAIT overrides the 25 s (5: 5 reads)" || bad "compact wait override: rc $(rc), $(reads_after 1) reads (want 5)"
scenario sent 1; run lane1 "$(printf 'two\nlines')"
[ "$(rc)" = 22 ] && ! grep -qE '^(CU|LIT|ENTER)' "$S/keys.log" && ok "a control character in the text: 22, nothing sent" || bad "ctrl: rc $(rc)"

# --- the use log (Sen 2026-12-26 11:1x, row a842ef11): one line per run, the before-and-after instrument ---
LOGF="$TMP/lane-type.log"; HN=$(hostname -s 2>/dev/null || echo '?')
rm -f "$LOGF"; scenario sent 1; run --reason "raven: wake none" lane1 "$TEXT"   # the script creates it: its mode is checked
IFS=$'\t' read -r l_ts l_host l_sess l_op l_rc l_why < "$LOGF"
[ "$(rc)" = 0 ] && [ "$(wc -l < "$LOGF")" = 1 ] && [ "$l_host" = "$HN" ] && [ "$l_sess" = lane1 ] && [ "$l_op" = type ] && [ "$l_rc" = 0 ] \
  && [ "$l_why" = "raven: wake none" ] && [[ "$l_ts" =~ ^20[0-9]{2}-[0-9]{2}-[0-9]{2}T[0-9]{2}:[0-9]{2}:[0-9]{2}[-+][0-9]{4}$ ]] \
  && ok "a submitted run logs one line: time, host, session, type, 0, the reason" || bad "use log after a submit: rc $(rc): $(cat "$LOGF")"
[ "$(stat -c %a "$LOGF")" = 600 ] && ok "the use log is 0600" || bad "use log mode $(stat -c %a "$LOGF")"
: > "$LOGF"; scenario sent 99; run lane1 "$TEXT"
[ "$(rc)" = 3 ] && [ "$(cut -f5 "$LOGF")" = 3 ] && [ "$(cut -f6 "$LOGF")" = - ] && ok "a NOT-submitted run logs its 3, and no reason reads -" || bad "use log after a stuck run: rc $(rc): $(cat "$LOGF")"
: > "$LOGF"; scenario sent 1; LANE_TYPE_REASON="from the env" run lane1 "$TEXT"
[ "$(cut -f6 "$LOGF")" = "from the env" ] && ok "LANE_TYPE_REASON names the reason" || bad "env reason: $(cat "$LOGF")"
: > "$LOGF"; scenario sent 1; run --reason "$(printf 'tab\there\rcr')" lane1 "$TEXT"
[ "$(wc -l < "$LOGF")" = 1 ] && [ "$(awk -F'\t' '{print NF}' "$LOGF")" = 6 ] && [ "$(cut -f6 "$LOGF")" = "tab here cr" ] && ok "a tab or CR in the reason cannot split the line" || bad "reason flattening: $(cat -A "$LOGF")"
: > "$LOGF"; scenario compact 1 /compact; run --compact lane1
[ "$(cut -f4 "$LOGF")" = compact ] && ok "--compact logs op compact" || bad "compact op: $(cat "$LOGF")"
: > "$LOGF"; scenario sent 1; LANE_TYPE_NESTED=1 run lane1 "$TEXT"
[ "$(rc)" = 0 ] && [ ! -s "$LOGF" ] && ok "a nested (remote) run logs nothing: its caller logs it" || bad "nested run logged: $(cat "$LOGF")"
scenario sent 1; LANE_TYPE_LOG=/proc/no/such/dir/lane-type.log run lane1 "$TEXT"
[ "$(rc)" = 0 ] && ok "an unwritable use log never changes the outcome (still 0)" || bad "unwritable log: rc $(rc)"
scenario sent 99; LANE_TYPE_LOG=/proc/no/such/dir/lane-type.log run lane1 "$TEXT"
[ "$(rc)" = 3 ] && ok "an unwritable use log never changes the outcome (still 3)" || bad "unwritable log on a stuck run: rc $(rc)"

# Oracle dreamteam#745 r1 L1: a run killed by a signal logs the exit code it ends with (128 + the signal), never 0
: > "$LOGF"; scenario sent 1 "$TEXT" hang
( LT_STATE="$S" PATH="$TMP/bin:$PATH" CLAUDE_PLUGIN_ROOT="$ROOT" LANE_TYPE_WAIT=1 LANE_TYPE_STEP=0.5 setsid -w bash "$LT" lane1 "$TEXT" > "$TMP/out" 2> "$TMP/err"; echo $? > "$TMP/rc" ) &
lt_bg=$!
for _ in $(seq 1 100); do [ -s "$S/hung" ] && break; /bin/sleep 0.1; done
if [ -s "$S/hung" ]; then
  kill -TERM -- "-$(cat "$S/hung")" 2>/dev/null; wait "$lt_bg"
  [ "$(rc)" = 143 ] && [ "$(wc -l < "$LOGF")" = 1 ] && [ "$(cut -f5 "$LOGF")" = 143 ] \
    && ok "a run killed by TERM exits 143 and logs 143 (L1)" || bad "killed run: rc $(rc), log: $(cat "$LOGF")"
else
  kill "$lt_bg" 2>/dev/null; wait "$lt_bg"; bad "killed run: the stub never hung"
fi
# Oracle dreamteam#745 r1 L2: the reason is cut at 300 characters (D6)
: > "$LOGF"; scenario sent 1; run --reason "$(printf 'r%.0s' $(seq 1 400))" lane1 "$TEXT"
[ "$(cut -f6 "$LOGF" | tr -d '\n' | wc -c)" = 300 ] && ok "the reason is cut at 300 characters (D6)" || bad "reason cut: $(cut -f6 "$LOGF" | tr -d '\n' | wc -c)"
# a usage error (22) before the run starts logs nothing (D11)
: > "$LOGF"; scenario sent 1; run lane1
[ "$(rc)" = 22 ] && [ ! -s "$LOGF" ] && ok "a usage error (22) logs nothing (D11)" || bad "usage error logged: rc $(rc): $(cat "$LOGF")"
# LANE_TYPE_LOG= (empty) turns the log off: nothing at the default path either (D4)
mkdir -p "$TMP/home"; : > "$LOGF"; scenario sent 1; HOME="$TMP/home" LANE_TYPE_LOG= run lane1 "$TEXT"
[ "$(rc)" = 0 ] && [ ! -s "$LOGF" ] && [ ! -e "$TMP/home/.local/state/dreamteam/lane-type.log" ] && ok "LANE_TYPE_LOG= (empty) logs nothing (D4)" \
  || bad "empty LANE_TYPE_LOG logged: rc $(rc): $(ls -la "$TMP/home/.local/state/dreamteam" 2>&1)"

echo "lane-type: $PASS passed, $FAIL failed"
[ "$FAIL" = 0 ]
