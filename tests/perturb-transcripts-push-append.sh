#!/usr/bin/env bash
# By hand (not under run.sh): one mutation per rule of transcripts-push.sh's append mode (TRANSCRIPTS_APPEND=1).
# Each mutant is a copy with ONE sed edit; it must differ from the original (an edit that did not apply tests
# nothing) and tests/test-transcripts-push-append.sh must then go RED, by a failing assertion and not a build error.
# An unchanged copy runs first as the control: it must stay GREEN (the copy's location is not what turns mutants red).
set -uo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
W="$(mktemp -d)"; trap 'rm -rf -- "$W"' EXIT
TPS="$ROOT/scripts/transcripts-push.sh"
n=0; dead=0; bad=0
cp -- "$TPS" "$W/tp.sh"
if TP="$W/tp.sh" bash "$ROOT/tests/test-transcripts-push-append.sh" >/dev/null 2>&1; then echo "CONTROL GREEN: the unchanged copy passes"
else echo "CONTROL RED: the unchanged copy fails; no mutant result means anything"; exit 1; fi
mut() {   # mut <name> <sed expression>
  local name="$1" expr="$2" out rc
  [ -z "${ONLY:-}" ] || [[ "$name" =~ $ONLY ]] || return 0
  n=$((n+1))
  sed -e "$expr" "$TPS" > "$W/tp.sh"; cmp -s "$TPS" "$W/tp.sh" && { echo "NOT APPLIED: $name"; bad=$((bad+1)); return; }
  bash -n "$W/tp.sh" || { echo "BUILD ERROR: $name"; bad=$((bad+1)); return; }
  out=$(TP="$W/tp.sh" bash "$ROOT/tests/test-transcripts-push-append.sh" 2>&1); rc=$?
  if [ "$rc" -ne 0 ] && grep -q '^FAIL:' <<< "$out"; then dead=$((dead+1)); echo "RED  $name  <- $(grep -m1 '^FAIL:' <<< "$out" | cut -c7-100)"
  else echo "GREEN (SURVIVED) $name"; fi
}
mut "A1 append mode copies whole (old flags)"   's/^  CPFLAGS=(--append)$/  CPFLAGS=(--partial-dir="$PDIR" --no-whole-file)/'
mut "A2 cap not lifted"                         's/DEFMAX=999999;/DEFMAX=300;/'
mut "A3 quiet period not lifted"                's/DEFQUIET=0; }/DEFQUIET=120; }/'
mut "A4 any mode value accepted"                's/^case "\$APPEND" in 0|1) ;;/case "$APPEND" in *) ;;/'
mut "A5 partial dir made in append mode"        's/^if \[ "\$APPEND" = 1 \] \&\& \[ "\$VERIFY" = 0 \]; then$/at_dest mkdir -p -- "$PDIR" >\/dev\/null 2>\&1; if [ "$APPEND" = 1 ] \&\& [ "$VERIFY" = 0 ]; then/'
mut "A6 a given cap ignored"                    's/^MAXMB="\${TRANSCRIPTS_MAX_MB:-\$DEFMAX}"/MAXMB="$DEFMAX"/'
mut "A7 a given quiet period ignored"           's/^QUIET="\${TRANSCRIPTS_QUIET_S:-\$DEFQUIET}"/QUIET="$DEFQUIET"/'
mut "A8 append mode on by default"              's/^APPEND="\${TRANSCRIPTS_APPEND-0}"/APPEND="${TRANSCRIPTS_APPEND-1}"/'
mut "A9 --append-verify (resends in place)"     's/^  CPFLAGS=(--append)$/  CPFLAGS=(--append-verify)/'
mut "A10 an empty mode value accepted as 0"       's/^APPEND="\${TRANSCRIPTS_APPEND-0}"/APPEND="${TRANSCRIPTS_APPEND:-0}"/'
mut "A11 never a verify pass"                     's/^if \[ "\$APPEND" = 1 \] \&\& \[ "\$VERIFYH" -gt 0 \]; then$/if false; then/'
mut "A12 the verify pass without --checksum"      's/^  \[ "\$VERIFY" = 0 \] || CPFLAGS+=(--checksum)$/  :/'
mut "A13 the verify pass appends (no repair)"     's/^if \[ "\$APPEND" = 1 \] \&\& \[ "\$VERIFY" = 0 \]; then$/if [ "$APPEND" = 1 ]; then/'
mut "A14 a failed verify pass renews the stamp"   's/^  if \[ "\$rc" -eq 0 \] \&\& \[ "\$left" -eq 0 \]/  if true \&\& [ "$left" -eq 0 ]/'
mut "A15 a file over the cap keeps the verify pass due" 's/^  if \[ "\$rc" -eq 0 \] \&\& \[ "\$left" -eq 0 \] \\$/  if [ "$rc" -eq 0 ] \&\& [ "$left" -eq 0 ] \&\& [ "$nover" -eq 0 ] \\/'
mut "A16 the stamp age ignored (verify every pass)" 's/ || \[ -n "\$(find "\$VSTAMP" -maxdepth 0 -mmin +\$(( VERIFYH \* 60 )) 2>\/dev\/null)" \]; then VERIFY=1; fi/ || true; then VERIFY=1; fi/'
mut "A17 an old stamp never due"                  's/ || \[ -n "\$(find "\$VSTAMP" -maxdepth 0 -mmin +\$(( VERIFYH \* 60 )) 2>\/dev\/null)" \]; then VERIFY=1; fi/; then VERIFY=1; fi/'
mut "A18 a symlinked stamp followed"              's/^  if ! { \[ -f "\$VSTAMP" \] \&\& \[ ! -L "\$VSTAMP" \]; }/  if ! [ -f "$VSTAMP" ]/; s/mv -fT -- "\$vt" "\$VSTAMP"/cat -- "$vt" > "$VSTAMP"/'
mut "A19 VERIFY_H not checked"                    's/^\[\[ "\$VERIFYH" =~ \^(0|\[1-9\]\[0-9\]{0,3})\$ \]\] ||/true ||/'
mut "A20 the verify pass is batched"              's/^    \[ "\$VERIFY" = 1 \] || \[ "\$bsz"/    [ "$bsz"/'
mut "A21 a leading zero accepted in VERIFY_H"     's/=~ \^(0|\[1-9\]\[0-9\]{0,3})\$ \]\]/=~ ^[0-9]{1,4}$ ]]/'
echo "----"; echo "mutants: $n, red: $dead, not applied or not built: $bad"
[ "$dead" -eq "$n" ] && [ "$bad" -eq 0 ]
