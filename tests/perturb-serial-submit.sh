#!/usr/bin/env bash
# By hand, not under run.sh: one mutation per rule of scripts/serial-submit.sh's --class option, its this-host path and its
# named queue error (frictions 36e3a0c, c692f83), applied to a COPY, each of which must turn tests/test-serial-submit.sh
# red. The unmutated copy runs first and must be green. A mutation whose text is not found exactly once prints NOT APPLIED
# and fails this harness. Each run is bounded (120 s). Run it under the host's heavy-run (--small; about 2 min).
# Equivalent, not listed: the "(cd ~ && ...)" of the local path (the remote commands name absolute paths or $HOME).
# Not listed: 9>&- on the other sleeps and on r()/rin() children (same fix as K1; the test kills a step only in the slot wait,
# and a remote call ends within its own SERIAL_SSH_TIMEOUT).
set -uo pipefail
R="$(cd "$(dirname "$0")/.." && pwd)"
mkdir -p "${XDG_CACHE_HOME:-$HOME/.cache}" || exit 2
T=$(mktemp -d "${XDG_CACHE_HOME:-$HOME/.cache}/perturb-serial-submit.XXXXXX") || exit 2
trap 'rm -rf -- "$T"' EXIT
red=0; notred=0; na=0
S=scripts/serial-submit.sh
copy() { rm -rf "$T/t"; mkdir -p "$T/t/scripts" "$T/t/tests"; cp "$R/$S" "$T/t/scripts/"; cp "$R/tests/test-serial-submit.sh" "$T/t/tests/"; }
copy; timeout 120 bash "$T/t/tests/test-serial-submit.sh" >/dev/null 2>&1 || { echo "perturb-serial-submit: the unmutated copy is not green: no mutant can be judged"; exit 2; }
m() {  # m <name> <old literal> <new literal>
  copy
  OLD="$2" NEW="$3" python3 -I -B - "$T/t/$S" <<'EOF'
import os, sys
p = sys.argv[1]; t = open(p, encoding="utf-8").read(); old = os.environ["OLD"]
if t.count(old) != 1: sys.exit(3)
open(p, "w", encoding="utf-8").write(t.replace(old, os.environ["NEW"]))
EOF
  if [ $? -ne 0 ]; then echo "$1: NOT APPLIED"; na=$((na+1)); return; fi
  if timeout 120 bash "$T/t/tests/test-serial-submit.sh" >/dev/null 2>&1; then echo "$1: STILL GREEN"; notred=$((notred+1)); else echo "$1: red"; red=$((red+1)); fi
}
m "C1 the class never reaches the submit"   'bash "$HR" ${CF:+"$CF"} --who' 'bash "$HR" --who'
m "C2 the queue read ignores the class"     '--queue --json${CF:+ $CF}"' '--queue --json"'
m "C3 any class is accepted"                '*) echo "serial-submit: --class is heavy, small or long" >&2; usage ;;' '*) CF="--$CLASS" ;;'
m "C4 heavy passes a flag"                  'heavy) CF="" ;;' 'heavy) CF="--heavy" ;;'
m "C5 the class is not handed to the host"  '"$HR" "$CF")' '"$HR")'
m "L1 this host still goes through ssh"     '&& [ "${HOST%%.*}" = "${THIS%%.*}" ] && LOCAL=1' '&& false && LOCAL=1'
m "L2 a full name never matches"            '[ "${HOST%%.*}" = "${THIS%%.*}" ]' '[ "$HOST" = "$THIS" ]'
m "L3 SERIAL_SSH does not win"              '[ -z "${SERIAL_SSH:-}" ] && [ -n "$THIS" ]' '[ -n "$THIS" ]'
m "L4 rin ignores the local path"           'rin() { if [ "$LOCAL" = 1 ]; then' 'rin() { if false; then'
m "E1 the queue error is not named"         '$( [ -s "$ERRF" ] && printf' '$( false && printf'
m "K1 the slot-wait sleep keeps the lock fd"  'sleep "$PS" 9>&-' 'sleep "$PS"'
echo "perturb-serial-submit: $red red, $notred still green, $na not applied"
[ "$notred" = 0 ] && [ "$na" = 0 ]
