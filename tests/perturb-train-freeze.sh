#!/usr/bin/env bash
# Mutation run for the train freeze (Flow 7d8ce926): scripts/pr-merge.sh's freeze_check and scripts/train-freeze.sh against
# tests/test-pr-merge-train-freeze.sh. By hand, not under run.sh, and only where a gate host lets it run. Each mutant is
# applied to a COPY. The unmutated copy must pass first. RED = the suite fails with a FAIL line; NOT APPLIED, SURVIVED
# and BROKEN (anything else, a timeout too) are problems.   --apply-only: apply and parse, judge nothing
set -uo pipefail
R="$(cd "$(dirname "$0")/.." && pwd)"; ONLY=0; [ "${1:-}" != --apply-only ] || ONLY=1
T=$(mktemp -d "${TMPDIR:-$HOME/.cache}/perturb-tf.XXXXXX") || exit 2; trap 'rm -rf -- "${T:?}"' EXIT
red=0 problems=0 n=0
copy() { rm -rf -- "${T:?}/t"; mkdir -p "$T/t/tests/lib"; cp -r "$R/scripts" "$T/t/"; cp "$R/tests/test-pr-merge-train-freeze.sh" "$T/t/tests/"; cp "$R/tests/lib/sen-stamp-key.sh" "$T/t/tests/lib/"; }
suite() { timeout -k 5 180 bash "$T/t/tests/test-pr-merge-train-freeze.sh" > "$T/out" 2>&1 </dev/null; }
m() {  # m <name> <file> <old literal, there exactly once> <new>
  n=$((n+1)); copy
  if ! OLD="$3" NEW="$4" python3 -I -B - "$T/t/scripts/$2" <<'PY'
import os, sys
p = sys.argv[1]; t = open(p, encoding="utf-8").read()
if t.count(os.environ["OLD"]) != 1: sys.exit(3)
open(p, "w", encoding="utf-8").write(t.replace(os.environ["OLD"], os.environ["NEW"]))
PY
  then echo "$1: NOT APPLIED"; problems=$((problems+1)); return; fi
  bash -n "$T/t/scripts/$2" || { echo "$1: BROKEN (does not parse)"; problems=$((problems+1)); return; }
  [ "$ONLY" = 0 ] || return 0
  if suite; then echo "$1: SURVIVED"; problems=$((problems+1))
  elif grep -q '^FAIL' "$T/out"; then red=$((red+1)); echo "$1: RED ($(grep -m1 '^FAIL' "$T/out" | cut -c1-90))"
  else echo "$1: BROKEN"; problems=$((problems+1)); fi
}
if [ "$ONLY" = 0 ]; then copy; suite || { echo "BASELINE: FAILED; no mutant can be judged"; grep '^FAIL' "$T/out" | head -n 5; exit 2; }; fi
P=pr-merge.sh F=train-freeze.sh
m "F01 not read before the gate"        $P $'\nfreeze_check\n\n# SEN-STAMP GATE' $'\n\n# SEN-STAMP GATE'
m "F02 not read again before the merge" $P $'exit 4; }\nfreeze_check\n' $'exit 4; }\n'
m "F03 side branches frozen too"        $P '[ "$base" = "$default" ] || return 0' ':'
m "F04 the repo's case kept"            $P 'k=${repo,,}; k=' 'k=$repo; k='
m "F05 an absent directory refuses"     $P 'if [[ "$names" == *": No such file or directory" ]]; then' 'if false; then'
m "F06 any failed listing is absent"    $P 'if [[ "$names" == *": No such file or directory" ]]; then' 'if true; then'
m "F07 the absent line not printed"     $P 'echo "train freeze: no marker directory' ': "train freeze: no marker directory'
m "F08 the absent line printed twice"   $P '[ "$FZABSENT" = 1 ] || echo' 'echo'
m "F09 absent once is absent for good"  $P $'\n  local k names body' $'\n  [ "$FZABSENT" = 0 ] || return 0; local k names body'
m "F10 the directory not named"         $P 'on this host ($FZDIR);' 'on this host;'
m "F18 a refused listing passes"        $P 'no answer in 10 s})" >&2; exit 3' 'no answer in 10 s})" >&2; return 0'
m "F19 the reason read, not the marker" $P 'names=$(LC_ALL=C timeout 10 ls -a -- "$FZDIR/" 2>&1)' 'names=$(LC_ALL=C timeout 10 ls -a -- "$FZDIR/" 2>/dev/null)'
m "F11 any marker name matches"         $P 'grep -qxF -- "$k"' 'grep -q "__"'
m "F12 an odd marker passes"            $P '(fails closed)" >&2; exit 3; }
  train=' '(fails closed)" >&2; return 0; }
  train='
m "F13 text after the PR lines taken"   $P '(\npr [1-9][0-9]* [0-9a-f]{40})+$' '(\npr [1-9][0-9]* [0-9a-f]{40})+'
m "F14 a marker with no PR taken"       $P '[0-9a-f]{40})+$' '[0-9a-f]{40})*$'
m "F15 the head not compared"           $P '[ "$mine" != "$headsha" ] || return 0' '[ -z "$mine" ] || return 0'
m "F16 PR 77 matches 7"                 $P '"s/^pr $pr //p"' '"s/^pr $pr[0-9]* //p"'
m "F17 refused with exit 0"             $P '  exit 23' '  exit 0'
m "F21 set replaces a marker"           $F 'ln -T --' 'ln -f -T --'
m "F22 clear takes any train's marker"  $F '[ "$(held)" = "$3" ] ||' 'true ||'
m "F23 clear leaves the file"           $F 'rm -f -- "$K" ||' 'true ||'
m "F24 set makes the directory"         $F '[ -d "$DIR" ] || die 3 "$DIR is not there: set' 'mkdir -p "$DIR" || die 3 "$DIR is not there: set'
m "F25 a short tip taken"               $F '[[ "$tip" =~ ^[0-9a-f]{40}$ ]]' '[[ "$tip" =~ ^[0-9a-f]{7,40}$ ]]'
m "F26 a short head taken"              $F '=([0-9a-f]{40})$' '=([0-9a-f]{7,40})$'
m "F27 a train with no PR taken"        $F '[ $# -ge 5 ] || usage' '[ $# -ge 4 ] || usage'
m "F28 any train name taken"            $F '[[ "$train" =~ ^[A-Za-z0-9][A-Za-z0-9._-]{0,39}$ ]] &&' ''
m "F29 dot segments taken"              $F 'case "/$repo/" in */./*|*/../*) usage ;; esac' ':'
m "F30 the setter not recorded"         $F ':%SZ) $by"' ':%SZ) someone"'
m "F31 a wrong set time recorded"       $F 'set $(date -u +%Y' 'set $(date -u -d "-1 day" +%Y'
m "F32 show without setter and age"     $F 'cannot read $K"; age; else' 'cannot read $K"; else'
m "F33 the age's minutes wrong"         $F '$((d % 3600 / 60))' '$((d / 60 % 100))'
m "F34 the age in days"                 $F '$((d / 3600))' '$((d / 86400))'
m "F35 a future time given an age"      $F ' && [ "$d" -ge 0 ]; then' '; then'
m "F36 no name is no obstacle"          $F 'by=$(who) || die 2' 'by=$(who) || by=nobody || die 2'
m "F37 any name taken"                  $F '[[ "$w" =~ ^[A-Za-z0-9][A-Za-z0-9._@-]{0,63}$ ]]' '[ -n "$w" ]'
m "F38 ASK_WHO before the own variable" $F '${DREAMTEAM_TRAIN_FREEZE_WHO:-${ASK_WHO:-}}' '${ASK_WHO:-${DREAMTEAM_TRAIN_FREEZE_WHO:-}}'
m "F39 the tmux session not asked"      $F "tmux display-message -p -t \"\$TMUX_PANE\" '#{session_name}' 2>/dev/null" 'true'
m "F40 ASK_WHO not read"                $F '${ASK_WHO:-}' ''
m "F41 a marker without a set line"     $P '\nset [0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9:]{8}Z [A-Za-z0-9][A-Za-z0-9._@-]{0,63}(' '(\nset [^\n]*)?('
m "F42 a space in the marker's name"    $P '[A-Za-z0-9._@-]{0,63}(' '[A-Za-z0-9._@ -]{0,63}('
m "F43 a bad name replaced by tmux's"   $F '[ -n "$w" ] || [ -z' '[[ "$w" =~ ^[A-Za-z0-9._@-]+$ ]] || [ -z'
if [ "$ONLY" = 1 ]; then echo "$n mutants apply-checked, none judged, problems=$problems"; else echo "$n mutants, $red RED, problems=$problems"; fi
[ "$problems" -eq 0 ]
