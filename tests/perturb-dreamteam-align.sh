#!/usr/bin/env bash
# One mutant per rule of scripts/dreamteam-align.sh; tests/test-dreamteam-align.sh must go red for each. By hand, not
# under run.sh. Each mutant must apply exactly once (else it tests nothing and the runner fails); the script is
# restored and its sha256 checked after every mutant. ONLY=<regex> runs a few.
set -uo pipefail
R="$(cd "$(dirname "$0")/.." && pwd)"; S="$R/scripts/dreamteam-align.sh"; T="$R/tests/test-dreamteam-align.sh"
orig=$(mktemp "${XDG_RUNTIME_DIR:-$HOME/.cache}/perturb-dreamteam-align.XXXXXX") || exit 1
cp -p -- "$S" "$orig"; h0=$(sha256sum < "$S")
trap 'cp -p -- "$orig" "$S"; rm -f -- "$orig"' EXIT
problems=0; n=0
mutant() {   # name, old text, new text (each must occur exactly once)
  local name=$1
  [ -n "${ONLY:-}" ] && ! [[ "$name" =~ $ONLY ]] && return
  n=$((n + 1))
  if ! OLD=$2 NEW=$3 python3 -c '
import os, sys
p = sys.argv[1]; s = open(p).read(); o, w = os.environ["OLD"], os.environ["NEW"]
if s.count(o) != 1: sys.exit(3)
open(p, "w").write(s.replace(o, w))' "$S"; then
    echo "$name: NOT APPLIED"; problems=$((problems + 1)); return
  fi
  if timeout 600 bash "$T" > /dev/null 2>&1; then echo "$name: NOT RED"; problems=$((problems + 1)); else echo "$name: RED"; fi
  cp -p -- "$orig" "$S"
  [ "$(sha256sum < "$S")" = "$h0" ] || { echo "$name: RESTORE FAILED"; exit 1; }
}
mutant "no clean check"               'if [ -n "$dirty" ]; then'                       'if false; then'
mutant "untracked files not counted"  'git status --porcelain=v1 --untracked-files=normal' 'git status --porcelain=v1 --untracked-files=no'
mutant "ahead aligned anyway"         'if [ "$ahead" != 0 ]; then'                     'if false; then'
mutant "behind read as current"       'if [ "$behind" = 0 ]; then'                     'if true; then'
mutant "no heavy lock"                'bash "$HEAVY" --wait 0 --who dreamteam-align -- bash' 'bash'
mutant "waits for the lock"           '--wait 0 --who dreamteam-align'                 '--wait 60 --who dreamteam-align'
mutant "skips not counted"            'n=$((n + 1))'                                   'n=1'
mutant "skips never reset"            "noskip() { printf '0\\n' > \"\$STATE/skips\" 2>/dev/null; }" 'noskip() { :; }'
mutant "skip threshold ignored"       'if [ "$n" -ge "$SKIPW" ] && [ "$SKIPW" -gt 0 ]; then' 'if false; then'
mutant "a failed fetch read on"       'if ! GIT_TERMINAL_PROMPT=0'                     'if false && ! GIT_TERMINAL_PROMPT=0'
mutant "align refused read as ok"     '4) say warn refused'                            '4) say ok refused'
mutant "align partial read as ok"     '5) say warn partial'                            '5) say ok partial'
mutant "branch moved read as warn"    '6) say fail moved'                              '6) say warn moved'
mutant "an unknown align exit ok"     '*) say fail error'                              '*) say ok error'
mutant "no wrapper: runs unguarded"   'say fail no-wrapper - - - - "nothing changed: the heavy-job wrapper ${HEAVY/#$HOME/\~} is missing, and this never runs unguarded"' 'locked'
mutant "a failing wrapper leaves ok"  '  say fail wrapper-failed'                      '  return 0; say fail wrapper-failed'
mutant "no stop trap"                 "trap 'noskip; say fail stopped"                 ": 'noskip; say fail stopped"
mutant "detached read on"             'say warn detached "-" "$(git rev-parse --short HEAD 2>/dev/null)" "-" "-" "nothing changed: HEAD is detached"; return $?; }' 'head_ref=refs/heads/main; }'
# round 2 (xreview #415 r1)
mutant "the align without --require-clean"  'bash "$ALIGN" --require-clean "$REPO"'     'bash "$ALIGN" "$REPO"'
mutant "an align lacking the flag called"   "grep -q -e '--require-clean' -- \"\$ALIGN\" 2>/dev/null || {" 'true || {'
mutant "no provisional fail"          'say fail running - - - - "tick started $(date +%H:%M), not finished (killed before its end?)" > /dev/null' ':'
mutant "no ExecStopPost line"         '  [ "$res" = success ] && return 0'             '  return 0'
mutant "stop-post over a published fail" '  [ "$res" = exit-code ] && [ "$code" = exited ] && [ "$status" = 2 ] && return 0' '  :'
mutant "a published fail exits 0"     '  [ "$st" = fail ] && return 2'                 '  [ "$st" = fail ] && return 0'
mutant "the locked fail overwritten"  '[ "$rc" -eq 0 ] || [ "$rc" -eq 2 ] && return "$rc"' '[ "$rc" -eq 0 ] && return 0'
mutant "a missing wrapper keeps skips" $'    noskip\n    say fail no-wrapper'       '    say fail no-wrapper'
mutant "the locked run keeps skips"   'noskip; locked;'                                'locked;'
mutant "stop-post keeps skips"        $'  noskip\n  say fail stopped - - - - "the unit ended' '  say fail stopped - - - - "the unit ended'
mutant "items written unchecked"      '"$STATE/items.tmp" && mv -f -T -- "$STATE/items.tmp" "$STATE/items.tsv"; } 2>/dev/null; then' '"$STATE/items.tmp"; mv -f -T -- "$STATE/items.tmp" "$STATE/items.tsv"; true; } 2>/dev/null; then'
mutant "items failure keeps its status" $'    st=fail\n    CHECK_LINE_ITEMS=' $'    CHECK_LINE_ITEMS='
echo "mutants: $n, problems: $problems"
[ "$problems" -eq 0 ]
