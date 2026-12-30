#!/usr/bin/env bash
# perturb-lane-session-key.sh: tests/test-lane-session-key.sh must be able to go red. Each mutant edits a COPY of
# scripts/lib/lane-launch-lib.sh (one at a time); a mutant whose text is not found exactly once FAILS this runner
# (NOT APPLIED). A mutant may carry a second OLD/NEW pair, applied after the first. Each test run is bounded
# (PERTURB_RUN_SECS, default 600): a mutant that hangs the suite counts as caught by the bound, and says so.
# Usage: perturb-lane-session-key.sh [N …]   (only the mutants numbered N; all when none is given)
# PERTURB_ANCHORS_ONLY=1: apply each mutant and report it, run no test (a cheap check that every anchor is found once).
set -uo pipefail
export LANE_LEXICON_ROOTS=   # launch() looks at no lexicon clone of the real HOME (test-lane-lexicon-hook.sh 9)
R=$(cd "$(dirname "$0")/.." && pwd); W=$(mktemp -d "${TMPDIR:-/var/tmp}/perturb-lsk.XXXXXX"); trap 'rm -rf -- "${W:?}"' EXIT
L=scripts/lib/lane-launch-lib.sh; bad=0; n=0; WANT=" $* "
copy() { rm -rf "$W/c"; mkdir -p "$W/c/scripts/lib"; cp "$R/$L" "$W/c/$L"; }
run() { LANE_LAUNCH_LIB="$W/c/$L" timeout --kill-after=10 "${PERTURB_RUN_SECS:-600}" bash "$R/tests/test-lane-session-key.sh" > "$W/out" 2>&1; }
if [ "${PERTURB_ANCHORS_ONLY:-}" = 1 ]; then :; else copy; if run; then echo "  ok: the unchanged copy passes"; else echo "  FAIL: the unchanged copy fails: $(grep -m2 FAIL "$W/out" | tr '\n' ' ')"; bad=1; fi; fi
mut() {   # mut NAME OLD NEW [OLD2 NEW2]
  n=$((n + 1))
  case "$WANT" in "  "|*" $n "*) ;; *) return 0 ;; esac
  copy
  OLD=$2 NEW=$3 OLD2=${4-} NEW2=${5-} python3 -I -c 'import os, sys
p = sys.argv[1]; s = open(p).read()
for o, w in ((os.environ["OLD"], os.environ["NEW"]), (os.environ["OLD2"], os.environ["NEW2"])):
    if not o:
        continue
    if s.count(o) != 1: sys.exit(3)
    s = s.replace(o, w)
open(p, "w").write(s)' "$W/c/$L"
  case $? in
    0) if [ "${PERTURB_ANCHORS_ONLY:-}" = 1 ]; then echo "  ok: M$n $1 applies"; return 0; fi
       run; local rc=$?
       if [ "$rc" = 0 ]; then echo "  FAIL: M$n $1 survives"; bad=1
       elif [ "$rc" = 124 ] || [ "$rc" = 137 ]; then echo "  ok: M$n $1 is caught by the run bound (exit $rc)"
       else echo "  ok: M$n $1 is caught ($(grep -m1 '^FAIL' "$W/out" | cut -c1-90))"; fi ;;
    *) echo "  FAIL: M$n $1 NOT APPLIED (text not found exactly once)"; bad=1 ;;
  esac
}
# finding 1: the allowlist
mut "the allowlist check removed"            '  if ! lane_placeholder_listed "$v" "$rs"; then' '  if false; then'
mut "a guard that blocks only the one fake key" '  if ! lane_placeholder_listed "$v" "$rs"; then' '  if [ "$v" = "sk-ant-FAKE-test-only-not-a-key" ]; then'
mut "a prefix test instead of the allowlist" '  if ! lane_placeholder_listed "$v" "$rs"; then' '  if [[ "$v" == sk-ant-* ]]; then'
mut "an allowlist symlink accepted"          'os.O_RDONLY | os.O_NOFOLLOW | os.O_NONBLOCK' 'os.O_RDONLY | os.O_NONBLOCK'
mut "an allowlist writable by others accepted" ' or st.st_mode & 0o022:' ':'
# xreview r2 on dt#545, findings 1 and 3: the one open and what is checked on it
mut "an allowlist not this user's accepted"  ' or st.st_uid != os.geteuid()' ''
mut "an allowlist that is not a regular file accepted" 'not stat.S_ISREG(st.st_mode) or ' ''
mut "the owner judged on the real uid (xreview r3 on dt#545, finding 3)" 'st.st_uid != os.geteuid()' 'st.st_uid != os.getuid()'
mut "no 1 MiB bound (xreview r3, finding 2)"  'if len(b) > LIMIT:
    sys.exit(1)' 'if False:
    sys.exit(1)'
mut "one os.read, not read to EOF (xreview r3, finding 1)" '        if not c:
            break' '        break'
mut "the allowlist open may block (no O_NONBLOCK)" 'os.O_NOFOLLOW | os.O_NONBLOCK | os.O_NOCTTY' 'os.O_NOFOLLOW | os.O_NOCTTY'
mut "a CR not refused"                       "    *\$'\\n'*|*\$'\\r'*)" "    *\$'\\n'*)"
# finding 2: the read
mut "the launcher's own variable counts"     'v=$(env -u ANTHROPIC_API_KEY timeout' 'v=$(env timeout'
mut "env-file output reaches the value"      '. "$1" >/dev/null 2>&1 && printf' '. "$1" 2>/dev/null && printf'
mut "a failed source still prints"           '>/dev/null 2>&1 && printf "%s."' '>/dev/null 2>&1; printf "%s."'
mut "no || v= (a failing reader's output kept)" '2>/dev/null) || v=""' '2>/dev/null)'
mut "no sentinel (a trailing newline stripped)" 'printf "%s." "${ANTHROPIC_API_KEY-}"' 'printf "%s" "${ANTHROPIC_API_KEY-}"'
mut "a value on two lines not refused"       "    *\$'\\n'*|*\$'\\r'*)" "    *\$'\\x01'*)"
mut "an empty value is judged"               '  [ -n "$v" ] || return 0
  case "$v" in' '  case "$v" in'
# finding 3: bounds and the caller
mut "no read timeout"                        'timeout --kill-after=1 "$rs" \' '\'
mut "LANE_ENV_READ_SECS=0 disables the bound" '  [[ "$rs" =~ ^[1-9][0-9]{0,3}$ ]] || rs=10' ''
mut "LANE_ENV_READ_SECS clamp loosened (0, 10000 pass)" '  [[ "$rs" =~ ^[1-9][0-9]{0,3}$ ]] || rs=10' '  [[ "$rs" =~ ^[0-9]+$ ]] || rs=10'
mut "no LANE_TMUX_SECS clamp"                '  [[ "$ts" =~ ^[1-9][0-9]{0,3}$ ]] || ts=10' ''
mut "LANE_TMUX_SECS clamp loosened (0, 10000 pass)" '  [[ "$ts" =~ ^[1-9][0-9]{0,3}$ ]] || ts=10' '  [[ "$ts" =~ ^[0-9]+$ ]] || ts=10'
mut "no set-environment timeout"             '  if ! timeout --kill-after=1 "$ts" tmux' '  if ! tmux'
mut "no || : (set -e stops the caller)"      '  if [ "$rc" = 0 ]; then lane_session_key "$1" 9>&- || :; fi' '  if [ "$rc" = 0 ]; then lane_session_key "$1"; fi'
mut "9>&- removed from the helper's call (xreview r2 on dt#545, finding 2)" 'lane_session_key "$1" 9>&- || :; fi' 'lane_session_key "$1" || :; fi'
# targeting and order
mut "the target dropped"                     'set-environment -t "=$1:" ANTHROPIC_API_KEY' 'set-environment ANTHROPIC_API_KEY'
mut "the target not exact (no =)"            'set-environment -t "=$1:" ANTHROPIC_API_KEY' 'set-environment -t "$1" ANTHROPIC_API_KEY'
mut "the target without the colon (a dotted name reads as session.pane)" 'set-environment -t "=$1:" ANTHROPIC_API_KEY' 'set-environment -t "=$1" ANTHROPIC_API_KEY'
mut "the read-back never runs"               '  [ "${LANE_SESSION_KEY_READBACK:-}" = 1 ] || return 0' '  return 0'
mut "called before new-session"             '  if [ "$rc" = 0 ]; then lane_session_key "$1" 9>&- || :; fi' '' \
                                             '  local cmd="bash -lc' '  lane_session_key "$1" || :
  local cmd="bash -lc'
mut "called when new-session failed"         '  if [ "$rc" = 0 ]; then lane_session_key "$1" 9>&- || :; fi' '  lane_session_key "$1" || :'
mut "rc taken from set-environment"          '  if [ "$rc" = 0 ]; then lane_session_key "$1" 9>&- || :; fi' '  if [ "$rc" = 0 ]; then lane_session_key "$1" || rc=$?; fi'
# the notes
mut "the unlisted note names the value"      'ANTHROPIC_API_KEY in the env file is not a listed placeholder' 'ANTHROPIC_API_KEY ($v) in the env file is not a listed placeholder'
mut "no note for an unlisted value"          '    echo "lane-launch-lib: lane $1: ANTHROPIC_API_KEY in the env file is not a listed' '    : "lane-launch-lib: lane $1: ANTHROPIC_API_KEY in the env file is not a listed'
mut "no note when set-environment fails"     '  echo "lane-launch-lib: lane $1: ANTHROPIC_API_KEY could not be set' '  : "lane-launch-lib: lane $1: ANTHROPIC_API_KEY could not be set'
echo "perturb-lane-session-key: $n mutants, problems=$bad"
exit "$bad"
