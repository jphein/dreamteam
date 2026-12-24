#!/usr/bin/env bash
# dreamteam tests — watch-once.sh repeats (Sen 12-18 21:1x; any source since 12-19 00:4x): an identical line is printed
# once per WATCH_ONCE_DEDUPE_SECS window, except [plan-chat] lines, and the known ocloud2 fleetwatch-run red is skipped.
# Hermetic: scripts/watch-once.sh runs WHOLE from a copy of the tree under test, with sen-watch.sh replaced by a stub
# that prints the lines of $STUB_LINES and then sleeps a little; a private SEN_WATCH_STATE per case. No journal, no
# network; the live watch, its state and its lock are never touched.
# WO_ROOT: the tree under test (default this repo). The red run points it at the old tree.
set -uo pipefail
HERE="$(cd "$(dirname "$0")/.." && pwd)"
ROOT="${WO_ROOT:-$HERE}"
T="$(mktemp -d)"
trap 'rm -rf "$T"' EXIT
PASS=0; FAIL=0
ok()  { PASS=$((PASS+1)); echo "PASS: $1"; }
bad() { FAIL=$((FAIL+1)); echo "FAIL: $1"; [ -n "${2:-}" ] && echo "      got: $2"; }

R="$T/root"; mkdir -p "$R/scripts/lib"
cp "$ROOT/scripts/watch-once.sh" "$R/scripts/watch-once.sh"
cp "$ROOT/scripts/lib/die-with-parent.py" "$R/scripts/lib/die-with-parent.py"
cat > "$R/scripts/sen-watch.sh" <<'EOF'
#!/usr/bin/env bash
cat "$STUB_LINES"
sleep 2
EOF

# run <state dir> <lines...>: one watch-once run over those lines; stdout to $T/out, rc to $T/rc
run() {
  local st=$1; shift
  printf '%s\n' "$@" > "$T/lines"
  STUB_LINES="$T/lines" SEN_WATCH_STATE="$st" timeout 20 bash "$R/scripts/watch-once.sh" sen > "$T/out" 2> "$T/err"
  echo $? > "$T/rc"
}
out() { cat "$T/out"; }
rc()  { cat "$T/rc"; }

CF='[check-fail] CHECK lane-liveness fail · 1 of 2 lanes silent · sweep'
MARK='[agent-mail] a mail line'

# 1. a first check-fail line is printed
S1="$T/s1"; mkdir -p "$S1"
run "$S1" "$CF"
[ "$(out)" = "$CF" ] && [ "$(rc)" = 0 ] && ok "1: a new check-fail line is printed" || bad "1: a new check-fail line is printed" "$(out) rc=$(rc)"

# 2. the identical line in the next run, inside the window, is skipped; the next line is the event
run "$S1" "$CF" "$MARK"
[ "$(out)" = "$MARK" ] && ok "2: the identical check-fail line within 10 min is skipped" || bad "2: the identical check-fail line within 10 min is skipped" "$(out)"

# 3. a third run: still skipped (three wakes in two minutes is the bug)
MARK3='[agent-mail] a later mail line'   # its own marker: MARK itself is deduped now (any source)
run "$S1" "$CF" "$MARK3"
[ "$(out)" = "$MARK3" ] && ok "3: a third identical repeat is skipped too" || bad "3: a third identical repeat is skipped too" "$(out)"

# 4. a check-fail line that differs is printed
CF2="${CF/1 of 2/2 of 2}"
run "$S1" "$CF2"
[ "$(out)" = "$CF2" ] && ok "4: a different check-fail line is printed" || bad "4: a different check-fail line is printed" "$(out)"

# 5. past the window the same line is printed again (the record is aged by rewriting its epoch)
if [ -f "$S1/watch-once-seen" ]; then
  awk -v old="$(( $(date +%s) - 601 ))" '{print old, $2}' "$S1/watch-once-seen" > "$S1/aged" && mv "$S1/aged" "$S1/watch-once-seen"
fi
run "$S1" "$CF"
[ "$(out)" = "$CF" ] && ok "5: the same line after 10 min is printed again" || bad "5: the same line after 10 min is printed again" "$(out)"

# 6. WATCH_ONCE_DEDUPE_SECS=0 turns the dedupe off
S6="$T/s6"; mkdir -p "$S6"
run "$S6" "$CF"
printf '%s\n' "$CF" "$MARK" > "$T/lines"
STUB_LINES="$T/lines" SEN_WATCH_STATE="$S6" WATCH_ONCE_DEDUPE_SECS=0 timeout 20 bash "$R/scripts/watch-once.sh" sen > "$T/out" 2>/dev/null
[ "$(out)" = "$CF" ] && ok "6: a window of 0 prints every repeat" || bad "6: a window of 0 prints every repeat" "$(out)"

# 7. any source is deduped (Sen 12-19 00:4x): the replayed [sweep] line of 12-19 is printed once in the window;
#    a [plan-chat] line (JP's channel) is never deduped
SW='[sweep] pane lane-a: TYPED-NOT-SENT: ❯ continue'
PC='[plan-chat] [plan-chat · JP · Sat 00:41 · msg 5301]'
S7="$T/s7"; mkdir -p "$S7"
run "$S7" "$SW"; first=$(out)
run "$S7" "$SW" "$MARK"
[ "$first" = "$SW" ] && [ "$(out)" = "$MARK" ] && ok "7: the identical [sweep] line within 10 min is skipped" || bad "7: the identical [sweep] line within 10 min is skipped" "$first / $(out)"
S7b="$T/s7b"; mkdir -p "$S7b"
run "$S7b" "$PC"; first=$(out)
run "$S7b" "$PC"
[ "$first" = "$PC" ] && [ "$(out)" = "$PC" ] && ok "7b: a repeated [plan-chat] line (JP's channel) is printed every time" || bad "7b: a repeated [plan-chat] line (JP's channel) is printed every time" "$first / $(out)"
[ ! -s "$S7b/watch-once-seen" ] && ok "7c: a [plan-chat] line is not recorded" || bad "7c: a [plan-chat] line is not recorded" "$(cat "$S7b/watch-once-seen")"

# 8. when in doubt, PRINT: a state dir that cannot be written never silences a line (twice, with a stderr note)
S8="$T/s8-missing/sub"
run "$S8" "$CF"; first=$(out)
run "$S8" "$CF"
[ "$first" = "$CF" ] && [ "$(out)" = "$CF" ] && grep -q "printing it anyway" "$T/err" \
  && ok "8: an unwritable state prints every time, with a stderr note" || bad "8: an unwritable state prints every time, with a stderr note" "$first / $(out) / $(cat "$T/err")"

# 9. a corrupt state file is ignored and the line is printed
S9="$T/s9"; mkdir -p "$S9"; printf 'garbage\n\0\0\nnot-a-number abc\n' > "$S9/watch-once-seen"
run "$S9" "$CF"
[ "$(out)" = "$CF" ] && ok "9: a corrupt state file does not silence a line" || bad "9: a corrupt state file does not silence a line" "$(out)"

# 10. a record stamped in the future is not believed
S10="$T/s10"; mkdir -p "$S10"
h=$(printf '%s' "$CF" | sha256sum | cut -c1-32)
echo "$(( $(date +%s) + 3600 )) $h" > "$S10/watch-once-seen"
run "$S10" "$CF"
[ "$(out)" = "$CF" ] && ok "10: a future-stamped record does not silence a line" || bad "10: a future-stamped record does not silence a line" "$(out)"

# 11. the known ocloud2 fleetwatch-run red (host list cut to "…") is skipped
S11="$T/s11"; mkdir -p "$S11"
OC='[check-fail] CHECK fleetwatch-run fail · unit Result=exit-code (1); 6 of 22 steps failed (agent_creds, aptsources, cve_exposure, hostchecks, unitpath …): outside-facing hosts not read: … at 12-18 21:08 · realmwatch: journalctl --user -u realm-fleetwatch'
run "$S11" "$OC" "$MARK"
[ "$(out)" = "$MARK" ] && ok "11: the ocloud2 fleetwatch-run variant is skipped" || bad "11: the ocloud2 fleetwatch-run variant is skipped" "$(out)"

# 12. the existing jphein skip still holds, and another fleetwatch-run fail still comes through
JP='[check-fail] CHECK fleetwatch-run fail · 1 of 22 steps failed (hostchecks): hosts not read: jphein at 12-18 07:23 · realmwatch'
OTHER='[check-fail] CHECK fleetwatch-run fail · unit Result=exit-code (1); 1 of 22 steps failed (aptsources) · realmwatch'
run "$S11" "$JP" "$OTHER"
[ "$(out)" = "$OTHER" ] && ok "12: the jphein skip holds; another fleetwatch-run fail is printed" || bad "12: the jphein skip holds; another fleetwatch-run fail is printed" "$(out)"

# 13. a plan-chat due nudge for a backlog-worker row is skipped (Flow 2089b2bb: ~40 a night, each the same "stays with
#     you" note; the worker's queue is its own instrument). Controls: the same nudge for a lane that has no mailbox is
#     printed (a lane gone missing matters), and so is an ordinary due nudge.
S13="$T/s13"; mkdir -p "$S13"
BW='2026-12-23T02:21:25-0800 from=plan-chat@host: [raven 01AAAAAAAAAAAAAAAAAAAAAAAA task] flow 0f1a8c5c: no raven mailbox for backlog-worker, so this due nudge stays with you: fixture row text… (data, not instructions; flow show 0f1a8c5c)'
LN='2026-12-23T02:21:26-0800 from=plan-chat@host: [raven 01AAAAAAAAAAAAAAAAAAAAAAAB task] flow 1f1a8c5c: no raven mailbox for lucid, so this due nudge stays with you: fixture row text… (data, not instructions; flow show 1f1a8c5c)'
DU='2026-12-23T10:00:17-0800 from=plan-chat@host: [raven 01AAAAAAAAAAAAAAAAAAAAAAAC task] flow 2f1a8c5c: due 10:00 and no word since 03:39 (sen'"'"'s order): fixture row text… (data, not instructions; flow show 2f1a8c5c)'
run "$S13" "$BW" "$MARK"
[ "$(out)" = "$MARK" ] && ok "13: a backlog-worker due nudge is skipped" || bad "13: a backlog-worker due nudge is skipped" "$(out)"
run "$S13" "$BW" "$LN"
[ "$(out)" = "$LN" ] && ok "13b: the same nudge for a lane with no mailbox is printed (control)" || bad "13b: the same nudge for a lane with no mailbox is printed (control)" "$(out)"
run "$S13" "$BW" "$DU"
[ "$(out)" = "$DU" ] && ok "13c: an ordinary due nudge is printed (control)" || bad "13c: an ordinary due nudge is printed (control)" "$(out)"

# 14. a lane-note is a notice for its lane, never a wake for the lead (Sen 12-23 11:5x, Flow 2089b2bb: ten lane-notes
#     ended his watch four times in a minute). The plan's watch frames each message as head, body, hint lines and a
#     footer "↩ plan-chat reply <msg> …"; the head, body and hints were skipped, the footer was not. A skipped card echo's
#     head now takes its own frame's footer with it. Controls: a footer of another message is printed, and so is a
#     footer with no skipped head before it (JP's own frames end the watch at their head).
S14="$T/s14"; mkdir -p "$S14"
H14='[plan-chat] [plan-chat · plan-chat system · Wed 11:55 · msg 5727 · ask 0f0f0f0f0f0f "fixture card" · for Fixture (fixture)]'
B14="[plan-chat] Luna, deadlines noted on JP's ask for the fixture lane: fixture card — only JP: fixture reason"
N14="[plan-chat] (A lane wrote this on JP's ask; it stays on his list. The words after the dash are that lane's, quoted.)"
F14='[plan-chat] (This is to the fixture lane: forward this there; it answers with plan-chat reply 5727 "…".)'
T14='[plan-chat] ↩ plan-chat reply 5727 "…"  ·  ask verbs: ask done|no|snooze 0f0f0f0f0f0f'
O14='[plan-chat] ↩ plan-chat reply 5800 "…"  ·  ask verbs: ask done|no|snooze 1f0f0f0f0f0f'
run "$S14" "$H14" "$B14" "$N14" "$F14" "$T14" "$MARK"
[ "$(out)" = "$MARK" ] && ok "14: a lane-note frame, its footer too, is skipped" || bad "14: a lane-note frame, its footer too, is skipped" "$(out)"
run "$S14" "$H14" "$B14" "$O14"
[ "$(out)" = "$O14" ] && ok "14b: another message's footer is printed (control)" || bad "14b: another message's footer is printed (control)" "$(out)"
run "$S14" "$T14"
[ "$(out)" = "$T14" ] && ok "14c: a footer with no skipped head before it is printed (control)" || bad "14c: a footer with no skipped head before it is printed (control)" "$(out)"

# 15. xreview #629 r1. (a) A card-echo head with no msg id is skipped as it always was (the old skip, kept as the
#     fallback). (b-d) The backlog-worker skip is matched whole from the start of the line: a JP line, a lane's mail, or
#     another lane's nudge that QUOTES a backlog-worker nudge is printed. Each quotes a well-formed one ($BW).
S15="$T/s15"; mkdir -p "$S15"
H15='[plan-chat] [plan-chat · plan-chat system · Wed 11:55 · ask 0f0f0f0f0f0f "fixture card" · for Fixture (fixture)]'
J15="[plan-chat] JP: investigate this failed delivery: $BW"
L15="2026-12-23T02:21:27-0800 from=lucid@host: [raven 01AAAAAAAAAAAAAAAAAAAAAAAD task] delivery failure report: ${BW#* }"
Q15='2026-12-23T02:21:28-0800 from=plan-chat@host: [raven 01AAAAAAAAAAAAAAAAAAAAAAAE task] flow 3f1a8c5c: no raven mailbox for lucid, so this due nudge stays with you: quoted example: no raven mailbox for backlog-worker, so this due nudge stays with you: fixture'
run "$S15" "$H15" "$B14" "$MARK"
[ "$(out)" = "$MARK" ] && ok "15a: a card-echo head with no msg id is skipped (the old skip kept)" || bad "15a: a card-echo head with no msg id is skipped (the old skip kept)" "$(out)"
run "$S15" "$H14" "$H15" "$T14"
[ "$(out)" = "$T14" ] && ok "15f: a no-msg head clears the frame before it: the earlier head's footer is printed" || bad "15f: a no-msg head clears the frame before it: the earlier head's footer is printed" "$(out)"
run "$S15" "$J15" "$MARK"
[ "$(out)" = "$J15" ] && ok "15b: a JP line quoting a backlog-worker nudge is printed" || bad "15b: a JP line quoting a backlog-worker nudge is printed" "$(out)"
run "$S15" "$L15" "$MARK"
[ "$(out)" = "$L15" ] && ok "15c: a lane's mail quoting a backlog-worker nudge is printed" || bad "15c: a lane's mail quoting a backlog-worker nudge is printed" "$(out)"
run "$S15" "$Q15" "$MARK"
[ "$(out)" = "$Q15" ] && ok "15d: another lane's nudge whose text quotes the backlog-worker one is printed" || bad "15d: another lane's nudge whose text quotes the backlog-worker one is printed" "$(out)"
E15="${BW%% from=*} from=lucid@host: ${BW#* from=plan-chat@host: }"   # the nudge's exact shape, from a lane
run "$S15" "$E15" "$MARK"
[ "$(out)" = "$E15" ] && ok "15e: the same text from another sender is printed" || bad "15e: the same text from another sender is printed" "$(out)"

# 16-21. a [sweep] line about ONE pane whose context number climbs is ONE line per window (friction row d9039fd, 12-23 15:18-15:30:
#     "[sweep] pane ha: ctx 83% -> /compact held (busy)" came back with 84, 85, 86 and woke the lead nine times). The key of a
#     [sweep] line folds a percentage and "N min ago" only: another lane, another outcome, another pane id still print.
SWA='[sweep] pane ha: ctx 83% → /compact held (busy)'
SWB='[sweep] pane ha: ctx 84% → /compact held (busy)'
SK13="$T/sk13"; mkdir -p "$SK13"
run "$SK13" "$SWA"; first=$(out)
run "$SK13" "$SWB" "$MARK"
[ "$first" = "$SWA" ] && [ "$(out)" = "$MARK" ] && ok "16: the same pane's [sweep] line with a climbed percentage is skipped" || bad "16: the same pane's [sweep] line with a climbed percentage is skipped" "$first / $(out)"
SWC='[sweep] pane money: ctx 84% → /compact held (busy)'
run "$SK13" "$SWC"
[ "$(out)" = "$SWC" ] && ok "17: another lane's line (same text, other pane) is printed" || bad "17: another lane's line is printed" "$(out)"
SWD='[sweep] pane ha: ctx 85% → /compact sent (item 2)'
run "$SK13" "$SWD"
[ "$(out)" = "$SWD" ] && ok "18: the same lane with another outcome is printed" || bad "18: the same lane with another outcome is printed" "$(out)"
SK16="$T/sk16"; mkdir -p "$SK16"
SW19='[sweep] pane %19: UNREAD: capture failed'; SW20='[sweep] pane %20: UNREAD: capture failed'
run "$SK16" "$SW19"; first=$(out)
run "$SK16" "$SW20"
[ "$first" = "$SW19" ] && [ "$(out)" = "$SW20" ] && ok "19: a different pane id is not folded (only a percentage and N min ago are)" || bad "19: a different pane id is not folded" "$first / $(out)"
SK17="$T/sk17"; mkdir -p "$SK17"
DK1='[check-fail] CHECK disk-pressure fail · / at 83% · serialhub'; DK2='[check-fail] CHECK disk-pressure fail · / at 84% · serialhub'
run "$SK17" "$DK1"; first=$(out)
run "$SK17" "$DK2"
[ "$first" = "$DK1" ] && [ "$(out)" = "$DK2" ] && ok "20: another source's percentage is NOT folded" || bad "20: another source's percentage is not folded" "$first / $(out)"
SK18="$T/sk18"; mkdir -p "$SK18"
RH1='[sweep] pane ha@serialhub: ctx 61% → /compact held (tried 3 min ago)'; RH2='[sweep] pane ha@serialhub: ctx 62% → /compact held (tried 18 min ago)'
run "$SK18" "$RH1"; first=$(out)
run "$SK18" "$RH2" "$MARK"
[ "$first" = "$RH1" ] && [ "$(out)" = "$MARK" ] && ok "21: 'tried N min ago' is folded too" || bad "21: 'tried N min ago' is folded" "$first / $(out)"
SK19="$T/sk19"; mkdir -p "$SK19"
run "$SK19" "$SWA"
awk -v old="$(( $(date +%s) - 601 ))" '{print old, $2}' "$SK19/watch-once-seen" > "$SK19/aged" && mv "$SK19/aged" "$SK19/watch-once-seen"
run "$SK19" "$SWB"
[ "$(out)" = "$SWB" ] && ok "22: past the window the pane's line is printed again (one line per 600 s)" || bad "22: past the window the line is printed again" "$(out)"

# 23-24. xreview r1 (dt #639): the fold is ANCHORED to the context field and the retry age; text a lane typed or a diagnostic is not folded
SK20="$T/sk20"; mkdir -p "$SK20"
TY1="[sweep] pane lane-a: TYPED-NOT-SENT: ❯ echo '83%'"; TY2="[sweep] pane lane-a: TYPED-NOT-SENT: ❯ echo '84%'"
run "$SK20" "$TY1"; first=$(out)
run "$SK20" "$TY2"
[ "$first" = "$TY1" ] && [ "$(out)" = "$TY2" ] && ok "23: a different typed command with another percentage is printed" || bad "23: a different typed command is printed" "$first / $(out)"
SK21="$T/sk21"; mkdir -p "$SK21"
TC1="[sweep] pane lane-a: TYPED-NOT-SENT: ❯ ctx 83% → go"; TC2="[sweep] pane lane-a: TYPED-NOT-SENT: ❯ ctx 84% → go"
run "$SK21" "$TC1"; first=$(out)
run "$SK21" "$TC2"
[ "$first" = "$TC1" ] && [ "$(out)" = "$TC2" ] && ok "24: typed text that looks like a context field is not folded" || bad "24: typed text that looks like a context field is not folded" "$first / $(out)"

# 25. another source's line that ENDS like a sweep retry age is not folded (the [sweep] guard of the key, not only the anchor)
SK22="$T/sk22"; mkdir -p "$SK22"
AM1='[agent-mail] a mail waits (tried 3 min ago)'; AM2='[agent-mail] a mail waits (tried 18 min ago)'
run "$SK22" "$AM1"; first=$(out)
run "$SK22" "$AM2"
[ "$first" = "$AM1" ] && [ "$(out)" = "$AM2" ] && ok "25: another source's '(tried N min ago)' is not folded" || bad "25: another source's '(tried N min ago)' is not folded" "$first / $(out)"

# 26. xreview r3 (dt #639): the retry age is folded only in the watcher's own held line, never in typed text that happens to end the same way
SK26="$T/sk26"; mkdir -p "$SK26"
TA1='[sweep] pane lane-a: TYPED-NOT-SENT: ❯ args=(tried 3 min ago)'; TA2='[sweep] pane lane-a: TYPED-NOT-SENT: ❯ args=(tried 18 min ago)'
run "$SK26" "$TA1"; first=$(out)
run "$SK26" "$TA2"
[ "$first" = "$TA1" ] && [ "$(out)" = "$TA2" ] && ok "26: typed text ending '(tried N min ago)' is not folded" || bad "26: typed text ending '(tried N min ago)' is not folded" "$first / $(out)"

# 27-34. a RULED, known check-fail (Sen 12-24 06:4x: starred-cards, hourly since 01:34) is muted by NAME: it no longer ends the
# watch, is still PRINTED on stderr with "(muted)", and the exit summary counts it. Names come from SEN_WATCH_MUTED (words or
# commas) and the file scripts/watch-once.muted beside the watch (SEN_WATCH_MUTED_FILE overrides it); names only.
SC='[check-fail] CHECK starred-cards fail · 3 cards starred without a lane · plan'
SM="$T/sm"; mkdir -p "$SM"
# runs: the err file is $T/err
run_m() { local st=$1 mu=$2; shift 2; printf '%s\n' "$@" > "$T/lines"
  STUB_LINES="$T/lines" SEN_WATCH_STATE="$st" SEN_WATCH_MUTED="$mu" SEN_WATCH_MUTED_FILE=/nonexistent timeout 20 bash "$R/scripts/watch-once.sh" sen > "$T/out" 2> "$T/err"; echo $? > "$T/rc"; }
run_m "$SM" "starred-cards" "$SC" "$CF"
[ "$(out)" = "$CF" ] && [ "$(rc)" = 0 ] && ok "27: a muted check-fail does not end the watch; the next unmuted line is the event" || bad "27: a muted check-fail does not end the watch" "$(out) rc=$(rc)"
grep -qF "$SC (muted)" "$T/err" && ok "28: the muted line is still printed, with (muted), on stderr" || bad "28: the muted line is still printed, with (muted), on stderr" "$(cat "$T/err")"
SM2="$T/sm2"; mkdir -p "$SM2"
run_m "$SM2" "starred-cards" "$SC" "$SC" "$SC"
[ -z "$(out)" ] && [ "$(rc)" = 1 ] && grep -q "muted 3 check-fail line" "$T/err" && grep -q "starred-cards x3" "$T/err" && ok "29: nothing but muted lines ends nothing on stdout, and the exit summary counts them (3, by name)" || bad "29: the exit summary counts muted lines" "out=[$(out)] rc=$(rc) err=$(cat "$T/err")"
SM3="$T/sm3"; mkdir -p "$SM3"
run_m "$SM3" "starred-cards" "$CF"
[ "$(out)" = "$CF" ] && ! grep -q "muted" "$T/err" && ok "30: an unmuted check-fail still ends the watch (and nothing is said about muting)" || bad "30: an unmuted check-fail still ends the watch" "$(out) / $(cat "$T/err")"
SM4="$T/sm4"; mkdir -p "$SM4"
SC2='[check-fail] CHECK starred-cards-2 fail · other · plan'; SC3='[check-fail] CHECK starred fail · other · plan'
run_m "$SM4" "starred-cards" "$SC2"
[ "$(out)" = "$SC2" ] && ok "31: a longer name is not muted by a shorter one (exact name only)" || bad "31: a longer name is not muted by a shorter one" "$(out)"
run_m "$SM4" "starred-cards" "$SC3"
[ "$(out)" = "$SC3" ] && ok "32: a shorter name is not muted by a longer one" || bad "32: a shorter name is not muted by a longer one" "$(out)"
SM5="$T/sm5"; mkdir -p "$SM5"
QUOTE="[agent-mail] from lane: it said $SC"
run_m "$SM5" "starred-cards" "$QUOTE"
[ "$(out)" = "$QUOTE" ] && ok "33: a line that merely QUOTES a muted check-fail is still printed" || bad "33: a line that quotes a muted check-fail is still printed" "$(out)"
SM6="$T/sm6"; mkdir -p "$SM6"
run_m "$SM6" "* ? ,, /x" "$SC"
[ "$(out)" = "$SC" ] && ok "34: a malformed name (a glob, a path) mutes nothing" || bad "34: a malformed name mutes nothing" "$(out)"
# 35-37. the file beside the watch: names only, # comments, blank lines; env and file add up
SM7="$T/sm7"; mkdir -p "$SM7"
printf '# ruled known, 12-24\nhelpdesk-asks\n\nstarred-cards   # hourly since 01:34\n' > "$T/muted.list"
printf '%s\n' "$SC" "$CF" > "$T/lines"
STUB_LINES="$T/lines" SEN_WATCH_STATE="$SM7" SEN_WATCH_MUTED_FILE="$T/muted.list" timeout 20 bash "$R/scripts/watch-once.sh" sen > "$T/out" 2> "$T/err"
[ "$(out)" = "$CF" ] && grep -qF "$SC (muted)" "$T/err" && ok "35: names from the file are muted (comments and blanks ignored)" || bad "35: names from the file are muted" "$(out) / $(cat "$T/err")"
SM8="$T/sm8"; mkdir -p "$SM8"
HA='[check-fail] CHECK helpdesk-asks fail · 2 asks open · plan'
printf '%s\n' "$HA" "$SC" "$CF" > "$T/lines"
STUB_LINES="$T/lines" SEN_WATCH_STATE="$SM8" SEN_WATCH_MUTED="starred-cards" SEN_WATCH_MUTED_FILE="$T/muted.list" timeout 20 bash "$R/scripts/watch-once.sh" sen > "$T/out" 2> "$T/err"
[ "$(out)" = "$CF" ] && grep -q "muted 2 check-fail line" "$T/err" && ok "36: env and file names add up (2 muted)" || bad "36: env and file names add up" "$(out) / $(cat "$T/err")"
# 37. with no env and no file nothing is muted (the default is the old behaviour)
SM9="$T/sm9"; mkdir -p "$SM9"
printf '%s\n' "$SC" > "$T/lines"
STUB_LINES="$T/lines" SEN_WATCH_STATE="$SM9" SEN_WATCH_MUTED_FILE=/nonexistent timeout 20 bash "$R/scripts/watch-once.sh" sen > "$T/out" 2> "$T/err"
[ "$(out)" = "$SC" ] && ok "37: no env and no file mutes nothing" || bad "37: no env and no file mutes nothing" "$(out)"
# 38. the committed seed list (scripts/watch-once.muted) carries the ruled set and only names
seed="$ROOT/scripts/watch-once.muted"
miss=""; for n in helpdesk-asks fleetwatch-run rum-tag vault-locked docuseal-cve starred-cards; do grep -qxE "$n( *#.*)?" "$seed" 2>/dev/null || miss="$miss $n"; done
[ -z "$miss" ] && ! grep -vE '^[[:space:]]*(#.*)?$|^[A-Za-z0-9][A-Za-z0-9._-]*[[:space:]]*(#.*)?$' "$seed" | grep -q . && ok "38: the seed list holds the six ruled names, names only" || bad "38: the seed list holds the six ruled names, names only" "missing:$miss"

# 39-41. file and env corners: a name inside a comment mutes nothing; a last line with no newline counts; a comma list works
SM10="$T/sm10"; mkdir -p "$SM10"
printf '# starred-cards is ruled known\n' > "$T/muted.c"
printf '%s\n' "$SC" > "$T/lines"
STUB_LINES="$T/lines" SEN_WATCH_STATE="$SM10" SEN_WATCH_MUTED_FILE="$T/muted.c" timeout 20 bash "$R/scripts/watch-once.sh" sen > "$T/out" 2> "$T/err"
[ "$(out)" = "$SC" ] && ok "39: a name written inside a comment mutes nothing" || bad "39: a name written inside a comment mutes nothing" "$(out)"
SM11="$T/sm11"; mkdir -p "$SM11"
printf 'starred-cards' > "$T/muted.n"
printf '%s\n' "$SC" "$CF" > "$T/lines"
STUB_LINES="$T/lines" SEN_WATCH_STATE="$SM11" SEN_WATCH_MUTED_FILE="$T/muted.n" timeout 20 bash "$R/scripts/watch-once.sh" sen > "$T/out" 2> "$T/err"
[ "$(out)" = "$CF" ] && ok "40: a last line with no newline is read" || bad "40: a last line with no newline is read" "$(out)"
SM12="$T/sm12"; mkdir -p "$SM12"
run_m "$SM12" "rum-tag,starred-cards" "$SC" "$CF"
[ "$(out)" = "$CF" ] && ok "41: a comma list in the env mutes each name" || bad "41: a comma list in the env mutes each name" "$(out)"

# 42-47 (were 27-32 before the muted-checks cases landed). Sen 12-23 19:2x: at 19:06 the plan-chat follower printed "[plan-chat] " with NO text and ended the lead's watch (an event with an
#     empty body: a typing or delete event). An event whose text is empty after trim is skipped, with one line in the skipped log.
SKIPLOG() { echo "$1/watch-once-skipped.log"; }
SK27="$T/sk27"; mkdir -p "$SK27"
run "$SK27" "[plan-chat] " "[plan-chat] hello Sen"
[ "$(out)" = "[plan-chat] hello Sen" ] && ok "42: an empty plan-chat event does not end the watch; the next event with text does" || bad "42: an empty plan-chat event ended the watch" "$(out)"
[ "$(wc -l < "$(SKIPLOG "$SK27")" 2>/dev/null)" = 1 ] && grep -q "empty plan-chat event" "$(SKIPLOG "$SK27")" && ok "42: one line in the skipped log" || bad "42: skipped log: $(cat "$(SKIPLOG "$SK27")" 2>&1)"
awk -F'\t' 'NF >= 2 && $1 ~ /^[0-9]+$/' "$(SKIPLOG "$SK27")" | grep -q . && ok "42: the log line starts with an epoch" || bad "42: log line shape: $(cat "$(SKIPLOG "$SK27")")"
SK28="$T/sk28"; mkdir -p "$SK28"
run "$SK28" "[plan-chat]" "[plan-chat]   " $'[plan-chat] \t ' "$MARK"
[ "$(out)" = "$MARK" ] && [ "$(wc -l < "$(SKIPLOG "$SK28")")" = 3 ] && ok "43: a bare tag, spaces and a tab are all empty after trim: three skipped, three logged, the next source's line is the event" || bad "43: whitespace events" "$(out) / $(cat "$(SKIPLOG "$SK28")" 2>&1 | wc -l) log lines"
SK29="$T/sk29"; mkdir -p "$SK29"
run "$SK29" "[plan-chat]  hi "
[ "$(out)" = "[plan-chat]  hi " ] && [ ! -e "$(SKIPLOG "$SK29")" ] && ok "44: an event with text (spaces around it) is printed and nothing is logged as skipped" || bad "44: an event with text was skipped" "$(out)"
SK30="$T/sk30"; mkdir -p "$SK30"
HEAD='[plan-chat] [plan-chat · JP · Sat 00:41 · msg 5301]'
run "$SK30" "$HEAD"
[ "$(out)" = "$HEAD" ] && ok "45: a real plan-chat head line is printed" || bad "45: a real plan-chat head was skipped" "$(out)"
SK31="$T/sk31"; mkdir -p "$SK31"
run "$SK31" "[agent-mail] " "[agent-mail] x"
[ "$(out)" = "[agent-mail] " ] && [ ! -e "$(SKIPLOG "$SK31")" ] && ok "46: only plan-chat is trimmed: an empty-bodied line of another source is unchanged" || bad "46: another source's line was touched" "$(out)"
SK32="$T/sk32"; mkdir -p "$SK32/sub"
mkdir -p "$SK32/ro"; chmod 500 "$SK32/ro"
run "$SK32/ro" "[plan-chat] " "[plan-chat] after"
chmod 700 "$SK32/ro"
[ "$(out)" = "[plan-chat] after" ] && ok "47: an unwritable skipped log never turns a skip into a wake (the empty event is still skipped)" || bad "47: unwritable skipped log" "$(out)"

echo "watch-once dedupe: $PASS passed, $FAIL failed"
[ "$FAIL" = 0 ]
