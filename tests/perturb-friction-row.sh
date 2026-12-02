#!/usr/bin/env bash
# By hand, not under run.sh: one mutation per rule of scripts/friction-row.sh, applied to a COPY, each of which must
# turn tests/test-friction-row.sh red. A mutation whose text is not found prints NOT APPLIED and counts as a failure of
# this harness (a mutant that was never applied tests nothing). Each run is bounded (120 s): a mutant that loops is red.
set -uo pipefail
R="$(cd "$(dirname "$0")/.." && pwd)"
T=$(mktemp -d "${XDG_RUNTIME_DIR:-$HOME/.cache}/perturb-friction-row.XXXXXX") || exit 2
trap 'rm -rf -- "$T"' EXIT
red=0; notred=0; na=0
m() {  # m <name> <old literal> <new literal>
  rm -rf "$T/t"; mkdir -p "$T/t/scripts" "$T/t/tests"; cp "$R/scripts/friction-row.sh" "$T/t/scripts/"; cp "$R/tests/test-friction-row.sh" "$T/t/tests/"
  OLD="$2" NEW="$3" python3 -I - "$T/t/scripts/friction-row.sh" <<'EOF'
import os, sys
p = sys.argv[1]; t = open(p, encoding="utf-8").read(); old = os.environ["OLD"]
if t.count(old) != 1: sys.exit(3)
open(p, "w", encoding="utf-8").write(t.replace(old, os.environ["NEW"]))
EOF
  if [ $? -ne 0 ]; then echo "$1: NOT APPLIED"; na=$((na+1)); return; fi
  if timeout 120 bash "$T/t/tests/test-friction-row.sh" >/dev/null 2>&1; then echo "$1: STILL GREEN"; notred=$((notred+1)); else echo "$1: red"; red=$((red+1)); fi
}
m "no blob-sha check"            '[ "$(git hash-object "$W/cur")" = "$sha" ] || die 3' 'true || die 3'
m "duplicate not refused"        '{ f = 1; exit } } END { exit !f }' '{ f = 0; exit } } END { exit !f }'
m "duplicate by prefix"          'substr(s, 1, p - 1) == ENVIRON["KEY"]' 'index(s, ENVIRON["KEY"] " | ") == 1'
m "a separator counts as a row"  'print (real ? n : 0)' 'print n + 0'
m "the row goes above the separator" '{ n = NR; if ($0 !~' '{ if ($0 !~ /^[-:|[:space:]]+$/) n = NR; if ($0 !~'
m "duplicate needs all four cells" 'key=${r% |}; key=${key% | *}' 'key=${r% |}'
m "the row goes to the end of file" 'head -n "$last" "$W/cur" > "$W/new"' 'cat "$W/cur" > "$W/new"; last=999999'
m "no table is accepted"         '[ "$last" -gt 0 ] || die 3' '[ "$last" -gt 0 ] || last=1 || die 3'
m "status dropped on the read"   'on $BRANCH of $REPO ($(http_status))"' 'on $BRANCH of $REPO"'
m "status dropped on the content read" 'the content of $FPATH ($(http_status))"' 'the content of $FPATH"'
m "the whole gh text shown"      "s=\$(grep -oE 'HTTP [0-9]{3}' \"\$W/err\" 2>/dev/null | head -n 1)" 's=$(cat "$W/err")'
m "loopback allowed"             '|127\.[0-9]{1,3}|' '|'
m "no retry on a stale write"    '&& [ "$try" -lt 3 ]; then continue; fi' '&& [ "$try" -lt 1 ]; then continue; fi'
m "retries without end"          '&& [ "$try" -lt 3 ]; then continue; fi' '&& [ "$try" -lt 99 ]; then continue; fi'
m "the write carries no sha"     "'{message:\$m, sha:\$s, branch:\$b, content:\$c}'" "'{message:\$m, sha:\"\", branch:\$b, content:\$c}'"
m "another branch"               '--arg b "$BRANCH"' '--arg b "other"'
m "private address allowed"      'die 22 "a row holds a private network address' 'true "a row holds a private network address'
m "e-mail address allowed"       'die 22 "a row holds an e-mail address' 'true "a row holds an e-mail address'
m "e-mail: one domain label only" "@[A-Za-z0-9.-]+\\.[A-Za-z]{2,}'" "@[A-Za-z0-9-]+\\.[A-Za-z]{2,}'"
m "pipes not escaped"            's=${s//\\|/|}; s=${s//|/\\|}' 's=$s'
m "three cells pass as a row"    "'^\\| .+ \\| .+ \\| .+ \\| .+ \\|\$'" "'^\\| .+ \\| .+ \\| .+ \\|\$'"
m "a line break allowed"         'die 22 "a cell holds a line break' 'true "a cell holds a line break'
m "an empty cell allowed"        '[ -n "$s" ] || die 22 "an empty cell' '[ -n "$s" ] || true "an empty cell'
m "dry run sends"                'if [ "$DRY" -eq 1 ]; then' 'if [ "$DRY" -eq 7 ]; then'
m "no newline before the row"    '[ -z "$(tail -c1 "$W/new")" ] || echo >> "$W/new"' ':'
m "symlinked row file read"      '[ -f "$ROWFILE" ] && [ ! -L "$ROWFILE" ] || die 22' '[ -f "$ROWFILE" ] || die 22'
m "name not reduced"             "| tr -cd 'A-Za-z0-9._@-' | cut -c1-40" "| cut -c1-40"
m "scratch left behind"          "trap 'rm -rf -- \"\${W:?}\"' EXIT" "trap ':' EXIT"
m "a refused write reads as 5"   'die 3 "the write was refused' 'die 5 "the write was refused'
m "the write error shows gh's text" 'die 3 "the write was refused ($(http_status))"' 'die 3 "the write was refused ($(http_status)): $(head -c 200 "$W/err")"'
echo "perturb-friction-row: $red red, $notred still green, $na not applied"; [ "$notred" -eq 0 ] && [ "$na" -eq 0 ]
