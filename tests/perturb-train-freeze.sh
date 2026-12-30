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
m "F05 no directory passes"             $P 'if [ -z "$FZWHY" ]; then' 'if false; then'
m "F06 the override never works"        $P 'if [ -z "$FZWHY" ]; then' 'if true; then'
m "F07 a blank reason taken"            $P '[[ "$FZWHY" =~ [^[:space:]] ]] && ! ' '! '
m "F08 a two-line reason taken"         $P '&& ! [[ "$FZWHY" =~ [[:cntrl:]] ]] &&' '&&'
m "F09 a long reason taken"             $P '[ "${#FZWHY}" -le 200 ]' 'true'
m "F10 the override lifts a marker"     $P '  grep -qxF -- "$k" <<< "$names" || return 0' '  [ -z "$FZWHY" ] || return 0; grep -qxF -- "$k" <<< "$names" || return 0'
m "F11 any marker name matches"         $P 'grep -qxF -- "$k"' 'grep -q "__"'
m "F12 an odd marker passes"            $P '(fails closed)" >&2; exit 3; }
  train=' '(fails closed)" >&2; return 0; }
  train='
m "F13 text after the PR lines taken"   $P '(\npr [1-9][0-9]* [0-9a-f]{40})+$' '(\npr [1-9][0-9]* [0-9a-f]{40})+'
m "F14 a marker with no PR taken"       $P '[0-9a-f]{40})+$' '[0-9a-f]{40})*$'
m "F15 the head not compared"           $P '[ "$mine" != "$headsha" ] || return 0' '[ -z "$mine" ] || return 0'
m "F16 PR 77 matches 7"                 $P '"s/^pr $pr //p"' '"s/^pr $pr[0-9]* //p"'
m "F17 refused with exit 0"             $P '  exit 23' '  exit 0'
m "F18 the reason not posted"           $P 'if [ "$UNSEEN" = 1 ]; then' 'if false; then'
m "F19 the reason always posted"        $P 'if [ "$UNSEEN" = 1 ]; then' 'if true; then'
m "F20 the unchecked line not printed"  $P 'echo "train freeze NOT checked' ': "train freeze NOT checked'
m "F21 set replaces a marker"           $F 'ln -T --' 'ln -f -T --'
m "F22 clear takes any train's marker"  $F '[ "$(held)" = "$3" ] ||' 'true ||'
m "F23 clear leaves the file"           $F 'rm -f -- "$K" ||' 'true ||'
m "F24 set makes the directory"         $F '[ -d "$DIR" ] || die 3 "$DIR is not there: set' 'mkdir -p "$DIR" || die 3 "$DIR is not there: set'
m "F25 a short tip taken"               $F '[[ "$tip" =~ ^[0-9a-f]{40}$ ]]' '[[ "$tip" =~ ^[0-9a-f]{7,40}$ ]]'
m "F26 a short head taken"              $F '=([0-9a-f]{40})$' '=([0-9a-f]{7,40})$'
m "F27 a train with no PR taken"        $F '[ $# -ge 5 ] || usage' '[ $# -ge 4 ] || usage'
m "F28 any train name taken"            $F '[[ "$train" =~ ^[A-Za-z0-9][A-Za-z0-9._-]{0,39}$ ]] &&' ''
m "F29 dot segments taken"              $F 'case "/$repo/" in */./*|*/../*) usage ;; esac' ':'
if [ "$ONLY" = 1 ]; then echo "$n mutants apply-checked, none judged, problems=$problems"; else echo "$n mutants, $red RED, problems=$problems"; fi
[ "$problems" -eq 0 ]
