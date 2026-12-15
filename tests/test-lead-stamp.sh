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
if [ "$1" = -X ]; then shift 2; f="${3#body=@}"; cp -- "$f" "$FAKE_GH/posted.md"; echo '{"id": 9000000001}'; exit 0; fi
case "$1" in
  repos/o/r/pulls/7) cat "$FAKE_GH/pr.json" ;;
  repos/o/r/issues/7/comments\?per_page=100\&page=1) cat "$FAKE_GH/comments.json" ;;
  repos/o/r/issues/7/comments\?*) echo '[]' ;;
  repos/o/r/issues/comments/9000000001) jq -Rs '{body: .}' "$FAKE_GH/posted.md" ;;
  *) echo "stub gh: $1" >&2; exit 1 ;;
esac
EOF
cat > "$T/bin/xreview" <<'EOF'
#!/usr/bin/env bash
[ "$1" = --rounds ] && [ "$2" = "o/r#7" ] && { cat "$FAKE_GH/rounds"; exit 0; }
exit 8
EOF
cat > "$T/bin/tmux" <<'EOF'
#!/usr/bin/env bash
[ -n "${FAKE_PANE:-}" ] && echo "$FAKE_PANE"
EOF
chmod +x "$T/bin/gh" "$T/bin/xreview" "$T/bin/tmux"
export PATH="$T/bin:$PATH" FAKE_GH="$T/gh" GH="$T/bin/gh" XREVIEW="$T/bin/xreview" LEAD_WATCHDOG_STATE="$T/state"
export LEAD_STAMP_KEY="$T/key/id_ed25519" TMUX_PANE=%11 FAKE_PANE=spire:0.0
printf '{"head": {"sha": "%s"}}' "$HEAD" > "$T/gh/pr.json"

# comments.json from (id, association, body) triples
comments() {
  local out='[]' id assoc body
  while [ $# -ge 3 ]; do
    id=$1 assoc=$2 body=$3; shift 3
    out=$(jq --argjson id "$id" --arg a "$assoc" --arg b "$body" '. + [{id: $id, author_association: $a, body: $b}]' <<<"$out")
  done
  printf '%s' "$out" > "$T/gh/comments.json"
}
roundlog() {   # roundlog <n> <head> <verdict line> [model]
  printf 'xreview log (lane realmwatch) round %s (head %s)\n\nmodel: %s\n`%s`\n- notes' "$1" "$2" "${4:-$MODEL}" "$3"
}
run_ls() { python3 -I "$LS" "$@" > "$T/out" 2> "$T/err"; echo $?; }
reset() { rm -f -- "$T/gh/posted.md"; echo 3 > "$T/gh/rounds"; FAKE_PANE=spire:0.0; }

# ---- the key
rc=$(run_ls --init); ok "--init makes the key from the lead's pane (rc $rc)" '[ "$rc" = 0 ] && [ -f "$LEAD_STAMP_KEY" ]'
ok "--init key is 0600" '[ "$(stat -c %a "$LEAD_STAMP_KEY")" = 600 ]'
ok "--init prints the allowed_signers line" 'grep -Eq "^lead-stamp@realm namespaces=\"lead-stamp,lead-ruling\",valid-after=\"[0-9]{14}Z\" ssh-ed25519 " "$T/out"'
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
rc=$(run_ls o/r#7); ok "a stamp is posted for a last round that says VERDICT: MERGE at the head (rc $rc)" '[ "$rc" = 0 ] && [ -f "$T/gh/posted.md" ]'
ok "its first line is the canonical stamp at the full head" '[ "$(head -n 1 "$T/gh/posted.md")" = "xreview: MERGE · $MODEL · rounds 3 · $HEAD" ]'
TOK=$(sed -n 's/^lead-stamp: v1 //p' "$T/gh/posted.md")
ok "its second line is the signature" '[ "${#TOK}" -gt 100 ]'
ok "the token verifies over the gate's message (the contract)" 'verify lead-stamp "lead-stamp v1 o/r#7 MERGE $MODEL 3 $HEAD" "$TOK"'
ok "and not over another PR's message" '! verify lead-stamp "lead-stamp v1 o/r#8 MERGE $MODEL 3 $HEAD" "$TOK"'
ok "and not in the ruling namespace" '! verify lead-ruling "lead-stamp v1 o/r#7 MERGE $MODEL 3 $HEAD" "$TOK"'

reset; FAKE_PANE=lanes:0.0
rc=$(run_ls o/r#7); ok "refused outside the lead's pane (rc $rc), nothing posted" '[ "$rc" = 3 ] && [ ! -e "$T/gh/posted.md" ] && grep -q "not the lead" "$T/err"'
reset; FAKE_PANE=""
rc=$(run_ls o/r#7); ok "refused when tmux names no pane (rc $rc)" '[ "$rc" = 3 ] && [ ! -e "$T/gh/posted.md" ]'

for case in "MERGE-AFTER-FIXES:VERDICT: MERGE-AFTER-FIXES" "HOLD:VERDICT: MERGE (HOLD)" "DO-NOT-MERGE:VERDICT: DO-NOT-MERGE"; do
  reset; comments 7300000001 OWNER "$(roundlog 3 "$HEAD" "${case#*:}")"
  rc=$(run_ls o/r#7); ok "refused when the last round says ${case%%:*} (rc $rc)" '[ "$rc" = 3 ] && [ ! -e "$T/gh/posted.md" ]'
done
reset; comments 7300000001 OWNER "$(roundlog 2 "$HEAD" 'VERDICT: MERGE')"
rc=$(run_ls o/r#7); ok "refused when the MERGE round is not the last counted round (rc $rc)" '[ "$rc" = 3 ] && [ ! -e "$T/gh/posted.md" ]'
reset; comments 7300000001 OWNER "$(roundlog 3 decade2 'VERDICT: MERGE')"
rc=$(run_ls o/r#7); ok "refused when the round read another head (rc $rc)" '[ "$rc" = 3 ] && [ ! -e "$T/gh/posted.md" ]'
reset; comments 7300000001 NONE "$(roundlog 3 "$HEAD" 'VERDICT: MERGE')"
rc=$(run_ls o/r#7); ok "refused when the round's comment is not by a trusted author (rc $rc)" '[ "$rc" = 3 ]'
reset; comments 7300000001 OWNER "$(roundlog 3 "$HEAD" 'VERDICT: MERGE')"$'\nmodel: gpt-other'
rc=$(run_ls o/r#7); ok "refused when the round names two models (rc $rc)" '[ "$rc" = 3 ]'
reset; comments 7300000001 OWNER "$(roundlog 3 "$HEAD" 'VERDICT: MERGE')"$'\nVERDICT: DO-NOT-MERGE'
rc=$(run_ls o/r#7); ok "refused when the round carries a second VERDICT line (rc $rc)" '[ "$rc" = 3 ]'
reset; comments 7300000001 OWNER "$(roundlog 3 "$HEAD" 'VERDICT: MERGE')" 7300000002 OWNER "$(roundlog 3 "$HEAD" 'VERDICT: MERGE')"
rc=$(run_ls o/r#7); ok "refused when two comments claim the last round (rc $rc)" '[ "$rc" = 3 ]'
reset; echo 0 > "$T/gh/rounds"; comments 7300000001 OWNER "$(roundlog 3 "$HEAD" 'VERDICT: MERGE')"
rc=$(run_ls o/r#7); ok "refused with no counted round, said as such (rc $rc)" '[ "$rc" = 3 ] && grep -q "has no counted xreview round" "$T/err"'
reset; comments 7300000001 OWNER "$(roundlog 3 "$HEAD" 'VERDICT: MERGE')"
rc=$(run_ls o/r#7 --dry-run); ok "--dry-run prints the stamp and posts nothing (rc $rc)" '[ "$rc" = 0 ] && [ ! -e "$T/gh/posted.md" ] && grep -q "^lead-stamp: v1 " "$T/out"'
chmod 644 "$LEAD_STAMP_KEY"; reset
rc=$(run_ls o/r#7); ok "refused with a key that is not 0600 (rc $rc)" '[ "$rc" = 3 ] && [ ! -e "$T/gh/posted.md" ]'
chmod 600 "$LEAD_STAMP_KEY"
ln -s "$LEAD_STAMP_KEY" "$T/key/link"; reset
rc=$(LEAD_STAMP_KEY="$T/key/link" run_ls o/r#7); ok "refused with a key that is a symlink (rc $rc)" '[ "$rc" = 3 ] && [ ! -e "$T/gh/posted.md" ]'
mkdir -m 600 "$T/key/dir"; reset
rc=$(LEAD_STAMP_KEY="$T/key/dir" run_ls o/r#7); ok "refused with a key path that is a 0600 directory, not a file (rc $rc)" '[ "$rc" = 3 ] && grep -q "not a plain 0600 file" "$T/err"'
chmod 700 "$T/key/dir"
reset; cp "$T/state/lead.session" "$T/lead.ok"; printf 'session=%s\npane=spire:0.0\npane=lanes:0.0\n' "$SID" > "$T/state/lead.session"
rc=$(run_ls o/r#7); ok "a lead record with two pane lines makes nobody the lead (rc $rc)" '[ "$rc" = 3 ]'
rm -f "$T/state/lead.session"; ln -s "$T/lead.ok" "$T/state/lead.session"
rc=$(run_ls o/r#7); ok "a lead record that is a symlink makes nobody the lead (rc $rc)" '[ "$rc" = 3 ]'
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

echo "lead-stamp: $PASS passed, $FAIL failed"
[ "$FAIL" = 0 ]
