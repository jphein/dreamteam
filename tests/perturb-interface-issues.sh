#!/usr/bin/env bash
# By hand, not under run.sh: one mutation per rule of scripts/interface-issues-check.sh, applied to a COPY; each must
# turn tests/test-interface-issues.sh red. A mutation whose text is not found prints NOT APPLIED and fails the harness.
set -uo pipefail
R="$(cd "$(dirname "$0")/.." && pwd)"
T=$(mktemp -d "${XDG_RUNTIME_DIR:-$HOME/.cache}/perturb-iface.XXXXXX") || exit 2
trap 'rm -rf -- "$T"' EXIT
red=0; notred=0; na=0
m() {
  cp "$R/scripts/interface-issues-check.sh" "$T/s.sh"
  OLD="$2" NEW="$3" python3 -I - "$T/s.sh" <<'P'
import os, sys
p = sys.argv[1]; t = open(p, encoding="utf-8").read(); o = os.environ["OLD"]
if t.count(o) != 1: sys.exit(3)
open(p, "w", encoding="utf-8").write(t.replace(o, os.environ["NEW"]))
P
  if [ $? -ne 0 ]; then echo "$1: NOT APPLIED"; na=$((na+1)); return; fi
  if IFACE_SCRIPT="$T/s.sh" CLAUDE_PLUGIN_ROOT="$R" timeout 120 bash "$R/tests/test-interface-issues.sh" >/dev/null 2>&1; then echo "$1: STILL GREEN"; notred=$((notred+1)); else echo "$1: red"; red=$((red+1)); fi
}
m "incomplete accepted"        '.incomplete_results == false and ' ''
m "a second page accepted"     ' and .total_count == (.items | length)' ''
m "a failed search is a zero"  '|| die 0 "the issue search for $q did not answer"' '|| continue'
m "the edge is fresh"          'if [ "$t" -le "$cut" ]; then' 'if [ "$t" -lt "$cut" ]; then'
m "full name not looked up"    'local o="${MAP[$1]:-${MAP[${1#*/}]:-}}"' 'local o="${MAP[${1#*/}]:-}"'
m "repo name not looked up"    'local o="${MAP[$1]:-${MAP[${1#*/}]:-}}"' 'local o="${MAP[$1]:-}"'
m "a symlinked map read"       '[ -L "$owners" ] && die 1 "the owner map is a symlink"' ':'
m "a missing map is empty"     '[ -f "$owners" ] || die 1 "the owner map is missing"' ':'
m "an unreadable map is empty" 'cat -- "$owners" > "$W/map" 2>/dev/null || die 1 "the owner map could not be read"' 'cat -- "$owners" > "$W/map" 2>/dev/null || true'
m "no lead fallback"           "printf '%s' \"\$o\" || printf '%s' \"\$lead\"" "printf '%s' \"\$o\" || printf '%s' nobody"
m "tell cannot be switched off" '[ "${DREAMTEAM_IFACE_TELL:-1}" = 0 ] && exit "$rc"' ':'
m "a lane gets every issue"    '$1 == l { printf' '{ printf'
m "items not validated"        'jq -e '"'"'all(.items[];' 'jq -e '"'"'true or all(.items[];'
m "number zero accepted"       '. >= 1 and . == floor' '. >= 0 and . == floor'
m "any time string accepted"   'test("^[0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9]{2}:[0-9]{2}:[0-9]{2}Z$")' 'true'
m "a non-calendar time accepted" '&& [ "$(date -u -d "@$t" +%Y-%m-%dT%H:%M:%SZ 2>/dev/null)" = "$upd" ]' ''
m "title not checked"          'and (.title | type == "string"))' ')'
m "control characters kept"    'map(if . < 32 or (. >= 127 and . < 160) then 32 else . end)' 'map(.)'
m "titles not in the message"  '"%s%s \"%s\" (untouched %s d)", (n++ ? "; " : ""), $2, $4, $3' '"%s%s (untouched %s d)", (n++ ? "; " : ""), $2, $3'
m "list publish failure ignored" '|| die 0 "the stale list could not be published"' '|| true'
m "messages from the old list" 'for lane in $(cut -f1 "$W/stale.sorted" | sort -u); do' 'for lane in $(cut -f1 "$listf" | sort -u); do'
m "no EXIT publisher"          'trap finish EXIT' 'trap '"'"'[ -n "$W" ] \&\& rm -rf -- "$W"'"'"' EXIT'
m "TERM not trapped"           "trap 'WHY=\"stopped by a signal (the unit timed out or was stopped)\"; exit 143' TERM INT HUP" ':'
m "a unit failure is silent"   'st=${3:-none}; die 0 "the unit failed' 'DONE=1; exit 0; die 0 "the unit failed'
m "any qualifier accepted"     '[[ "$q" =~ ^(user|org):' '[[ "user:$q" =~ ^(user|org):'
m "stale days not validated"   '[[ "$DAYS" =~ ^[0-9]{1,3}$ ]] ||' 'true ||'
m "the map's last record dropped" 'mapfile -t MAPLINES < "$W/map"' 'MAPLINES=(); while IFS= read -r x; do MAPLINES+=("$x"); done < "$W/map"'
m "an unpublished line still mails" 'then DONE=1; return 0; fi; WHY="the line could not be published"; exit 1; }' 'then :; fi; DONE=1; return 0; }'
m "days read as octal"         'DAYS=$((10#$DAYS))' 'DAYS=$((DAYS))'
m "the label not asked"        'q="$q label:interface state:open"' 'q="$q state:open"'
echo "perturb-interface-issues: $red red, $notred still green, $na not applied"; [ "$notred" -eq 0 ] && [ "$na" -eq 0 ]
