#!/usr/bin/env bash
# dreamteam — the lead's signed stamp (Sen 2026-12-15 12:03; TOOLING-FRICTION rows 476 and 571):
#   • scripts/lead-stamp       signs and posts the stamp / a ruling, only from the lead's recorded pane, only on a
#                              last round that says exactly "VERDICT: MERGE" at the PR's head
#   • scripts/stamp-guard.sh   PreToolUse(Bash|Read): nobody posts the stamp or ruling shape by hand; only the lead
#                              runs the signer or reads its key
# Hermetic: a stub gh (files in $T/gh), a stub xreview (--rounds), a stub tmux (the pane), a lead.session fixture,
# and the REAL ssh-keygen with throwaway keys: the signature is the thing under test. The message formats are the
# contract with realmwatch's infra-PR gate (fleetwatch_infra_prs.stamp_message / ruling_message) and are checked here
# by verifying the posted token against a message this test writes out itself.
# Run standalone:  bash tests/test-lead-stamp.sh
set -uo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
LS="$ROOT/scripts/lead-stamp"; GUARD="$ROOT/scripts/stamp-guard.sh"
PASS=0; FAIL=0
pass() { echo "PASS: $1"; PASS=$((PASS+1)); }
fail() { echo "FAIL: $1"; FAIL=$((FAIL+1)); }
ok() { if eval "$2"; then pass "$1"; else fail "$1"; fi; }
T="$(mktemp -d)" && T="$(cd "$T" && pwd -P)" || { echo "FAIL: no temp dir"; exit 1; }
trap 'rm -rf -- "${T:?}"' EXIT
unset TMUX TMUX_PANE LEAD_TMUX_SOCKET DREAMTEAM_LEAD_SESSION

SID=74fa5f62-0000-4000-8000-000000000001
OTHER_SID=11111111-0000-4000-8000-000000000002
HEAD=c0ffee1111111111111111111111111111111111
MODEL=gpt-6.1-sol-2026-09-29
mkdir -p "$T/bin" "$T/gh" "$T/state" "$T/key"
chmod 700 "$T/key"
printf 'session=%s\npane=spire:0.0\ncwd=%s\n' "$SID" "$HOME" > "$T/state/lead.session"

cat > "$T/bin/gh" <<'EOF'
#!/usr/bin/env bash
# stub: gh api [-X POST] <path> [-F body=@file]
[ "$1" = api ] || exit 9; shift
if [ "$1" = -X ]; then shift 2; f="${3#body=@}"
  [ -f "$FAKE_GH/postsleep" ] && { cp -- "$f" "$FAKE_GH/inflight"; f="$FAKE_GH/inflight"; : > "$FAKE_GH/poststarted"; sleep 8; }   # gh has read the body; the POST is still in flight at the time limit
  [ -f "$FAKE_GH/postfail" ] && { cat "$FAKE_GH/postfail" >&2; exit 1; }
  cp -- "$f" "$FAKE_GH/posted.md"; if [ -f "$FAKE_GH/postresp" ]; then cat "$FAKE_GH/postresp"; else echo '{"id": 9000000001}'; fi; exit 0; fi
case "$1" in
  # pr.next.json / rounds.next: what the SECOND read sees (a head or a round that moved while the signer worked)
  # Flow 724b3feb: GitHub's name for the repository; old/r (a transfer) and O/r (case) answer with it too
  repos/o/r) [ -f "$FAKE_GH/repofail" ] && { echo "stub gh: 502" >&2; exit 1; }; echo '{"full_name": "o/r"}' ;;
  repos/old/r|repos/O/r) echo '{"full_name": "o/r"}' ;;
  repos/o/r/pulls/7) cat "$FAKE_GH/pr.json"; if [ -f "$FAKE_GH/pr.next.json" ]; then mv "$FAKE_GH/pr.next.json" "$FAKE_GH/pr.json"; fi ;;
  repos/o/r/issues/7/comments\?per_page=100\&page=1) cat "$FAKE_GH/comments.json"; if [ -f "$FAKE_GH/comments.next.json" ]; then mv "$FAKE_GH/comments.next.json" "$FAKE_GH/comments.json"; fi ;;
  repos/o/r/issues/7/comments\?*) echo '[]' ;;
  repos/o/r/issues/comments/9000000001)
    [ -f "$FAKE_GH/readfail" ] && { echo "stub gh: 502" >&2; exit 1; }
    [ -f "$FAKE_GH/readlist" ] && { echo '[{"body": "sen-stamp: x"}]'; exit 0; }   # a non-empty list: no "or {}" rescue
    if [ -f "$FAKE_GH/tamper" ]; then sed -f "$FAKE_GH/tamper" "$FAKE_GH/posted.md" | jq -Rs '{body: .}'
    else jq -Rs '{body: .}' "$FAKE_GH/posted.md"; fi ;;
  *) echo "stub gh: $1" >&2; exit 1 ;;
esac
EOF
cat > "$T/bin/xreview" <<'EOF'
#!/usr/bin/env bash
[ "$1" = --rounds ] && [ "$2" = "o/r#7" ] && {
  cat "$FAKE_GH/rounds"; [ -f "$FAKE_GH/rounds.next" ] && mv "$FAKE_GH/rounds.next" "$FAKE_GH/rounds"; exit 0; }
exit 8
EOF
cat > "$T/bin/tmux" <<'EOF'
#!/usr/bin/env bash
[ -n "${FAKE_PANE:-}" ] && echo "$FAKE_PANE"
EOF
cat > "$T/bin/agent-mail" <<'EOF'
#!/usr/bin/env bash
# stub: agent-mail send <to> <text>; one line per call in mail.log; mailfail makes it fail like raven and ssh both did
[ -f "$FAKE_GH/mailfail" ] && { echo "agent-mail: raven did not take it; ssh fallback failed" >&2; exit 5; }
[ -f "$FAKE_GH/mailsleep" ] && exec sleep 30
printf '%s\t%s\t%s\n' "$1" "$2" "$3" >> "$FAKE_GH/mail.log"
EOF
chmod +x "$T/bin/gh" "$T/bin/xreview" "$T/bin/tmux"
chmod +x "$T/bin/agent-mail"
export PATH="$T/bin:$PATH" FAKE_GH="$T/gh" GH="$T/bin/gh" XREVIEW="$T/bin/xreview" LEAD_WATCHDOG_STATE="$T/state"
export GH_PACED_STATE="$T/paced" GH_PACED_GAP=0 GH_PACED_PER_WINDOW=100000
export LEAD_STAMP_KEY="$T/key/id_ed25519" TMUX_PANE=%11 FAKE_PANE=spire:0.0 AGENT_MAIL="$T/bin/agent-mail"
printf '{"head": {"sha": "%s"}}' "$HEAD" > "$T/gh/pr.json"

# comments.json from (id, association, body) triples
comments() {
  local out='[]' id assoc body
  while [ $# -ge 3 ]; do
    id=$1 assoc=$2 body=$3; shift 3
    out=$(jq --argjson id "$id" --arg a "$assoc" --arg b "$body" --arg at "${AT-2026-12-30T12:00:00Z}" '. + [{id: $id, author_association: $a, body: $b, created_at: $at}]' <<<"$out")
  done
  printf '%s' "$out" > "$T/gh/comments.json"
}
roundlog() {   # roundlog <n> <head> <verdict line> [model]
  printf 'xreview log (lane realmwatch) round %s (head %s)\n\nmodel: %s\n`%s`\n- notes' "$1" "$2" "${4:-$MODEL}" "$3"
}
run_ls() { python3 -I "$LS" "$@" > "$T/out" 2> "$T/err"; echo $?; }
run_ls_at() { local s=$1; shift; python3 -I "$s" "$@" > "$T/out" 2> "$T/err"; echo $?; }
reset() {
  rm -f -- "$T/gh/posted.md" "$T/gh/pr.next.json" "$T/gh/rounds.next" "$T/gh/tamper" "$T/gh/readfail" "$T/gh/comments.next.json" "$T/gh/mail.log" "$T/gh/mailfail" "$T/gh/postresp" "$T/gh/readlist" "$T/gh/mailsleep" "$T/gh/repofail"
  echo 3 > "$T/gh/rounds"; printf '{"head": {"sha": "%s"}}' "$HEAD" > "$T/gh/pr.json"; FAKE_PANE=spire:0.0
}

# ---- the key
rc=$(run_ls --init); ok "--init makes the key from the lead's pane (rc $rc)" '[ "$rc" = 0 ] && [ -f "$LEAD_STAMP_KEY" ]'
cp "$T/out" "$T/init.out"
ok "--init key is 0600" '[ "$(stat -c %a "$LEAD_STAMP_KEY")" = 600 ]'
ok "--init prints the allowed_signers line" 'grep -Eq "^lead-stamp@realm namespaces=\"lead-stamp,lead-ruling,sen-stamp\",valid-after=\"[0-9]{14}Z\" ssh-ed25519 " "$T/out"'
rc=$(run_ls --init); ok "--init refuses to replace a key (rc $rc)" '[ "$rc" = 3 ]'
read -r KT KB _ < "$LEAD_STAMP_KEY.pub"
printf 'lead-stamp@realm namespaces="lead-stamp,lead-ruling" %s %s\n' "$KT" "$KB" > "$T/allowed"
verify() {   # verify <namespace> <message> <token>: the gate's check, written out independently
  local a; a=$(printf '%s' "$3" | fold -w 70)
  printf -- '-----BEGIN SSH SIGNATURE-----\n%s\n-----END SSH SIGNATURE-----\n' "$a" > "$T/v.sig"
  printf '%s' "$2" | ssh-keygen -Y verify -f "$T/allowed" -I lead-stamp@realm -n "$1" -s "$T/v.sig" >/dev/null 2>&1
}

# ---- the stamp
reset; comments 7300000001 OWNER "$(roundlog 3 "${HEAD:0:7}" 'VERDICT: MERGE')"
rc=$(run_ls o/r#7 --mail lane@hostb); ok "a stamp is posted for a last round that says VERDICT: MERGE at the head (rc $rc)" '[ "$rc" = 0 ] && [ -f "$T/gh/posted.md" ]'
ok "its first line is the canonical stamp at the full head" '[ "$(head -n 1 "$T/gh/posted.md")" = "xreview: MERGE · $MODEL · rounds 3 · $HEAD" ]'
TOK=$(sed -n 's/^lead-stamp: v1 //p' "$T/gh/posted.md")
ok "its second line is the signature" '[ "${#TOK}" -gt 100 ]'
ok "the token verifies over the gate's message (the contract)" 'verify lead-stamp "lead-stamp v1 o/r#7 MERGE $MODEL 3 $HEAD" "$TOK"'
ok "and not over another PR's message" '! verify lead-stamp "lead-stamp v1 o/r#8 MERGE $MODEL 3 $HEAD" "$TOK"'
ok "and not in the ruling namespace" '! verify lead-ruling "lead-stamp v1 o/r#7 MERGE $MODEL 3 $HEAD" "$TOK"'

reset; FAKE_PANE=lanes:0.0
rc=$(run_ls o/r#7 --mail lane@hostb); ok "refused outside the lead's pane (rc $rc), nothing posted" '[ "$rc" = 3 ] && [ ! -e "$T/gh/posted.md" ] && grep -q "not the lead" "$T/err"'
reset; FAKE_PANE=""
rc=$(run_ls o/r#7 --mail lane@hostb); ok "refused when tmux names no pane (rc $rc)" '[ "$rc" = 3 ] && [ ! -e "$T/gh/posted.md" ]'

for case in "MERGE-AFTER-FIXES:VERDICT: MERGE-AFTER-FIXES" "HOLD:VERDICT: MERGE (HOLD)" "DO-NOT-MERGE:VERDICT: DO-NOT-MERGE"; do
  reset; comments 7300000001 OWNER "$(roundlog 3 "$HEAD" "${case#*:}")"
  rc=$(run_ls o/r#7 --mail lane@hostb); ok "refused when the last round says ${case%%:*} (rc $rc)" '[ "$rc" = 3 ] && [ ! -e "$T/gh/posted.md" ]'
done
reset; comments 7300000001 OWNER "$(roundlog 2 "$HEAD" 'VERDICT: MERGE')"
rc=$(run_ls o/r#7 --mail lane@hostb); ok "refused when the MERGE round is not the last counted round (rc $rc)" '[ "$rc" = 3 ] && [ ! -e "$T/gh/posted.md" ]'
reset; comments 7300000001 OWNER "$(roundlog 3 decade2 'VERDICT: MERGE')"
rc=$(run_ls o/r#7 --mail lane@hostb); ok "refused when the round read another head (rc $rc)" '[ "$rc" = 3 ] && [ ! -e "$T/gh/posted.md" ]'
reset; comments 7300000001 NONE "$(roundlog 3 "$HEAD" 'VERDICT: MERGE')"
rc=$(run_ls o/r#7 --mail lane@hostb); ok "refused when the round's comment is not by a trusted author (rc $rc)" '[ "$rc" = 3 ]'
reset; comments 7300000001 OWNER "$(roundlog 3 "$HEAD" 'VERDICT: MERGE')"$'\nmodel: gpt-other'
rc=$(run_ls o/r#7 --mail lane@hostb); ok "refused when the round names two models (rc $rc)" '[ "$rc" = 3 ]'
reset; comments 7300000001 OWNER "$(roundlog 3 "$HEAD" 'VERDICT: MERGE')"$'\nVERDICT: DO-NOT-MERGE'
rc=$(run_ls o/r#7 --mail lane@hostb); ok "refused when the round carries a second VERDICT line (rc $rc)" '[ "$rc" = 3 ]'
reset; comments 7300000001 OWNER "$(roundlog 3 "$HEAD" 'VERDICT: MERGE')" 7300000002 OWNER "$(roundlog 3 "$HEAD" 'VERDICT: MERGE')"
rc=$(run_ls o/r#7 --mail lane@hostb); ok "refused when two comments claim the last round (rc $rc)" '[ "$rc" = 3 ]'
reset; echo 0 > "$T/gh/rounds"; comments 7300000001 OWNER "$(roundlog 3 "$HEAD" 'VERDICT: MERGE')"
rc=$(run_ls o/r#7 --mail lane@hostb); ok "refused with no counted round, said as such (rc $rc)" '[ "$rc" = 3 ] && grep -q "has no counted xreview round" "$T/err"'
reset; comments 7300000001 OWNER "$(roundlog 3 "$HEAD" 'VERDICT: MERGE')"
rc=$(run_ls o/r#7 --mail lane@hostb --dry-run); ok "--dry-run prints the stamp and posts nothing (rc $rc)" '[ "$rc" = 0 ] && [ ! -e "$T/gh/posted.md" ] && grep -q "^lead-stamp: v1 " "$T/out"'
chmod 644 "$LEAD_STAMP_KEY"; reset
rc=$(run_ls o/r#7 --mail lane@hostb); ok "refused with a key that is not 0600 (rc $rc)" '[ "$rc" = 3 ] && [ ! -e "$T/gh/posted.md" ] && grep -q "not a plain 0600 file" "$T/err"'
chmod 600 "$LEAD_STAMP_KEY"
ln -s "$LEAD_STAMP_KEY" "$T/key/link"; reset
rc=$(LEAD_STAMP_KEY="$T/key/link" run_ls o/r#7 --mail lane@hostb); ok "refused with a key that is a symlink (rc $rc)" '[ "$rc" = 3 ] && [ ! -e "$T/gh/posted.md" ]'
mkdir -m 600 "$T/key/dir"; reset
rc=$(LEAD_STAMP_KEY="$T/key/dir" run_ls o/r#7 --mail lane@hostb); ok "refused with a key path that is a 0600 directory, not a file (rc $rc)" '[ "$rc" = 3 ] && grep -q "not a plain 0600 file" "$T/err"'
chmod 700 "$T/key/dir"
reset; cp "$T/state/lead.session" "$T/lead.ok"; printf 'session=%s\npane=spire:0.0\npane=lanes:0.0\n' "$SID" > "$T/state/lead.session"
rc=$(run_ls o/r#7 --mail lane@hostb); ok "a lead record with two pane lines makes nobody the lead (rc $rc)" '[ "$rc" = 3 ]'
rm -f "$T/state/lead.session"; ln -s "$T/lead.ok" "$T/state/lead.session"
rc=$(run_ls o/r#7 --mail lane@hostb); ok "a lead record that is a symlink makes nobody the lead (rc $rc)" '[ "$rc" = 3 ]'
rm -f "$T/state/lead.session"; cp "$T/lead.ok" "$T/state/lead.session"

# ---- a ruling
VSHA=f638847ced5d5b14e83ae9b44837d9159c21b2e7
reset; comments 7300000005 OWNER "xreview: DO-NOT-MERGE · $MODEL · round 3 · $VSHA"
printf 'Lead ruling (Sen, Tue 2026-12-15 12:3x) after xreview round 3, comment 7300000005 (DO-NOT-MERGE at f638847c).\nMerge once the two fixes land.\n' > "$T/ruling.md"
rc=$(run_ls o/r#7 --ruling 7300000005 --text-file "$T/ruling.md"); ok "a ruling is posted with its signature line (rc $rc)" '[ "$rc" = 0 ] && head -n 1 "$T/gh/posted.md" | grep -q "^Lead ruling (Sen"'
RTOK=$(sed -n 's/^lead-ruling: v1 //p' "$T/gh/posted.md")
ok "the ruling token verifies over the gate's ruling message (the contract)" 'verify lead-ruling "lead-ruling v1 o/r#7 7300000005 DO-NOT-MERGE $MODEL 3 $VSHA" "$RTOK"'
ok "and not over the old message without the verdict's fields" '! verify lead-ruling "lead-ruling v1 o/r#7 7300000005 $VSHA" "$RTOK"'
reset; printf 'A ruling, comment 7300000005\n' > "$T/bad.md"
rc=$(run_ls o/r#7 --ruling 7300000005 --text-file "$T/bad.md"); ok "a ruling text not starting 'Lead ruling (Sen' is refused (rc $rc)" '[ "$rc" = 3 ] && [ ! -e "$T/gh/posted.md" ]'
reset; printf 'Lead ruling (Sen) without the citation\n' > "$T/bad.md"
rc=$(run_ls o/r#7 --ruling 7300000005 --text-file "$T/bad.md"); ok "a ruling that does not cite the verdict is refused (rc $rc)" '[ "$rc" = 3 ]'
reset; comments 7300000005 OWNER "no verdict line here"
rc=$(run_ls o/r#7 --ruling 7300000005 --text-file "$T/ruling.md"); ok "a ruling on a comment with no canonical verdict is refused (rc $rc)" '[ "$rc" = 3 ]'
reset; comments 7300000005 OWNER "xreview: DO-NOT-MERGE · $MODEL · round 3 · $VSHA"$'\n'"xreview: MERGE · $MODEL · round 3 · $VSHA"
rc=$(run_ls o/r#7 --ruling 7300000005 --text-file "$T/ruling.md"); ok "a ruling on a comment with two canonical lines is refused (rc $rc)" '[ "$rc" = 3 ] && grep -q "2 canonical" "$T/err"'

# ---- a ruling on xreview's raw block (Flow a10cc09a): a round log with one model: and one VERDICT: line, as the stamp reads it
raw() { roundlog "$1" "$VSHA" "$2" "${3:-}"; }     # raw <round> <verdict line> [model]
rule() { reset; comments 7300000005 "${2:-OWNER}" "$1"; rc=$(run_ls o/r#7 --ruling 7300000005 --text-file "$T/ruling.md"); }
refused() { [ "$rc" = 3 ] && [ ! -e "$T/gh/posted.md" ] && grep -q "$1" "$T/err"; }
for v in DO-NOT-MERGE MERGE-AFTER-FIXES MERGE; do
  rule "$(raw 3 "VERDICT: $v")"; RTOK=$(sed -n 's/^lead-ruling: v1 //p' "$T/gh/posted.md" 2>/dev/null)
  ok "THE RED: a ruling on a raw block that says $v signs that outcome, the model, the round and the head it read (rc $rc)" \
    '[ "$rc" = 0 ] && verify lead-ruling "lead-ruling v1 o/r#7 7300000005 $v $MODEL 3 $VSHA" "$RTOK"'
done
LINE="xreview: MERGE · $MODEL · rounds 3 · $VSHA"
ok "it prints the line the gate still needs in that comment" 'grep -qxF "$LINE" "$T/err"'
reset; comments 7300000005 OWNER "$(raw 3 'VERDICT: MERGE')"$'\n'"$LINE"
rc=$(run_ls o/r#7 --ruling 7300000005 --text-file "$T/ruling.md"); RTOK2=$(sed -n 's/^lead-ruling: v1 //p' "$T/gh/posted.md")
ok "with that line added the same message is signed, so the first token still verifies; nothing more is printed (rc $rc)" \
  '[ "$rc" = 0 ] && [ -n "$RTOK" ] && [ "$RTOK" = "$RTOK2" ] && ! grep -qF "$LINE" "$T/err"'
rule "$(printf 'xreview round 2 (head %s)\n\n**model: %s**\n> **VERDICT: DO-NOT-MERGE**\n' "${VSHA:0:12}" "$MODEL")"; RTOK=$(sed -n 's/^lead-ruling: v1 //p' "$T/gh/posted.md" 2>/dev/null)
ok "the other round header, a short head and Markdown are read (rc $rc)" '[ "$rc" = 0 ] && verify lead-ruling "lead-ruling v1 o/r#7 7300000005 DO-NOT-MERGE $MODEL 2 ${VSHA:0:12}" "$RTOK"'
rule "$(printf 'model: %s\nVERDICT: MERGE\n' "$MODEL")"; ok "a raw block with no round header is refused: no round, no head (rc $rc)" 'refused "round header"'
rule "$(raw 3 'VERDICT: MERGE')" NONE; ok "a raw block by an untrusted author is refused (rc $rc)" 'refused "not a trusted comment"'
rule "$(raw 3 'VERDICT: MERGE')"$'\nVERDICT: DO-NOT-MERGE'; ok "a raw block with two verdicts is refused (rc $rc)" 'refused "declares a verdict 2 times"'
rule "$(raw 3 'VERDICT: MERGE')"$'\nmodel: gpt-other'; ok "a raw block with two models is refused (rc $rc)" 'refused "declares a model 2 times"'
rule "$(raw 3 'VERDICT: MERGE' claude-opus-5)"; ok "a raw block by a model the gate does not read is refused (rc $rc)" 'refused "model line"'
for v in 'VERDICT: MERGE (HOLD)' 'VERDICT: CHANGES' 'verdict: MERGE' 'VERDICT: merge'; do
  rule "$(raw 3 "$v")"; ok "a raw block whose verdict line is '$v' is refused (rc $rc)" 'refused "verdict line"'
done
rule "$(raw 3 'VERDICT: MERGE')"$'\n'"xreview: DO-NOT-MERGE · $MODEL · round three · $VSHA"
ok "a raw block beside a malformed canonical line is refused, not read past it (rc $rc)" 'refused "canonical"'
rule "$(raw 3 'VERDICT: MERGE')"$'\n'"$LINE"$'\n'"xreview: DO-NOT-MERGE · $MODEL · rounds 3 · $VSHA"
ok "a raw block beside two canonical lines is refused (rc $rc)" 'refused "2 canonical"'
reset; comments 7300000005 OWNER "$(raw 3 'VERDICT: MERGE')"; cp "$T/gh/comments.json" "$T/keep.json"; comments 7300000005 OWNER "$(raw 3 'VERDICT: DO-NOT-MERGE')"
mv "$T/gh/comments.json" "$T/gh/comments.next.json"; mv "$T/keep.json" "$T/gh/comments.json"
rc=$(run_ls o/r#7 --ruling 7300000005 --text-file "$T/ruling.md"); ok "a raw verdict that changes before the read-back is exit 4 (rc $rc)" '[ "$rc" = 4 ]'

# ---- what the parse counts is what a reader sees (review r1 on #876, S1 + S2), on the ruling path and the stamp path
Z=$'\u200b' DNM='VERDICT: DO-NOT-MERGE' GOOD="$(raw 3 'VERDICT: MERGE')"
CAN="xreview: DO-NOT-MERGE · $MODEL · rounds 3 · $VSHA"
hide() { printf 'xreview log (lane realmwatch) round 3 (head %s)\n\n%s' "$VSHA" "$1"; }   # hide <the lines under the header>
unseen() {   # unseen <what> <body>: a ruling on it, and a stamp on the same lines at the PR's head, are refused with exit 3
  rule "$2"; ok "a raw block with $1 is refused (rc $rc)" 'refused .'
  reset; comments 7300000005 OWNER "${2//$VSHA/$HEAD}"; rc=$(run_ls o/r#7 --mail lane@host)
  ok "a stamp on a raw block with $1 is refused (rc $rc)" 'refused .'; }
unseen "a second verdict led by a zero-width space" "$GOOD"$'\n'"$Z$DNM"
unseen "a second verdict spelled with a Cyrillic letter" "$GOOD"$'\n'$'V\u0415RDICT: DO-NOT-MERGE'
unseen "a second verdict with a fullwidth colon" "$GOOD"$'\n'$'VERDICT\uff1a DO-NOT-MERGE'
unseen "a second verdict with a ratio sign for its colon" "$GOOD"$'\n'$'VERDICT\u2236 DO-NOT-MERGE'
unseen "a second verdict with a combining mark in it" "$GOOD"$'\n'$'VERDI\u0307CT: DO-NOT-MERGE'
unseen "a second verdict led by a Hangul filler" "$GOOD"$'\n'$'\u3164'"$DNM"
unseen "a second verdict whose colon is an HTML entity" "$GOOD"$'\n''VERDICT&#58; DO-NOT-MERGE'
unseen "a second verdict whose colon is escaped" "$GOOD"$'\n''VERDICT\: DO-NOT-MERGE'
unseen "the visible verdict uncounted and a MERGE inside an HTML comment" "$(hide "model: $MODEL"$'\n'"$Z$DNM"$'\n<!--\nVERDICT: MERGE\n-->')"
unseen "its only verdict inside an HTML comment" "$(hide "model: $MODEL"$'\n<!--\nVERDICT: MERGE\n-->')"
unseen "its only verdict inside an HTML comment that never ends" "$(hide "model: $MODEL"$'\n<!--\nVERDICT: MERGE')"
unseen "another verdict in a one-line HTML comment" "$GOOD"$'\n'"<!-- $DNM -->"
unseen "another verdict shown between a quoted comment start and end" "$GOOD"$'\n''the marks `<!--`'$'\n'"$DNM"$'\n''and `-->`'
unseen "a visible Claude model led by a zero-width space and a gpt model in an HTML comment" "$(hide "${Z}model: claude-opus-5"$'\n<!--\n'"model: $MODEL"$'\n-->\nVERDICT: MERGE')"
unseen "a U+2028 and a condition after the verdict" "$(raw 3 'VERDICT: MERGE' | sed 's/`//g; s/MERGE$/MERGE\xe2\x80\xa8(HOLD for fixes)/')"
unseen "a second verdict after a U+2028" "$GOOD"$'\n'$'notes\u2028'"$DNM"
unseen "a second verdict spelled with a dotless i (S2)" "$GOOD"$'\n'$'VERD\u0131CT: DO-NOT-MERGE'
unseen "its only verdict spelled with a dotless i (S2)" "$(raw 3 $'VERD\u0131CT: MERGE')"
unseen "its only verdict spelled with a dotted capital I (S2)" "$(raw 3 $'VERD\u0130CT: MERGE')"
for c in "led by a zero-width space|$Z$CAN" "with one inside its first word|x${Z}${CAN#x}" "in an HTML comment|<!-- $CAN -->" \
         "with a Cyrillic letter in its first word|"$'xr\u0435'"${CAN#xre}" "with a Cyrillic letter in its outcome|${CAN/NOT-ME/$'NOT-M\u0415'}"; do
  rule "$GOOD"$'\n'"${c#*|}"; ok "a raw block beside a canonical line ${c%%|*} is refused (rc $rc)" 'refused "canonical"'
  rule "$LINE"$'\n'"${c#*|}"; ok "a canonical line beside another one ${c%%|*} is refused (rc $rc)" 'refused "canonical"'
done
rule "$Z$LINE"; ok "a canonical line the gate cannot read (a zero-width space) is refused, not signed (rc $rc)" 'refused "canonical"'
rule "$GOOD"$'\n<!-- a marker -->\nüber: a note · “quoted” … 模型\nпример: слово\n'"model$Z card"
ok "a raw block with harmless non-ASCII text and an HTML comment that declares nothing still signs (rc $rc)" '[ "$rc" = 0 ] && [ -e "$T/gh/posted.md" ]'
reset; comments 7300000005 OWNER "$(roundlog 3 "$HEAD" 'VERDICT: MERGE')"$'\n<!-- a marker -->\nüber: “quoted” …'; rc=$(run_ls o/r#7 --mail lane@host)
ok "a stamp on such a raw block still signs (rc $rc)" '[ "$rc" = 0 ] && [ -e "$T/gh/posted.md" ]'

# ---- a ruling on an Oracle read (realmwatch Flow e50afc6a): the one line lanes post while Azure is off, as the gate reads it
OL="oracle: CHANGES · opus · rounds 2 · $VSHA"
for m in opus claude-opus-5-6; do for v in CHANGES MERGE MERGE-WITH-ROWS MERGE-AFTER-NITS MERGE-AFTER-FIXES DO-NOT-MERGE; do
  rule "**oracle: $v · $m · rounds 2 · $VSHA**"$'\n\n1. LOW: a test gap'; RTOK=$(sed -n 's/^lead-ruling: v1 //p' "$T/gh/posted.md" 2>/dev/null)
  ok "THE RED: a ruling on an Oracle read by $m that says $v signs its own fields (rc $rc)" \
    '[ "$rc" = 0 ] && verify lead-ruling "lead-ruling v1 o/r#7 7300000005 $v $m 2 $VSHA" "$RTOK" && ! grep -q "raw block" "$T/err"'
done; done
rule "$OL" NONE; ok "an Oracle read by an untrusted author is refused (rc $rc)" 'refused "not a trusted comment"'
for l in "oracle: CHANGES · sonnet · rounds 2 · $VSHA" "oracle: CHANGES · opus · rounds 2 · ${VSHA:0:12}" "oracle: HOLD · opus · rounds 2 · $VSHA" \
         "oracle: changes · opus · rounds 2 · $VSHA" "$OL (delta read)" "> $OL" "see $OL"; do
  rule "$l"; ok "an Oracle line the gate does not read is refused: '${l:0:46}' (rc $rc)" 'refused "comment 7300000005"'
done
rule "$OL"$'\n'"oracle: MERGE · opus · rounds 3 · $VSHA"; ok "a comment with two Oracle lines is refused (rc $rc)" 'refused "2 canonical"'
rule "$OL"$'\n'"$LINE"; ok "a comment with an Oracle line and an xreview line is refused (rc $rc)" 'refused "2 canonical"'
rule "$OL"$'\n'"xreview: DO-NOT-MERGE · $MODEL · round three · $VSHA"; ok "an Oracle line beside a malformed xreview line is refused, not read past it (rc $rc)" 'refused "canonical"'
# the Oracle line, too, is signed only as a reader and the gate both see it (review r1 on dt#885)
OL2="oracle: DO-NOT-MERGE · opus · rounds 3 · $VSHA"
for c in "led by a zero-width space|$Z$OL2" "with one inside its first word|o${Z}${OL2#o}" "in an HTML comment|<!-- $OL2 -->" \
         "in an HTML comment of three lines|<!--"$'\n'"$OL2"$'\n'"-->" "with a Cyrillic first letter|"$'\u043e'"${OL2#o}" \
         "with a Cyrillic letter in its outcome|${OL2/NOT-ME/$'NOT-M\u0415'}" "with a fullwidth colon|${OL2/:/$'\uff1a'}" \
         "with bullets for its dots|${OL2//·/•}" "that says CHANGES with bullets|${OL//·/•}" "that says MERGE-WITH-ROWS with bullets|oracle: MERGE-WITH-ROWS • opus • rounds 3 • $VSHA" \
         "that says MERGE-AFTER-NITS with commas|oracle: MERGE-AFTER-NITS, opus, rounds 3, $VSHA" "in a list|- $OL2" "in a heading|## $OL2" "in bold HTML|<b>$OL2</b>" "after other words|see $OL2" \
         "indented like code|    $OL2" "after a U+2028|"$'notes\u2028'"$OL2" "that says HOLD|${OL2/DO-NOT-MERGE/HOLD}" "in small letters|${OL2/DO-NOT-MERGE/changes}" \
         "with a short sha|${OL2:0:50}" "by another model|${OL2/opus/sonnet}" "with words after it|$OL2 (delta read)"; do
  rule "$OL"$'\n\n'"${c#*|}"; ok "an Oracle line beside another one ${c%%|*} is refused (rc $rc)" 'refused "Oracle"'
done
for c in "in a fence|"$'```\n'"$OL"$'\n```' "in a fence that never ends|"$'~~~\n'"$OL" "in an HTML comment of three lines|<!--"$'\n'"$OL"$'\n-->' \
         "in an HTML comment that never ends|<!--"$'\n'"$OL" "in a pre block|<pre>"$'\n'"$OL"$'\n</pre>' "indented like code|    $OL"; do
  rule "${c#*|}"; ok "an Oracle line only ${c%%|*} is refused: the gate does not read it (rc $rc)" 'refused .'
done
for c in "another one in a fence|"$'```\n'"$OL2"$'\n```' "another one in a tilde fence that holds backticks|"$'~~~\n```\n'"$OL2"$'\n~~~' "another one in a quotation|> $OL2" \
         "prose about an oracle|The oracle said no. Oracle: see below"$'\nпример: слово\n<!-- a marker -->'; do
  rule "$OL"$'\n\n'"${c#*|}"; ok "an Oracle line beside ${c%%|*} still signs its own fields (rc $rc)" \
    '[ "$rc" = 0 ] && verify lead-ruling "lead-ruling v1 o/r#7 7300000005 CHANGES opus 2 $VSHA" "$(sed -n "s/^lead-ruling: v1 //p" "$T/gh/posted.md")"'
done
for c in "2026-12-27T17:26:59Z:refused" "2026-12-27T17:27:00Z:signed" "2027-03-01T07:59:59Z:signed" "2027-03-01T08:00:00Z:refused" ":refused"; do
  AT="${c%:*}" rule "$OL"; if [ "${c##*:}" = signed ]; then ok "an Oracle line posted at ${c%:*} is signed: Azure is off (rc $rc)" '[ "$rc" = 0 ]'
  else ok "an Oracle line posted at '${c%:*}' is refused: the gate does not count it (rc $rc)" 'refused "2026-12-27T17:27:00Z"'; fi
done
AT=2027-04-01T00:00:00Z rule "$LINE"; ok "an xreview line has no such dates (rc $rc)" '[ "$rc" = 0 ]'

# The gate's Oracle dates and line, as realmwatch plugins/system-updates/fleetwatch_infra_prs.py has them (ORACLE_FROM,
# ORACLE_UNTIL, _ORACLE). The signer holds a copy, and a ruling signed by another rule never counts at the gate. To change one:
# change the gate, the signer and this row together, then regenerate realmwatch's fixture (fixtures/lead_stamp_oracle_rulings.json).
# The one intended difference: the signer takes at most 3 leading spaces, because more is a code block to a reader.
cat > "$T/gate-oracle" <<'GATE'
2026-12-27T17:27:00Z
2027-03-01T08:00:00Z
^\s*(?i:oracle):\s*(DO-NOT-MERGE|CHANGES|MERGE-AFTER-FIXES|MERGE-AFTER-NITS|MERGE-WITH-ROWS|MERGE)\s*[·|]\s*((?:claude-)?opus[-\w.]*)\s*[·|]\s*rounds?\s*(\d+)\s*[·|]\s*([0-9a-f]{40})\s*$
GATE
python3 -I -B -c 'import importlib.machinery, importlib.util, sys
ld = importlib.machinery.SourceFileLoader("ls", sys.argv[1]); m = importlib.util.module_from_spec(importlib.util.spec_from_loader("ls", ld)); ld.exec_module(m)
print(m.ORACLE_FROM, m.ORACLE_UNTIL, m.ORACLE.pattern.replace("^ {0,3}", r"^\s*", 1), sep="\n")' "$LS" > "$T/signer-oracle" 2>&1
ok "the signer's Oracle dates and line are the gate's" 'cmp -s "$T/gate-oracle" "$T/signer-oracle"'

# ---- --am-i-lead
FAKE_PANE=lanes:0.0
ok "--am-i-lead: the record's session id is the lead from any pane" 'python3 -I "$LS" --am-i-lead --session "$SID"'
ok "--am-i-lead: another session in another pane is not" '! python3 -I "$LS" --am-i-lead --session "$OTHER_SID"'
FAKE_PANE=spire:0.0
ok "--am-i-lead: the record's pane is the lead" 'python3 -I "$LS" --am-i-lead'

# ---- the guard
export DREAMTEAM_STAMPGUARD_LOG="$T/guard.log" DREAMTEAM_CONFIG="$T/none.json"
guard() {   # guard <tool> <session> <command or file_path>: prints the exit code
  local key=command; [ "$1" = Read ] && key=file_path
  jq -n --arg t "$1" --arg s "$2" --arg c "$3" --arg k "$key" --arg cwd "$T" \
     '{tool_name: $t, session_id: $s, cwd: $cwd, tool_input: {($k): $c}}' | bash "$GUARD" >/dev/null 2>"$T/gerr"; echo $?
}
FAKE_PANE=lanes:0.0
printf 'xreview: MERGE · %s · rounds 3 · %s\n' "$MODEL" "$HEAD" > "$T/stamp.md"
printf '**xreview: MERGE** · %s · rounds 3 · %s\n' "$MODEL" "$HEAD" > "$T/stamp2.md"
roundlog 3 "$HEAD" 'VERDICT: MERGE' > "$T/log.md"
cp "$T/ruling.md" "$T/ruling2.md"
ok "guard: a lane posting a stamp file is blocked" '[ "$(guard Bash "$OTHER_SID" "gh api repos/o/r/issues/7/comments -F body=@$T/stamp.md")" = 2 ]'
ok "guard: a bold stamp is the same shape" '[ "$(guard Bash "$OTHER_SID" "gh api repos/o/r/issues/7/comments -F body=@stamp2.md")" = 2 ]'
ok "guard: the lead posting a hand-typed stamp is blocked too (use lead-stamp)" '[ "$(guard Bash "$SID" "gh api repos/o/r/issues/7/comments -F body=@$T/stamp.md")" = 2 ] && grep -q "scripts/lead-stamp" "$T/gerr"'
ok "guard: an inline -f body stamp is blocked" '[ "$(guard Bash "$OTHER_SID" "gh api repos/o/r/issues/7/comments -f body='"'"'xreview: MERGE · gpt-x · rounds 2 · abc1234'"'"'")" = 2 ]'
ok "guard: gh pr comment --body-file with a stamp is blocked" '[ "$(guard Bash "$OTHER_SID" "gh pr comment 7 --body-file $T/stamp.md")" = 2 ]'
ok "guard: a hand-posted ruling is blocked" '[ "$(guard Bash "$SID" "gh api repos/o/r/issues/7/comments -F body=@$T/ruling2.md")" = 2 ]'
ok "guard: a lane's round log posts" '[ "$(guard Bash "$OTHER_SID" "gh api repos/o/r/issues/7/comments -F body=@$T/log.md")" = 0 ]'
ok "guard: a comment that only mentions a stamp mid-line posts" '[ "$(guard Bash "$OTHER_SID" "gh api repos/o/r/issues/7/comments -f body=\"see the lead stamp, not xreview: MERGE\"")" = 0 ]'
ok "guard: a lane running lead-stamp is blocked" '[ "$(guard Bash "$OTHER_SID" "~/Projects/dreamteam/scripts/lead-stamp o/r#7")" = 2 ]'
ok "guard: a lane reading the key is blocked" '[ "$(guard Read "$OTHER_SID" "$HOME/.config/lead-stamp/id_ed25519")" = 2 ]'
ok "guard: a lane catting the key is blocked" '[ "$(guard Bash "$OTHER_SID" "cat ~/.config/lead-stamp/id_ed25519")" = 2 ]'
ok "guard: the lead runs lead-stamp" '[ "$(guard Bash "$SID" "scripts/lead-stamp o/r#7")" = 0 ]'
ok "guard: the lead reads its key directory" '[ "$(guard Read "$SID" "$HOME/.config/lead-stamp/id_ed25519.pub")" = 0 ]'
ok "guard: a path that only contains the word passes" '[ "$(guard Bash "$OTHER_SID" "ls ~/srv/wt/rw-lead-stamp-20261215 scratch/lead-stamp.log")" = 0 ]'
ok "guard: STAMP_GUARD_OK=1 lets a deliberate post through and logs it" '[ "$(guard Bash "$OTHER_SID" "STAMP_GUARD_OK=1 gh api repos/o/r/issues/7/comments -F body=@$T/stamp.md")" = 0 ] && grep -q "ALLOWED bypass=STAMP_GUARD_OK=1 (A)" "$T/guard.log"'
echo '{"stampguard": {"mode": "off"}}' > "$T/off.json"
ok "guard: mode off (the kill switch) lets it through and logs it" '[ "$(DREAMTEAM_CONFIG="$T/off.json" guard Bash "$OTHER_SID" "gh api repos/o/r/issues/7/comments -F body=@$T/stamp.md")" = 0 ] && grep -q "bypass=stampguard.mode=off" "$T/guard.log"'
echo '{"stampguard": {"mode": "warn"}}' > "$T/warn.json"
ok "guard: mode warn lets a stamp post run, logs WOULD-BLOCK and warns" '[ "$(DREAMTEAM_CONFIG="$T/warn.json" guard Bash "$SID" "gh api repos/o/r/issues/7/comments -F body=@$T/stamp.md")" = 0 ] && grep -q "WOULD-BLOCK mode=warn" "$T/guard.log" && grep -q "warn mode, not blocking" "$T/gerr"'
ok "guard: mode warn still lets a lane run the signer only with a warning" '[ "$(DREAMTEAM_CONFIG="$T/warn.json" guard Bash "$OTHER_SID" "scripts/lead-stamp o/r#7")" = 0 ] && grep -q "warn mode" "$T/gerr"'
echo '{"stampguard": {"mode": "bogus"}}' > "$T/bogus.json"
ok "guard: an unknown mode enforces" '[ "$(DREAMTEAM_CONFIG="$T/bogus.json" guard Bash "$OTHER_SID" "gh api repos/o/r/issues/7/comments -F body=@$T/stamp.md")" = 2 ]'
ok "guard: the shipped config.json is in warn mode (rollout step 2)" '[ "$(jq -r .stampguard.mode "$ROOT/config.json")" = warn ]'
ok "guard: an unrelated Bash call passes" '[ "$(guard Bash "$OTHER_SID" "git status")" = 0 ]'
# Flow 9358f391 (dt#835 r1 N1, N2): the sen-stamp shape, and posts made through scripts/gh-paced.sh (the pacer that runs
# gh for every write: the lead's own signer posts through it since dt#835)
printf 'sen-stamp: %s\n' "$HEAD" > "$T/sen.md"
ok "guard: a lane posting 'sen-stamp: <sha>' inline is blocked" '[ "$(guard Bash "$OTHER_SID" "gh api repos/o/r/issues/7/comments -f body='"'"'sen-stamp: $HEAD'"'"'")" = 2 ]'
ok "guard: a sen-stamp file through gh pr comment --body-file is blocked" '[ "$(guard Bash "$OTHER_SID" "gh pr comment 7 --body-file $T/sen.md")" = 2 ]'
ok "guard: the lead hand-posting a sen-stamp is blocked too (use lead-stamp --sen-stamp)" '[ "$(guard Bash "$SID" "gh api repos/o/r/issues/7/comments -F body=@$T/sen.md")" = 2 ] && grep -q "sen-stamp" "$T/gerr"'
ok "guard: a stamp file posted through scripts/gh-paced.sh is blocked" '[ "$(guard Bash "$OTHER_SID" "scripts/gh-paced.sh api repos/o/r/issues/7/comments -F body=@$T/stamp.md")" = 2 ]'
ok "guard: an inline stamp through ~/Projects/dreamteam/scripts/gh-paced.sh is blocked" '[ "$(guard Bash "$OTHER_SID" "~/Projects/dreamteam/scripts/gh-paced.sh api -X POST repos/o/r/issues/7/comments -f body='"'"'xreview: MERGE · gpt-x · rounds 2 · abc1234'"'"'")" = 2 ]'
ok "guard: a sen-stamp through gh-paced.sh pr comment is blocked" '[ "$(guard Bash "$OTHER_SID" "bash scripts/gh-paced.sh pr comment 7 --body-file $T/sen.md")" = 2 ]'
ok "guard: gh-paced.sh posting an ordinary comment passes" '[ "$(guard Bash "$OTHER_SID" "scripts/gh-paced.sh api repos/o/r/issues/7/comments -f body='"'"'an ordinary note'"'"'")" = 0 ]'
ok "guard: gh-paced.sh reading the comments passes" '[ "$(guard Bash "$OTHER_SID" "scripts/gh-paced.sh api repos/o/r/issues/7/comments --jq .[].body")" = 0 ]'
ok "guard: a comment that names sen-stamp mid-line passes" '[ "$(guard Bash "$OTHER_SID" "gh api repos/o/r/issues/7/comments -f body='"'"'the lead posts the sen-stamp: not me'"'"'")" = 0 ]'

# ==== xreview dt#430 r1 (each note's negative cases) ====
FAKE_PANE=spire:0.0
stamp_ok() {  # stamp_ok <label> <comment body>: refused, nothing posted
  reset; comments 7300000001 OWNER "$2"
  rc=$(run_ls o/r#7 --mail lane@hostb); ok "r1#1: refused when $1 (rc $rc)" '[ "$rc" = 3 ] && [ ! -e "$T/gh/posted.md" ]'
}
# r1 #1 — declarations behind Markdown, malformed or doubled
stamp_ok "a second verdict hides behind underscore emphasis" "$(roundlog 3 "$HEAD" 'VERDICT: MERGE')"$'\n**_VERDICT: DO-NOT-MERGE_**'
stamp_ok "a second verdict hides in a block quote" "$(roundlog 3 "$HEAD" 'VERDICT: MERGE')"$'\n> VERDICT: DO-NOT-MERGE'
stamp_ok "a second verdict is a heading in another case" "$(roundlog 3 "$HEAD" 'VERDICT: MERGE')"$'\n## Verdict: HOLD'
stamp_ok "a second verdict is a list item" "$(roundlog 3 "$HEAD" 'VERDICT: MERGE')"$'\n- VERDICT: DO-NOT-MERGE'
stamp_ok "a second verdict sits in an HTML tag" "$(roundlog 3 "$HEAD" 'VERDICT: MERGE')"$'\n<b>VERDICT: HOLD</b>'
stamp_ok "a second, malformed model line is added" "$(roundlog 3 "$HEAD" 'VERDICT: MERGE')"$'\nmodel: gpt-x extra'
stamp_ok "the one model line is malformed" "$(roundlog 3 "$HEAD" 'VERDICT: MERGE' 'gpt-x extra')"
reset; comments 7300000001 OWNER "$(roundlog 3 "$HEAD" '**VERDICT: MERGE**')"
rc=$(run_ls o/r#7 --mail lane@hostb); ok "r1#1: a bold VERDICT: MERGE is still the one declaration (rc $rc)" '[ "$rc" = 0 ]'
# r1 #2 — a later round, and a head or count that moves between the two reads
reset; comments 7300000001 OWNER "$(roundlog 3 "$HEAD" 'VERDICT: MERGE')" 7300000002 OWNER "$(roundlog 4 "$HEAD" 'VERDICT: DO-NOT-MERGE')"
rc=$(run_ls o/r#7 --mail lane@hostb); ok "r1#2: refused when a trusted round 4 exists past the counter's 3 (rc $rc)" '[ "$rc" = 3 ] && [ ! -e "$T/gh/posted.md" ] && grep -q "past the counter" "$T/err"'
reset; comments 7300000001 OWNER "$(roundlog 3 "$HEAD" 'VERDICT: MERGE')"; echo 4 > "$T/gh/rounds.next"
rc=$(run_ls o/r#7 --mail lane@hostb); ok "r1#2: refused when the count moves while signing (rc $rc)" '[ "$rc" = 3 ] && [ ! -e "$T/gh/posted.md" ]'
reset; comments 7300000001 OWNER "$(roundlog 3 "$HEAD" 'VERDICT: MERGE' gpt-other)"; mv "$T/gh/comments.json" "$T/gh/comments.next.json"; comments 7300000001 OWNER "$(roundlog 3 "$HEAD" 'VERDICT: MERGE')"
rc=$(run_ls o/r#7 --mail lane@hostb); ok "r1#2: refused when the last round's record changes while signing (rc $rc)" '[ "$rc" = 3 ] && [ ! -e "$T/gh/posted.md" ] && grep -q "changed while signing" "$T/err"'
reset; comments 7300000001 OWNER "$(roundlog 3 "$HEAD" 'VERDICT: MERGE')"; printf '{"head": {"sha": "%s"}}' "${HEAD//c/d}" > "$T/gh/pr.next.json"
rc=$(run_ls o/r#7 --mail lane@hostb); ok "r1#2: refused when the head moves while signing (rc $rc)" '[ "$rc" = 3 ] && [ ! -e "$T/gh/posted.md" ]'
# r1 #7 — preflight of the public half; read-back rebuilt from the posted comment; failures after a post are 4
reset; comments 7300000001 OWNER "$(roundlog 3 "$HEAD" 'VERDICT: MERGE')"
mv "$LEAD_STAMP_KEY.pub" "$T/pub.save"
rc=$(run_ls o/r#7 --mail lane@hostb); ok "r1#7: a missing .pub refuses before posting (rc $rc)" '[ "$rc" = 3 ] && [ ! -e "$T/gh/posted.md" ]'
echo "not a key" > "$LEAD_STAMP_KEY.pub"
rc=$(run_ls o/r#7 --mail lane@hostb); ok "r1#7: a malformed .pub refuses before posting (rc $rc)" '[ "$rc" = 3 ] && [ ! -e "$T/gh/posted.md" ]'
ssh-keygen -q -t ed25519 -N "" -f "$T/other" && cp "$T/other.pub" "$LEAD_STAMP_KEY.pub"
rc=$(run_ls o/r#7 --mail lane@hostb); ok "r1#7: another key's .pub refuses before posting (rc $rc)" '[ "$rc" = 3 ] && [ ! -e "$T/gh/posted.md" ] && grep -q "not the public half" "$T/err"'
mv "$T/pub.save" "$LEAD_STAMP_KEY.pub"
mkdir -m 700 "$T/rsa"; ssh-keygen -q -t rsa -b 2048 -N "" -f "$T/rsa/id_rsa"
rc=$(LEAD_STAMP_KEY="$T/rsa/id_rsa" run_ls o/r#7 --mail lane@hostb); ok "r1#7: a key pair that is not ed25519 refuses before posting (rc $rc)" '[ "$rc" = 3 ] && [ ! -e "$T/gh/posted.md" ] && grep -q "not an ssh-ed25519" "$T/err"'
cp "$LEAD_STAMP_KEY.pub" "$T/pub.save"; sed -i 's/^ssh-ed25519 /ssh-rsa /' "$LEAD_STAMP_KEY.pub"
rc=$(run_ls o/r#7 --mail lane@hostb); ok "r1#7: the right blob under another key type refuses as not ed25519 (rc $rc)" '[ "$rc" = 3 ] && [ ! -e "$T/gh/posted.md" ] && grep -q "not an ssh-ed25519" "$T/err"'
mv "$T/pub.save" "$LEAD_STAMP_KEY.pub"
reset; comments 7300000001 OWNER "$(roundlog 3 "$HEAD" 'VERDICT: MERGE')"; echo 's/rounds 3/rounds 2/' > "$T/gh/tamper"
rc=$(run_ls o/r#7 --mail lane@hostb); ok "r1#7: a read-back whose stamp line changed (token intact) is 4 (rc $rc)" '[ "$rc" = 4 ]'
reset; comments 7300000001 OWNER "$(roundlog 3 "$HEAD" 'VERDICT: MERGE')"; echo '/^xreview: MERGE/d' > "$T/gh/tamper"
rc=$(run_ls o/r#7 --mail lane@hostb); ok "r1#7: a read-back without the stamp line is 4 (rc $rc)" '[ "$rc" = 4 ]'
reset; comments 7300000001 OWNER "$(roundlog 3 "$HEAD" 'VERDICT: MERGE')"; touch "$T/gh/readfail"
rc=$(run_ls o/r#7 --mail lane@hostb); ok "r1#7: a read-back the API fails is 4, not 5 (rc $rc)" '[ "$rc" = 4 ] && grep -q "could not be checked" "$T/err"'
reset; comments 7300000005 OWNER "xreview: DO-NOT-MERGE · $MODEL · round 3 · $VSHA"; echo 's/comment 7300000005/comment 7300000006/' > "$T/gh/tamper"
rc=$(run_ls o/r#7 --ruling 7300000005 --text-file "$T/ruling.md"); ok "r1#7: a ruling read-back that no longer cites the verdict is 4 (rc $rc)" '[ "$rc" = 4 ]'
reset; comments 7300000005 OWNER "xreview: DO-NOT-MERGE · $MODEL · round 3 · $VSHA"
rc=$(run_ls o/r#7 --ruling 7300000005 --text-file "$T/ruling.md"); ok "r1#7: an untouched ruling read-back verifies (rc $rc)" '[ "$rc" = 0 ]'
# r1 #3 — a given session id that is not the record's is final, even in the lead's pane
FAKE_PANE=spire:0.0
ok "r1#3: another session in the LEAD's pane is not the lead" '! python3 -I "$LS" --am-i-lead --session "$OTHER_SID"'
ok "r1#3: and the guard blocks it running the signer" '[ "$(guard Bash "$OTHER_SID" "scripts/lead-stamp o/r#7")" = 2 ]'
FAKE_PANE=lanes:0.0
# r1 #4 — execution, not mention; comment posts are always read
ok "r1#4: the lead's comment that mentions the signer is still read (stamp shape blocked)" '[ "$(guard Bash "$SID" "gh pr comment 7 --body '"'"'xreview: MERGE · gpt-x · rounds 2 · abc1234; use scripts/lead-stamp'"'"'")" = 2 ]'
ok "r1#4: a lane explaining the signer in a comment posts" '[ "$(guard Bash "$OTHER_SID" "gh pr comment 7 --body '"'"'the lead signs with scripts/lead-stamp, not by hand'"'"'")" = 0 ]'
ok "r1#4: the lead running the signer AND hand-posting a stamp is blocked" '[ "$(guard Bash "$SID" "scripts/lead-stamp o/r#7 --dry-run && gh api repos/o/r/issues/7/comments -F body=@$T/stamp.md")" = 2 ]'
ok "r1#4: a lane running the signer through bash -c is blocked" '[ "$(guard Bash "$OTHER_SID" "bash -c '"'"'cd /x && scripts/lead-stamp o/r#7'"'"'")" = 2 ]'
ok "r1#4: a lane running the signer in \$( ) is blocked" '[ "$(guard Bash "$OTHER_SID" "echo \"\$(python3 -I scripts/lead-stamp o/r#7)\"")" = 2 ]'
ok "r1#4: a lane running the signer under nice/timeout is blocked" '[ "$(guard Bash "$OTHER_SID" "FOO=1 timeout 30 nice -n 5 ~/x/scripts/lead-stamp o/r#7")" = 2 ]'
HD=$(printf "cat > %s/n.md <<'EOF'\nIt's signed by scripts/lead-stamp, the lead's tool\nEOF" "$T")
ok "r1#4: a heredoc that mentions the signer (with an apostrophe) passes" '[ "$(guard Bash "$OTHER_SID" "$HD")" = 0 ]'
HD2=$(printf "cat > %s/n.md <<EOF\nscripts/lead-stamp o/r#7 is how the lead signs\nEOF" "$T")
ok "r1#4: a heredoc line that looks like a signer command is data, not a command" '[ "$(guard Bash "$OTHER_SID" "$HD2")" = 0 ]'
mkdir -p "$T/broken/scripts"; cp "$ROOT/scripts/stamp-guard.py" "$T/broken/scripts/"; echo 'raise RuntimeError("broken")' > "$T/broken/scripts/lead-stamp"
ok "r1#6: a lead check that cannot run is 'not the lead' (blocked)" '[ "$(CLAUDE_PLUGIN_ROOT="$T/broken" guard Bash "$SID" "scripts/lead-stamp o/r#7")" = 2 ]'
# r1 #5 — Markdown, quoted names, stdin, global flags, whole files, --input
printf '**xreview:** MERGE · %s · rounds 3 · %s\n' "$MODEL" "$HEAD" > "$T/stamp3.md"
printf 'xreview: **MERGE** · %s · rounds 3 · %s\n' "$MODEL" "$HEAD" > "$T/stamp4.md"
mkdir -p "$T/a b"; cp "$T/stamp.md" "$T/a b/s.md"
{ head -c 300000 /dev/zero | tr '\0' 'x'; printf '\n'; cat "$T/stamp.md"; } > "$T/big.md"
jq -n --arg b "note
xreview: MERGE · gpt-x · rounds 2 · abc1234" '{body: $b}' > "$T/in.json"
ok "r1#5: '**xreview:** MERGE' is the shape" '[ "$(guard Bash "$OTHER_SID" "gh api repos/o/r/issues/7/comments -F body=@$T/stamp3.md")" = 2 ]'
ok "r1#5: 'xreview: **MERGE**' is the shape" '[ "$(guard Bash "$OTHER_SID" "gh api repos/o/r/issues/7/comments -F body=@$T/stamp4.md")" = 2 ]'
ok "r1#5: a quoted body file with a space in its name is read" '[ "$(guard Bash "$OTHER_SID" "gh pr comment 7 --body-file \"$T/a b/s.md\"")" = 2 ]'
ok "r1#5: a body from stdin is blocked (cannot be read)" '[ "$(guard Bash "$OTHER_SID" "cat $T/stamp.md | gh pr comment 7 --body-file -")" = 2 ] && grep -q "stdin" "$T/gerr"'
ok "r1#5: body=@- is blocked too" '[ "$(guard Bash "$OTHER_SID" "gh api repos/o/r/issues/7/comments -F body=@- < $T/log.md")" = 2 ]'
ok "r1#5: gh --repo o/r pr comment is recognised" '[ "$(guard Bash "$OTHER_SID" "gh --repo o/r pr comment 7 --body-file $T/stamp.md")" = 2 ]'
ok "r1#5: gh -R o/r issue comment is recognised" '[ "$(guard Bash "$OTHER_SID" "gh -R o/r issue comment 7 -F $T/stamp.md")" = 2 ]'
ok "r1#5: a stamp past 300 kB of a body file is found" '[ "$(guard Bash "$OTHER_SID" "gh api repos/o/r/issues/7/comments -F body=@$T/big.md")" = 2 ]'
ok "r1#5: gh api --input with a stamp in its JSON body is blocked" '[ "$(guard Bash "$OTHER_SID" "gh api repos/o/r/issues/7/comments --input $T/in.json")" = 2 ]'
ok "r1#5: a body file not written yet passes with a note" '[ "$(guard Bash "$OTHER_SID" "gh api repos/o/r/issues/7/comments -F body=@$T/later.md")" = 0 ] && grep -q "not read" "$T/gerr"'
# r1 #6 — the key wherever it is configured, relative paths, and failing closed
gcwd() {   # gcwd <tool> <session> <cwd> <command or file_path>
  local key=command; [ "$1" = Read ] && key=file_path
  jq -n --arg t "$1" --arg s "$2" --arg c "$4" --arg k "$key" --arg cwd "$3" \
     '{tool_name: $t, session_id: $s, cwd: $cwd, tool_input: {($k): $c}}' | bash "$GUARD" >/dev/null 2>"$T/gerr"; echo $?
}
ok "r1#6: a Read of the key by a relative name in its directory is blocked" '[ "$(gcwd Read "$OTHER_SID" "$HOME/.config/lead-stamp" id_ed25519)" = 2 ]'
ok "r1#6: a Read of .config/lead-stamp/… relative to home is blocked" '[ "$(gcwd Read "$OTHER_SID" "$HOME" .config/lead-stamp/id_ed25519)" = 2 ]'
ok "r1#6: a Read of the configured LEAD_STAMP_KEY outside the default directory is blocked" '[ "$(guard Read "$OTHER_SID" "$LEAD_STAMP_KEY")" = 2 ]'
ln -sf "$LEAD_STAMP_KEY" "$T/innocent"
ok "r1#6: a Read through a symlink to the key is blocked" '[ "$(guard Read "$OTHER_SID" "$T/innocent")" = 2 ]'
ok "r1#6: catting the configured key is blocked" '[ "$(guard Bash "$OTHER_SID" "cat $LEAD_STAMP_KEY")" = 2 ]'
ok "r1#6: catting id_ed25519 from inside the key directory is blocked" '[ "$(gcwd Bash "$OTHER_SID" "$T/key" "cat id_ed25519")" = 2 ]'
mkdir -p "$T/nopy"; printf '#!/bin/sh\nexit 127\n' > "$T/nopy/python3"; chmod +x "$T/nopy/python3"
ok "r1#6: no python3: a lane naming the signer is blocked (fails closed)" '[ "$(PATH="$T/nopy:$PATH" guard Bash "$OTHER_SID" "scripts/lead-stamp o/r#7")" = 2 ] && grep -q "is blocked (fail closed)" "$T/gerr"'
ok "#470 r1#3: no python3: a comment post is blocked too (its body is unread)" '[ "$(PATH="$T/nopy:$PATH" guard Bash "$OTHER_SID" "gh api repos/o/r/issues/7/comments -F body=@$T/log.md")" = 2 ]'
ok "#470 r3#4: no python3: an unrelated Bash command fails closed too (Sen 04:41)" '[ "$(PATH="$T/nopy:$PATH" guard Bash "$OTHER_SID" "ls -la /")" = 2 ]'
ok "#470 r3#4: no python3: warn mode still lets it through" '[ "$(PATH="$T/nopy:$PATH" DREAMTEAM_CONFIG="$T/warn.json" guard Bash "$OTHER_SID" "ls -la /")" = 0 ]'
mkdir -p "$T/slowpy"; printf '#!/bin/sh\nsleep 30\n' > "$T/slowpy/python3"; chmod +x "$T/slowpy/python3"
ok "oracle: a decision slower than the bound fails closed on the key (a timed-out hook would pass it)" '[ "$(PATH="$T/slowpy:$PATH" STAMP_GUARD_TIMEOUT_S=1 guard Bash "$OTHER_SID" "cat ~/.config/lead-stamp/id_ed25519")" = 2 ] && grep -q "rc 124" "$T/gerr"'
ok "#470 r1#3: a timeout above 4 s is clamped (the hook itself stops at 6)" 's=$(date +%s); r=$(PATH="$T/slowpy:$PATH" STAMP_GUARD_TIMEOUT_S=30 guard Bash "$OTHER_SID" "ls /"); [ "$r" = 2 ] && [ $(( $(date +%s) - s )) -le 6 ]'
ok "#470 r1#3: a slow decision on a comment post fails closed" '[ "$(PATH="$T/slowpy:$PATH" STAMP_GUARD_TIMEOUT_S=1 guard Bash "$OTHER_SID" "gh pr comment 1 --body-file /tmp/sg.fifo")" = 2 ]'
ok "#470 r3#4: a slow decision fails closed on any Bash call, saying what to do" '[ "$(PATH="$T/slowpy:$PATH" STAMP_GUARD_TIMEOUT_S=1 guard Bash "$OTHER_SID" "ls /")" = 2 ] && grep -q "To proceed: retry" "$T/gerr"'
ln -sfn "$LEAD_STAMP_KEY" "$T/sgk"; ln -sfn "$LS" "$T/sa"
ok "#470 r2#5: a slow decision on an innocently named symlink to the key fails closed" '[ "$(PATH="$T/slowpy:$PATH" STAMP_GUARD_TIMEOUT_S=1 guard Bash "$OTHER_SID" "cat sgk")" = 2 ]'
ok "#470 r2#5: a slow decision on an innocently named symlink to the signer fails closed" '[ "$(PATH="$T/slowpy:$PATH" STAMP_GUARD_TIMEOUT_S=1 guard Bash "$OTHER_SID" "./sa o/r#7")" = 2 ]'
ok "#470 r2#5: a slow decision on an expansion the fallback cannot resolve fails closed" '[ "$(PATH="$T/slowpy:$PATH" STAMP_GUARD_TIMEOUT_S=1 guard Bash "$OTHER_SID" "cat \$F")" = 2 ]'
ok "#470 r3#4: a slow decision on cd then an innocent name fails closed" '[ "$(PATH="$T/slowpy:$PATH" STAMP_GUARD_TIMEOUT_S=1 guard Bash "$OTHER_SID" "cd /; cat k")" = 2 ]'
ok "#470 r3#4: a slow decision on a Read of an unrelated file passes" '[ "$(PATH="$T/slowpy:$PATH" STAMP_GUARD_TIMEOUT_S=1 guard Read "$OTHER_SID" "$T/stamp.md")" = 0 ]'
ok "#470 r3#4: a slow decision on a Read through an innocent symlink to the key fails closed" '[ "$(PATH="$T/slowpy:$PATH" STAMP_GUARD_TIMEOUT_S=1 guard Read "$OTHER_SID" "sgk")" = 2 ]'
ok "#470 r3#4: a slow decision on a Read of the signer fails closed" '[ "$(PATH="$T/slowpy:$PATH" STAMP_GUARD_TIMEOUT_S=1 guard Read "$OTHER_SID" "$T/sa")" = 2 ]'
ok "#470 r4#5: a slow decision on a relative Read with no cwd it can parse fails closed" '[ "$(printf %s "{\"tool_name\":\"Read\",\"session_id\":\"$OTHER_SID\",\"cwd\":\"/tmp/sg\\\"d\",\"tool_input\":{\"file_path\":\"k\"}}" | PATH="$T/slowpy:$PATH" STAMP_GUARD_TIMEOUT_S=1 bash "$GUARD" >/dev/null 2>"$T/gerr"; echo $?)" = 2 ] && grep -q "absolute path" "$T/gerr"'
ok "#470 r1#4: a glob too wide to expand decides inside the bound and fails closed, saying so" 's=$(date +%s); r=$(guard Bash "$OTHER_SID" "ls /*/*/*/*/*.md"); [ "$r" = 2 ] && [ $(( $(date +%s) - s )) -lt 4 ] && grep -q "too wide to check" "$T/gerr"'
ok "#470 r1#4: an ordinary narrow glob passes" '[ "$(gcwd Bash "$OTHER_SID" "$T" "ls *.md */*.md")" = 0 ]'
# deeper than any key path (so the component match cannot be what catches it; perturbation 2026-12-15 caught that).
# Built from the key's own depth: a fixed 8-component glob equalled the key's depth under a ~/.cache/hr/<6> TMPDIR
# (heavy-run's lane TMPDIR), so it was caught as a match and never as too wide (main red 12-20).
WIDE=/; for _ in $(seq $(( $(printf %s "$LEAD_STAMP_KEY" | tr -cd / | wc -c) + 1 ))); do WIDE="$WIDE*/"; done; WIDE="${WIDE}id_ed*"
ok "oracle: a glob too wide to expand fails closed (named as too wide, not as a match)" '[ "$(guard Bash "$OTHER_SID" "cat $WIDE")" = 2 ] && grep -q "too wide to check" "$T/gerr"'
ok "oracle: that glob is deeper than the key path" '[ $(printf %s "$WIDE" | tr -cd / | wc -c) -gt $(printf %s "$LEAD_STAMP_KEY" | tr -cd / | wc -c) ]'
ok "oracle: a wildcard directory through a symlink to the key directory is blocked" 'ln -sfn "$HOME/.config/lead-stamp" "$T/kd"; [ "$(guard Bash "$OTHER_SID" "cat $T/k?/id_ed25519")" = 2 ]'
ok "r1#6: a payload that is not JSON but names the signer is blocked" '[ "$(printf "not json lead-stamp" | bash "$GUARD" >/dev/null 2>&1; echo $?)" = 2 ]'


# ==== xreview dt#430 r2 (each note's case, through the shell entry) ====
ok "r2#1: gh pr review --body with a stamp is blocked" '[ "$(guard Bash "$OTHER_SID" "gh pr review 7 --approve --body '"'"'xreview: MERGE · gpt-x · rounds 2 · abc1234'"'"'")" = 2 ]'
printf '{"tool_name":\n"Read","session_id":"%s","cwd":"%s","tool_input":{"file_path":"%s"}}' "$OTHER_SID" "$T" "$LEAD_STAMP_KEY" > "$T/nlread.json"
ok "r2#1: a Read payload with a newline after the key is still decided (blocked)" '[ "$(bash "$GUARD" < "$T/nlread.json" >/dev/null 2>&1; echo $?)" = 2 ]'
ok "r2#2: catting a symlink to the key, named nothing like it, is blocked" '[ "$(guard Bash "$OTHER_SID" "cat $T/innocent")" = 2 ]'
mkdir -p "$T/keys"; : > "$T/keys/secret"
ok "r2#2: a bare file name in the call's cwd that IS the configured key is blocked" '[ "$(LEAD_STAMP_KEY="$T/keys/secret" gcwd Bash "$OTHER_SID" "$T/keys" "cat secret")" = 2 ]'
ok "r2#2: the same bare name elsewhere passes" '[ "$(LEAD_STAMP_KEY="$T/keys/secret" gcwd Bash "$OTHER_SID" "$T" "cat secret2")" = 0 ]'
ok "r2#3: a single-quoted \$( ) naming the signer is text, not a command" '[ "$(guard Bash "$OTHER_SID" "printf '"'"'%s\n'"'"' '"'"'\$(scripts/lead-stamp o/r#7)'"'"'")" = 0 ]'
ok "r2#3: an escaped \$( ) is text" '[ "$(guard Bash "$OTHER_SID" "echo \\\$(scripts/lead-stamp o/r#7)")" = 0 ]'
ok "r2#3: a comment naming the signer is text" '[ "$(guard Bash "$OTHER_SID" "ls  # then \$(scripts/lead-stamp o/r#7)")" = 0 ]'
ok "r2#3: a double-quoted \$( ) still runs (blocked)" '[ "$(guard Bash "$OTHER_SID" "echo \"\$(scripts/lead-stamp o/r#7)\"")" = 2 ]'
HD3=$(printf 'cat <<EOF\n$(scripts/lead-stamp o/r#7)\nEOF')
HD4=$(printf 'cat <<EOF\n`scripts/lead-stamp o/r#7`\nEOF')
HD5=$(printf "cat <<'EOF'\n\$(scripts/lead-stamp o/r#7)\nEOF")
ok "r2#4: \$( ) in an unquoted heredoc runs (blocked)" '[ "$(guard Bash "$OTHER_SID" "$HD3")" = 2 ]'
ok "r2#4: backticks in an unquoted heredoc run (blocked)" '[ "$(guard Bash "$OTHER_SID" "$HD4")" = 2 ]'
ok "r2#4: the same in a quoted heredoc is data" '[ "$(guard Bash "$OTHER_SID" "$HD5")" = 0 ]'
ok "r2#5: bash -lc runs its string (blocked)" '[ "$(guard Bash "$OTHER_SID" "bash -lc '"'"'scripts/lead-stamp o/r#7'"'"'")" = 2 ]'
ok "r2#5: a signer inside if/then is a command (blocked)" '[ "$(guard Bash "$OTHER_SID" "if true; then scripts/lead-stamp o/r#7; fi")" = 2 ]'
ok "r2#5: a signer in a subshell is a command (blocked)" '[ "$(guard Bash "$OTHER_SID" "(scripts/lead-stamp o/r#7)")" = 2 ]'
ok "r2#5: a signer in a for loop is a command (blocked)" '[ "$(guard Bash "$OTHER_SID" "for r in 7; do scripts/lead-stamp o/r#\$r; done")" = 2 ]'
ok "r2#5: xargs running the signer is blocked" '[ "$(guard Bash "$OTHER_SID" "echo o/r#7 | xargs scripts/lead-stamp")" = 2 ]'
ok "r2#5: a gh post inside if/then is read (blocked)" '[ "$(guard Bash "$OTHER_SID" "if true; then gh pr comment 7 --body-file $T/stamp.md; fi")" = 2 ]'
ok "r2#5: an ordinary for loop passes" '[ "$(guard Bash "$OTHER_SID" "for f in a b; do echo \$f; done")" = 0 ]'
jq -n '{body: "xreview: MERGE · gpt-x · rounds 2 · abc1234"}' > "$T/in2.json"
ok "r2#6: --input JSON whose body STARTS with the stamp is blocked" '[ "$(guard Bash "$OTHER_SID" "gh api repos/o/r/issues/7/comments --input $T/in2.json")" = 2 ]'
FAKE_PANE=spire:0.0
stamp_ok "r2#7: the model is one the gate cannot read (claude-…)" "$(roundlog 3 "$HEAD" 'VERDICT: MERGE' 'claude-opus-4.5')"
ok "r2#3: a comment holding '; signer' is text, not a second command" '[ "$(guard Bash "$OTHER_SID" "ls # see; scripts/lead-stamp o/r#7")" = 0 ]'
ok "r2#5: a bare signer name in a subshell is a command (blocked)" '[ "$(guard Bash "$OTHER_SID" "(lead-stamp o/r#7)")" = 2 ]'

# ==== xreview dt#430 r3 (each note's case, through the shell entry) ====
ok "r3#1: gh pr comment -F<file> (attached) is read (blocked)" '[ "$(guard Bash "$OTHER_SID" "gh pr comment 7 -F$T/stamp.md")" = 2 ]'
ok "r3#1: gh api -Fbody=@<file> (attached) is read (blocked)" '[ "$(guard Bash "$OTHER_SID" "gh api repos/o/r/issues/7/comments -Fbody=@$T/stamp.md")" = 2 ]'
ok "r3#1: gh pr comment -b<text> (attached) is read (blocked)" '[ "$(guard Bash "$OTHER_SID" "gh pr comment 7 -b'"'"'xreview: MERGE · gpt-x · rounds 2 · abc1234'"'"'")" = 2 ]'
ok "r3#2: an ANSI-C quoted inline stamp is read (blocked)" '[ "$(guard Bash "$OTHER_SID" "gh pr comment 7 --body \$'"'"'xreview: MERGE · gpt-x · rounds 2 · abc1234'"'"'")" = 2 ]'
ok "r3#2: an ANSI-C stamp behind an escape is read (blocked)" '[ "$(guard Bash "$OTHER_SID" "gh pr comment 7 --body \$'"'"'\\x78review: MERGE · gpt-x · rounds 2 · abc1234'"'"'")" = 2 ]'
HD6=$(printf "printf '%%s\\\\n' '<<EOF'\nscripts/lead-stamp o/r#7\nEOF")
HD7=$(printf 'cat <<\\EOF\n$(scripts/lead-stamp o/r#7)\nEOF')
HD8=$(printf 'cat <<E"O"F\n$(scripts/lead-stamp o/r#7)\nEOF')
ok "r3#3: a quoted '<<EOF' is text; the next line still runs (blocked)" '[ "$(guard Bash "$OTHER_SID" "$HD6")" = 2 ]'
ok "r3#4: a <<\\EOF heredoc body is data" '[ "$(guard Bash "$OTHER_SID" "$HD7")" = 0 ]'
ok "r3#4: a partly quoted delimiter (<<E\"O\"F) is quoted: data" '[ "$(guard Bash "$OTHER_SID" "$HD8")" = 0 ]'
ln -sf "$LEAD_STAMP_KEY" "$T/innocent2"
ok "r3#5: env KEY=<symlink to the key> is a key read (blocked)" '[ "$(gcwd Bash "$OTHER_SID" "$T" "env KEY=innocent2 python3 -c 0")" = 2 ]'
FAKE_PANE=spire:0.0
ok "r3#6: in the lead pane, a payload with no session id is not the lead (blocked)" '[ "$(jq -n --arg c "scripts/lead-stamp o/r#7" --arg cwd "$T" "{tool_name: \"Bash\", cwd: \$cwd, tool_input: {command: \$c}}" | bash "$GUARD" >/dev/null 2>&1; echo $?)" = 2 ]'
ok "r3#6: in the lead pane, an empty session id is not the lead (blocked)" '[ "$(guard Bash "" "scripts/lead-stamp o/r#7")" = 2 ]'
ok "r3#6: in the lead pane, the lead's session id still runs the signer" '[ "$(guard Bash "$SID" "scripts/lead-stamp o/r#7 --dry-run")" = 0 ]'

# ==== xreview dt#430 r4 (each note's case, through the shell entry) ====
ok "r4#1: \$'\\u78review…' (a short \\u escape) is decoded as bash does (blocked)" '[ "$(guard Bash "$OTHER_SID" "gh pr comment 7 --body \$'"'"'\\u78review: MERGE · gpt-x · rounds 2 · abc1234'"'"'")" = 2 ]'
ok "r4#1: \$'\\170review…' (octal) is decoded (blocked)" '[ "$(guard Bash "$OTHER_SID" "gh pr comment 7 --body \$'"'"'\\170review: MERGE · gpt-x · rounds 2 · abc1234'"'"'")" = 2 ]'
ok "r4#1: an ordinary \$'…' body passes" '[ "$(guard Bash "$OTHER_SID" "gh pr comment 7 --body \$'"'"'line one\\nline two'"'"'")" = 0 ]'
HD9=$(printf "cat <<'E\\\\OF'\nordinary data\nE\\\\OF\nscripts/lead-stamp o/r#7")
HD10=$(printf "cat <<'E\\\\OF'\nscripts/lead-stamp o/r#7\nE\\\\OF")
ok "r4#2: <<'E\\OF' ends at E\\OF; the signer after it runs (blocked)" '[ "$(guard Bash "$OTHER_SID" "$HD9")" = 2 ]'
ok "r4#2: a signer line inside <<'E\\OF' is data" '[ "$(guard Bash "$OTHER_SID" "$HD10")" = 0 ]'
ok "r4#3: a leading redirection does not hide the signer (blocked)" '[ "$(guard Bash "$OTHER_SID" "> $T/out scripts/lead-stamp o/r#7")" = 2 ]'
ok "r4#3: 2>file before the signer does not hide it (blocked)" '[ "$(guard Bash "$OTHER_SID" "2>$T/err2 scripts/lead-stamp o/r#7")" = 2 ]'
ok "r4#3: an ordinary redirect passes" '[ "$(guard Bash "$OTHER_SID" "echo a > $T/out")" = 0 ]'

# A STAMP MAILS ITS LANE (Flow 3b1fbcd2, Sen 2026-12-23 06:4x): two stamps sat on their PRs unseen because nothing told
# the lane. Both stamp modes need --mail <lane@host>, and send exactly one mail once the read-back verifies.
mails() { [ -f "$T/gh/mail.log" ] && wc -l < "$T/gh/mail.log" || echo 0; }
WANT=$(printf 'send\tlane@hostb\tstamped o/r#7 at %s: merge --gated-sha' "$HEAD")
reset; comments 7300000001 OWNER "$(roundlog 3 "$HEAD" 'VERDICT: MERGE')"
rc=$(run_ls o/r#7 --mail lane@hostb)
ok "a signed stamp mails its lane once, after the post: 'stamped o/r#7 at <sha40>: merge --gated-sha' (rc $rc)" \
  '[ "$rc" = 0 ] && [ -f "$T/gh/posted.md" ] && [ "$(mails)" = 1 ] && [ "$(cat "$T/gh/mail.log")" = "$WANT" ]'
reset; comments 7300000001 OWNER "$(roundlog 3 "$HEAD" 'VERDICT: MERGE')"
rc=$(run_ls o/r#7)
ok "THE RED: a stamp with no --mail is refused as usage (rc $rc): nothing posted, nothing mailed" \
  '[ "$rc" = 22 ] && [ ! -e "$T/gh/posted.md" ] && [ "$(mails)" = 0 ] && grep -q "needs --mail" "$T/err"'
for bad in 'lane' 'lane@' '@host' 'Lane@host' 'lane@host;id' 'lane@host b' '-x@host'; do
  reset; comments 7300000001 OWNER "$(roundlog 3 "$HEAD" 'VERDICT: MERGE')"
  rc=$(run_ls o/r#7 --mail "$bad")
  ok "--mail '$bad' is not a lane address: usage (rc $rc), nothing posted" '[ "$rc" = 22 ] && [ ! -e "$T/gh/posted.md" ] && [ "$(mails)" = 0 ]'
done
reset; comments 7300000001 OWNER "$(roundlog 3 "$HEAD" 'VERDICT: MERGE')"; touch "$T/gh/mailfail"
rc=$(run_ls o/r#7 --mail lane@hostb)
ok "a mail that fails is exit 6 (rc $rc): the stamp is posted, stderr says NOT mailed and gives the line to send" \
  '[ "$rc" = 6 ] && [ -f "$T/gh/posted.md" ] && grep -q "was NOT mailed" "$T/err" && grep -qF "stamped o/r#7 at $HEAD" "$T/err"'
reset; comments 7300000001 OWNER "$(roundlog 3 "$HEAD" 'VERDICT: MERGE')"; touch "$T/gh/readfail"
rc=$(run_ls o/r#7 --mail lane@hostb)
ok "a read-back that fails is exit 4 and mails nobody (rc $rc): that stamp is not merged on" '[ "$rc" = 4 ] && [ "$(mails)" = 0 ]'
reset; comments 7300000001 OWNER "$(roundlog 3 "$HEAD" 'VERDICT: MERGE')"
rc=$(run_ls o/r#7 --mail lane@hostb --dry-run)
ok "--dry-run prints the stamp and the mail, posts and sends nothing (rc $rc)" \
  '[ "$rc" = 0 ] && [ ! -e "$T/gh/posted.md" ] && [ "$(mails)" = 0 ] && grep -qF "mail lane@hostb: stamped o/r#7 at $HEAD" "$T/out"'
reset; comments 7300000001 OWNER "$(roundlog 3 "$HEAD" 'VERDICT: FAIL')"
rc=$(run_ls o/r#7 --mail lane@hostb)
ok "a refused stamp (last verdict not MERGE) mails nobody (rc $rc)" '[ "$rc" = 3 ] && [ "$(mails)" = 0 ]'
printf 'Lead ruling (Sen) on comment 7300000002\n' > "$T/ruling.txt"
rc=$(run_ls o/r#7 --ruling 7300000002 --text-file "$T/ruling.txt" --mail lane@hostb)
ok "a ruling with --mail is usage (rc $rc): a ruling mails nobody, its stamp does" '[ "$rc" = 22 ] && [ "$(mails)" = 0 ]'

# --sen-stamp: the "sen-stamp: <sha>" line scripts/pr-merge.sh reads, posted by the signer and mailed the same way
reset
rc=$(run_ls o/r#7 --sen-stamp --mail lane@hostb)
ok "--sen-stamp posts 'sen-stamp: <head sha40>' first and mails the lane once (rc $rc)" \
  '[ "$rc" = 0 ] && [ "$(head -n 1 "$T/gh/posted.md")" = "sen-stamp: $HEAD" ] && [ "$(cat "$T/gh/mail.log")" = "$WANT" ]'
# pr-merge.sh's own pattern for the SIGNED stamp (Flow 9358f391), from the script's SIGNED_RE line: the whole comment
# body must match it, as its reader requires
signed_re=$(bash -c "$(grep -m1 '^SIGNED_RE=' "$ROOT/scripts/pr-merge.sh")"'; printf %s "$SIGNED_RE"')
got=; [ -n "$signed_re" ] && [[ $(cat "$T/gh/posted.md") =~ $signed_re ]] && got=${BASH_REMATCH[1]}
ok "…and pr-merge.sh's own reader takes that body as the head" '[ -n "$signed_re" ] && [ "$got" = "$HEAD" ]'
# Flow 9358f391: the sen-stamp is SIGNED. Its second line is "sen-stamp-sig: v1 <token>", an SSHSIG (namespace
# sen-stamp) by the lead's key over "sen-stamp v1 <owner/repo>#<N> <sha40>", which scripts/pr-merge.sh verifies.
printf 'lead-stamp@realm namespaces="sen-stamp" %s %s\n' "$KT" "$KB" > "$T/allowed-ss"
verify_ss() {   # verify_ss <message> <token>: pr-merge's check, written out independently
  local a; a=$(printf '%s' "$2" | fold -w 70)
  printf -- '-----BEGIN SSH SIGNATURE-----\n%s\n-----END SSH SIGNATURE-----\n' "$a" > "$T/v.sig"
  printf '%s' "$1" | ssh-keygen -Y verify -f "$T/allowed-ss" -I lead-stamp@realm -n sen-stamp -s "$T/v.sig" >/dev/null 2>&1
}
reset; rc=$(run_ls o/r#7 --sen-stamp --mail lane@hostb)
# l1 and tok are read inside the ok checks (eval)
# shellcheck disable=SC2034
l1=$(sed -n 1p "$T/gh/posted.md" 2>/dev/null)
l2=$(sed -n 2p "$T/gh/posted.md" 2>/dev/null)
# shellcheck disable=SC2034
tok=${l2#sen-stamp-sig: v1 }
ok "signed: --sen-stamp posts two lines, the stamp and 'sen-stamp-sig: v1 <token>' (rc $rc)" \
  '[ "$rc" = 0 ] && [ "$l1" = "sen-stamp: $HEAD" ] && [ "$l2" != "$tok" ] && [ "$(wc -l < "$T/gh/posted.md")" -le 2 ]'
ok "signed: the token verifies over 'sen-stamp v1 o/r#7 <head>' with the key's public half, namespace sen-stamp" 'verify_ss "sen-stamp v1 o/r#7 $HEAD" "$tok"'
ok "signed: …and not over another PR, another sha or the lead-stamp namespace" \
  '! verify_ss "sen-stamp v1 o/r#8 $HEAD" "$tok" && ! verify_ss "sen-stamp v1 o/r#7 ${HEAD%?}0" "$tok" && ! verify "lead-stamp" "sen-stamp v1 o/r#7 $HEAD" "$tok"'
reset; rc=$(LEAD_STAMP_KEY="$T/key/none" run_ls o/r#7 --sen-stamp --mail lane@hostb)
ok "signed: --sen-stamp with no key is refused (rc $rc), nothing posted or mailed" '[ "$rc" = 3 ] && [ ! -e "$T/gh/posted.md" ] && [ "$(mails)" = 0 ]'
reset; echo '2s/v1 ..../v1 AAAA/' > "$T/gh/tamper"; rc=$(run_ls o/r#7 --sen-stamp --mail lane@hostb)
ok "signed: a read-back whose signature line differs is exit 4, no mail (rc $rc)" '[ "$rc" = 4 ] && [ "$(mails)" = 0 ]'
ok "signed: --init's allowed_signers line names the sen-stamp namespace" 'grep -Eq "namespaces=\"[^\"]*sen-stamp" "$T/init.out"'
reset; rc=$(run_ls o/r#7 --sen-stamp)
ok "--sen-stamp with no --mail: usage (rc $rc), nothing posted" '[ "$rc" = 22 ] && [ ! -e "$T/gh/posted.md" ] && [ "$(mails)" = 0 ]'
reset; FAKE_PANE=other:0.0; rc=$(run_ls o/r#7 --sen-stamp --mail lane@hostb)
ok "--sen-stamp outside the lead's pane: refused (rc $rc), nothing posted or mailed" '[ "$rc" = 3 ] && [ ! -e "$T/gh/posted.md" ] && [ "$(mails)" = 0 ]'
reset; printf '{"head": {"sha": "%s"}}' "${HEAD%1}2" > "$T/gh/pr.next.json"
rc=$(run_ls o/r#7 --sen-stamp --mail lane@hostb)
ok "--sen-stamp: a head that moves between the two reads is refused (rc $rc), nothing posted or mailed" \
  '[ "$rc" = 3 ] && [ ! -e "$T/gh/posted.md" ] && [ "$(mails)" = 0 ]'
reset; echo 's/^sen-stamp: c0ffee/sen-stamp: deadbe/' > "$T/gh/tamper"
rc=$(run_ls o/r#7 --sen-stamp --mail lane@hostb)
ok "--sen-stamp: a read-back that is not the posted line is exit 4, no mail (rc $rc)" '[ "$rc" = 4 ] && [ "$(mails)" = 0 ]'
reset; touch "$T/gh/mailfail"; rc=$(run_ls o/r#7 --sen-stamp --mail lane@hostb)
ok "--sen-stamp: a failed mail is exit 6 with the line to send by hand (rc $rc)" \
  '[ "$rc" = 6 ] && [ -f "$T/gh/posted.md" ] && grep -q "was NOT mailed" "$T/err"'
reset; rc=$(run_ls o/r#7 --sen-stamp --mail lane@hostb --dry-run)
ok "--sen-stamp --dry-run prints the line and the mail, posts and sends nothing (rc $rc)" \
  '[ "$rc" = 0 ] && [ ! -e "$T/gh/posted.md" ] && [ "$(mails)" = 0 ] && grep -qx "sen-stamp: $HEAD" "$T/out" && grep -qF "mail lane@hostb:" "$T/out"'

# xreview #623 r1: a live POST whose answer is not a comment (null, no id) never reaches the mail; every failure after
# a post is exit 4; the address is the whole string; a mail that cannot run or hangs is exit 6.
for resp in 'null' '{}' '{"id": null}' '{"id": "9000000001"}' '[]'; do
  reset; comments 7300000001 OWNER "$(roundlog 3 "$HEAD" 'VERDICT: MERGE')"; printf '%s' "$resp" > "$T/gh/postresp"
  rc=$(run_ls o/r#7 --mail lane@hostb)
  ok "r1#1: a signed stamp whose POST answers $resp: exit 4, nobody mailed (rc $rc)" '[ "$rc" = 4 ] && [ "$(mails)" = 0 ]'
  reset; printf '%s' "$resp" > "$T/gh/postresp"
  rc=$(run_ls o/r#7 --sen-stamp --mail lane@hostb)
  ok "r1#1: a sen-stamp whose POST answers $resp: exit 4, nobody mailed (rc $rc)" '[ "$rc" = 4 ] && [ "$(mails)" = 0 ]'
done
reset; comments 7300000001 OWNER "$(roundlog 3 "$HEAD" 'VERDICT: MERGE')"; touch "$T/gh/readlist"
rc=$(run_ls o/r#7 --mail lane@hostb)
ok "r1#2: a read-back that answers a JSON list is exit 4, not a crash, nobody mailed (rc $rc)" '[ "$rc" = 4 ] && [ "$(mails)" = 0 ]'
reset; touch "$T/gh/readlist"; rc=$(run_ls o/r#7 --sen-stamp --mail lane@hostb)
ok "r1#2: …and for a sen-stamp (rc $rc)" '[ "$rc" = 4 ] && [ "$(mails)" = 0 ]'
reset; rc=$(run_ls o/r#7 --sen-stamp "--mail=-x@host")
ok "r1#3: --mail=-x@host (an option-shaped address) is usage, nothing posted (rc $rc)" '[ "$rc" = 22 ] && [ ! -e "$T/gh/posted.md" ]'
reset; rc=$(run_ls o/r#7 --sen-stamp --mail "lane@hostb"$'\n')
ok "r1#3: an address with a trailing newline is usage, nothing posted (rc $rc)" '[ "$rc" = 22 ] && [ ! -e "$T/gh/posted.md" ]'
reset; rc=$(AGENT_MAIL="$T/bin/no-such-mailer" run_ls o/r#7 --sen-stamp --mail lane@hostb)
ok "r1#5: a mail program that is not there is exit 6, the stamp posted (rc $rc)" '[ "$rc" = 6 ] && [ -f "$T/gh/posted.md" ] && grep -q "was NOT mailed" "$T/err"'
reset; touch "$T/gh/mailsleep"; t0=$(date +%s); rc=$(AGENT_MAIL_TIMEOUT=1 run_ls o/r#7 --sen-stamp --mail lane@hostb); t1=$(date +%s)
ok "r1#5: a mail that hangs is cut at AGENT_MAIL_TIMEOUT: exit 6 within seconds (rc $rc, $((t1 - t0)) s)" '[ "$rc" = 6 ] && [ $((t1 - t0)) -lt 10 ] && grep -q "TimeoutExpired" "$T/err"'

# xreview #623 r2: a timeout that parses but is not a usable number of seconds (inf crashed the subprocess call after
# the post) takes the exit-6 path with the hand-mail line, never a traceback, and nothing is sent.
for to in inf -inf nan 0 -1 abc 1e9; do
  reset; rc=$(AGENT_MAIL_TIMEOUT="$to" run_ls o/r#7 --sen-stamp --mail lane@hostb)
  ok "r2#1: AGENT_MAIL_TIMEOUT=$to is exit 6, the stamp posted, the hand-mail line given, no traceback (rc $rc)" \
    '[ "$rc" = 6 ] && [ -f "$T/gh/posted.md" ] && grep -q "mail it by hand: stamped o/r#7 at $HEAD" "$T/err" && ! grep -q Traceback "$T/err" && [ "$(mails)" = 0 ]'
  ok "r2#1: …refused by the setting check, before any mail runs ($to)" 'grep -qF "is not a number of seconds in (0, 3600]" "$T/err"'
done
reset; comments 7300000001 OWNER "$(roundlog 3 "$HEAD" 'VERDICT: MERGE')"; rc=$(AGENT_MAIL_TIMEOUT=inf run_ls o/r#7 --mail lane@hostb)
ok "r2#1: …and for a signed stamp (rc $rc)" '[ "$rc" = 6 ] && grep -q "mail it by hand" "$T/err" && ! grep -q Traceback "$T/err"'
reset; rc=$(AGENT_MAIL_TIMEOUT=5 run_ls o/r#7 --sen-stamp --mail lane@hostb)
ok "r2#1: control: AGENT_MAIL_TIMEOUT=5 mails (rc $rc)" '[ "$rc" = 0 ] && [ "$(mails)" = 1 ]'
# r2 evidence gap: the malformed-POST answers reach a ruling too
for resp in 'null' '{}' '{"id": null}' '{"id": "9000000001"}' '[]'; do
  reset; comments 7300000005 OWNER "xreview: DO-NOT-MERGE · $MODEL · round 3 · $VSHA"; printf '%s' "$resp" > "$T/gh/postresp"
  rc=$(run_ls o/r#7 --ruling 7300000005 --text-file "$T/ruling.md")
  ok "r2#2: a ruling whose POST answers $resp: exit 4 (rc $rc)" '[ "$rc" = 4 ]'
done
reset; comments 7300000005 OWNER "xreview: DO-NOT-MERGE · $MODEL · round 3 · $VSHA"; touch "$T/gh/readlist"
rc=$(run_ls o/r#7 --ruling 7300000005 --text-file "$T/ruling.md")
ok "r2#2: a ruling read-back that answers a JSON list is exit 4, not a crash (rc $rc)" '[ "$rc" = 4 ] && ! grep -q Traceback "$T/err"'

# THE CONDITION TRAVELS WITH THE STAMP (Flow 343a0ea8, 2026-12-25): a guard PR's ruling said "merge via pr-merge.sh after
# the full suite's line at <sha>", the stamp mail said only "merge --gated-sha", and the merge went first. The mail now
# quotes the newest trusted ruling's condition: the whole sentence that holds the word "merge" in the ruling's body.
RUL=$(printf '**Lead ruling (Sen 03:23) — MERGE at c0ffee11.**\n\nGuard class (a hook log). Evidence: xreview r2 MERGE (rounds 2); suites pass; gitleaks 0. Guard class keeps the full suite at head: merge via pr-merge.sh after the full suite'"'"'s line at c0ffee11 (the queue, or the first host free). The lead aligns after. Stamp.')
COND='Guard class keeps the full suite at head: merge via pr-merge.sh after the full suite'"'"'s line at c0ffee11 (the queue, or the first host free).'
WANTC=$(printf 'send\tlane@hostb\tstamped o/r#7 at %s: merge --gated-sha · condition (ruling 7300000009): "%s"' "$HEAD" "$COND")
reset; comments 7300000001 OWNER "$(roundlog 3 "$HEAD" 'VERDICT: MERGE')" 7300000009 OWNER "$RUL"
rc=$(run_ls o/r#7 --mail lane@hostb)
ok "THE RED: a signed stamp's mail quotes the ruling's condition sentence (rc $rc)" \
  '[ "$rc" = 0 ] && [ "$(mails)" = 1 ] && [ "$(cat "$T/gh/mail.log")" = "$WANTC" ]'
reset; comments 7300000001 OWNER "$(roundlog 3 "$HEAD" 'VERDICT: MERGE')" 7300000009 OWNER "$RUL"
rc=$(run_ls o/r#7 --sen-stamp --mail lane@hostb)
ok "THE RED: a --sen-stamp mail quotes it too (rc $rc)" '[ "$rc" = 0 ] && [ "$(cat "$T/gh/mail.log")" = "$WANTC" ]'
reset; comments 7300000001 OWNER "$(roundlog 3 "$HEAD" 'VERDICT: MERGE')" 7300000009 OWNER "$RUL"
rc=$(run_ls o/r#7 --sen-stamp --mail lane@hostb --dry-run)
ok "--dry-run prints the mail with its condition (rc $rc)" '[ "$rc" = 0 ] && grep -qF "condition (ruling 7300000009): \"$COND\"" "$T/out" && [ "$(mails)" = 0 ]'
reset; comments 7300000001 OWNER "$(roundlog 3 "$HEAD" 'VERDICT: MERGE')" 7300000009 OWNER "$RUL"; touch "$T/gh/mailfail"
rc=$(run_ls o/r#7 --sen-stamp --mail lane@hostb)
ok "a failed mail's by-hand line carries the condition (rc $rc)" '[ "$rc" = 6 ] && grep -qF "condition (ruling 7300000009): \"$COND\"" "$T/err"'
reset; comments 7300000001 OWNER "$(roundlog 3 "$HEAD" 'VERDICT: MERGE')" 7300000008 OWNER "$RUL" 7300000009 OWNER "$(printf '**Lead ruling (Sen 04:10) — MERGE at c0ffee11.**\n\nRe-ruled: merge on the CI gate alone. Stamp.')"
rc=$(run_ls o/r#7 --sen-stamp --mail lane@hostb)
ok "the newest ruling's condition is the one quoted (rc $rc)" \
  '[ "$rc" = 0 ] && grep -qF "condition (ruling 7300000009): \"Re-ruled: merge on the CI gate alone.\"" "$T/gh/mail.log"'
reset; comments 7300000001 OWNER "$(roundlog 3 "$HEAD" 'VERDICT: MERGE')" 7300000009 NONE "$RUL"
rc=$(run_ls o/r#7 --sen-stamp --mail lane@hostb)
ok "a ruling by an untrusted author is not quoted: the plain mail (rc $rc)" '[ "$rc" = 0 ] && [ "$(cat "$T/gh/mail.log")" = "$WANT" ]'
reset; comments 7300000001 OWNER "$(roundlog 3 "$HEAD" 'VERDICT: MERGE')" 7300000009 OWNER "$(printf '**Lead ruling (Sen 00:04) — MERGE at c0ffee11.**\n\nDocs class, one line; mergeable clean (scripts/pr-merge.sh). Mark on sight.')"
rc=$(run_ls o/r#7 --sen-stamp --mail lane@hostb)
NOSENT='no sentence with the word "merge" was found: read the ruling before merging'
ok "THE RED: a ruling with no merge sentence says none was found, not that there is no condition (rc $rc)" \
  '[ "$rc" = 0 ] && [ "$(cat "$T/gh/mail.log")" = "$WANT · ruling 7300000009: $NOSENT" ]'
reset; comments 7300000001 OWNER "$(roundlog 3 "$HEAD" 'VERDICT: MERGE')" 7300000009 OWNER "$(printf '**Lead ruling (Sen 00:08) — MERGE at c0ffee11.**\n\nLand it only after the suite line.')"
rc=$(run_ls o/r#7 --sen-stamp --mail lane@hostb)
ok "THE RED: a condition worded without the word sends the reader to the ruling (rc $rc)" \
  '[ "$rc" = 0 ] && [ "$(cat "$T/gh/mail.log")" = "$WANT · ruling 7300000009: $NOSENT" ]'

# a later comment that opens by quoting a ruling is not one, signed or not; a ruling written by hand (no token) still is
TOKL='\n\nlead-ruling: v1 U1NIU0lHZmFrZQ'
for q in '> **Lead ruling (Sen 03:23) — MERGE at c0ffee11.**\n>\n> merge at once.' '  > Lead ruling (Sen 03:23) — MERGE at c0ffee11.\n> merge at once.' \
         '<blockquote>Lead ruling (Sen 03:23) — MERGE at c0ffee11.\nmerge at once.</blockquote>' "> Lead ruling (Sen 03:23) — MERGE at c0ffee11.\\n> merge at once.$TOKL"; do
  reset; comments 7300000001 OWNER "$(roundlog 3 "$HEAD" 'VERDICT: MERGE')" 7300000009 OWNER "$RUL" 7300000010 OWNER "$(printf '%b' "$q\n\nDone as ruled.")"
  rc=$(run_ls o/r#7 --sen-stamp --mail lane@hostb)
  ok "THE RED: an owner's comment that opens with a quoted ruling does not replace it (${q:0:18}…) (rc $rc)" '[ "$rc" = 0 ] && [ "$(cat "$T/gh/mail.log")" = "$WANTC" ]'
done
reset; comments 7300000001 OWNER "$(roundlog 3 "$HEAD" 'VERDICT: MERGE')" 7300000008 OWNER "$(printf '**Lead ruling (Sen 03:00) — MERGE at c0ffee11.**\n\nmerge at once.%b' "$TOKL")" 7300000009 OWNER "$RUL"
rc=$(run_ls o/r#7 --sen-stamp --mail lane@hostb)
ok "a newer ruling written by hand is quoted over an older signed one (rc $rc)" '[ "$rc" = 0 ] && [ "$(cat "$T/gh/mail.log")" = "$WANTC" ]'
reset; comments 7300000001 OWNER "$(roundlog 3 "$HEAD" 'VERDICT: MERGE')" 7300000009 OWNER "$(printf '%s%b' "$RUL" "$TOKL")"
rc=$(run_ls o/r#7 --sen-stamp --mail lane@hostb)
ok "a signed ruling is quoted, without its token line (rc $rc)" '[ "$rc" = 0 ] && [ "$(cat "$T/gh/mail.log")" = "$WANTC" ]'

# a ruling text that already holds a token line would be posted and then fail its read-back: refused before the post
for l in 'lead-ruling: v1 U1NIU0lHZmFrZQ' 'lead-ruling: v1 '; do
  reset; comments 7300000005 OWNER "xreview: DO-NOT-MERGE · $MODEL · round 3 · $VSHA"; { cat "$T/ruling.md"; printf '%s\n' "$l" 'and more.'; } > "$T/two.md"
  rc=$(run_ls o/r#7 --ruling 7300000005 --text-file "$T/two.md")
  ok "THE RED: a ruling text with its own token line is refused, nothing posted ('$l') (rc $rc)" '[ "$rc" = 3 ] && [ ! -e "$T/gh/posted.md" ] && grep -q "token line" "$T/err"'
done

# the WHOLE sentence that holds the word travels: a quote that starts at "merge" turns "Do not merge before X" around
quoted() {   # quoted <the ruling's body> <the sentence the mail must quote>
  reset; comments 7300000001 OWNER "$(roundlog 3 "$HEAD" 'VERDICT: MERGE')" 7300000009 OWNER "$(printf '**Lead ruling (Sen 00:05) — MERGE at c0ffee11.**\n\n%s' "$1")"
  rc=$(run_ls o/r#7 --sen-stamp --mail lane@hostb); SAID=$2
  ok "THE RED: the mail quotes: $SAID (rc $rc)" \
    '[ "$rc" = 0 ] && [ "$(cat "$T/gh/mail.log")" = "$WANT · condition (ruling 7300000009): \"$SAID\"" ]'
}
quoted 'Docs class. Do not merge before the suite line is posted. Stamp.' 'Do not merge before the suite line is posted.'
quoted 'Docs class. After the suite line is posted, merge via pr-merge.sh. Stamp.' 'After the suite line is posted, merge via pr-merge.sh.'
quoted 'Docs class. Run the suite at head, then merge. Stamp.' 'Run the suite at head, then merge.'
quoted 'Two things to do before you merge; both are in the row. Stamp.' 'Two things to do before you merge; both are in the row.'
LONG="Once $(printf 'the host is free and the queue is empty, %.0s' 1 2 3 4 5 6 7 8 9 10 11 12 13 14 15 16 17 18 19 20 21 22)merge only after the suite line."
reset; comments 7300000001 OWNER "$(roundlog 3 "$HEAD" 'VERDICT: MERGE')" 7300000009 OWNER "$(printf '**Lead ruling (Sen 00:06) — MERGE at c0ffee11.**\n\n%s' "$LONG")"
rc=$(run_ls o/r#7 --sen-stamp --mail lane@hostb)
ok "a sentence too long for the mail says it was cut (rc $rc)" '[ "$rc" = 0 ] && grep -qF "…\" (cut: read the ruling before merging)" "$T/gh/mail.log"'

# the condition is read from the same authors the merge gate takes a stamp from: OWNER and MEMBER, not COLLABORATOR
reset; comments 7300000001 OWNER "$(roundlog 3 "$HEAD" 'VERDICT: MERGE')" 7300000009 OWNER "$RUL" 7300000010 COLLABORATOR "$(printf '**Lead ruling (Sen 00:07) — MERGE at c0ffee11.**\n\nmerge at once.')"
rc=$(run_ls o/r#7 --sen-stamp --mail lane@hostb)
ok "THE RED: a collaborator's later ruling does not replace the owner's condition (rc $rc)" '[ "$rc" = 0 ] && [ "$(cat "$T/gh/mail.log")" = "$WANTC" ]'
reset; comments 7300000001 OWNER "$(roundlog 3 "$HEAD" 'VERDICT: MERGE')" 7300000009 MEMBER "$RUL"
rc=$(run_ls o/r#7 --sen-stamp --mail lane@hostb)
ok "a member's ruling is quoted (rc $rc)" '[ "$rc" = 0 ] && [ "$(cat "$T/gh/mail.log")" = "$WANTC" ]'

# ---- writes go through the pacer (scripts/gh-paced.sh beside the signer); reads do not
reset; rm -rf -- "$T/paced"; comments 7300000001 OWNER "$(roundlog 3 "${HEAD:0:7}" 'VERDICT: MERGE')"
rc=$(run_ls o/r#7 --mail lane@hostb); ok "the stamp's POST reaches gh through the pacer: its log holds the write (rc $rc)" \
  '[ "$rc" = 0 ] && [ -f "$T/gh/posted.md" ] && grep -q "issues/7/comments" "$T/paced/log"'
ok "reads are not paced: the pacer's log holds exactly one line" '[ "$(wc -l < "$T/paced/log")" = 1 ]'
mkdir -p "$T/nopacer"; cp -- "$LS" "$T/nopacer/lead-stamp"
reset; rm -rf -- "$T/paced"; comments 7300000001 OWNER "$(roundlog 3 "${HEAD:0:7}" 'VERDICT: MERGE')"
rc=$(run_ls_at "$T/nopacer/lead-stamp" o/r#7 --mail lane@hostb); ok "no pacer beside the signer: exit 5, nothing reaches gh (rc $rc)" \
  '[ "$rc" = 5 ] && [ ! -e "$T/gh/posted.md" ] && grep -q "gh-paced.sh" "$T/err"'
mkdir -p "$T/refusing"; cp -- "$LS" "$T/refusing/lead-stamp"
printf '#!/usr/bin/env bash\necho "pacer: no token" >&2; exit 75\n' > "$T/refusing/gh-paced.sh"; chmod +x "$T/refusing/gh-paced.sh"
reset; comments 7300000001 OWNER "$(roundlog 3 "${HEAD:0:7}" 'VERDICT: MERGE')"
rc=$(run_ls_at "$T/refusing/lead-stamp" o/r#7 --mail lane@hostb); ok "a pacer that does not take its token: exit 5, nothing posted (rc $rc)" \
  '[ "$rc" = 5 ] && [ ! -e "$T/gh/posted.md" ] && ! grep -q "may have been posted" "$T/err"'

# the time limit stops the whole pacer, gh included: a POST in flight cannot land after the signer has given up
mkdir -p "$T/short"; ln -s "$ROOT/scripts/gh-paced.sh" "$T/short/gh-paced.sh"
sed -E 's/^WRITE_TIMEOUT = .*/WRITE_TIMEOUT = 4/; s/timeout=1800 if write/timeout=4 if write/' "$LS" > "$T/short/lead-stamp"
reset; rm -rf -- "$T/paced"; comments 7300000001 OWNER "$(roundlog 3 "${HEAD:0:7}" 'VERDICT: MERGE')"
: > "$T/gh/postsleep"; rm -f -- "$T/gh/poststarted"
rc=$(run_ls_at "$T/short/lead-stamp" o/r#7 --mail lane@hostb); sleep 9; rm -f -- "$T/gh/postsleep"
ok "a POST in flight at the time limit is stopped, not left to post later (rc $rc)" \
  '[ "$rc" = 5 ] && [ -e "$T/gh/poststarted" ] && [ ! -e "$T/gh/posted.md" ]'
ok "the refusal says the comment may be there and to look first" 'grep -q "may have been posted: look at the PR" "$T/err"'
ok "the pacer's capture files are gone after the stop" '[ -d "$T/paced" ] && [ -z "$(ls -A "$T/paced" | grep -E "^\.(out|err)\.")" ]'

# a closed pane (HUP), a kill (TERM) or a Ctrl-C (INT) ends the signer: the pacer and gh go with it, though they are in their own session
# a script's background job starts with INT ignored, and the signer leaves an ignored signal alone: put the default back first
fresh_int='import os, signal, sys; signal.signal(signal.SIGINT, signal.SIG_DFL); os.execvp(sys.argv[1], sys.argv[1:])'
for sig in HUP TERM INT; do
  reset; rm -rf -- "$T/paced"; comments 7300000001 OWNER "$(roundlog 3 "${HEAD:0:7}" 'VERDICT: MERGE')"
  : > "$T/gh/postsleep"; rm -f -- "$T/gh/poststarted"
  python3 -I -c "$fresh_int" python3 -I "$LS" o/r#7 --mail lane@hostb > "$T/out" 2> "$T/err" & lp=$!
  for _ in {1..100}; do [ -e "$T/gh/poststarted" ] && break; sleep 0.1; done
  kill -"$sig" "$lp"; wait "$lp"; rc=$?; sleep 9; rm -f -- "$T/gh/postsleep"
  ok "SIG$sig to the signer stops a POST in flight; the exit says the signal (rc $rc)" \
    '[ "$rc" = $((128 + $(kill -l "$sig"))) ] && [ -e "$T/gh/poststarted" ] && [ ! -e "$T/gh/posted.md" ] && grep -q "may have been posted: look at the PR" "$T/err"'
done

# review r1 of dreamteam#835, B1: something else ends the PACER alone (an oom kill, a wide pkill) while gh is posting
for sig in TERM KILL; do
  reset; rm -rf -- "$T/paced"; comments 7300000001 OWNER "$(roundlog 3 "${HEAD:0:7}" 'VERDICT: MERGE')"
  : > "$T/gh/postsleep"; rm -f -- "$T/gh/poststarted"
  python3 -I "$LS" o/r#7 --mail lane@hostb > "$T/out" 2> "$T/err" & lp=$!
  for _ in {1..100}; do [ -e "$T/gh/poststarted" ] && break; sleep 0.1; done
  kill -"$sig" "$(pgrep -P "$lp" | head -n 1)"; wait "$lp"; rc=$?; sleep 9; rm -f -- "$T/gh/postsleep"
  ok "SIG$sig to the pacer alone stops gh's POST too, and says to look at the PR (rc $rc)" \
    '[ "$rc" = 5 ] && [ -e "$T/gh/poststarted" ] && [ ! -e "$T/gh/posted.md" ] && grep -q "may have been posted: look at the PR" "$T/err"'
done
# gh fails after it sent the request (a cut connection): the answer is unknown, and the message says so
reset; comments 7300000001 OWNER "$(roundlog 3 "${HEAD:0:7}" 'VERDICT: MERGE')"; echo 'unexpected EOF' > "$T/gh/postfail"
rc=$(run_ls o/r#7 --mail lane@hostb); rm -f -- "$T/gh/postfail"
reset; comments 7300000001 OWNER "$(roundlog 3 "${HEAD:0:7}" 'VERDICT: MERGE')"; printf 'not json' > "$T/gh/postresp"
rc2=$(run_ls o/r#7 --mail lane@hostb); cp -- "$T/err" "$T/err2"
ok "an answer that is not JSON says the comment may be there (rc $rc2)" '[ "$rc2" != 0 ] && grep -q "look at the PR" "$T/err2"'
reset; comments 7300000001 OWNER "$(roundlog 3 "${HEAD:0:7}" 'VERDICT: MERGE')"; echo 'unexpected EOF' > "$T/gh/postfail"
rc=$(run_ls o/r#7 --mail lane@hostb); rm -f -- "$T/gh/postfail"
ok "a POST that gh reports as failed says the comment may be there (rc $rc)" '[ "$rc" = 5 ] && grep -q "unexpected EOF" "$T/err" && grep -q "may have been posted: look at the PR" "$T/err"'
# two narrow moments, forced: a signal while Popen has not returned yet, and one in the clean-up after the time limit
cat > "$T/moments.py" <<'EOF'
import importlib.machinery, importlib.util, os, signal, subprocess, sys, threading, time
sys.dont_write_bytecode = True
ld = importlib.machinery.SourceFileLoader("ls", sys.argv[1]); m = importlib.util.module_from_spec(importlib.util.spec_from_loader("ls", ld)); ld.exec_module(m)
mark, real = sys.argv[3], subprocess.Popen
if sys.argv[2] == "early":
    def popen(*a, **k):
        p = real(*a, **k); os.kill(os.getpid(), signal.SIGTERM); time.sleep(0.05); return p
    m.subprocess.Popen = popen
    cmd, limit = ["bash", "-c", 'sleep 3; echo x > "$0"', mark], 60
else:
    threading.Timer(1.5, lambda: os.kill(os.getpid(), signal.SIGHUP)).start()
    cmd, limit = ["bash", "-c", 'trap "" TERM; sleep 8; echo x > "$0"', mark], 0.5
m.run_group(cmd, dict(os.environ), limit)
EOF
rm -f -- "$T/mark"; python3 -I "$T/moments.py" "$LS" early "$T/mark" > /dev/null 2> "$T/err"; rc=$?; sleep 4
ok "a TERM before the pacer's start has returned still stops it (rc $rc)" '[ "$rc" = 143 ] && [ ! -e "$T/mark" ]'
rm -f -- "$T/mark"; python3 -I "$T/moments.py" "$LS" late "$T/mark" > /dev/null 2> "$T/err"; sleep 9
ok "a HUP during the clean-up after the time limit does not cut it short: a group that ignores TERM gets its KILL" '[ ! -e "$T/mark" ]'

# Flow 724b3feb (friction 3de554d, 2026-12-29): a stamp signed for jphein/palace-daemon#493 did not verify, because GitHub
# redirected the post to techempower-org/palace-daemon#493 and pr-merge.sh verifies that name. The signer now signs only
# the name GitHub gives for the repository: any other spelling of it is refused before anything is signed or posted.
reset; rc=$(run_ls old/r#7 --sen-stamp --mail lane@hostb)
ok "--sen-stamp on a name GitHub redirects (old/r, now o/r) is refused (rc $rc), naming o/r#7, nothing posted or mailed" \
  '[ "$rc" = 3 ] && grep -q "use o/r#7" "$T/err" && [ ! -e "$T/gh/posted.md" ] && [ "$(mails)" = 0 ]'
reset; comments 7300000001 OWNER "$(roundlog 3 "$HEAD" 'VERDICT: MERGE')"; rc=$(run_ls old/r#7 --mail lane@hostb)
ok "a lead stamp on a redirecting name is refused the same way (rc $rc)" \
  '[ "$rc" = 3 ] && grep -q "use o/r#7" "$T/err" && [ ! -e "$T/gh/posted.md" ] && [ "$(mails)" = 0 ]'
reset; rc=$(run_ls O/r#7 --sen-stamp --mail lane@hostb)
ok "a name that differs only in case is refused too: the signed text is GitHub's exactly (rc $rc)" \
  '[ "$rc" = 3 ] && grep -q "use o/r#7" "$T/err" && [ ! -e "$T/gh/posted.md" ] && [ "$(mails)" = 0 ]'
reset; : > "$T/gh/repofail"; rc=$(run_ls o/r#7 --sen-stamp --mail lane@hostb)
ok "a repository name that cannot be read is a tool failure (rc $rc), nothing posted or mailed" \
  '[ "$rc" = 5 ] && [ ! -e "$T/gh/posted.md" ] && [ "$(mails)" = 0 ]'
reset; rc=$(run_ls o/r#7 --sen-stamp --mail lane@hostb)
ok "GitHub's own name still stamps (rc $rc)" '[ "$rc" = 0 ] && [ "$(head -n 1 "$T/gh/posted.md")" = "sen-stamp: $HEAD" ]'

echo "lead-stamp: $PASS passed, $FAIL failed"
[ "$FAIL" = 0 ]
