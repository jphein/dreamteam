#!/usr/bin/env bash
# By hand, not under run.sh: one mutation per rule of the checks' JSON output (dreamteam#199), applied to a COPY of the
# tree's scripts/ in a scratch root; each must turn the named suite red. A mutation whose text is not found prints
# NOT APPLIED and fails the harness.
set -uo pipefail
R="$(cd "$(dirname "$0")/.." && pwd)"
T=$(mktemp -d "${XDG_RUNTIME_DIR:-$HOME/.cache}/perturb-json.XXXXXX") || exit 2
trap 'rm -rf -- "$T"' EXIT
red=0; notred=0; na=0
m() {   # m <label> <suite> <file under scripts/> <old> <new>
  rm -rf "$T/root"; mkdir -p "$T/root" && cp -r "$R/scripts" "$R/tests" "$R/systemd" "$R/docs" "$R/config.json" "$T/root/" || exit 2
  OLD="$4" NEW="$5" python3 -I - "$T/root/scripts/$3" <<'P'
import os, sys
p = sys.argv[1]; t = open(p, encoding="utf-8").read(); o = os.environ["OLD"]
if t.count(o) != 1: sys.exit(3)
open(p, "w", encoding="utf-8").write(t.replace(o, os.environ["NEW"]))
P
  if [ $? -ne 0 ]; then echo "$1: NOT APPLIED"; na=$((na+1)); return; fi
  if env -u IFACE_SCRIPT CLAUDE_PLUGIN_ROOT="$T/root" timeout 300 bash "$T/root/tests/test-$2.sh" >/dev/null 2>&1; then echo "$1: STILL GREEN"; notred=$((notred+1)); else echo "$1: red"; red=$((red+1)); fi
}
# control: the unmutated copy is green in all four suites, or no red below means anything
rm -rf "$T/root"; mkdir -p "$T/root" && cp -r "$R/scripts" "$R/tests" "$R/systemd" "$R/docs" "$R/config.json" "$T/root/" || exit 2
for s in check-line unpushed-commits sync-conflicts interface-issues; do
  env -u IFACE_SCRIPT CLAUDE_PLUGIN_ROOT="$T/root" timeout 300 bash "$T/root/tests/test-$s.sh" >/dev/null 2>&1 || { echo "control: test-$s.sh is red on the unmutated copy"; exit 2; }
done
echo "control: the unmutated copy is green in 4 suites"
L=lib/check-line.sh
m "the text line is printed too"       check-line "$L" '[ "${CHECK_LINE_JSON:-0}" = 1 ] || echo "$line"' 'echo "$line"'
m "a refused name says published"      check-line "$L" '_check_emit "$line" "${obj:-}" false; return 1' '_check_emit "$line" "${obj:-}" true; return 1'
m "an unpublished line says published" check-line "$L" '[ "${CHECK_LINE_JSON:-0}" = 1 ] && _check_emit "$line" "$obj" false' '[ "${CHECK_LINE_JSON:-0}" = 1 ] && _check_emit "$line" "$obj" true'
m "a symlinked items file is read"     check-line "$L" ' && [ ! -L "$CHECK_LINE_ITEMS" ]' ''
m "a directory as items is read"       check-line "$L" '[ -f "$CHECK_LINE_ITEMS" ] && ' ''
m "no jq still publishes"              check-line "$L" 'nothing printed, nothing published" >&2; return 1; }' 'nothing printed, nothing published" >&2; obj="{}"; }'
m "a non-object from jq accepted"      check-line "$L" ' && [[ "$obj" == \{*\} ]]' ''
m "rows not split into fields"         check-line "$L" 'split("\t")' '[.]'
m "empty rows kept"                    check-line "$L" 'select(length > 0) | ' ''
m "the sanitized fact not used"        check-line "$L" '--arg fact "$fact"' '--arg fact "$3"'
m "published is not appended"          check-line "$L" "printf '%s,\"published\":%s}\\n' \"\${2%\\}}\" \"\$3\"" "printf '%s\\n' \"\$2\""
m "unpushed: inherited switch"         unpushed-commits unpushed-commits-check.sh 'LIST=0; CHECK_LINE_JSON=0; unset CHECK_LINE_ITEMS' 'LIST=0'
m "unpushed: --json not an argument"   unpushed-commits unpushed-commits-check.sh '  --json) CHECK_LINE_JSON=1 ;;' '  --json) ;;'
m "unpushed: no rows"                  unpushed-commits unpushed-commits-check.sh 'CHECK_LINE_ITEMS=$listf ' ': '
m "conflicts: inherited switch"        sync-conflicts sync-conflicts-check.sh 'LIST=0; CHECK_LINE_JSON=0; unset CHECK_LINE_ITEMS' 'LIST=0'
m "conflicts: --json not an argument"  sync-conflicts sync-conflicts-check.sh '  --json) CHECK_LINE_JSON=1 ;;' '  --json) ;;'
m "conflicts: no rows"                 sync-conflicts sync-conflicts-check.sh 'CHECK_LINE_ITEMS=$listf ' ': '
m "interface: inherited switch"        interface-issues interface-issues-check.sh 'SAID=0; CHECK_LINE_JSON=0; unset CHECK_LINE_ITEMS' 'SAID=0'
m "interface: no rows on warn"         interface-issues interface-issues-check.sh 'CHECK_LINE_ITEMS="$W/stale.sorted" judged warn' 'judged warn'
m "interface: a failed run is silent"  interface-issues interface-issues-check.sh '[ "$SAID" = 0 ]; then check_line "$NAME" fail "${WHY:-the check ended before its line (exit $rc)}" "$OWNER" || rc=1' '[ "$SAID" = 0 ]; then check_line "$NAME" fail "${WHY:-the check ended before its line (exit $rc)}" "$OWNER" >/dev/null || rc=1'
m "interface: two objects in one run"  interface-issues interface-issues-check.sh 'judged() { SAID=1; if' 'judged() { if'
m "interface: --json takes extras"     interface-issues interface-issues-check.sh '--json) [ "$#" -eq 1 ] || die 22 "bad arguments"; CHECK_LINE_JSON=1 ;;' '--json) CHECK_LINE_JSON=1 ;;'
echo "perturb-check-json: $red red, $notred still green, $na not applied"; [ "$notred" -eq 0 ] && [ "$na" -eq 0 ]
