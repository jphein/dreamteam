#!/usr/bin/env bash
# dreamteam tests — watch-once.sh repeats (Sen 12-18 21:1x; any source since 12-19 00:4x): an identical line is printed
# once per WATCH_ONCE_DEDUPE_SECS window, except [plan-chat] lines. The known ocloud2 fleetwatch-run red is held by the
# fleetwatch-run name mute (scripts/watch-once.muted), not by a filter rule (TOOLING-FRICTION L693).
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

# 11. no filter rule hides a fleetwatch-run line whose host list is cut to "…" any more (TOOLING-FRICTION L693:
#     realmwatch #843, master 9104d7a3, names every host not read first, so a "…" there would hide hosts nobody ruled);
#     with no mute list the old line is printed
S11="$T/s11"; mkdir -p "$S11"
OC='[check-fail] CHECK fleetwatch-run fail · unit Result=exit-code (1); 6 of 22 steps failed (agent_creds, aptsources, cve_exposure, hostchecks, unitpath …): outside-facing hosts not read: … at 12-18 21:08 · realmwatch: journalctl --user -u realm-fleetwatch'
run "$S11" "$OC" "$MARK"
[ "$(out)" = "$OC" ] && ok "11: a fleetwatch-run line cut to \"…\" is no longer skipped by a filter rule" || bad "11: a fleetwatch-run line cut to \"…\" is no longer skipped by a filter rule" "$(out)"
# 11b. control: the ocloud2 red as realmwatch now prints it is held by the committed name mute (stderr, "(muted)"),
#      so the watch goes on to the next line
S11b="$T/s11b"; mkdir -p "$S11b"
OCN='[check-fail] CHECK fleetwatch-run fail · unit Result=exit-code (1); not read: ocloud2 (…timed out); 4 of 22 steps fai… · realmwatch'
printf '%s\n' "$OCN" "$MARK" > "$T/lines"
STUB_LINES="$T/lines" SEN_WATCH_STATE="$S11b" SEN_WATCH_MUTED_FILE="$ROOT/scripts/watch-once.muted" timeout 20 bash "$R/scripts/watch-once.sh" sen > "$T/out" 2> "$T/err"
[ "$(out)" = "$MARK" ] && grep -qF "$OCN (muted)" "$T/err" && ok "11b: the named ocloud2 line is held by the fleetwatch-run mute" || bad "11b: the named ocloud2 line is held by the fleetwatch-run mute" "$(out) / $(cat "$T/err")"

# 12. no filter rule names a fleetwatch-run host any more: the jphein rule's cause is fixed (realmwatch Flow 868ff6ed,
#     done 12-15: a 90 s timeout and one retry), and its pattern no longer matched realmwatch's line since #843. A jphein
#     not-read is a new red, so with no mute list it is printed, first of the two
S12="$T/s12"; mkdir -p "$S12"
JP='[check-fail] CHECK fleetwatch-run fail · 1 of 22 steps failed (hostchecks): hosts not read: jphein at 12-18 07:23 · realmwatch'
OTHER='[check-fail] CHECK fleetwatch-run fail · unit Result=exit-code (1); 1 of 22 steps failed (aptsources) · realmwatch'
run "$S12" "$JP" "$OTHER"
[ "$(out)" = "$JP" ] && ok "12: a jphein fleetwatch-run line is no longer skipped by a filter rule" || bad "12: a jphein fleetwatch-run line is no longer skipped by a filter rule" "$(out)"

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

# 42-45. the ORDER nudge too (Flow a6476dcb): plan-chat sends a backlog-worker row's order with the same "stays with
#     you" note ("so this order nudge"), 171 of the 210 such lines in a week; 13 matched only "due nudge". Controls: a lane
#     with no mailbox still prints its order nudge; a nudge kind other than order or due prints; a lane's order nudge that
#     QUOTES the backlog-worker one prints.
S42="$T/s42"; mkdir -p "$S42"
BWO="${BW/so this due nudge/so this order nudge}"
LNO="${LN/so this due nudge/so this order nudge}"
BWX="${BW/so this due nudge/so this other nudge}"
LQO='2026-12-23T02:21:29-0800 from=plan-chat@host: [raven 01AAAAAAAAAAAAAAAAAAAAAAAF task] flow 4f1a8c5c: no raven mailbox for lucid, so this order nudge stays with you: quoted: no raven mailbox for backlog-worker, so this order nudge stays with you: fixture'
run "$S42" "$BWO" "$MARK"
[ "$(out)" = "$MARK" ] && ok "42: a backlog-worker order nudge is skipped" || bad "42: a backlog-worker order nudge is skipped" "$(out)"
run "$S42" "$BWO" "$LNO"
[ "$(out)" = "$LNO" ] && ok "43: the order nudge for a lane with no mailbox is printed (control)" || bad "43: the order nudge for a lane with no mailbox is printed (control)" "$(out)"
run "$S42" "$BWX"
[ "$(out)" = "$BWX" ] && ok "44: a backlog-worker nudge of another kind is printed (control)" || bad "44: a backlog-worker nudge of another kind is printed (control)" "$(out)"
run "$S42" "$LQO" "$MARK"
[ "$(out)" = "$LQO" ] && ok "45: a lane's order nudge quoting the backlog-worker one is printed (control)" || bad "45: a lane's order nudge quoting the backlog-worker one is printed (control)" "$(out)"

# 46-50. durations in a CHECK-FAIL line do not make it new (friction 12-19 09:53: the quota-resume warn line counts down every
# run). Only [check-fail] lines: another source's age or countdown is still a new line (25 and 26 pin the [sweep] scope).
QA='[check-fail] CHECK quota-resume warn · 21 panes read, 1 walled: lane-a (seat wall: tried 3 min ago, next try in 7 min) · every 2 min, owner lead'
QB='[check-fail] CHECK quota-resume warn · 21 panes read, 1 walled: lane-a (seat wall: tried 5 min ago, next try in 5 min) · every 2 min, owner lead'
S46="$T/s46"; mkdir -p "$S46"; M46='[agent-mail] marker 46'
run "$S46" "$QA"; first=$(out)
run "$S46" "$QB" "$M46"
[ "$first" = "$QA" ] && [ "$(out)" = "$M46" ] && ok "46: a check-fail line differing only in its minutes is skipped" || bad "46: a check-fail line differing only in its minutes is skipped" "$first / $(out)"

# 47. seconds, hours and the unspaced forms count as durations too
WA='[check-fail] CHECK reset-wait warn · lane-a waits 412 s for the reset (idle 2h, last 30s)'
WB='[check-fail] CHECK reset-wait warn · lane-a waits 300 s for the reset (idle 3h, last 45s)'
S47="$T/s47"; mkdir -p "$S47"; M47='[agent-mail] marker 47'
run "$S47" "$WA"; first=$(out)
run "$S47" "$WB" "$M47"
[ "$first" = "$WA" ] && [ "$(out)" = "$M47" ] && ok "47: seconds, hours and unspaced durations are ignored" || bad "47: seconds, hours and unspaced durations are ignored" "$first / $(out)"

# 48. a number that is not a duration still counts, even beside a word starting with s, m or h
NA='[check-fail] CHECK fleetwatch-run fail · 6 of 22 steps failed (aptsources) on 3 hosts · realmwatch'
NB='[check-fail] CHECK fleetwatch-run fail · 7 of 22 steps failed (aptsources) on 3 hosts · realmwatch'
NC='[check-fail] CHECK fleetwatch-run fail · 7 of 22 steps failed (aptsources) on 4 hosts · realmwatch'
S48="$T/s48"; mkdir -p "$S48"
run "$S48" "$NA"; a=$(out)
run "$S48" "$NB"; b=$(out)
run "$S48" "$NC"; c=$(out)
[ "$a" = "$NA" ] && [ "$b" = "$NB" ] && [ "$c" = "$NC" ] && ok "48: counts are not durations ('22 steps', '3 hosts'): each change is printed" || bad "48: counts are not durations" "$a / $b / $c"

# 49. the same countdown about ANOTHER lane is a new line
QC="${QB/lane-a/lane-b}"
run "$S46" "$QC"
[ "$(out)" = "$QC" ] && ok "49: the countdown line about another lane is printed" || bad "49: the countdown line about another lane is printed" "$(out)"

# 50. another source's duration still makes a new line (the fold is for [check-fail] lines only)
XA='[agent-mail] a job waits 412 s for its slot'; XB='[agent-mail] a job waits 300 s for its slot'
S50="$T/s50"; mkdir -p "$S50"
run "$S50" "$XA"; first=$(out)
run "$S50" "$XB"
[ "$first" = "$XA" ] && [ "$(out)" = "$XB" ] && ok "50: another source's duration is not folded" || bad "50: another source's duration is not folded" "$first / $(out)"

# 51. a number glued inside a word is no duration (#531 r1 row): "ab3h" and "ab5h" are two tokens, not one duration
GA='[check-fail] CHECK job-stuck warn · job ab3h stuck on lane-a'; GB='[check-fail] CHECK job-stuck warn · job ab5h stuck on lane-a'
S51="$T/s51"; mkdir -p "$S51"
run "$S51" "$GA"; first=$(out)
run "$S51" "$GB"
[ "$first" = "$GA" ] && [ "$(out)" = "$GB" ] && ok "51: digits inside a word (ab3h, ab5h) are not a duration" || bad "51: digits inside a word (ab3h, ab5h) are not a duration" "$first / $(out)"

echo "watch-once dedupe: $PASS passed, $FAIL failed"
[ "$FAIL" = 0 ]
