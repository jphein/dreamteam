#!/usr/bin/env bash
# One mutant per rule of scripts/transcript-archive.sh; tests/test-transcript-archive.sh must go red for each. By hand, not under run.sh,
# and NOT through heavy-run: a small suite on its own temp dirs.
# Each test run is bounded by MUTANT_TIMEOUT (default 60 s); a hang there counts as RED (killed).
# Each mutant must apply exactly once (else it tests nothing and the runner fails); the script is restored and its
# sha256 checked after every mutant. ONLY=<regex> runs a few.
set -uo pipefail
R="$(cd "$(dirname "$0")/.." && pwd)"; S="$R/scripts/transcript-archive.sh"; T="$R/tests/test-transcript-archive.sh"
orig=$(mktemp "${XDG_RUNTIME_DIR:-$HOME/.cache}/perturb-transcript-archive.XXXXXX") || exit 1
cp -p -- "$S" "$orig"; h0=$(sha256sum < "$S")
PT=$(mktemp -d "${XDG_RUNTIME_DIR:-$HOME/.cache}/perturb-transcript-archive.d.XXXXXX") || exit 1
trap 'cp -p -- "$orig" "$S"; rm -f -- "$orig"; rm -rf -- "$PT"' EXIT
# Every test run gets a hard bound (Sen 2026-12-15: a mutant that hangs the test counts as killed, never as hung).
# timeout signals the whole process group; the test's own temp dir lives under $PT, which is emptied after each run
# because a killed test never reaches its EXIT trap.
TMO=${MUTANT_TIMEOUT:-120}
runtest() {   # 0 green, 1 red, 124 killed at the bound
  local rc
  mkdir -p -- "$PT/x"
  TMPDIR="$PT/x" XDG_RUNTIME_DIR="$PT/x" timeout -k 5 "$TMO" bash "$T" > /dev/null 2>&1; rc=$?
  rm -rf -- "$PT/x"
  case $rc in 0) return 0 ;; 124|137) return 124 ;; *) return 1 ;; esac
}
# positive control: the unmutated script passes, inside the same bound, or no RED below means anything
t0=$SECONDS; runtest; rc=$?
[ $rc -eq 0 ] || { echo "CONTROL: the unmutated test is not green (rc $rc) within ${TMO}s"; exit 1; }
echo "control: unmutated test green in $((SECONDS - t0))s (bound ${TMO}s)"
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
  runtest; case $? in
    0) echo "$name: NOT RED"; problems=$((problems + 1)) ;;
    124) echo "$name: RED (hung; killed at ${TMO}s)" ;;
    *) echo "$name: RED" ;;
  esac
  cp -p -- "$orig" "$S"
  [ "$(sha256sum < "$S")" = "$h0" ] || { echo "$name: RESTORE FAILED"; exit 1; }
}
mutant "dry run is not the default"   'REAL=0

usage()'                                            'REAL=1

usage()'
mutant "size floor ignored"           '-size +"$((MINB - 1))"c'                       '-size +0c'
mutant "another host's file moves"    '[ -n "${OWN[$rel]:-}" ] ||'                    'true ||'
mutant "origin error reads as mine"   '      *) origin_ok=0 ;;'                        '      *) while IFS= read -r -d "" rec; do OWN["${rec#* }"]=1; done < "$cands" ;;'
mutant "registry failure ignored"     '[ "$reg_ok" = 0 ] || { keep'                   'true || { keep'
mutant "sessions file not read"       '&& [ -d "$PROC/$pid" ] && printf'              '&& false && printf'
mutant "dead pid still protects"      '[ -n "$sid" ] && [ -d "$PROC/$pid" ]'          '[ -n "$sid" ]'
mutant "lead.session not read"        '[ -f "$LEADF" ] && grep'                       'false && grep'
mutant "registry not read"            'print "lane " $1 "\t" $4'                       'next'
mutant "quiet window ignored"         '[ $((now - m0)) -ge "$QUIET" ] ||'             'true ||'
mutant "open holder ignored"          'h=$(holder "$f"); [ -z "$h" ] || { keep'       'h=""; [ -z "$h" ] || { keep'
mutant "palace failure moves"         'if ! pr=$(palace "$f" 2>&1); then keep "$f" "palace: $pr: not proven mined"; continue; fi' 'pr=$(palace "$f" 2>&1) || pr="1 0"'
mutant "0 drawers moves"              '[ "$drw" -gt 0 ] ||'                           '[ "$drw" -ge 0 ] ||'
mutant "lag ignored"                  '[ "$lag" -le "$MAXLAG" ] ||'                   'true ||'
mutant "no key still asks"            '[ -n "$KEY" ] || { echo "no palace key in $PENV" >&2; return 1; }' ':'
mutant "free space ignored"           '[ "$fk" -ge $(( (s0 + 1023) / 1024 + MINFREE * 1048576 )) ] ||' 'true ||'
mutant "clash overwritten"            'if [ "$ex" != none ] && [ "${ex%%$'"'"'\n'"'"'*}" != "$lsha" ]; then keep' 'if false; then keep'
mutant "copy not proven"              'if [ "${got%%$'"'"'\n'"'"'*}" != "$lsha" ] || [ "${got#*$'"'"'\n'"'"'}" != "$s0" ]; then' 'if false; then'
mutant "source change not seen"       'if [ "$s1" != "$s0" ] || [ "$m1" != "$m0" ] || [ "$(sha256sum < "$f" | cut -d'"'"' '"'"' -f1)" != "$lsha" ]; then' 'if false; then'
mutant "no marker"                    '> "$tmk" \
    && mv -f -- "$tmk" "$mk"'                                                              '> /dev/null'
mutant "source not removed"           'mv -n -T -- "$f" "$aside" 2>/dev/null && [ -f "$aside" ] && [ ! -e "$f" ]' 'cp -p -- "$f" "$aside" 2>/dev/null && [ -f "$aside" ]'
mutant "dry run moves"                'if [ "$REAL" = 0 ]; then say "would archive' 'if false; then say "would archive'
mutant "remote not over ssh"          'if [ -n "$RHOST" ]; then timeout -k 5 "$DTO" "${SSH[@]}" -n "$RHOST" "$1" < /dev/null' 'if false; then :'
mutant "unknown flag accepted"        '*) usage;; esac; done'                         '*) shift;; esac; done'
mutant "no destination still runs"     '[ -n "$DEST" ] || { echo "transcript-archive: no archive destination' 'true || { echo "transcript-archive: no archive destination'
# Retired 2026-12-22 (Flow cbec3d5d), equivalent: "the list shares stdin" ('done 3< "$cands"' → '... 0<&3'). Its only
# detector was curl reading the loop's stdin; curl now reads its config from a printf pipe (-K -) and ssh runs -n with
# </dev/null, so no reader in the loop sees stdin. The list stays on fd 3 for any reader added later.
mutant "strict origin rule"            '$ORIGIN_CMD --last-writer --src'                '$ORIGIN_CMD --src'
mutant "ssh may read stdin"            '"${SSH[@]}" -n "$RHOST" "$1" < /dev/null'      '"${SSH[@]}" "$RHOST" "$1"'
mutant "the key back in argv"          '--max-time 30 -K - --data-urlencode'          '--max-time 30 -K - -H "X-API-Key: $KEY" --data-urlencode'
mutant "the key not escaped"           'kq=${KEY//\\/\\\\}; kq=${kq//\"/\\\"}'        'kq=$KEY'
mutant "a control character passes"    '[[ "$KEY" != *[[:cntrl:]]* ]] ||'             'true ||'
mutant "the escape order swapped"      'kq=${KEY//\\/\\\\}; kq=${kq//\"/\\\"}'        'kq=${KEY//\"/\\\"}; kq=${kq//\\/\\\\}'
mutant "a NUL passes"                  '  [ "$KEY_NUL" = 0 ] || {' '  true || {'
mutant "the key read through \$( )"     "  if IFS= read -r -d '' KEY < <(sed -n 's/^PALACE_API_KEY=//p' \"\$PENV\" 2>/dev/null | head -n 1); then KEY_NUL=1; fi" "  KEY=\$(sed -n 's/^PALACE_API_KEY=//p' \"\$PENV\" 2>/dev/null | head -n 1)"
mutant "the key read twice"            "  KEY=\${KEY%\$'\\n'}" "  KEY=\$(sed -n 's/^PALACE_API_KEY=//p' \"\$PENV\" 2>/dev/null | head -n 1 | tr -d '\\000')"
mutant "allexport left on"             'set +a +x; unset KEY kq'                       'set +x; unset KEY kq'
mutant "xtrace left on"                'set +a +x; unset KEY kq'                       'set +a; unset KEY kq'
mutant "an inherited export kept"      'set +a +x; unset KEY kq'                       'set +a +x'
mutant "an inherited kq kept"          'set +a +x; unset KEY kq'                       'set +a +x; unset KEY'
mutant "the default curlrc is read"    '| curl -q -s -f -G'                            '| curl -s -f -G'
# the removal (Flow fa909e8d): renamed aside, re-verified, only then unlinked; a mismatch puts it back and drops the marker
mutant "the sha256 not re-read aside"   '[ "$(sha256sum < "$aside" | cut -d'"'"' '"'"' -f1)" != "$lsha" ]; then' 'false; then'
mutant "a changed source is not put back" 'if mv -n -T -- "$aside" "$f" 2>/dev/null && [ ! -e "$aside" ]; then' 'if true; then'
mutant "the marker stays on a mismatch"  '  if [ -n "$h" ] || [ "$s2" != "$s0" ] || [ "$m2" != "$m0" ] || [ "$(sha256sum < "$aside" | cut -d'"'"' '"'"' -f1)" != "$lsha" ]; then
    rm -f -- "$mk"' '  if [ -n "$h" ] || [ "$s2" != "$s0" ] || [ "$m2" != "$m0" ] || [ "$(sha256sum < "$aside" | cut -d'"'"' '"'"' -f1)" != "$lsha" ]; then
    :'
mutant "the aside copy is left behind"   '  rm -f -- "$aside" || { say "FAILED $f: copied and marked' '  : || { say "FAILED $f: copied and marked'
echo "mutants: $n, problems: $problems"
[ "$problems" -eq 0 ] && echo "ALL MUTANTS RED" || echo "SOME MUTANTS NOT RED"
[ "$problems" -eq 0 ]
