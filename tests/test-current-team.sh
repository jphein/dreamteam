#!/bin/bash
# dreamteam_current_team (scripts/lib.sh): this session's team, from the session-<8> convention or the first team config
# that names the session id. Pinned after the grep|head sweep (Flow 76d7fdfa): the lookup reads the whole `grep -rl`
# list and keeps its first file, and a later file grep cannot read must not throw away a match it already found.
set -uo pipefail
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
PASS=0; FAIL=0
pass() { echo "PASS: $1"; PASS=$((PASS + 1)); }
fail() { echo "FAIL: $1"; FAIL=$((FAIL + 1)); }
TMP="$(mktemp -d)" || exit 1
trap 'rm -rf -- "$TMP"' EXIT
. "$ROOT/scripts/lib.sh"

ID=deadbeef-1111-2222-3333-444455556666
T="$TMP/teams"
team() { DREAMTEAM_SESSION_ID="$1" CLAUDE_CODE_SESSION_ID="" DREAMTEAM_TEAMS_DIR="$T" dreamteam_current_team; }
fresh() { rm -rf -- "$T"; mkdir -p "$T"; }
cfg() { mkdir -p "$T/$1"; printf '%s\n' "$2" > "$T/$1/config.json"; }

fresh; cfg session-deadbeef '{}'
got=$(team "$ID"); rc=$?
[ "$rc" = 0 ] && [ "$got" = session-deadbeef ] && pass "the session-<8> convention wins (got $got)" || fail "convention: rc $rc got '$got'"

fresh; cfg alpha '{}'; cfg beta "{\"lead\":\"$ID\"}"
got=$(team "$ID"); rc=$?
[ "$rc" = 0 ] && [ "$got" = beta ] && pass "a team config naming the id is found (got $got)" || fail "one config: rc $rc got '$got'"

fresh; cfg beta "{\"lead\":\"$ID\"}"; cfg gamma "{\"lead\":\"$ID\"}"
got=$(team "$ID"); rc=$?
[ "$rc" = 0 ] && [ "$got" = beta ] && pass "of two configs naming the id, the first in glob order (got $got)" || fail "two configs: rc $rc got '$got'"

fresh; cfg alpha '{}'
got=$(team "$ID"); rc=$?
[ "$rc" = 0 ] && [ -z "$got" ] && pass "no config names the id: nothing, status 0" || fail "no match: rc $rc got '$got'"

got=$(DREAMTEAM_SESSION_ID="" CLAUDE_CODE_SESSION_ID="" DREAMTEAM_TEAMS_DIR="$T" dreamteam_current_team); rc=$?
[ "$rc" = 0 ] && [ -z "$got" ] && pass "no session id: nothing, status 0" || fail "no id: rc $rc got '$got'"

# xreview #624 r1 #4: grep exits 2 when a later file cannot be read (here a directory where a config file should be),
# and the old `|| hit=""` then threw away the match it had printed. The match must survive. (A directory there is no
# error: grep -r recurses into it. A dangling symlink is.)
fresh; cfg beta "{\"lead\":\"$ID\"}"; mkdir -p "$T/zeta"; ln -s "$T/gone" "$T/zeta/config.json"
grep -rl -- "$ID" "$T"/*/config.json >/dev/null 2>&1; grc=$?
got=$(team "$ID"); rc=$?
[ "$grc" = 2 ] && pass "control: grep over a matched file and an unreadable one exits 2" || fail "control: grep rc $grc, not 2 (the case is not built)"
[ "$rc" = 0 ] && [ "$got" = beta ] && pass "a match survives a later file grep cannot read (got $got)" || fail "match then unreadable: rc $rc got '$got'"

# under set -e, a lookup that finds nothing does not end the caller
out=$(bash -c '. "$1/scripts/lib.sh"; set -e; DREAMTEAM_SESSION_ID=nope DREAMTEAM_TEAMS_DIR="$2" dreamteam_current_team; echo survived' _ "$ROOT" "$T" 2>&1)
[ "$out" = survived ] && pass "under set -e a lookup with no match does not end the caller" || fail "set -e: '$out'"

echo "current-team: $PASS passed, $FAIL failed"
[ "$FAIL" -eq 0 ]
