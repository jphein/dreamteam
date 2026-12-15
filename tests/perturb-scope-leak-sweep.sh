#!/usr/bin/env bash
# One mutant per rule of scripts/scope-leak-sweep.sh (tests/test-scope-leak-sweep.sh must go red) and of the cce39c2
# guard (tests/test-lifecycle.sh must go red). By hand, not under run.sh. Each mutant must apply exactly once (else it
# tests nothing and the runner fails); the file is restored and its sha256 checked after every mutant. ONLY=<regex>.
set -uo pipefail
R="$(cd "$(dirname "$0")/.." && pwd)"
problems=0; n=0
mutant() {   # name, file (repo-relative), suite (repo-relative), old, new
  local name=$1 f="$R/$2" t="$R/$3" orig h0
  [ -n "${ONLY:-}" ] && ! [[ "$name" =~ $ONLY ]] && return
  n=$((n + 1))
  orig=$(mktemp "${XDG_RUNTIME_DIR:-$HOME/.cache}/perturb-sls.XXXXXX") || exit 1
  cp -p -- "$f" "$orig"; h0=$(sha256sum < "$f")
  if ! OLD=$4 NEW=$5 python3 -c '
import os, sys
p = sys.argv[1]; s = open(p).read(); o, w = os.environ["OLD"], os.environ["NEW"]
if s.count(o) != 1: sys.exit(3)
open(p, "w").write(s.replace(o, w))' "$f"; then
    echo "$name: NOT APPLIED"; problems=$((problems + 1)); rm -f -- "$orig"; return
  fi
  if bash "$t" > /dev/null 2>&1; then echo "$name: NOT RED"; problems=$((problems + 1)); else echo "$name: RED"; fi
  cp -p -- "$orig" "$f"; rm -f -- "$orig"
  [ "$(sha256sum < "$f")" = "$h0" ] || { echo "$name: RESTORE FAILED"; exit 1; }
}
SW=scripts/scope-leak-sweep.sh; TS=tests/test-scope-leak-sweep.sh
mutant "(a) any process count"     $SW $TS '[ "${#pids[@]}" -eq 1 ] ||'                 'true ||'
mutant "(a) any command"           $SW $TS '*) echo "KEEP (a) not a lone sleep infinity: $(clean "$cmd")"; return ;; esac' '*) ;; esac'
mutant "(b) no age bound"          $SW $TS '[ "$age" -gt "$MIN" ] ||'                    'true ||'
mutant "(b) --min-age ignored"     $SW $TS '--min-age) [ $# -ge 2 ] || usage; MIN=$2; shift 2 ;;' '--min-age) [ $# -ge 2 ] || usage; shift 2 ;;'
mutant "(b) age from the wrong field" $SW $TS '-v s="${f[19]}"'                      '-v s="${f[18]}"'
mutant "(c) others never seen"     $SW $TS 'case "$qc" in "$c"|"$c"/*) others="$others $qp" ;; esac' ':'
mutant "(c) prefix match"          $SW $TS 'case "$qc" in "$c"|"$c"/*)'                  'case "$qc" in "$c"*)'
mutant "(c) deleted suffix kept"   $SW $TS 'qc=$(readlink "$q/cwd" 2>/dev/null) || continue; qc=${qc% (deleted)}' 'qc=$(readlink "$q/cwd" 2>/dev/null) || continue'
mutant "(c) wide cwd judged"       $SW $TS 'case "$c" in ""|/|"$HOME"|"$HOME/") echo' 'case "$c" in "") echo'
mutant "list-only stops"           $SW $TS 'if [ $STOP -eq 0 ]; then echo'                'if false; then echo'
mutant "no re-judge before stop"   $SW $TS 'v2=$(judge "$u")   # again'                  'v2=$v   # again'
mutant "refused stop is ok"        $SW $TS 'else echo "FAILED $(clean "$u"): stop refused"; rc=1; fi ;;' 'else echo "FAILED $(clean "$u"): stop refused"; fi ;;'
mutant "every scope judged"        $SW $TS 'case "$u" in dreamteam-*.scope) ;; *) continue ;; esac' ':'
mutant "usage accepts junk"        $SW $TS '[[ "$MIN" =~ ^[0-9]{1,8}$ ]] || usage'     ':'
SA=scripts/spawn-accounting.sh; TL=tests/test-lifecycle.sh
mutant "cce39c2 guard removed"     $SA $TL '[ -n "${DREAMTEAM_TEST:-}" ] || bash "$ROOT/scripts/scope-attach.sh"' 'bash "$ROOT/scripts/scope-attach.sh"'
mutant "cce39c2 stub off PATH"     $TL $TL 'export PATH="$TMP/sr-bin:$PATH"'              ':'
mutant "cce39c2 stub records nothing" $TL $TL '>> "$TMP/systemd-run.calls"'                 '> /dev/null'
echo "$n mutants, problems=$problems"
[ $problems -eq 0 ]
