#!/usr/bin/env bash
# perturb-lane-relaunch-session-keys.sh: tests/test-lane-relaunch-session-keys.sh must be able to go red. Each mutant
# edits a COPY of scripts/ (lane-relaunch.sh, or the lib it sources when a 4th argument names it; one at a time; the copy
# carries the registry beside it, as the script finds them); a mutant whose text is not found exactly once FAILS
# this runner (NOT APPLIED). Each test run is
# bounded (PERTURB_RUN_SECS, default 300): a mutant that hangs the suite counts as caught by the bound, and says so.
# Usage: perturb-lane-relaunch-session-keys.sh [N …]   (only the mutants numbered N; all when none is given)
# PERTURB_ANCHORS_ONLY=1: apply each mutant and report it, run no test (a cheap check that every anchor is found once).
set -uo pipefail
export LANE_LEXICON_ROOTS=   # launch() looks at no lexicon clone of the real HOME (test-lane-lexicon-hook.sh 9)
R=$(cd "$(dirname "$0")/.." && pwd); W=$(mktemp -d "${TMPDIR:-/var/tmp}/perturb-lrsk.XXXXXX"); trap 'rm -rf -- "${W:?}"' EXIT
L=scripts/lane-relaunch.sh; bad=0; n=0; WANT=" $* "
copy() { rm -rf "$W/c"; mkdir -p "$W/c"; cp -R "$R/scripts" "$W/c/scripts"; }
run() { env -u CLAUDE_PLUGIN_ROOT LANE_RELAUNCH_SH="$W/c/$L" timeout --kill-after=10 "${PERTURB_RUN_SECS:-300}" bash "$R/tests/test-lane-relaunch-session-keys.sh" > "$W/out" 2>&1; }
if [ "${PERTURB_ANCHORS_ONLY:-}" = 1 ]; then :; else copy; if run; then echo "  ok: the unchanged copy passes"; else echo "  FAIL: the unchanged copy fails: $(grep -m2 FAIL "$W/out" | tr '\n' ' ')"; bad=1; fi; fi
mut() {   # mut NAME OLD NEW [FILE, default lane-relaunch.sh]
  n=$((n + 1))
  case "$WANT" in "  "|*" $n "*) ;; *) return 0 ;; esac
  copy
  OLD=$2 NEW=$3 python3 -I -c 'import os, sys
p = sys.argv[1]; s = open(p).read(); o = os.environ["OLD"]
if s.count(o) != 1: sys.exit(3)
open(p, "w").write(s.replace(o, os.environ["NEW"]))' "$W/c/${4:-$L}"
  case $? in
    0) if [ "${PERTURB_ANCHORS_ONLY:-}" = 1 ]; then echo "  ok: M$n $1 applies"; return 0; fi
       run; local rc=$?
       if [ "$rc" = 0 ]; then echo "  FAIL: M$n $1 survives"; bad=1
       elif [ "$rc" = 124 ] || [ "$rc" = 137 ]; then echo "  ok: M$n $1 is caught by the run bound (exit $rc)"
       else echo "  ok: M$n $1 is caught ($(grep -m1 '^FAIL' "$W/out" | cut -c1-90))"; fi ;;
    *) echo "  FAIL: M$n $1 NOT APPLIED (text not found exactly once)"; bad=1 ;;
  esac
}
mut "the flag not parsed"                    '    --session-keys) KEYS=1; shift ;;' ''
mut "a session, not a running lane, is enough" '  if [ "$KEYS" = 1 ]; then
    if bash "$REG" alive "$name"; then' '  if [ "$KEYS" = 1 ]; then
    if tm has-session -t "=$name" 2>/dev/null; then'
mut "--dry-run ignored in a key run"         '      if [ "$DRY" = 1 ]; then say "lane $name: would set the session key"; continue; fi' ''
mut "a shell-only session gets the key too"  '    elif tm has-session -t "=$name" 2>/dev/null; then say "lane $name: session exists, no Claude in it: left alone"' '    elif tm has-session -t "=$name" 2>/dev/null; then lane_session_key "$name" 9>&- || :; say "lane $name: session exists, no Claude in it: left alone"'
mut "the key branch falls through to the boot path" '    else say "lane $name: not running: nothing to set"; fi
    continue' '    else say "lane $name: not running: nothing to set"; fi'
mut "a parked running lane gets the key"    '  if [ "$(bash "$REG" list 2>/dev/null | awk' '  if [ "$KEYS" = 0 ] && [ "$(bash "$REG" list 2>/dev/null | awk'
mut "--as-if-down accepted with it"          '[ "$KEYS" = 0 ] || [ "$DOWN" = 0 ] || fail "--session-keys does not go with --as-if-down" 22' ''
mut "a key run rewrites the CHECK line"      '[ "$DRY" = 1 ] || [ "$KEYS" = 1 ] || bash "$REG" check' '[ "$DRY" = 1 ] || bash "$REG" check'
# round 2: "set" is only a value written in this run and read back exactly
mut "the helper never called"                '      if LANE_SESSION_KEY_READBACK=1 lane_session_key "$name" 9>&- && [ "$LANE_SESSION_KEY_RESULT" = verified ]; then' \
                                             '      if [ "$LANE_SESSION_KEY_RESULT" = verified ]; then'
mut "the helper's result not checked"        '      if LANE_SESSION_KEY_READBACK=1 lane_session_key "$name" 9>&- && [ "$LANE_SESSION_KEY_RESULT" = verified ]; then' \
                                             '      if LANE_SESSION_KEY_READBACK=1 lane_session_key "$name" 9>&-; then'
mut "a set taken without the read-back"      '      if LANE_SESSION_KEY_READBACK=1 lane_session_key "$name" 9>&- && [ "$LANE_SESSION_KEY_RESULT" = verified ]; then' \
                                             '      if lane_session_key "$name" 9>&- && [ "$LANE_SESSION_KEY_RESULT" = set ]; then'
mut "NOT set does not fail the run"          '        say "lane $name: session key NOT set: $why"; rc=1' '        say "lane $name: session key NOT set: $why"'
mut "NOT set without its reason"             '        say "lane $name: session key NOT set: $why"; rc=1' '        say "lane $name: session key NOT set"; rc=1'
mut "a parked lane gets boot wording in a key run" '    if [ "$KEYS" = 1 ]; then say "lane $name: parked: nothing set"
    elif' '    if false; then :
    elif'
mut "another host's lane in a key run"       '  [ "$(val host)" = "$HOST" ] || continue' '  [ "$KEYS" = 1 ] || [ "$(val host)" = "$HOST" ] || continue'
LB=scripts/lib/lane-launch-lib.sh
mut "the read-back reads the global env"     'show-environment -t "=$1:" ANTHROPIC_API_KEY' 'show-environment -g ANTHROPIC_API_KEY' "$LB"
mut "the socket dropped from the read-back"  '  got=$(timeout --kill-after=1 "$ts" tmux ${DREAMTEAM_TMUX_SOCKET:+-L "$DREAMTEAM_TMUX_SOCKET"} \' \
                                             '  got=$(timeout --kill-after=1 "$ts" tmux \' "$LB"
mut "the read-back checks presence only"     '  if [ "$got" = "ANTHROPIC_API_KEY=$v" ]; then' '  if [ -n "${got#ANTHROPIC_API_KEY=}" ]; then' "$LB"
mut "the write target without the colon"     'set-environment -t "=$1:" ANTHROPIC_API_KEY' 'set-environment -t "=$1" ANTHROPIC_API_KEY' "$LB"
mut "xtrace left on in the helper"           '  case $- in *x*) _lsk_x=1; { set +x; } 2>/dev/null ;; esac' '' "$LB"
mut "xtrace not restored after the helper"   '  [ "$_lsk_x" = 0 ] || set -x' '' "$LB"
mut "an unlisted value not recorded"         '    LANE_SESSION_KEY_RESULT=unlisted' '    :' "$LB"
mut "a failed write not recorded"            '    LANE_SESSION_KEY_RESULT=set-failed' '    :' "$LB"
echo "perturb-lane-relaunch-session-keys: $n mutants, problems=$bad"
exit "$bad"
