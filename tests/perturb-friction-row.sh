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
m "no retry on a stale write"    '&& [ "$try" -lt 3 ]; then return 1; fi' '&& [ "$try" -lt 1 ]; then return 1; fi'
m "retries without end"          '&& [ "$try" -lt 3 ]; then return 1; fi' '&& [ "$try" -lt 99 ]; then return 1; fi'
m "the write carries no sha"     "'{message:\$m, sha:\$s, branch:\$b, content:\$c}'" "'{message:\$m, sha:\"\", branch:\$b, content:\$c}'"
m "another branch"               '--arg b "$BRANCH"' '--arg b "other"'
m "private address allowed"      'die 22 "a row holds a private network address' 'true "a row holds a private network address'
m "e-mail address allowed"       'die 22 "a row holds an e-mail address' 'true "a row holds an e-mail address'
m "e-mail: one domain label only" "@[A-Za-z0-9.-]+\\.[A-Za-z]{2,}'" "@[A-Za-z0-9-]+\\.[A-Za-z]{2,}'"
m "pipes not escaped"            's=${s//\\|/|}; s=${s//|/\\|}' 's=$s'
m "three cells pass as a row"    "'^\\| .+ \\| .+ \\| .+ \\| .+ \\|\$'" "'^\\| .+ \\| .+ \\| .+ \\|\$'"
m "a line break allowed"         'die 22 "a cell holds a line break' 'true "a cell holds a line break'
m "an empty cell allowed"        '[ -n "$s" ] || die 22 "an empty cell' '[ -n "$s" ] || true "an empty cell'
m "dry run sends"                'if [ "$DRY" -eq 1 ]; then
    echo "friction-row: dry run, nothing sent. Would append' 'if [ "$DRY" -eq 7 ]; then
    echo "friction-row: dry run, nothing sent. Would append'
m "no newline before the row"    '[ -z "$(tail -c1 "$W/new")" ] || echo >> "$W/new"' ':'
m "symlinked row file read"      '[ -f "$ROWFILE" ] && [ ! -L "$ROWFILE" ] || die 22' '[ -f "$ROWFILE" ] || die 22'
m "name not reduced"             "| tr -cd 'A-Za-z0-9._@-' | cut -c1-40" "| cut -c1-40"
m "scratch left behind"          "trap 'rm -rf -- \"\${W:?}\"' EXIT" "trap ':' EXIT"
m "a refused write reads as 5"   'die 3 "the write was refused' 'die 5 "the write was refused'
m "the write error shows gh's text" 'die 3 "the write was refused ($(http_status))"' 'die 3 "the write was refused ($(http_status)): $(head -c 200 "$W/err")"'
# --shipped and --count (Sen 2026-12-17)
m "shipped: any key count is fine"  '[ "$nh" -eq 1 ] || die 22 "the key matches' '[ "$nh" -ge 1 ] || die 22 "the key matches'
m "shipped: no row is fine"         '[ "$nh" -ge 1 ] || die 22 "no dated row' 'true || die 22 "no dated row'
m "shipped: the header is a row"    "grep -nE '^\\| [0-9]{4}-.* \\|\$' \"\$W/cur\" | grep -F" "grep -nE '^\\| .* \\|\$' \"\$W/cur\" | grep -F"
m "shipped: a commit of N rows"     '[ "$na" -eq 1 ] || die 22 "commit' '[ "$na" -ge 1 ] || die 22 "commit'
m "shipped: a row edited since"     '[ -s "$W/hits" ] || die 22 "the row commit' 'true || die 22 "the row commit'
m "shipped: commit read fails open" '|| die 3 "could not read commit' '|| true "could not read commit'
m "shipped: the same fix twice"     '&& die 4 "already marked' '&& true "already marked'
m "shipped: any fix text"           '[[ "$SFIX" =~ ^([A-Za-z0-9_.-]+/[A-Za-z0-9_.-]+@)?[0-9a-f]{7,40}$ ]] || die 22' 'true || die 22'
m "shipped: an empty key"           '[ -n "$SROW" ] || die 22' 'true || die 22'
m "shipped: no date in the mark"    'new="${old% |}; fixed: $SFIX $SDATE |"' 'new="${old% |}; fixed: $SFIX |"'
m "shipped: the mark replaces the cell" 'new="${old% |}; fixed:' 'new="${old% | *} | fixed:'
m "shipped: dry run sends"          'printf '"'"'%s\n'"'"' "$new"; exit 0' 'printf '"'"'%s\n'"'"' "$new"'
m "shipped: a stray argument"       '    [ "$#" -eq 0 ] && [ -z "$ROWFILE" ] || usage
    [[ "$SFIX"' '    [[ "$SFIX"'
m "count: earliest mark counts"     "| sort | tail -n 1)" "| sort | head -n 1)"
m "count: since is exclusive"       '[[ ! "$latest" < "$SINCE" ]]' '[[ "$latest" > "$SINCE" ]]'
m "count: free-text fixed counts"   "MARK='fixed: ([A-Za-z0-9_.-]+/[A-Za-z0-9_.-]+@)?[0-9a-f]{7,40} [0-9]{4}-[0-9]{2}-[0-9]{2}'" "MARK='fixed: [^ ]+'"
m "count: any since text"           '|| die 22 "--since takes YYYY-MM-DD"' '|| true'
m "count: since without count"      '[ -z "$SINCE" ] || [ "$MODE" = count ] || usage' ':'
echo "perturb-friction-row: $red red, $notred still green, $na not applied"; [ "$notred" -eq 0 ] && [ "$na" -eq 0 ]
