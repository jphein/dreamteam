#!/usr/bin/env bash
# By hand (not under run.sh): one mutation per rule of scripts/hook-load-check.sh. Each mutant is a COPY of the repo's
# scripts dir with one literal replacement (python, first occurrence); a replacement whose text is not found is NOT
# APPLIED and fails the run, as does one that does not parse; tests/test-hook-load-check.sh must then go RED by a
# failing assertion. An unchanged copy runs first as the control and must stay GREEN.
set -uo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
W="$(mktemp -d)"; trap 'rm -rf -- "$W"' EXIT
n=0; dead=0; bad=0
mkcopy() { rm -rf -- "$W/r"; mkdir -p "$W/r"; cp -r "$ROOT/scripts" "$ROOT/tests" "$ROOT/systemd" "$W/r/"; }
mkcopy
if bash "$W/r/tests/test-hook-load-check.sh" >/dev/null 2>&1; then echo "CONTROL GREEN: the unchanged copy passes"
else echo "CONTROL RED: the unchanged copy fails; no mutant result means anything"; exit 1; fi
mut() {   # mut <name> <old text> <new text>
  local name="$1" out rc; n=$((n+1)); mkcopy
  if ! python3 -I - "$W/r/scripts/hook-load-check.sh" "$2" "$3" <<'PY'
import sys
p, o, nw = sys.argv[1:4]
s = open(p).read()
if o not in s: sys.exit(1)
open(p, 'w').write(s.replace(o, nw, 1))
PY
  then echo "NOT APPLIED: $name"; bad=$((bad+1)); return; fi
  bash -n "$W/r/scripts/hook-load-check.sh" || { echo "BUILD ERROR: $name"; bad=$((bad+1)); return; }
  out=$(bash "$W/r/tests/test-hook-load-check.sh" 2>&1); rc=$?
  if [ "$rc" -ne 0 ] && grep -q '^FAIL:' <<< "$out"; then dead=$((dead+1)); echo "RED  $name  <- $(grep -m1 '^FAIL:' <<< "$out" | cut -c7-110)"
  else echo "GREEN (SURVIVED) $name"; fi
}
mut "H1 a session loaded before the change passes" '  [ "$loaded" -gt "$changed" ] && continue' '  continue'
mut "H2 any Reloaded text counts (not only local_command lines)" "grep -F '\"subtype\":\"local_command\"' | " ''
mut "H3 the whole transcript is read (no scan window)" 'tail -c "$((SCAN * 1048576))" -- "$t"' 'cat -- "$t"'
mut "H4 comm not checked" '  [[ "$comm" == claude || "$comm" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]] || continue' '  :'
mut "H5 kind not checked" '  [ "$kind" = interactive ] || continue' '  :'
mut "H6 a reused pid counts as the session" '  [ -z "$pstart" ] || [ "$pstart" = "$st" ] || continue' '  :'
mut "H7 a stale session with no transcript is passed" '    stale=$((stale + 1)); names="${names:+$names, }$who ($(when "$started"), no transcript)"; continue' '    continue'
mut "H8 a symlinked hooks.json is read" 'if [ -L "$HOOKS" ] || [ ! -f "$HOOKS" ]' 'if [ ! -f "$HOOKS" ]'
mut "H9 the scan setting not checked" 'if ! { [[ "$SCAN" =~ ^[1-9][0-9]{0,4}$ ]]; }; then' 'if false; then'
mut "H10 mtime instead of ctime" 'changed=$(stat -c %Z -- "$HOOKS" 2>/dev/null)' 'changed=$(stat -c %Y -- "$HOOKS" 2>/dev/null)'
mut "H11 a reload before the change counts" '  if [ -n "$ts" ]; then r=$(date -d "$ts" +%s 2>/dev/null) && [ "$r" -gt "$loaded" ] && loaded=$r; fi' '  [ -n "$ts" ] && loaded=$(( changed + 2 ))'
mut "H12 the sessions dir not checked" '[ -d "$SESS" ] && [ -r "$SESS" ] && [ -x "$SESS" ] ||' 'true ||'
echo "----"; echo "mutants: $n, red: $dead, not applied or not built: $bad"
[ "$dead" -eq "$n" ] && [ "$bad" -eq 0 ]
