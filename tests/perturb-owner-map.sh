#!/usr/bin/env bash
# By hand, not under run.sh: one mutation per rule of scripts/owner-map.sh, applied to a COPY; each must turn
# tests/test-owner-map.sh red. A mutation whose text is not found prints NOT APPLIED and fails the harness.
# Not mutated, because the script's own earlier check hides them (second lines of defence, read by eye): the second
# symlink test under the lock, the "other lines would change" comparison, the "map changed while the lock was held"
# comparison, and the plain-file test before the lock.
set -uo pipefail
R="$(cd "$(dirname "$0")/.." && pwd)"
T=$(mktemp -d "${XDG_RUNTIME_DIR:-$HOME/.cache}/perturb-om.XXXXXX") || exit 2
trap 'rm -rf -- "$T"' EXIT
cd "$T" || exit 2          # a mutant that accepts a relative map path writes here, not into the repo
red=0; notred=0; na=0
OWNER_MAP_SCRIPT="$R/scripts/owner-map.sh" timeout 120 bash "$R/tests/test-owner-map.sh" >/dev/null 2>&1 || { echo "control: the suite is red on the unmutated script"; exit 2; }
echo "control: the suite is green on the unmutated script"
m() {
  cp "$R/scripts/owner-map.sh" "$T/s.sh"
  OLD="$2" NEW="$3" python3 -I - "$T/s.sh" <<'P'
import os, sys
p = sys.argv[1]; t = open(p, encoding="utf-8").read(); o = os.environ["OLD"]
if t.count(o) != 1: sys.exit(3)
open(p, "w", encoding="utf-8").write(t.replace(o, os.environ["NEW"]))
P
  if [ $? -ne 0 ]; then echo "$1: NOT APPLIED"; na=$((na+1)); return; fi
  if OWNER_MAP_SCRIPT="$T/s.sh" timeout 120 bash "$R/tests/test-owner-map.sh" >/dev/null 2>&1; then echo "$1: STILL GREEN"; notred=$((notred+1)); else echo "$1: red"; red=$((red+1)); fi
}
m "no lock"                         'flock -w "${DREAMTEAM_OWNER_MAP_WAIT:-10}" 9 || fail "the lock is held (another change is being made)" 75' ':'
m "a held lock is a plain failure"  '"the lock is held (another change is being made)" 75' '"the lock is held (another change is being made)" 1'
m "add moves another lane's key"    '[ "$cur" = "$lane" ] || fail "$key is $cur in the map; use set to move it to $lane" 3' ':'
m "no backup"                       'cp -p -- "$MAP" "$bak" || fail "the backup could not be made: nothing written"' ':'
m "a symlinked map is read"         '[ ! -L "$MAP" ] || fail "the map is a symlink: refused"
if [ -e "$MAP" ]' 'if [ -e "$MAP" ]'
m "a symlinked lock is opened"      'if [ -L "$LOCK" ] || {' 'if false || {'
m "duplicates of the key kept"      '{ if (!done) { print ENVIRON["NEW"]; done = 1 } ; next }' '{ print ENVIRON["NEW"]; done = 1; next }'
m "a set line moves to the end"     '{ if (!done) { print ENVIRON["NEW"]; done = 1 } ; next }' '{ next }'
m "an identical set still writes"   'if [ "$n" -eq 1 ] && LOOKUP="$key" NEW="$new" awk' 'if false && LOOKUP="$key" NEW="$new" awk'
m "any key accepted"                '[[ "$key" =~ ^[A-Za-z0-9._-]+(/[A-Za-z0-9._-]+)?$ ]] ||' 'true ||'
m "dot-dot keys accepted"           'case "/$key/" in */./*|*/../*) fail "the key must not be . or .." 22 ;; esac' ':'
m "any lane accepted"               '[[ "$lane" =~ ^[a-z0-9][a-z0-9-]{0,62}$ ]] ||' 'true ||'
m "a tab in the note accepted"      'fail "the note holds a tab or a newline" 22' ':'
m "a relative map path accepted"    'case "$MAP" in /*) ;; *) fail "the map path must be absolute" 22 ;; esac' ':'
m "the mode is not kept"            'chmod --reference="$MAP" -- "$tmp" 2>/dev/null || true' ':'
m "get always succeeds"             'lookup "$key"; exit $?' 'lookup "$key"; exit 0'
m "the note is dropped"             '[ -n "$note" ] && new="$new"$'"'"'\t'"'"'"$note"' ':'
m "usage errors are not 22"         'usage() { echo "usage: owner-map.sh get <key> | list | add <key> <lane> [note] | set <key> <lane> [note]" >&2; exit 22; }' 'usage() { exit 1; }'
echo "perturb-owner-map: $red red, $notred still green, $na not applied"; [ "$notred" -eq 0 ] && [ "$na" -eq 0 ]
