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
m "80% is fail"                 'if [ "$pct" -gt "$FP" ]; then st=fail' 'if [ "$pct" -ge "$FP" ]; then st=fail'
m "fail default 50"             'FP="${DREAMTEAM_TMP_FAIL_PCT:-80}"' 'FP="${DREAMTEAM_TMP_FAIL_PCT:-50}"'
m "warn default 40"             'WP="${DREAMTEAM_TMP_WARN_PCT:-50}"' 'WP="${DREAMTEAM_TMP_WARN_PCT:-40}"'
m "one sample over 50 fails"    'else st=warn; fi' 'else st=fail; fi'
m "over the line is only warn"  'then st=fail
elif' 'then st=warn
elif'
m "rising ignored"              'if [ "$rising" = 1 ]; then st=fail' 'if false; then st=fail'
m "flat counts as rising"       'if (u[i] <= u[i - 1]) r = 0' 'if (u[i] < u[i - 1]) r = 0'
m "two samples are enough"      'r = (NR >= rn)' 'r = (NR >= 2)'
m 'no window'                        'now - $1 > rw { old++; next }' '0 { old++; next }'
m "samples never trimmed"       '| tail -n $((RN - 1)))' '| cat)'
m "junk sample read"            'NF == 2 && $1 ~ /^[0-9]+$/ && $2 ~ /^[0-9]+$/ &&' 'NF >= 1 &&'
m 'unsaved stays ok'                 'growth goes unseen)"; [ "$st" = ok ] && st=warn; }' 'growth goes unseen)"; }'
m "unsaved not named"           '(samples NOT SAVED to' '(samples to'
m "rising not in the fact"      '[ "$rising" = 1 ] && fact="$fact rising"' ':'
m "env fail threshold ignored"  'FP="${DREAMTEAM_TMP_FAIL_PCT:-80}"' 'FP=80'
m "env rise n ignored"          'RN="${DREAMTEAM_TMP_RISE_N:-3}"' 'RN=3'
m "rise n 1 accepted"           '[[ "$RN" =~ ^[2-9]$ ]]' '[[ "$RN" =~ ^[0-9]$ ]]'
m "window not validated"        '[[ "$RW" =~ ^[0-9]{1,7}$ ]]' 'true'
m "bad threshold accepted"      '[[ "$FP" =~ ^[0-9]{1,3}$ ]] && [[ "$WP" =~ ^[0-9]{1,3}$ ]] &&' 'true &&'
m "missing path passes"         '[ -d "$P" ] || {' 'true || {'
m "garbled df is ok"            '|| { check_line "$NAME" fail "df gave no usable answer' '|| { check_line "$NAME" ok "df gave no usable answer'
m "pct not validated"           '[[ "${pct:-}" =~ ^[0-9]{1,3}$ ]] &&' 'true &&'
m 'no entry count'                   'n=${#raw[@]}' 'n=0'
m "two shapes only"             '-k3,3 | head -3)' '-k3,3 | head -2)'
m "shapes by count"             '-k1,1nr -k2,2nr -k3,3 | head -3)' '-k2,2nr -k1,1nr -k3,3 | head -3)'
m "smallest shape first"        '-k1,1nr -k2,2nr -k3,3 | head -3)' '-k1,1n -k2,2nr -k3,3 | head -3)'
m "holds not named"             '[ -n "$inside" ] && fact="$fact; $top holds: $inside"' ':'
m "holds by count"              '-k1,1nr -k2,2nr -k3,3 | head -2 \' '-k2,2nr -k1,1nr -k3,3 | head -2 \'
m "holds: one signature"        '-k3,3 | head -2 \' '-k3,3 | head -1 \'
m "holds: no +~ marker"         'if (NR > 2) s = s "+~"' 'if (NR > 9) s = s "+~"'
m "holds: empty dir unnamed"    'else sig="(empty)"; fi' 'else sig=""; fi'
m "holds of every shape"        '[ "${shp[$i]}" = "$top" ] || continue' ':'
m "du not summed"               'seen=$(( seen + 10#$k ))' 'seen=$(( seen + 0 ))'
m 'sizes not joined'                 'names+=("${kb[$f]:-0}"' 'names+=("0"'
m "digits not a random tail"    'if (seg ~ /[0-9]/ ||' 'if (seg ~ /[@]/ ||'
m 'no shapes in the line'            '[ -n "$shapes" ] && fact="$fact; biggest' '[ -z "$shapes" ] && fact="$fact; biggest'
m "percent not in the fact"     'fact="$mnt $pct% of' 'fact="$mnt of'
m "bad argument accepted"       '*) echo "usage: tmp-usage-check.sh [--json]" >&2; exit 22 ;;' '*) ;;'
m "name not per host"           'NAME=$(check_name tmp-usage)' 'NAME=tmp-usage'
# xreview #625 r1
m 'window under a minute'            '[ "$RW" -ge 60 ]' '[ "$RW" -ge 0 ]'
m 'warn above fail'                  '[ "$WP" -lt "$FP" ]' 'true'
m 'fail over 100'                    '[ "$FP" -le 100 ]' 'true'
m 'leading zero octal'               'FP=$((10#$FP)); WP=$((10#$WP))' 'FP=$(($FP)); WP=$(($WP))'
m 'link at the samples path'         'if [ -L "$STATE" ] || [ ! -f "$STATE" ] || [ ! -O "$STATE" ]' 'if [ ! -f "$STATE" ] || [ ! -O "$STATE" ]'
m 'dir made 0755'                    'mkdir -m 700 -- "$d"' 'mkdir -- "$d"'
m 'mkdir -p through the walk (r4 #1)' 'mkdir -m 700 -- "$d"' 'mkdir -p -m 700 -- "$SD"'
m 'made name a link, kept (r4 #1)'   'mkdir -m 700 -- "$d" 2>/dev/null
      if [ -L "$d" ]' 'mkdir -m 700 -- "$d" 2>/dev/null
      if false'
m 'stale temp kept'                  '[ -O "$f" ] && rm -f -- "$f"; done' '[ -O "$f" ] && :; done'
m 'no lock'                          'elif ! flock -w "$LW" 8; then' 'elif false; then'
m 'held lock still publishes'        'nothing done" >&2; exit 75' 'nothing done" >&2'
m 'damage silent'                    '"BAD "*) hist="${chk#BAD }" ;;' '"BAD "*) hist="" ;;'
m 'damage stays ok'                  'the trend starts over)"; [ "$st" = ok ] && st=warn; }' 'the trend starts over)"; }'
m 'future sample trusted'            '$1 + 0 > now + 0 { bad =' '0 { bad ='
m 'order not checked'                'k > 0 && $1 + 0 <= last + 0 { bad =' '0 { bad ='
m 'same second kept'                 '      $1 + 0 == now + 0 { next }
' ''
m 'dropped not counted'              '[ "${old:-0}" -gt 0 ] && fact=' '[ "${old:-0}" -gt 99 ] && fact='
m 'raw names'                        '"${f//[[:cntrl:]]/?}"); done' '"$f"); done'
m 'long shape not cut'               'if (length(sh) > 40)' 'if (0)'
m 'du not NUL'                       'du -0 -x -a -k -d 1' 'du -x -a -k -d 1'
m 'du rc ignored'                    'case "$durc" in' 'case 0 in'
m 'biggest not qualified'            'biggest${dunote:+ of what du read}: ' 'biggest: '
# xreview #625 r2
m 'group may write the dir'          'if [ $((8#$m & 8#022)) -ne 0 ]; then' 'if [ $((8#$m & 8#002)) -ne 0 ]; then'
m 'others may write a parent'        '{ [ "$d" != "$SD" ] && [ $((8#$m & 8#1000)) -ne 0 ]; }' '{ [ "$d" != "$SD" ]; }'
m 'sticky parent refused'            '&& [ $((8#$m & 8#1000)) -ne 0 ]; }' '&& false; }'
m 'sticky dir itself trusted'        '{ [ "$d" != "$SD" ] &&' '{ true &&'
m 'parents not walked'               '[ -n "$rest" ] || break' 'break'
m 'link in the path trusted'         'while :; do
    if [ -L "$d" ]; then sd_why' 'while :; do
    if false; then sd_why'
m 'dir not ours trusted'             '[ "$final" = 0 ] || [ -O "$SD" ] ||' '[ "$final" = 0 ] || true ||'
# xreview #625 r3
m 'a non-plain path used'            'sd_plain() {
  case' 'sd_plain() { return 0
  case'
m 'mkdir before the walk'            'elif ! walk 0; then nolock="$sd_why"' 'elif false; then nolock="$sd_why"'
m 'whole chain not walked after'     'walk 1 || nolock="$sd_why"' 'true || nolock="$sd_why"'
m 'an unmade dir passes the walk'    '[ -e "$d" ] || { sd_why="its directory $SD is missing or not a directory ($d cannot be made)"; return 1; }' 'true'
m 'fifo lock opened'                 'if [ -L "$L" ] || { [ -e "$L" ] && [ ! -f "$L" ]; }; then' 'if [ -L "$L" ]; then'
m 'linked lock followed'             'if [ -L "$L" ] || { [ -e "$L" ] && [ ! -f "$L" ]; }; then' 'if false; then'
m 'unlocked run measures'            '[ -z "$nolock" ] || {' 'true || {'
m 'unlocked run exits 0'             'published: $nolock (samples $STATE)" >&2; exit 75; }' 'published: $nolock (samples $STATE)" >&2; exit 0; }'
m 'unlocked run not said'             'echo "tmp-usage-check: cannot run one at a time' 'true "tmp-usage-check: cannot run one at a time'
m 'du keyed by shown name'           'f=${f#"$P"/}; kb[$f]=' 'f=${f#"$P"/}; f=${f//[[:cntrl:]]/?}; kb[$f]='
echo "perturb tmp-usage: $red red, $notred still green, $na not applied"
[ "$notred" = 0 ] && [ "$na" = 0 ]
