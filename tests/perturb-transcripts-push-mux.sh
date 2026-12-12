#!/usr/bin/env bash
# By hand (not under run.sh): one mutation per rule of scripts/lib/ssh-mux.sh and its use in transcripts-push.sh.
# Each mutant is a copy with ONE sed edit; it must differ from the original (an edit that did not apply tests
# nothing) and tests/test-transcripts-push-mux.sh must then go RED, by a failing assertion and not by a build error.
set -uo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
W="$(mktemp -d)"; trap 'rm -rf -- "$W"' EXIT
LIB="$ROOT/scripts/lib/ssh-mux.sh"; TPS="$ROOT/scripts/transcripts-push.sh"
n=0; dead=0
mut() {   # mut <name> <lib|tp> <sed expression>
  local name="$1" what="$2" expr="$3" lib="$LIB" tp="$TPS" out
  n=$((n+1))
  if [ "$what" = lib ]; then sed -e "$expr" "$LIB" > "$W/m.sh"; cmp -s "$LIB" "$W/m.sh" && { echo "NOT APPLIED: $name"; return; }; lib="$W/m.sh"; bash -n "$lib" || { echo "BUILD ERROR: $name"; return; }
  else sed -e "$expr" "$TPS" > "$W/tp.sh"; cmp -s "$TPS" "$W/tp.sh" && { echo "NOT APPLIED: $name"; return; }; tp="$W/tp.sh"; bash -n "$tp" || { echo "BUILD ERROR: $name"; return; }; fi
  out=$(TP="$tp" TRANSCRIPTS_MUX_LIB="$lib" bash "$ROOT/tests/test-transcripts-push-mux.sh" 2>&1); local rc=$?
  if [ "$rc" -ne 0 ] && grep -q '^FAIL:' <<< "$out"; then dead=$((dead+1)); echo "RED  $name  <- $(grep -m1 '^FAIL:' <<< "$out" | cut -c7-90)"
  else echo "GREEN (SURVIVED) $name"; fi
}
mut "clients not ControlMaster=no"        lib 's/MUX=(-o ControlMaster=no /MUX=(-o ControlMaster=auto /; s/MUXE=" -o ControlMaster=no /MUXE=" -o ControlMaster=auto /'
mut "no -O check before sharing"          lib 's/     && mux_ctl check; then/     ; then/'
mut "no timeout on control calls"         lib 's/^  "\${MUX_TIMEOUT:-timeout}" -k 2 "\${MUX_CTL_SECS:-10}" "\$SSH"/  "$SSH"/'
mut "close does not remove the dir"       lib 's/^  rm -rf -- "\$MUX_DIR"; MUX_DIR=""; MUX=(); MUXE=""/  MUX_DIR=""; MUX=(); MUXE=""/'
mut "close does not send -O exit"         lib 's/^  mux_ctl exit || true/  true/'
mut "reclaim ignores age"                 lib 's/-mmin +"\${MUX_STALE_MIN:-50}"/-mmin +0/'
mut "reclaim ignores the run.* name"      lib "s/-name 'run.\\*' //"
mut "reclaim takes a 20 min old dir"      lib 's/-mmin +"\${MUX_STALE_MIN:-50}"/-mmin +15/'
mut "namespace symlink allowed (stat follows)" lib 's/\[ ! -L "\$ns" \] \&\& //; s/stat -c %a -- "\$ns"/stat -L -c %a -- "$ns"/'
mut "namespace mode not checked"         lib 's/ \&\& \[ "\$(stat -c %a -- "\$ns" 2>\/dev\/null)" = 700 \]//'
mut "path characters not checked"         lib 's/if ! \[\[ "\$MUX_DIR\/m" =~ \^\[A-Za-z0-9\/._-\]+\$ \]\] || /if /'
mut "path length not checked"             lib 's/ || \[ "\${#MUX_DIR}" -gt 80 \]//'
mut "master without ControlPersist=no"    lib 's/-o ControlPersist=no/-o ControlPersist=10m/'
mut "master sleep too short (330 s)"      tp  's/^MUX_SLEEP_S=2760;/MUX_SLEEP_S=330;/'
mut "at_dest without the mux options"     tp  '/timeout -k 5 "\$DTO" "\$SSH"/s/ "\${MUX\[@\]+"\${MUX\[@\]}"}"//'
mut "rsync -e without the mux options"    tp  's/ConnectTimeout=15\$MUXE" --/ConnectTimeout=15" --/'
mut "probe without the mux options"       tp  '/BatchMode=yes -o ConnectTimeout=15 "\${MUX/s/ "\${MUX\[@\]+"\${MUX\[@\]}"}"//; /-- "\$rhost" test/!b'
mut "EXIT trap replaced, not combined"    tp  "s/; mux_close' EXIT/' EXIT/"
mut "local destination opens a master"    tp  's/^  \/\*)$/  \/*) BOX=x; mux_open "$XDG_RUNTIME_DIR" || true/'
echo "----"; echo "mutants: $n, red: $dead"
[ "$dead" -eq "$n" ]
