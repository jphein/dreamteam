#!/usr/bin/env bash
# By hand (not under run.sh): one mutation per rule of transcripts-push.sh's append mode (TRANSCRIPTS_APPEND=1) and its
# verify cycle. Each mutant is a COPY with one literal replacement (python, first occurrence); a replacement whose text is
# not found is NOT APPLIED and fails the run (it tests nothing), as does one that does not parse; the suite
# tests/test-transcripts-push-append.sh must then go RED by a failing assertion. An unchanged copy runs first as the
# control and must stay GREEN (the copy's location is not what turns mutants red).
set -uo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
W="$(mktemp -d)"; trap 'rm -rf -- "$W"' EXIT
TPS="$ROOT/scripts/transcripts-push.sh"
n=0; dead=0; bad=0
cp -- "$TPS" "$W/tp.sh"
if TP="$W/tp.sh" bash "$ROOT/tests/test-transcripts-push-append.sh" >/dev/null 2>&1; then echo "CONTROL GREEN: the unchanged copy passes"
else echo "CONTROL RED: the unchanged copy fails; no mutant result means anything"; exit 1; fi
mut() {   # mut <name> <old text> <new text> [<old text 2> <new text 2>]
  local name="$1" out rc; shift
  [ -z "${ONLY:-}" ] || [[ "$name" =~ $ONLY ]] || return 0
  n=$((n+1))
  if ! python3 -I - "$TPS" "$W/tp.sh" "$@" <<'PY'
import sys
src, dst, pairs = sys.argv[1], sys.argv[2], sys.argv[3:]
s = open(src).read()
for o, nw in zip(pairs[0::2], pairs[1::2]):
    if o not in s: sys.exit(1)
    s = s.replace(o, nw, 1)
open(dst, 'w').write(s)
PY
  then echo "NOT APPLIED: $name"; bad=$((bad+1)); return; fi
  bash -n "$W/tp.sh" || { echo "BUILD ERROR: $name"; bad=$((bad+1)); return; }
  out=$(TP="$W/tp.sh" bash "$ROOT/tests/test-transcripts-push-append.sh" 2>&1); rc=$?
  if [ "$rc" -ne 0 ] && grep -q '^FAIL:' <<< "$out"; then dead=$((dead+1)); echo "RED  $name  <- $(grep -m1 '^FAIL:' <<< "$out" | cut -c7-100)"
  else echo "GREEN (SURVIVED) $name"; fi
}
# --- append passes ---
mut "A1 append mode copies whole (old flags)" 'then CPFLAGS=(--append); else' 'then CPFLAGS=(--partial-dir="$PDIR" --no-whole-file); else'
mut "A2 cap not lifted" 'DEFMAX=999999;' 'DEFMAX=300;'
mut "A3 quiet period not lifted" 'DEFQUIET=0; }' 'DEFQUIET=120; }'
mut "A4 any mode value accepted" 'case "$APPEND" in 0|1) ;;' 'case "$APPEND" in *) ;;'
mut "A5 partial dir made by an append pass" 'if [ "$APPEND" = 0 ]; then   # a verify chunk' 'if true; then   # a verify chunk'
mut "A6 a given cap ignored" 'MAXMB="${TRANSCRIPTS_MAX_MB:-$DEFMAX}"' 'MAXMB="$DEFMAX"'
mut "A7 a given quiet period ignored" 'QUIET="${TRANSCRIPTS_QUIET_S:-$DEFQUIET}"' 'QUIET="$DEFQUIET"'
mut "A8 append mode on by default" 'APPEND="${TRANSCRIPTS_APPEND-0}"' 'APPEND="${TRANSCRIPTS_APPEND-1}"'
mut "A9 --append-verify (resends in place)" 'CPFLAGS=(--append);' 'CPFLAGS=(--append-verify);'
mut "A10 an empty mode value accepted as 0" 'APPEND="${TRANSCRIPTS_APPEND-0}"' 'APPEND="${TRANSCRIPTS_APPEND:-0}"'
# --- the verify cycle ---
mut "A11 never a cycle" 'if [ "$APPEND" = 1 ] && [ "$VERIFYH" -gt 0 ]; then' 'if false; then'
mut "A12 a chunk without --checksum" 'rsync -a --no-owner --no-group --checksum --partial-dir' 'rsync -a --no-owner --no-group --partial-dir'
mut "A13 a failed chunk moves the cursor" 'file(s), checked again next pass"; return' 'file(s), checked again next pass"'
mut "A14 exit 24 retried forever" '      0|24) clear_retry;' '      0) clear_retry;'
mut "A15 a cycle pass stops the appends" 'if [ "$APPEND" = 1 ]; then CPFLAGS=(--append);' 'if [ "$APPEND" = 1 ] && [ "$VERIFY" = 0 ]; then CPFLAGS=(--append);'
mut "A16 the stamp age ignored (a cycle every pass)" ' || [ -n "$(find "$VSTAMP" -maxdepth 0 -mmin +$(( VERIFYH * 60 )) 2>/dev/null)" ]; then VERIFY=1; fi' ' || true; then VERIFY=1; fi'
mut "A17 an old stamp never due" ' || [ -n "$(find "$VSTAMP" -maxdepth 0 -mmin +$(( VERIFYH * 60 )) 2>/dev/null)" ]; then VERIFY=1; fi' '; then VERIFY=1; fi'
mut "A18 state symlinks followed" 'plainstate() { [ -f "$1" ] && [ ! -L "$1" ]; }' 'plainstate() { [ -f "$1" ]; }' 'mv -fT -- "$t" "$1" 2>/dev/null' 'cat -- "$t" > "$1"'
mut "A19 VERIFY_H not checked" '[[ "$VERIFYH" =~ ^(0|[1-9][0-9]{0,3})$ ]] ||' 'true ||'
mut "A20 the chunk size ignored (one chunk)" '{ [ "$taken" -gt 0 ] && [ $(( vb + sz )) -gt $(( VCHUNK * 1048576 )) ]; }' 'false'
mut "A21 a leading zero accepted in VERIFY_H" '=~ ^(0|[1-9][0-9]{0,3})$ ]]' '=~ ^[0-9]{1,4}$ ]]'
mut "A22 the cursor ignored (always from the top)" '    if [ -n "$cur" ] && ! [[ "$p" > "$cur" ]]; then continue; fi' '    :'
mut "A23 the chunks not in name order" 'LC_ALL=C sort -z -t " " -k2 "$list"' 'sort -z -rn "$list"'
mut "A24 a stamp write failure is silent" 'publish_state "$VSTAMP" "" || VWARN=' 'publish_state "$VSTAMP" "" || true || VWARN='
mut "A25 a complete cycle keeps its cursor" '    rm -f -- "$VCUR" 2>/dev/null' '    :'
mut "A26 CHUNK_MB not checked" '[[ "$VCHUNK" =~ ^(0|[1-9][0-9]{0,5})$ ]] ||' 'true ||'
mut "A27 a verify warning reads ok" ' || [ -n "$SWBAD" ] || [ -n "$VWARN" ]; then' ' || [ -n "$SWBAD" ]; then'
# --- round 5 (xreview r4) ---
mut "A28 no time bound on a chunk" 'timeout -k 10 "$VCHUNKS" rsync -a' 'rsync -a'
mut "A29 a failing chunk retried forever" '          if [ "$retry" != "$firstp" ]; then' '          if true; then'
mut "A30 a failing chunk passed over at once" '          if [ "$retry" != "$firstp" ]; then' '          if false; then'
mut "A31 the chunk's partial dir made before the appends" 'if [ "$APPEND" = 0 ]; then   # a verify chunk' 'if [ "$APPEND" = 0 ] || [ "$VERIFY" = 1 ]; then   # a verify chunk'
mut "A32 any append failure skips the chunk" '    10|12|30|35|255) VWARN=' '    *) VWARN='
mut "A33 a chunk runs with the destination out of reach" '    10|12|30|35|255) VWARN=' '    99999) VWARN='
mut "A34 the chunk list's sort result ignored" 'if ! LC_ALL=C sort -z -t " " -k2 "$list" > "$sorted" 2>/dev/null || [' 'if ! { LC_ALL=C sort -z -t " " -k2 "$list" > "$sorted" 2>/dev/null; true; } && ['
mut "A35 a cursor that stays is not said" '    if [ -e "$VCUR" ] || [ -L "$VCUR" ]; then VWARN=' '    if false; then VWARN='
mut "A36 CHUNK_S not checked" '[[ "$VCHUNKS" =~ ^[1-9][0-9]{0,3}$ ]] ||' 'true ||'
mut "A37 an unwritten retry marker still means a retry" '            if publish_state "$VRETRY" "$firstp"; then' '            if publish_state "$VRETRY" "$firstp" || true; then'
mut "A38 a stale marker survives the cycle's completion" '    [ ! -e "$VRETRY" ] && [ ! -L "$VRETRY" ] || clear_retry' '    true'
mut "A39 a marker that stays is not said" '  if [ -e "$VRETRY" ] || [ -L "$VRETRY" ]; then VWARN=' '  if false; then VWARN='
echo "----"; echo "mutants: $n, red: $dead, not applied or not built: $bad"
[ "$dead" -eq "$n" ] && [ "$bad" -eq 0 ]
