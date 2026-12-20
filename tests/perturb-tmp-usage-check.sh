#!/usr/bin/env bash
# By hand, not under run.sh: one mutation per rule of scripts/tmp-usage-check.sh, applied to a COPY; each must
# turn tests/test-tmp-usage-check.sh red. A mutation whose text is not found prints NOT APPLIED and fails the harness.
set -uo pipefail
R="$(cd "$(dirname "$0")/.." && pwd)"
T=$(mktemp -d "${XDG_RUNTIME_DIR:-$HOME/.cache}/perturb-tmpuse.XXXXXX") || exit 2
trap 'rm -rf -- "$T"' EXIT
red=0; notred=0; na=0
m() {
  cp "$R/scripts/tmp-usage-check.sh" "$T/s.sh"
  OLD="$2" NEW="$3" python3 -I - "$T/s.sh" <<'P'
import os, sys
p = sys.argv[1]; t = open(p, encoding="utf-8").read(); o = os.environ["OLD"]
if t.count(o) != 1: sys.exit(3)
open(p, "w", encoding="utf-8").write(t.replace(o, os.environ["NEW"]))
P
  if [ $? -ne 0 ]; then echo "$1: NOT APPLIED"; na=$((na+1)); return; fi
  if TMP_USAGE_SCRIPT="$T/s.sh" CLAUDE_PLUGIN_ROOT="$R" timeout 120 bash "$R/tests/test-tmp-usage-check.sh" >/dev/null 2>&1; then echo "$1: STILL GREEN"; notred=$((notred+1)); else echo "$1: red"; red=$((red+1)); fi
}
m "50% is fail"                 'if [ "$pct" -gt "$FP" ]; then st=fail' 'if [ "$pct" -ge "$FP" ]; then st=fail'
m "fail default 60"             'FP="${DREAMTEAM_TMP_FAIL_PCT:-50}"' 'FP="${DREAMTEAM_TMP_FAIL_PCT:-60}"'
m "warn default 50"             'WP="${DREAMTEAM_TMP_WARN_PCT:-40}"' 'WP="${DREAMTEAM_TMP_WARN_PCT:-50}"'
m "over the line is only warn"  'then st=fail; elif' 'then st=warn; elif'
m "no warn band"                'elif [ "$pct" -gt "$WP" ]; then st=warn; fi' 'fi'
m "env fail threshold ignored"  'FP="${DREAMTEAM_TMP_FAIL_PCT:-50}"' 'FP=50'
m "bad threshold accepted"      '[[ "$FP" =~ ^[0-9]{1,3}$ ]] && [[ "$WP" =~ ^[0-9]{1,3}$ ]] \' 'true \'
m "missing path passes"         '[ -d "$P" ] || {' 'true || {'
m "garbled df is ok"            '|| { check_line "$NAME" fail "df gave no usable answer' '|| { check_line "$NAME" ok "df gave no usable answer'
m "pct not validated"           '[[ "${pct:-}" =~ ^[0-9]{1,3}$ ]] &&' 'true &&'
m "no entry count"              'n=$(printf '"'"'%s\n'"'"' "$names" | wc -l)' 'n=0'
m "two shapes only"             '| head -3 |' '| head -2 |'
m "smallest shape first"        'sort -k1,1nr -k2,2' 'sort -k1,1n -k2,2'
m "digits not a random tail"    'if (seg ~ /[0-9]/ ||' 'if (seg ~ /[@]/ ||'
m "no shapes in the line"       '[ -n "$shapes" ] && fact="$fact; most: $shapes"' ':'
m "percent not in the fact"     'fact="$mnt $pct% of' 'fact="$mnt of'
m "bad argument accepted"       '*) echo "usage: tmp-usage-check.sh [--json]" >&2; exit 22 ;;' '*) ;;'
m "name not per host"           'NAME=$(check_name tmp-usage)' 'NAME=tmp-usage'
echo "perturb tmp-usage: $red red, $notred still green, $na not applied"
[ "$notred" = 0 ] && [ "$na" = 0 ]
