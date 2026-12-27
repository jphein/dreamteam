#!/usr/bin/env bash
# By hand, not under run.sh: one mutation per rule of the checks' JSON sidecar (dreamteam#199), applied to a COPY of the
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
m "a sidecar without the switch"       check-line "$L" 'if [ "${CHECK_LINE_JSON:-0}" = 1 ] && ! _check_sidecar' 'if ! _check_sidecar'
m "a failed sidecar leaves no fact"    check-line "$L" 'fact="$fact, json sidecar not written"; line=' 'line='
m "a failed sidecar fails the line"    check-line "$L" 'fact="$fact, json sidecar not written"; line="CHECK ${name} ${st} · ${fact} · ${nxt}"' 'return 1'
m "the old sidecar survives a failure" check-line "$L" 'rm -f -- "$dir/$name.json" 2>/dev/null' ':'
m "a symlinked items file is read"     check-line "$L" ' && [ ! -L "$CHECK_LINE_ITEMS" ]' ''
m "a directory as items is read"       check-line "$L" '[ -f "$CHECK_LINE_ITEMS" ] && ' ''
m "a non-object from jq accepted"      check-line "$L" '&& [[ "$obj" == \{*\} ]]' '&& true'
m "rows not split into fields"         check-line "$L" 'split("\t")' '[.]'
m "empty rows kept"                    check-line "$L" 'select(length > 0) | ' ''
m "no ts"                              check-line "$L" 'ts: $ts, ' ''
m "ts in local time"                   check-line "$L" 'ts=$(date -u +%Y-%m-%dT%H:%M:%SZ' 'ts=$(TZ=Asia/Tokyo date +%Y-%m-%dT%H:%M:%SZ'
m "no schema number"                   check-line "$L" 'schema: 1, ' ''
m "the line is not in the sidecar"     check-line "$L" 'line: $line,' 'line: "",'
m "a second source for the fact"       check-line "$L" '_check_sidecar "$dir" "$name" "$st" "$fact" "$nxt" "$line"' '_check_sidecar "$dir" "$name" "$st" "$3" "$nxt" "$line"'
m "the sidecar written in place"       check-line "$L" 'mv -T -f "$tmp" "$dir/$name.json" 2>/dev/null' 'cat "$tmp" > "$dir/$name.json" && rm -f "$tmp"'
m "the switch changes stdout"          check-line "$L" "  printf '%s\\n' \"\$line\"   # never echo" "  [ \"\${CHECK_LINE_JSON:-0}\" = 1 ] || printf '%s\\n' \"\$line\"   # never echo"   # repointed: dreamteam#640 r2 (printf)
m "unpushed: inherited switch"         unpushed-commits unpushed-commits-check.sh 'LIST=0; CHECK_LINE_JSON=0; unset CHECK_LINE_ITEMS' 'LIST=0'
m "unpushed: --json not an argument"   unpushed-commits unpushed-commits-check.sh '  --json) CHECK_LINE_JSON=1 ;;' '  --json) ;;'
m "unpushed: no rows"                  unpushed-commits unpushed-commits-check.sh 'CHECK_LINE_ITEMS=$listf ' ': '
m "conflicts: inherited switch"        sync-conflicts sync-conflicts-check.sh 'LIST=0; CHECK_LINE_JSON=0; unset CHECK_LINE_ITEMS' 'LIST=0'
m "conflicts: --json not an argument"  sync-conflicts sync-conflicts-check.sh '  --json) CHECK_LINE_JSON=1 ;;' '  --json) ;;'
m "conflicts: no rows"                 sync-conflicts sync-conflicts-check.sh 'CHECK_LINE_ITEMS=$listf ' ': '
m "interface: inherited switch"        interface-issues interface-issues-check.sh 'W=""; CHECK_LINE_JSON=0; unset CHECK_LINE_ITEMS' 'W=""'
m "interface: no rows on warn"         interface-issues interface-issues-check.sh 'CHECK_LINE_ITEMS="$W/stale.sorted" judged warn' 'judged warn'
m "interface: --json not an argument"  interface-issues interface-issues-check.sh '"bad arguments"; CHECK_LINE_JSON=1 ;;' '"bad arguments" ;;'
m "interface: --json takes extras"     interface-issues interface-issues-check.sh '--json) [ "$#" -eq 1 ] || die 22 "bad arguments"; CHECK_LINE_JSON=1 ;;' '--json) CHECK_LINE_JSON=1 ;;'
m "r3: the sidecar keeps mktemp's 0600"  check-line lib/check-line.sh  '&& chmod 0640 "$tmp" 2>/dev/null && mv -T' '&& mv -T'
m "r3: lossy rows carry no raw bytes"    check-line lib/check-line.sh  '(if $raw == "" then {} else {items_lossy: true, items_raw_b64: $raw} end)' '{}'
m "r3: every sidecar is flagged lossy"   check-line lib/check-line.sh  '[ "$lossy" != true ] || {' 'false || {'
m "r3: a run without --json writes a sidecar (sync)" sync-conflicts lib/check-line.sh 'if [ "${CHECK_LINE_JSON:-0}" = 1 ] && ! _check_sidecar' 'if ! _check_sidecar'
m "r3: the line without --json differs from main's (sync)" sync-conflicts sync-conflicts-check.sh 'fact="$total conflict copies ($parts), $age$skipnote"' 'fact="$total conflict copies ($parts),  $age$skipnote"'
m "r3: the line without --json differs from main's (unpushed)" unpushed-commits lib/check-line.sh 'if [ "${CHECK_LINE_JSON:-0}" = 1 ] && ! _check_sidecar' 'if ! _check_sidecar'
m "r3: the line without --json differs from main's (interface)" interface-issues lib/check-line.sh 'if [ "${CHECK_LINE_JSON:-0}" = 1 ] && ! _check_sidecar' 'if ! _check_sidecar'
# dreamteam#640 r2: stdout is the line byte for byte (printf, never echo: xpg_echo decodes a fact's \x escapes)
m "640 r2: the published line is echoed"  check-line lib/check-line.sh  "  printf '%s\\n' \"\$line\"   # never echo" "  echo \"\$line\"   # never echo"
m "640 r2: the refused line is echoed"    check-line lib/check-line.sh  "    printf '%s\\n' \"\$line\"; return 1" "    echo \"\$line\"; return 1"
echo "perturb-check-json: $red red, $notred still green, $na not applied"; [ "$notred" -eq 0 ] && [ "$na" -eq 0 ]
