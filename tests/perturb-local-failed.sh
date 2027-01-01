#!/usr/bin/env bash
# Mutation run for the failed-local record (Flow 0db29ad9): the quality check in scripts/local-jobs.sh and --tag in
# scripts/local-model.sh, and the withheld line in morning-briefing.sh and self-audit.sh, each against its own suite. By hand, not under run.sh;
# on a gate host only inside a heavy-run --small or --long ticket (tests/mutant-preamble.sh). --apply-only starts no suite, so it needs none.
# Each mutant is applied to a fresh COPY; the unmutated copy must pass first. RED = the suite fails with a FAIL line;
# NOT APPLIED, SURVIVED and BROKEN (anything else, a timeout too) are problems.   --apply-only: apply and parse only
ONLY=0; [ "$*" != --apply-only ] || { ONLY=1; shift; }
[ "$ONLY" = 1 ] || . "$(dirname "$0")/mutant-preamble.sh" "$@" || exit 2
set -uo pipefail
R="$(cd "$(dirname "$0")/.." && pwd)"
T=$(mktemp -d "${TMPDIR:-$HOME/.cache}/perturb-lf.XXXXXX") || exit 2; trap 'rm -rf -- "${T:?}"' EXIT
red=0 problems=0 n=0
copy() { rm -rf -- "${T:?}/t"; mkdir -p "$T/t"; cp -r "$R/scripts" "$R/tests" "$R/hooks" "$R/config.json" "$T/t/"; }
suite() { local s=$1; [ "$s" != morning-briefing.sh ] || s=briefing-line.sh; timeout -k 5 180 bash "$T/t/tests/test-$s" > "$T/out" 2>&1 </dev/null; }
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
  if suite "$2"; then echo "$1: SURVIVED"; problems=$((problems+1))
  elif grep -q '^FAIL' "$T/out"; then red=$((red+1)); echo "$1: RED ($(grep -m1 '^FAIL' "$T/out" | cut -c1-90))"
  else echo "$1: BROKEN"; problems=$((problems+1)); fi
}
J=local-jobs.sh M=local-model.sh B=morning-briefing.sh S=self-audit.sh
if [ "$ONLY" = 0 ]; then copy; for s in $J $M $B $S; do suite $s || { echo "BASELINE: $s FAILED; no mutant can be judged"; grep '^FAIL' "$T/out" | head -n 5; exit 2; }; done; fi
m "J01 the briefing digest not checked"  $J $'cites_ok || quality_failed source-line\n    report digest-briefing' 'report digest-briefing'
m "J02 the audit digest not checked"     $J $'cites_ok || quality_failed source-line\n    report digest-audit' 'report digest-audit'
m "J03 the commit stub not checked"      $J '|| quality_failed format' '|| :'
m "J04 an unlisted triage leaves no tag" $J '[ -s "$T/picked" ] || quality_failed source-line' '[ -s "$T/picked" ] || exit 3'
m "J05 a failed answer exits 0"          $J $'no local-failed record)" >&2; fi\n  exit 3' $'no local-failed record)" >&2; fi\n  exit 0'
m "J06 the record on stdout"             $J 'echo "local-failed:$1" >&2' 'echo "local-failed:$1"'
m "J07 any server counts as local"       $J 'startswith("local/")' 'startswith("")'
m "J08 ollama does not count as local"   $J '.backend == "ollama" or ' ''
m "J09 no measured line on failure"      $J $'\n  report "$JOB"\n' $'\n'
m "J10 quotes in backticks not read"     $J "'\`[^\`]+\`|" "'"
m "J11 quoted text not read"             $J '|"[^"]+"|' '|'
m "J12 file names not read"              $J '|[A-Za-z0-9_][A-Za-z0-9_./-]*\.(sh|py|js|ts|md|json|ya?ml|toml|service|timer|conf|log|txt)\b' ''
m "J13 curly quotes not read"            $J 's/“/"/g; s/”/"/g' 's/x/x/'
m "J14 curly quotes by byte"             $J 's/“/"/g; s/”/"/g' 's/[“”]/"/g'
m "J15 closing punctuation kept"         $J 'c=${c%[.,;:]}; ' ''
m "J16 the source's spacing kept"        $J 'src=$(flat "$T/in")' 'src=$(cat "$T/in")'
m "J17 73 characters pass"               $J '"${#l1}" -le 72' '"${#l1}" -le 74'
m "J18 71 is the limit"                  $J '"${#l1}" -le 72' '"${#l1}" -le 71'
m "J19 line 2 not checked"               $J '[ -z "$(sed -n 2p "$T/out")" ]' 'true'
m "J20 any type taken"                   $J '^(feat|fix|docs|test|refactor|perf|chore|build|ci|style|revert)' '^[a-z]+'
m "J21 a breaking mark refused"          $J '(\([^()]+\))?!?: ' '(\([^()]+\))?: '
m "J22 no space after the colon"         $J '!?: [^[:space:]]' '!?: ?[^[:space:]]'
m "M01 the tag not sent"                 $M 'if $tag == "" then {} else' 'if true then {} else'
m "M02 an empty tag always sent"         $M 'if $tag == "" then {} else' 'if false then {} else'
m "M03 --tag of any shape"               $M '! [[ "$TAG" =~ ^local-failed:[a-z0-9][a-z0-9-]{0,39}$ ]]' 'false'
m "M04 41 characters taken"              $M '[a-z0-9-]{0,39}$ ]]' '[a-z0-9-]{0,40}$ ]]'
m "M05 a leading dash taken"             $M '^local-failed:[a-z0-9][a-z0-9-]{0,39}$' '^local-failed:[a-z0-9-]{1,40}$'
m "M06 --tag with --embed taken"         $M '[ "$MODE" != generate ] || ! [[ "$TAG"' '! [[ "$TAG"'
m "M07 an empty --tag ignored"           $M 'if [ "$TAGGED" = 1 ] &&' 'if [ -n "$TAG" ] &&'
m "J23 the other line without its name"  $J 'echo "check-failed:$1 (served' 'echo "failed $1 (served'
m "B01 a withheld digest not shown"      $B 'echo "- **Local lane**: digest withheld: $WHY"' ':'
m "B02 the reason not shown"             $B 'digest withheld: $WHY' 'digest withheld'
m "B03 only a local failure shown"       $B '^(local|check)-failed:' '^local-failed:'
m "B04 any stderr text counts"           $B "grep -m1 -E '^(local|check)-failed:[a-z0-9]'" "grep -m1 -E ."
m "B05 the shape found mid-line"         $B "'^(local|check)-failed:[a-z0-9]'" "'(local|check)-failed:'"
m "B06 the log loses the lane's stderr"  $B 'cat "$JERR" >> "$STATE/local-jobs.log"; ' ''
m "B07 the temp file left"               $B 'rm -f "$JERR"' ':'
m "S01 a withheld digest not shown"      $S 'echo "--- local lane: digest withheld: $WHY ---"' ':'
m "S02 the reason not shown"             $S 'digest withheld: $WHY' 'digest withheld'
m "S03 only a local failure shown"       $S '^(local|check)-failed:' '^local-failed:'
m "S04 any stderr text counts"           $S "grep -m1 -E '^(local|check)-failed:[a-z0-9]'" "grep -m1 -E ."
m "S05 the shape found mid-line"         $S "'^(local|check)-failed:[a-z0-9]'" "'(local|check)-failed:'"
m "S06 the temp file left"               $S 'rm -f "$JERR"' ':'
if [ "$ONLY" = 1 ]; then echo "$n mutants apply-checked, none judged, problems=$problems"; else echo "$n mutants, $red RED, problems=$problems"; fi
[ "$problems" -eq 0 ]
