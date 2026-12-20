#!/usr/bin/env bash
# perturb-lane-session-key.sh: tests/test-lane-session-key.sh must be able to go red. Each mutant edits a COPY of
# scripts/lib/lane-launch-lib.sh (one at a time); a mutant whose text is not found exactly once FAILS this runner
# (NOT APPLIED). A mutant may carry a second OLD/NEW pair, applied after the first.
set -uo pipefail
R=$(cd "$(dirname "$0")/.." && pwd); W=$(mktemp -d "${TMPDIR:-/var/tmp}/perturb-lsk.XXXXXX"); trap 'rm -rf -- "${W:?}"' EXIT
L=scripts/lib/lane-launch-lib.sh; bad=0; n=0
copy() { rm -rf "$W/c"; mkdir -p "$W/c/scripts/lib"; cp "$R/$L" "$W/c/$L"; }
run() { LANE_LAUNCH_LIB="$W/c/$L" bash "$R/tests/test-lane-session-key.sh" > "$W/out" 2>&1; }
copy; if run; then echo "  ok: the unchanged copy passes"; else echo "  FAIL: the unchanged copy fails: $(grep -m2 FAIL "$W/out" | tr '\n' ' ')"; bad=1; fi
mut() {   # mut NAME OLD NEW [OLD2 NEW2]
  n=$((n + 1)); copy
  OLD=$2 NEW=$3 OLD2=${4-} NEW2=${5-} python3 -I -c 'import os, sys
p = sys.argv[1]; s = open(p).read()
for o, w in ((os.environ["OLD"], os.environ["NEW"]), (os.environ["OLD2"], os.environ["NEW2"])):
    if not o:
        continue
    if s.count(o) != 1: sys.exit(3)
    s = s.replace(o, w)
open(p, "w").write(s)' "$W/c/$L"
  case $? in
    0) if run; then echo "  FAIL: $1 survives"; bad=1; else echo "  ok: $1 is caught ($(grep -m1 '^FAIL' "$W/out" | cut -c1-90))"; fi ;;
    *) echo "  FAIL: $1 NOT APPLIED (text not found exactly once)"; bad=1 ;;
  esac
}
mut "the placeholder check removed"        '    sk-ant-*)' '    sk-ant-NEVER-MATCHES-*)'
mut "the target dropped"                   'tm set-environment -t "=$1" ANTHROPIC_API_KEY' 'tm set-environment ANTHROPIC_API_KEY'
mut "the target not exact (no =)"          'tm set-environment -t "=$1" ANTHROPIC_API_KEY' 'tm set-environment -t "$1" ANTHROPIC_API_KEY'
mut "called before new-session"            '  if [ "$rc" = 0 ]; then lane_session_key "$1"; fi' '' \
                                           '  local cmd="bash -lc' '  lane_session_key "$1"
  local cmd="bash -lc'
mut "called when new-session failed"       '  if [ "$rc" = 0 ]; then lane_session_key "$1"; fi' '  lane_session_key "$1"'
mut "rc taken from set-environment"        '  if [ "$rc" = 0 ]; then lane_session_key "$1"; fi' '  if [ "$rc" = 0 ]; then lane_session_key "$1"; rc=$?; fi'
mut "the launcher's own variable counts"   'v=$(env -u ANTHROPIC_API_KEY timeout' 'v=$(env timeout'
mut "env-file output reaches the value"    '. "$1" >/dev/null 2>&1; printf' '. "$1" 2>/dev/null; printf'
mut "the credential note names the value"  'in the env file is shaped like a real API credential; not copied' 'in the env file ($v) is shaped like a real API credential; not copied'
mut "no note for a credential"             '      echo "lane-launch-lib: lane $1: ANTHROPIC_API_KEY in the env file is shaped' '      : "lane-launch-lib: lane $1: ANTHROPIC_API_KEY in the env file is shaped'
mut "no note when set-environment fails"   '  echo "lane-launch-lib: lane $1: ANTHROPIC_API_KEY could not be set' '  : "lane-launch-lib: lane $1: ANTHROPIC_API_KEY could not be set'
mut "an empty value is set"                '  [ -n "$v" ] || return 0
  case "$v" in' '  case "$v" in'
echo "perturb-lane-session-key: $n mutants, problems=$bad"
exit "$bad"
