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
mutate "a grep with -m1 is not exempt" "$G" 'grep -qP -- "$COUNT1" <<<"$s" &&' 'false &&'
mutate "-o, -r or -h no longer stop the exemption" "$G" ' && ! grep -qP -- "$MANY" <<<"$s"' ''
mutate "any count is exempt, not only 1" "$G" "COUNT1='\\s(-m\\s*1|-[a-zA-Z]*m1|--max-count[=\\s]\\s*1)(?![0-9])'" "COUNT1='\\s(-m\\s*[0-9]|-[a-zA-Z]*m[0-9]|--max-count)'"
mutate "quoted text is read as options" "$G" "s=\$(sed -E \"s/'[^']*'//g; s/\\\"[^\\\"]*\\\"//g\" <<<\"\$s\")" ':'
mutate "r2: context options (-A/-B/-C) no longer stop the exemption" "$G" '[orRhABCzlL]' '[orRhzlL]'
mutate "r2: -NUM no longer stops the exemption" "$G" '|-[0-9]+|--only-matching' '|--only-matching'
mutate "r2: --context no longer stops the exemption" "$G" '|--(after-|before-)?context|' '|--(after-|before-)context|'
mutate "r2: -z and -l no longer stop the exemption" "$G" '[orRhABCzlL]' '[orRhABC]'
mutate "r2: the head's own -1 is read as a grep option" "$G" 'local s=${1%|*}' 'local s=$1'
mutate "r2: the ignored-SIGPIPE control does not ignore it (141, not 2)" "$G" 'restore_signals=not ign' 'restore_signals=True'
mutate "pgrep counts as grep" "$G" "SHAPE='(?<![\\w-])grep" "SHAPE='grep"
mutate "comments are not skipped" "$G" 'in \#*) continue ;; esac' 'in \#NEVER*) continue ;; esac'
mutate "a grep-head-ok marker needs no reason" "$G" '*"# grep-head-ok: "?*) continue' '*"# grep-head-ok:"*) continue'
mutate "a grep with a \$( ) argument is missed" "$G" "[^|;&])*)" "[^|;&()])*)"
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
mutate "a bounded grep earlier on the line excuses a later one" "$G" "grep\\b((?:(?!(?<![\\w-])grep\\b)[^|;&])*)" "grep\\b([^|;&]*)"
mutate "the scan no longer reaches scripts/" "$G" 'find "$ROOT/scripts" -type f' 'find "$ROOT/scripts/NEVER" -type f'
echo "---"
echo "$red red, $green still green, $na not applied, $herr harness errors"
[ "$green" -eq 0 ] && [ "$na" -eq 0 ] && [ "$herr" -eq 0 ]
