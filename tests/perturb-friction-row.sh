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
m "duplicate not refused"        'if grep -qxF -- "$r" "$W/cur"; then die 4' 'if false; then die 4'
m "no retry on a stale write"    '&& [ "$try" -lt 3 ]; then continue; fi' '&& [ "$try" -lt 1 ]; then continue; fi'
m "retries without end"          '&& [ "$try" -lt 3 ]; then continue; fi' '&& [ "$try" -lt 99 ]; then continue; fi'
m "the write carries no sha"     "'{message:\$m, sha:\$s, branch:\$b, content:\$c}'" "'{message:\$m, sha:\"\", branch:\$b, content:\$c}'"
m "another branch"               '--arg b "$BRANCH"' '--arg b "other"'
m "private address allowed"      'die 22 "a row holds a private network address' 'true "a row holds a private network address'
m "e-mail address allowed"       'die 22 "a row holds an e-mail address' 'true "a row holds an e-mail address'
m "pipes not escaped"            's=${s//\\|/|}; s=${s//|/\\|}' 's=$s'
m "three cells pass as a row"    "'^\\| .+ \\| .+ \\| .+ \\| .+ \\|\$'" "'^\\| .+ \\| .+ \\| .+ \\|\$'"
m "a line break allowed"         'die 22 "a cell holds a line break' 'true "a cell holds a line break'
m "an empty cell allowed"        '[ -n "$s" ] || die 22 "an empty cell' '[ -n "$s" ] || true "an empty cell'
m "dry run sends"                'if [ "$DRY" -eq 1 ]; then' 'if [ "$DRY" -eq 7 ]; then'
m "no newline before the row"    '[ ! -s "$W/new" ] || [ -z "$(tail -c1 "$W/new")" ] || echo >> "$W/new"' ':'
m "symlinked row file read"      '[ -f "$ROWFILE" ] && [ ! -L "$ROWFILE" ] || die 22' '[ -f "$ROWFILE" ] || die 22'
m "name not reduced"             "| tr -cd 'A-Za-z0-9._@-' | cut -c1-40" "| cut -c1-40"
m "scratch left behind"          "trap 'rm -rf -- \"\${W:?}\"' EXIT" "trap ':' EXIT"
m "a refused write reads as 5"   'die 3 "the write was refused' 'die 5 "the write was refused'
echo "perturb-friction-row: $red red, $notred still green, $na not applied"; [ "$notred" -eq 0 ] && [ "$na" -eq 0 ]
