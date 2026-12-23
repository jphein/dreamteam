#!/bin/bash
# By hand, not under run.sh: one mutant per rule of tests/test-grep-first-match.sh (Flow 1bc19222). Each must turn the
# lint red; a mutant whose text is not found exactly once is NOT APPLIED and tests nothing (said, and counted apart).
set -uo pipefail
export PYTHONDONTWRITEBYTECODE=1 PYTHONPYCACHEPREFIX=/dev/null/pyc
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
W="$(mktemp -d -p "${TMPDIR:-$HOME/.cache}" perturb-gfm.XXXXXX)" || exit 1
trap 'rm -rf -- "$W"' EXIT
red=0; green=0; na=0; herr=0
fresh() { rm -rf -- "${W:?}/t"; mkdir -p "$W/t"; cp -a "$ROOT/tests" "$ROOT/scripts" "$ROOT/config.json" "$W/t/"; }
# verdict NAME SUITE: red only when the suite exits non-zero AND has FAIL lines its own summary counts; a crash or a
# summary that does not add up is a harness error, never a kill.
verdict() {
  local o rc nf last
  o=$(bash "$W/t/tests/$2" 2>&1); rc=$?
  nf=$(grep -c '^FAIL: ' <<<"$o"); last=$(tail -n 1 <<<"$o")
  if [ "$rc" -eq 0 ] && [[ "$last" == *", 0 failed"* ]]; then echo "STILL GREEN: $1"; green=$((green+1))
  elif [ "$rc" -ne 0 ] && [ "$nf" -gt 0 ] && [[ "$last" == *" $nf failed"* ]]; then echo "red ($last): $1"; red=$((red+1))
  else echo "HARNESS ERROR (rc $rc, $nf FAIL lines, last: $last): $1"; herr=$((herr+1)); fi
}
mutate() { # name, file (a bare name is under tests/, else relative to the root), from, to [, suite]
  fresh
  local p="$2"; case "$p" in */*) ;; *) p="tests/$p" ;; esac
  python3 -I - "$W/t/$p" "$3" "$4" <<'P' || { echo "NOT APPLIED: $1"; na=$((na+1)); return; }
import sys
p, a, b = sys.argv[1:4]
s = open(p).read()
if s.count(a) != 1:
    sys.exit(1)
open(p, "w").write(s.replace(a, b))
P
  verdict "$1" "${5:-test-grep-first-match.sh}"
}
fresh
for b in test-grep-first-match.sh test-current-team.sh; do
  base=$(bash "$W/t/tests/$b" 2>&1); rc=$?
  if [ "$rc" -eq 0 ] && [[ "$(tail -n 1 <<<"$base")" == *", 0 failed"* ]]; then echo "baseline green: $(tail -n 1 <<<"$base")"
  else echo "BASELINE RED ($b): $(tail -n 1 <<<"$base")"; exit 2; fi
done
G=test-grep-first-match.sh
mutate "a grep with -m1 is not exempt" "$G" '&& [ "$count" = 1 ]' '&& false'
mutate "-o, -r or -h no longer stop the exemption" "$G" '[0-9oRrhzlLABCV]) return 1' '[0-9zlLABCV]) return 1'
mutate "any count is exempt, not only 1" "$G" '&& [ "$count" = 1 ]' '&& [ -n "$count" ]'
mutate "quoted text is split into words (read as options)" "$G" "\"'\"|'\"') q=\$ch; have=1; qd=1 ;;" "\"'\"|'\"') have=1; qd=1 ;;"
mutate "r4: what single quotes hold is dropped ('-o' is not -o)" "$G" "if [ \"\$ch\" = \"'\" ]; then q=; else w+=\$ch; fi" "if [ \"\$ch\" = \"'\" ]; then q=; else w+=Q; fi"
mutate "r4: what double quotes hold is dropped (\"-m5\" is not -m5)" "$G" '        *) w+=$ch ;;
      esac
      continue' '        *) w+=Q ;;
      esac
      continue'
mutate "r4: a backslash-escaped option is read as text" "$G" '\\) i=$((i + 1)); w+=${t:i:1}; have=1; qd=1 ;;' '\\) w+=Q; have=1; qd=1 ;;'
mutate "r4: the value of -d is not read" "$G" 'd) if [ -n "$c" ]; then dir_ok "$c" || return 1; else skip=d; fi; break ;;' 'd) [ -n "$c" ] || skip=1; break ;;'
mutate "r4: the value of --directories is not read" "$G" '*=*) dir_ok "${w#*=}" || return 1 ;; *) skip=d ;;' '*=*) ;; *) skip=1 ;;'
mutate "r4: rec, a prefix of recurse, is excused" "$G" 'rea|read|s|sk|ski|skip) return 0' 'rec|rea|read|s|sk|ski|skip) return 0'
mutate "r5: \$'…' quoting is excused" "$G" '  [ -z "$ODD" ] || return 1' '  :'
mutate "r5: a redirection target is read as a word" "$G" '              redir=1 ;;' '              ;;'
mutate "r5: the fd number of 2> is read as a word" "$G" 'then rfd=$((10#$w)); w= have= g= qd=' 'then rfd=$((10#$w)); end_word'
mutate "r5: two file operands are excused" "$G" '  [ "$ops" -le 1 ] && [ "$count" = 1 ]' '  [ "$count" = 1 ]'
mutate "r5: an unquoted glob is excused" "$G" '[*?[]) w+=$ch; have=1; g=1 ;;' '[*?[]) w+=$ch; have=1 ;;'
mutate "r5: an unquoted brace is excused" "$G" "'{') [ \"\${t:i-1:1}\" = '\$' ] || g=1; w+=\$ch; have=1 ;;" "'{') w+=\$ch; have=1 ;;"
mutate "r6: a glob or brace is checked in operands only, not in an option or its value" "$G" '    [ -z "${WG[i]}" ] || return 1
    case "$skip" in' '    [ -z "${WG[i]}" ] || [ -n "$skip" ] || [[ $w == -* ]] || return 1
    case "$skip" in'
mutate "r6: a quoted number before < is taken as an fd" "$G" 'if [ -n "$w" ] && [ -z "$qd" ] && [[' 'if [ -n "$w" ] && [['
mutate "r5: -e does not supply the pattern" "$G" '[ef]) if [ -n "$c" ]; then pat=1; else skip=p; fi; break ;;' '[ef]) [ -n "$c" ] || skip=1; break ;;'
mutate "r2: context options (-A/-B/-C) no longer stop the exemption" "$G" '[0-9oRrhzlLABCV]) return 1' '[0-9oRrhzlLV]) return 1'
mutate "r2/r3: a digit (-NUM, -1A2, -n5) is not context" "$G" '[0-9oRrhzlLABCV]) return 1' '[oRrhzlLABCV]) return 1'
mutate "r2: --context and the other long context names no longer stop the exemption" "$G" 'LONG_MANY=" after-context before-context context ' 'LONG_MANY=" '
mutate "r2: -z and -l no longer stop the exemption" "$G" '[0-9oRrhzlLABCV]) return 1' '[0-9oRrhLABCV]) return 1'
mutate "r2: the head's own -1 is read as a grep option" "$G" 'split_words "${1%|*}"' 'split_words "$1"'
mutate "r3: -V no longer stops the exemption" "$G" '[0-9oRrhzlLABCV]) return 1' '[0-9oRrhzlLABC]) return 1'
mutate "r3: a long-name prefix is not read as its option (--after=, --only)" "$G" '[ -n "$hit" ] && echo "$hit"' '[ -n "$hit" ] && echo "$n"'
mutate "r3: an ambiguous or unknown long name is excused" "$G" 'n=$(long_name "$n") || return 1' 'n=$(long_name "$n") || continue'
mutate "r3: a later count does not replace an earlier one" "$G" 'then count=$c;' 'then count=${count:-$c};'
mutate "r3: the value of -e is read as an option" "$G" '[ef]) if [ -n "$c" ]; then pat=1; else skip=p; fi; break ;;' '[ef]) break ;;'
mutate "r3: -- does not end the options" "$G" '      --) done=1 ;;' '      --) ;;'
mutate "r2: the ignored-SIGPIPE control does not ignore it (141, not 2)" "$G" 'restore_signals=not ign' 'restore_signals=True'
mutate "pgrep counts as grep" "$G" "SHAPE='(?<![\\w-])grep" "SHAPE='grep"
mutate "comments are not skipped" "$G" 'in \#*) continue ;; esac' 'in \#NEVER*) continue ;; esac'
mutate "a grep-head-ok marker needs no reason" "$G" '*"# grep-head-ok: "?*) continue' '*"# grep-head-ok:"*) continue'
mutate "a grep with a \$( ) argument is missed" "$G" "(?:[^|;&]|[<>]&|&>|>\\|))*)" "(?:[^|;&()]|[<>]&|&>|>\\|))*)"
mutate "one real grep|head line comes back" test-self-audit.sh 'grep -m1 FAIL "$H/out")' 'grep FAIL "$H/out" | head -1)'   # grep-head-ok: a mutant's to-text
# scripts/: each line fixed in the sweep, put back as it was on main; and a scan that no longer looks at scripts/
mutate "scripts: friction-row http_status comes back" scripts/friction-row.sh "s=\$(grep -m1 -oE 'HTTP [0-9]{3}' \"\$W/err\" 2>/dev/null); s=\${s%%\$'\\n'*}" "s=\$(grep -oE 'HTTP [0-9]{3}' \"\$W/err\" 2>/dev/null | head -n 1)"   # grep-head-ok: a mutant's to-text
mutate "scripts: gh-paced retry_after comes back (no -m1, head back)" scripts/gh-paced.sh "ra=\$(grep -m1 -ihE '^retry-after:[[:space:]]*[0-9]+' \"\$OUT\" 2>/dev/null | tr" "ra=\$(grep -ihE '^retry-after:[[:space:]]*[0-9]+' \"\$OUT\" 2>/dev/null | head -1 | tr"   # grep-head-ok: a mutant's to-text
mutate "scripts: lane-style session read comes back" scripts/lane-style-hook.sh "\$(sed -n '/^session=/{s/^session=//p;q}' \"\$LEADREC\" 2>/dev/null)" "\$(sed -n 's/^session=//p' \"\$LEADREC\" 2>/dev/null | head -1)"
mutate "scripts: lane-style pane read comes back" scripts/lane-style-hook.sh "\$(sed -n '/^pane=/{s/^pane=//p;q}' \"\$LEADREC\" 2>/dev/null)" "\$(sed -n 's/^pane=//p' \"\$LEADREC\" 2>/dev/null | head -1)"
mutate "scripts: lib.sh team lookup comes back" scripts/lib.sh '/*/config.json 2>/dev/null || :)"' '/*/config.json 2>/dev/null | head -1)" || hit=""'
mutate "lib.sh: a later unreadable file throws the match away (r1 #4)" scripts/lib.sh '/*/config.json 2>/dev/null || :)"' '/*/config.json 2>/dev/null)" || hit=""' test-current-team.sh
mutate "a tests/ -m1 -o line comes back with head" test-local-model.sh "-H @[^ ]*' \"\$REC\" | sed -n 1p" "-H @[^ ]*' \"\$REC\" | head -n 1"
mutate "scripts: callwatch docker id comes back (one of two)" scripts/gpu/callwatch.sh "      id=\$(grep -m1 -o" "      id=\$(grep -o 'x' f | head -1); id=\$(grep -m1 -o"   # grep-head-ok: a mutant's to-text
mutate "a bounded grep earlier on the line excuses a later one" "$G" "grep\\b((?:(?!(?<![\\w-])grep\\b)(?:[^|;&]|[<>]&|&>|>\\|))*)" "grep\\b((?:[^|;&]|[<>]&|&>|>\\|)*)"
mutate "#628 r1: stderr may go anywhere (2>/dev/stdout, 2>&1)" "$G" '[ "$w" = /dev/null ] || ODD=1' ':'
mutate "#628 r1: the shape stops at the & of 2>&1" "$G" '(?:[^|;&]|[<>]&|&>|>\|))*)\|' '(?:[^|;&]|>\|))*)\|'
mutate "#628 r1: &> does not redirect stderr" "$G" "then rfd=all; amp=" "then rfd=1; amp="
mutate "#628 r1: >&word does not redirect stderr" "$G" "&& rfd=dup1" "&& :"
mutate "#628 r2: 02> is not read as fd 2" "$G" 'rfd=$((10#$w)); w= have= g= qd=' 'rfd=$w; w= have= g= qd='
mutate "#628 r3: a pending target is read as the next operator's fd (2>&1>f)" "$G" '              if [ -n "$redir" ] && [ -n "$have" ]; then end_word; fi
' ''
mutate "#628 r5: a process substitution is read as a redirection" "$G" "if [ \"\${t:i+1:1}\" = '(' ]; then ODD=1; fi" ':'
mutate "#628 r4: the shape stops at the | of >|" "$G" '|&>|>\|))*)' '|&>))*)'
mutate "#628 r4: the tokenizer leaves the | of >| in the target" "$G" '[[ ${t:i+1:1} == [\<\>\&\|] ]]' '[[ ${t:i+1:1} == [\<\>\&] ]]'
mutate "#628 r4: the shape does not see |& head" "$G" '\|&?\s*head' '\|\s*head'
mutate "#628 r4: |& is excused when the grep sends stderr to /dev/null" "$G" "  case \"\${1##*|}\" in '&'*) return 1 ;; esac" '  :'
mutate "#628 r2: &> glued to a word is not an operator" "$G" "if [ \"\${t:i+1:1}\" = '>' ]; then end_word; amp=1; else" "if false; then end_word; amp=1; else"
mutate "the scan no longer reaches scripts/" "$G" 'find "$ROOT/scripts" -type f' 'find "$ROOT/scripts/NEVER" -type f'
echo "---"
echo "$red red, $green still green, $na not applied, $herr harness errors"
[ "$green" -eq 0 ] && [ "$na" -eq 0 ] && [ "$herr" -eq 0 ]
