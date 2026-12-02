#!/usr/bin/env bash
# By hand, not under run.sh: one mutation per rule of scripts/interface-issues-check.sh, applied to a COPY; each must
# turn tests/test-interface-issues.sh red. A mutation whose text is not found prints NOT APPLIED and fails the harness.
set -uo pipefail
R="$(cd "$(dirname "$0")/.." && pwd)"
T=$(mktemp -d "${XDG_RUNTIME_DIR:-$HOME/.cache}/perturb-iface.XXXXXX") || exit 2
trap 'rm -rf -- "$T"' EXIT
red=0; notred=0; na=0
m() {
  cp "$R/scripts/interface-issues-check.sh" "$T/s.sh"
  OLD="$2" NEW="$3" python3 -I - "$T/s.sh" <<'P'
import os, sys
p = sys.argv[1]; t = open(p, encoding="utf-8").read(); o = os.environ["OLD"]
if t.count(o) != 1: sys.exit(3)
open(p, "w", encoding="utf-8").write(t.replace(o, os.environ["NEW"]))
P
  if [ $? -ne 0 ]; then echo "$1: NOT APPLIED"; na=$((na+1)); return; fi
  if IFACE_SCRIPT="$T/s.sh" CLAUDE_PLUGIN_ROOT="$R" timeout 120 bash "$R/tests/test-interface-issues.sh" >/dev/null 2>&1; then echo "$1: STILL GREEN"; notred=$((notred+1)); else echo "$1: red"; red=$((red+1)); fi
}
m "incomplete accepted"        '.incomplete_results == false and ' ''
m "a second page accepted"     ' and .total_count == (.items | length)' ''
m "a failed search is a zero"  'check_line "$NAME" fail "the issue search for $q did not answer" "$OWNER"; exit $?' 'continue'
m "the edge is fresh"          'if [ "$t" -le "$cut" ]; then' 'if [ "$t" -lt "$cut" ]; then'
m "full name not looked up"    'o=$(LOOKUP_NAME="$1" awk' 'o=$(LOOKUP_NAME="#none#" awk'
m "repo name not looked up"    'o=$(LOOKUP_NAME="${1#*/}" awk' 'o=$(LOOKUP_NAME="#none#" awk'
m "a symlinked map read"       '[ -f "$owners" ] && [ ! -L "$owners" ]' '[ -f "$owners" ]'
m "no lead fallback"           "printf '%s' \"\$o\" || printf '%s' \"\$lead\"" "printf '%s' \"\$o\" || printf '%s' nobody"
m "tell cannot be switched off" '[ "${DREAMTEAM_IFACE_TELL:-1}" = 0 ] && exit "$rc"' ':'
m "a lane gets every issue"    '$1 == l { printf' '{ printf'
m "a bad date is skipped"      '|| { check_line "$NAME" fail "an issue'"'"'s update time' '|| continue; : || { check_line "$NAME" fail "an issue'"'"'s update time'
m "any qualifier accepted"     '[[ "$q" =~ ^(user|org):' '[[ "user:$q" =~ ^(user|org):'
m "stale days not validated"   '[[ "$DAYS" =~ ^[0-9]{1,3}$ ]] ||' 'true ||'
m "the label not asked"        'q="$q label:interface state:open"' 'q="$q state:open"'
echo "perturb-interface-issues: $red red, $notred still green, $na not applied"; [ "$notred" -eq 0 ] && [ "$na" -eq 0 ]
