#!/usr/bin/env bash
# By hand (not under run.sh): one mutation per rule of scripts/lib/ssh-mux.sh and its use in transcripts-push.sh.
# Each mutant is a copy with ONE sed edit; it must differ from the original (an edit that did not apply tests
# nothing) and tests/test-transcripts-push-mux.sh must then go RED, by a failing assertion and not by a build error.
set -uo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
W="$(mktemp -d)"; trap 'rm -rf -- "$W"' EXIT
LIB="$ROOT/scripts/lib/ssh-mux.sh"; TPS="$ROOT/scripts/transcripts-push.sh"
n=0; dead=0; bad=0   # bad: a mutant that did not apply or did not build tests nothing: it fails the run
mut() {   # mut <name> <lib|tp> <sed expression>
  local name="$1" what="$2" expr="$3" lib="$LIB" tp="$TPS" out
  [ -z "${ONLY:-}" ] || [[ "$name" =~ $ONLY ]] || return 0   # ONLY=<regex of mutant names>: run a few
  n=$((n+1))
  if [ "$what" = lib ]; then sed -e "$expr" "$LIB" > "$W/m.sh"; cmp -s "$LIB" "$W/m.sh" && { echo "NOT APPLIED: $name"; bad=$((bad+1)); return; }; lib="$W/m.sh"; bash -n "$lib" || { echo "BUILD ERROR: $name"; bad=$((bad+1)); return; }
  else sed -e "$expr" "$TPS" > "$W/tp.sh"; cmp -s "$TPS" "$W/tp.sh" && { echo "NOT APPLIED: $name"; bad=$((bad+1)); return; }; tp="$W/tp.sh"; bash -n "$tp" || { echo "BUILD ERROR: $name"; bad=$((bad+1)); return; }; fi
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
mut "namespace symlink allowed (stat follows)" lib 's/\[ ! -L "\$ns" \] \&\& //; s/stat -c %a -- "\$ns"/stat -L -c %a -- "$ns"/; s/ || \[ "\$rd" != "\$ns\/\${MUX_DIR##\*\/}" \]//'   # the realpath-inside check overlaps: off as well
mut "namespace mode not checked"         lib 's/ \&\& \[ "\$(stat -c %a -- "\$ns" 2>\/dev\/null)" = 700 \]//'
mut "path characters not checked"         lib 's/\[\[ "\$ns\/run.XXXXXX\/m" =~ \^\[A-Za-z0-9\/._-\]+\$ \]\] \&\& //'
mut "path length not checked"             lib 's/ \&\& \[ \$(( \${#ns} + 11 )) -le 80 \]//'
mut "master without ControlPersist=no"    lib 's/-o ControlPersist=no/-o ControlPersist=10m/'
mut "master sleep too short (330 s)"      tp  's/^MUX_SLEEP_S=2760;/MUX_SLEEP_S=330;/'
mut "rssh never uses the mux"             tp  's/^  if \[ "\${#MUX\[@\]}" -gt 0 \]; then$/  if false; then/'
mut "rsync -e without the mux options"    tp  's/ConnectTimeout=15\$MUXE" --/ConnectTimeout=15" --/'
mut "mux not dropped after a failed client" tp  's/124|137|255) MUX=(); MUXE=""/124|137|255) :/'
mut "EXIT trap replaced, not combined"    tp  "s/; mux_close' EXIT/' EXIT/"
mut "local destination opens a master"    tp  's/^  \/\*)$/  \/*) BOX=x; mux_open "$XDG_RUNTIME_DIR" || true/'
mut "mux client without an outer timeout"   tp  's/out=\$(timeout -k 2 "\$mc" "\$SSH"/out=$("$SSH"/'
mut "no retry without the mux"              tp  's/^    case "\$rc" in 124|137|255)/    case "$rc" in 99)/'
mut "rsync batch not retried"               tp  's/\[ "\$attempt" = 1 \] \&\& /[ "$attempt" = 9 ] \&\& /'
mut "budget on the raw clock"               tp  's/ \] || \[ \$(( now - MUXSPENT )) -ge "\$BUDGET" \]/ ] || [ "$now" -ge "$BUDGET" ]/'
mut "setup time not taken off the clock"    tp  's/then MUXSPENT=\$(( mx1 - mx0 )); else/then MUXSPENT=0; else/'
# xreview r1 of PR 621: a nonzero clock origin (finding 4) and the seam failing closed (findings 1-2)
mut "setup start not subtracted"            tp  's/then MUXSPENT=\$(( mx1 - mx0 )); else/then MUXSPENT=$(( mx1 )); else/'
mut "a failed reading leaves the budget open" tp 's/ || \[ -z "\$now" \] || / || /'
mut "a failed clock exit ignored"           tp  's/ | timeout -k 1 "\$cs" cat) || return 1$/ | timeout -k 1 "$cs" cat)/'
# xreview r2 of PR 621: a clock child holding the output pipe (finding 1), a failed setup reading latched (finding 2)
mut "clock output read without a bound"    tp  's/ | timeout -k 1 "\$cs" cat) || return 1$/) || return 1/'
mut "the clock inherits the lock fd"       tp  's/ 2>\/dev\/null 9>&- | / 2>\/dev\/null | /'
mut "a failed setup reading not latched"   tp  's/ else MUXSPENT=0; CLOCKBAD=1; fi$/ else MUXSPENT=0; fi/'
mut "the latch not consulted"              tp  's/    if \[ "\$CLOCKBAD" = 1 \] || /    if /'
mut "no whole-number check"                 tp  's/^  \[\[ "\$v" =~ \^\[0-9\]{1,12}\$ \]\] || return 1$/  :/'
mut "no clock timeout"                      tp  's/v=\$(timeout -k 1 "\$cs" "\$TRANSCRIPTS_CLOCK_CMD"/v=$("$TRANSCRIPTS_CLOCK_CMD"/'
mut "pass clock ignores its seam"           tp  's/^  if \[ -z "\${TRANSCRIPTS_CLOCK_CMD:-}" \]; then printf/  if true; then printf/'
mut "seam clock always used"                tp  's/then printf .%s\\n. "\$SECONDS"; return 0; fi$/then echo 0; return 0; fi/'
# xreview r3 of PR 621 #5 (Flow 29e1b87e): an exported empty seam is unset, not a command
mut "an empty seam taken as set"        tp  's/^  if \[ -z "\${TRANSCRIPTS_CLOCK_CMD:-}" \]; then printf/  if [ -z "${TRANSCRIPTS_CLOCK_CMD+x}" ]; then printf/'
mut "others-writable ancestor accepted"     lib 's/8#022 )) -ne 0/8#000 )) -ne 0/'
mut "sticky ancestor of any owner accepted" lib 's/ \&\& \[ "\$o" = 0 \]; } || return 1/; } || return 1/'
mut "symlinked base component accepted"     lib 's/^  \[ "\$(realpath -e -- "\$p" 2>\/dev\/null)" = "\$p" \] || return 1/  true/; s/ || \[ "\$rd" != "\$ns\/\${MUX_DIR##\*\/}" \]//; s/ || ! mux_trusted "\$base"//; s/stat -c .%u %a. -- "\$d"/stat -L -c "%u %a" -- "$d"/'   # the other layers overlap (a symlink is mode 777 to lstat): off as well
mut "namespace identity not compared"       lib 's/if \[ "\$(stat -c %d:%i -- "\$ns" 2>\/dev\/null)" != "\$id1" \] || /if false || /; s/ || \[ "\$rd" != "\$ns\/\${MUX_DIR##\*\/}" \]//'   # the realpath-inside check overlaps: off as well
mut "failed attempt's partial output emitted"  tp  's/^    case "\$rc" in 124|137|255) MUX=(); MUXE="" ;;/    case "$rc" in 124|137|255) [ -z "$out" ] || printf "%s\\n" "$out"; MUX=(); MUXE="" ;;/'
mut "first attempt's finished files lost"      tp  's/^      prev=\$(grep -E .*; MUX=(); MUXE=""$/      prev=""; MUX=(); MUXE=""/'
mut "a file both attempts sent counted twice"  tp  's/if (!(n in s)) {/if (1) {/'
# Flow 923f96dd: the short root
mut "base characters not checked"           lib 's/^  \[\[ "\$base" =~ \^\[A-Za-z0-9\/._-\]+\$ \]\] || return 1 /  true /'
mut "short-root parent not trusted"         lib 's/^  par=\$(mux_root_parent) \&\& mux_trusted "\$par" || return 1/  par=$(mux_root_parent) || return 1/; s/ || ! mux_trusted "\$par"//'
mut "short root symlink allowed"            lib 's/^  mux_private "\$sr" || return 1/  [ -d "$sr" ] || return 1/; s/ || ! mux_private "\$sr"//; s/ || \[ "\$rd" != "\$ns\/\${MUX_DIR##\*\/}" \]//'   # the realpath-inside check overlaps: off as well
mut "short root mode not checked"           lib 's/^  mux_private "\$sr" || return 1/  [ -d "$sr" ] \&\& [ ! -L "$sr" ] || return 1/; s/ || ! mux_private "\$sr"//'
mut "one namespace for every base"          lib 's/printf .%s. "\$base\/\${MUX_NS:-dreamteam-ssh-mux}" | sha256sum/printf "%s" "${MUX_NS:-dreamteam-ssh-mux}" | sha256sum/'
mut "XDG_RUNTIME_DIR of any length used"    lib 's/+ 43 )) -le 80 \]/+ 43 )) -le 999 ]/'
mut "no /tmp fallback (the base instead)"   lib "s/^  printf '\/tmp'\$/  printf '%s' \"\${XDG_RUNTIME_DIR:-\$HOME\/.cache}\"/"
mut "reclaim across the short root"         lib 's/^  find "\$ns" -mindepth 1 -maxdepth 1/  find "$sr" -mindepth 1 -maxdepth 2/'
# xreview r1 of 558: the namespace width (finding 4) and the cleanup after a detected swap (finding 2)
mut "an 8-hex namespace"                    lib 's/h=\${h:0:24} \&\& \[\[ "\$h" =~ \^\[0-9a-f\]{24}\$ \]\]/h=${h:0:8} \&\& [[ "$h" =~ ^[0-9a-f]{8}$ ]]/'
mut "a recursive cleanup after a detected swap" lib 's/^    rmdir -- "\$MUX_DIR" 2>\/dev\/null; MUX_DIR=""; return 1/    rm -rf -- "$MUX_DIR"; MUX_DIR=""; return 1/'
mut "no cleanup after a detected swap"      lib 's/^    rmdir -- "\$MUX_DIR" 2>\/dev\/null; MUX_DIR=""; return 1/    MUX_DIR=""; return 1/'
echo "----"; echo "mutants: $n, red: $dead, not applied or not built: $bad"
[ "$dead" -eq "$n" ] && [ "$bad" -eq 0 ]
