#!/usr/bin/env bash
# By hand, not under run.sh: one mutation per rule of scripts/owner-map.sh, applied to a COPY; each must turn
# tests/test-owner-map.sh red. A mutation whose text is not found prints NOT APPLIED and fails the harness.
# Not mutated, because an earlier check of the same thing hides them (second lines of defence, read by eye): the
# second symlink test under the lock, the shell's own byte comparison after the change is computed (the change
# makes the same comparison first), the "map changed while the lock was held" comparison, and the plain-file test
# before the lock.
set -uo pipefail
# a .py mutant must never run a previous break's bytecode (tests/test-perturb-bytecode.sh)
export PYTHONDONTWRITEBYTECODE=1 PYTHONPYCACHEPREFIX=/dev/null/pyc
R="$(cd "$(dirname "$0")/.." && pwd)"
T=$(mktemp -d "${XDG_RUNTIME_DIR:-$HOME/.cache}/perturb-om.XXXXXX") || exit 2
trap 'rm -rf -- "$T"' EXIT
cd "$T" || exit 2          # a mutant that accepts a relative map path writes here, not into the repo
red=0; notred=0; na=0
OWNER_MAP_SCRIPT="$R/scripts/owner-map.sh" timeout 180 bash "$R/tests/test-owner-map.sh" >/dev/null 2>&1 || { echo "control: the suite is red on the unmutated script"; exit 2; }
echo "control: the suite is green on the unmutated script"
m() {
  [[ -z "${ONLY:-}" || $1 =~ $ONLY ]] || return 0
  cp "$R/scripts/owner-map.sh" "$T/s.sh"
  OLD="$2" NEW="$3" python3 -I - "$T/s.sh" <<'P'
import os, sys
p = sys.argv[1]; t = open(p, encoding="utf-8").read(); o = os.environ["OLD"]
if t.count(o) != 1: sys.exit(3)
open(p, "w", encoding="utf-8").write(t.replace(o, os.environ["NEW"]))
P
  if [ $? -ne 0 ]; then echo "$1: NOT APPLIED"; na=$((na+1)); return; fi
  if OWNER_MAP_SCRIPT="$T/s.sh" timeout 180 bash "$R/tests/test-owner-map.sh" >/dev/null 2>&1; then echo "$1: STILL GREEN"; notred=$((notred+1)); else echo "$1: red"; red=$((red+1)); fi
}
m "no lock"                              'flock -w "${DREAMTEAM_OWNER_MAP_WAIT:-10}" 9 || fail "the lock is held (another change is being made)" 75' ':'
m "a held lock is a plain failure"       '"the lock is held (another change is being made)" 75' '"the lock is held (another change is being made)" 1'
m "add moves another lane's key"         'if verb == "add" and cur != lane:' 'if False:'
m "no backup"                            'if [ -s "$old" ]; then
  stamp=' 'if false; then
  stamp='
m "duplicates folded without --merge"    'if len(hits) > 1 and merge != "1":' 'if False:'
m "--merge is ignored"                   'if len(hits) > 1 and merge != "1":' 'if len(hits) > 1:'
m "a new note replaces the old"          'if note: notes.append(note.encode())' 'if note: notes = [note.encode()]'
m "a folded line loses its note"         'notes = [n for n in notes if n]' 'notes = [n for n in notes[:1] if n]'
m "a move needs no note"                 'if cur != lane and not note:' 'if False:'
m "a note needs no date"                 '^([0-9]{4}-[0-9]{2}-[0-9]{2})\ [^[:space:]] ]]' '^(.*) ]]'
m "the date alone is a note"             '^([0-9]{4}-[0-9]{2}-[0-9]{2})\ [^[:space:]] ]]' '^([0-9]{4}-[0-9]{2}-[0-9]{2}) ]]'
m "February 30 is a date"                '[ "$(date -u -d "$d" +%Y-%m-%d 2>/dev/null)" = "$d" ] ||' 'true ||'
m "an identical call still writes"       'if cur == lane and not note and len(hits) == 1:' 'if False:'
m "a set line moves to the end"          '    if i == first: out_lines.append(new + ending)           # the key'"'"'s line keeps its own ending, newline or none
    elif i in drop: continue' '    if i in hits: continue'
m "the target line gets a newline"       'out_lines.append(new + ending)' 'out_lines.append(new + b"\n")'
m "an untargeted last record gets a newline" '    else: out_lines.append(raw)' '    else: out_lines.append(raw if raw.endswith(b"\n") else raw + b"\n")'
m "an add always puts a newline first"   'sep = b"\n" if data and not data.endswith(b"\n") else b""' 'sep = b"\n" if data else b""'
m "an add never puts a newline first"    'sep = b"\n" if data and not data.endswith(b"\n") else b""' 'sep = b""'
m "a lone CR starts a line"              'lines = nl_lines(data)  ' 'lines = data.splitlines(keepends=True)  #'
m "control bytes accepted in a note"     'has_control "$note" && fail' 'false && fail'
m "only tab and newline refused in a note" '[[ "$1" == *[[:cntrl:]]* ]]' '[[ "$1" == *[$'"'"'\t\n\r'"'"']* ]]'
m "any key accepted"                     '[[ "$key" =~ ^[A-Za-z0-9._-]+(/[A-Za-z0-9._-]+)?$ ]] ||' 'true ||'
m "dot-dot keys accepted"                'case "/$key/" in */./*|*/../*) fail "the key must not be . or .." 22 ;; esac' ':'
m "any lane accepted"                    '[[ "$lane" =~ ^[a-z0-9][a-z0-9-]{0,62}$ ]] ||' 'true ||'
m "a relative map path accepted"         'case "$MAP" in /*) ;; *) fail "the map path must be absolute" 22 ;; esac' ':'
m "the mode is not kept"                 'chmod --reference="$BASE" -- "$tmp" 2>/dev/null || true' ':'
m "get always succeeds"                  'lookup "$key"; exit $?' 'lookup "$key"; exit 0'
m "get takes --merge"                    'case "$verb" in add|set) if [ "${1:-}" = --merge ]' 'case "$verb" in add|set|get) if [ "${1:-}" = --merge ]'
m "usage errors are not 22"              '>&2; exit 22; }
fail()' '>&2; exit 1; }
fail()'
# round 2 (xreview round 1): symlinked components, opens proven after the open, an exclusive backup, queued writers
m "r2: a symlinked map directory is entered"     '  cd -- "$a" 2>/dev/null || fail "no directory $a"
  [ "$(pwd -P)" = "$a" ] || fail' '  cd -- "$a" 2>/dev/null || fail "no directory $a"
  true || fail'
m "r2: dirs are made through a symlink"          '      [ "$(pwd -P)" = "$a" ] || fail' '      true || fail'
m "r2: a map swapped before its open is read"    '    opened_plain 8 "$BASE" && return 0' '    return 0'
m "r4: a reader fails when a writer publishes under it" '    [ ! -L "$BASE" ] && [ -f "$BASE" ] || break' '    break'
m "r2: a taken backup name is fatal"             '&& [ "$n" -lt 9 ] ||' '&& false ||'
m "r2: the map is written in place"              'mv -T -f -- "$tmp" "$BASE" || fail "the map could not be replaced"' '{ cat -- "$tmp" > "$BASE" && rm -f -- "$tmp"; } || fail "the map could not be replaced"'
m "r2: a queued writer works from before its wait" 'flock -w "${DREAMTEAM_OWNER_MAP_WAIT:-10}" 9 || fail "the lock is held (another change is being made)" 75' 'PRE=$(mktemp ./.repo-owners.XXXXXX); cat -- "$BASE" > "$PRE" 2>/dev/null; flock -w "${DREAMTEAM_OWNER_MAP_WAIT:-10}" 9 || { rm -f "$PRE"; fail "the lock is held (another change is being made)" 75; }; [ ! -s "$PRE" ] || cat "$PRE" > "$BASE"; rm -f "$PRE"'
# round 3 (xreview round 2)
m "r3: the backup is created through a symlink or over a file" '"new":  os.O_WRONLY | os.O_APPEND | os.O_CREAT | os.O_EXCL | os.O_NOFOLLOW}[how]' '"new":  os.O_WRONLY | os.O_APPEND | os.O_CREAT}[how]'
m "r3: the backup may be opened over a file"     '"new":  os.O_WRONLY | os.O_APPEND | os.O_CREAT | os.O_EXCL | os.O_NOFOLLOW}[how]' '"new":  os.O_WRONLY | os.O_APPEND | os.O_CREAT | os.O_NOFOLLOW}[how]'
m "r3: the lock is opened through a symlink"     'flags = {"lock": os.O_WRONLY | os.O_APPEND | os.O_CREAT | os.O_NOFOLLOW,' 'flags = {"lock": os.O_WRONLY | os.O_APPEND | os.O_CREAT,'
m "r3: the lock is opened by the shell"          'nofollow_open lock "$LOCK" || fail "the lock file could not be opened without following a symlink (${NFE}): refused"
exec 9>> "/proc/$NFP/fd/$NFD" || { nofollow_close; fail "the lock file could not be opened"; }' 'exec 9>> "$LOCK" || fail "the lock file could not be opened"'
m "r3: a symlink hidden by .. is not looked at"  '    [ ! -L "${p:-/}" ] || fail' '    true || fail'
m "r3: the writer publishes before the reader's point" 'pause before-publish
mv -T -f -- "$tmp" "$BASE" || fail "the map could not be replaced"' 'mv -T -f -- "$tmp" "$BASE" || fail "the map could not be replaced"
pause before-publish'
# round 4 (xreview round 3)
m "r4: path components are split by an unquoted expansion" '  for c in "${comps[@]}"; do
    case "$c" in ""|.) continue ;;' '  local IFS=/; set +f
  for c in $orig; do
    case "$c" in ""|.) continue ;;'
# round 5 (the lead's in-branch fix on the round-4 MERGE)
m "r5: a queued writer never says it is about to wait" 'flock -n 9 || { pause about-to-wait; flock -w' 'flock -n 9 || { flock -w'
m "r5: every writer stops at about-to-wait, queued or not" 'flock -n 9 || { pause about-to-wait; flock -w' 'false || { pause about-to-wait; flock -w'
# known lanes (Sen 2026-12-22 14:3x): a retired lane cannot hold an owner
m "kl: add/set take any lane"              '*) fail "$lane is not a known lane' '*) : "$lane is not a known lane'
m "kl: no names readable passes"           'KNOWN=$(known_lanes) && [ -n "$KNOWN" ] || fail' 'KNOWN=$(known_lanes) || true; [ -n "$KNOWN" ] || true || fail'
m "kl: a seam name is taken unchecked"     '[[ "$l" =~ ^[a-z0-9][a-z0-9-]{0,62}$ ]] && printf' 'printf'
m "kl: the match is a substring"           "case \$'\\n'\"\$KNOWN\"\$'\\n' in *\$'\\n'\"\$lane\"\$'\\n'*) ;;" "case \"\$KNOWN\" in *\"\$lane\"*) ;;"
m "kl: check passes every line"            'NF >= 2 && !($2 in ok) { print' 'NF >= 2 && 0 { print'
m "kl: check exits 0 on an unknown lane"   'END { exit bad ? 1 : 0 }' 'END { exit 0 }'
# the reader of the real sources, mutated in a copy the suite takes through KNOWN_LANES_PY
mp() {
  [[ -z "${ONLY:-}" || $1 =~ $ONLY ]] || return 0
  cp "$R/scripts/lib/known_lanes.py" "$T/kl.py"
  OLD="$2" NEW="$3" python3 -I - "$T/kl.py" <<'P'
import os, sys
p = sys.argv[1]; t = open(p, encoding="utf-8").read(); o = os.environ["OLD"]
if t.count(o) != 1: sys.exit(3)
open(p, "w", encoding="utf-8").write(t.replace(o, os.environ["NEW"]))
P
  if [ $? -ne 0 ]; then echo "$1: NOT APPLIED"; na=$((na+1)); return; fi
  if KNOWN_LANES_PY="$T/kl.py" OWNER_MAP_SCRIPT="$R/scripts/owner-map.sh" timeout 180 bash "$R/tests/test-owner-map.sh" >/dev/null 2>&1; then echo "$1: STILL GREEN"; notred=$((notred+1)); else echo "$1: red"; red=$((red+1)); fi
}
mp "kl.py: a retired catalog id counts"    'if str(a.get("status", "active")).lower() == "active":' 'if True:'
mp "kl.py: the overlay is not read"        'extra = (cfg.get("ownerMap") or {}).get("knownLanes")' 'extra = None'
mp "kl.py: no source still exits 0"        'return 0 if read and good else 1' 'return 0'
mp "kl.py: the catalog is not read"        '            if agents:
                read += 1' '            if False:
                read += 1'
mp "kl.py: aliases are not read"           'al = a.get("aliases")' 'al = None'
mp "kl.py: an aliases string is split"     'if isinstance(al, list):' 'if al:'
echo "perturb-owner-map: $red red, $notred still green, $na not applied"; [ "$notred" -eq 0 ] && [ "$na" -eq 0 ]
