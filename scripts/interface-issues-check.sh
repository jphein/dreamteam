#!/usr/bin/env bash
# dreamteam — CHECK interface-issues: open `interface` issues nobody has touched for a week, per lane (docs/CHECKS.md).
#
#   interface-issues-check.sh            read the issues, publish the line, send each lane its one weekly line
#   interface-issues-check.sh --list     also print the stale issues (stdout), after the line
#   interface-issues-check.sh --unit-result <result> <status>
#                                        the unit's ExecStopPost: publish a fail line when the run itself failed
#                                        (systemd's $SERVICE_RESULT is not "success"), so the old line never stands
#
# Why (lead's pass step 3j, Flow row abd11c3e, 2026-12-01): lexicon files an `interface` issue per gap in a project's
# CLI (no --json, no --dry-run, no tests). The pass was meant to read them each week and was never run: on 12-01, 36
# were open and none had moved for 16 days. This check makes the read weekly and sends each owning lane its list.
#
# Line:  CHECK interface-issues ok   · 0 of N open interface issues untouched 7 d or more · weekly, owner Sen
#        CHECK …                warn · S of N open interface issues untouched 7 d or more: <lane> k, <lane> k, … · list: <file>
#        CHECK …                fail · <why> · owner Sen
# FAIL CLOSED: every way this run can end without a judged line publishes a fail line (one EXIT-trap publisher: bad
#        arguments and settings, a missing tool, TERM from the unit's timeout, any exit before the line), and nothing
#        is ever sent on a fail. What can fail:
#   read:  GitHub's issue search, REST only (`gh api`), one query per entry of $DREAMTEAM_IFACE_QUALIFIERS (default
#          "user:jphein org:techempower-org"): `<qualifier> label:interface state:open`. A query that fails, is not
#          the search shape, says it is incomplete, or holds more than one page is a fail: a partial read is no count.
#   items: EVERY item must carry a repository URL naming owner/repo, a positive whole number, an updated_at in
#          GitHub's UTC form (YYYY-MM-DDTHH:MM:SSZ, a real calendar time) and a string title; one that does not is a fail.
#   map:   the owner map $DREAMTEAM_REPO_OWNERS (default ~/.config/dreamteam/repo-owners.tsv, `<key><TAB><lane>`) must
#          be a regular file (not a symlink) that reads whole; missing, unreadable or symlinked is a fail. A repo is
#          looked up by `owner/repo`, then by its name; a repo the map does not name goes to the lead
#          ($DREAMTEAM_LEAD_MAIL, default `sen`). The same map the unpushed-commits check reads.
#   list:  the stale list is built and sorted in a scratch dir and published by rename; a failure there is a fail.
#          Messages are built from THIS run's list, never from a file an earlier run left.
# Stale: not updated for $DREAMTEAM_IFACE_STALE_DAYS days (default 7), on the clock $DREAMTEAM_NOW (epoch; default now).
# Tell:  each lane with a stale issue gets ONE message per run naming its issues with their titles (control
#        characters stripped, 80 characters each), sent with $DREAMTEAM_MAIL_CMD (default `agent-mail send`).
#        DREAMTEAM_IFACE_TELL=0 sends nothing. A message that cannot be sent is said on stderr; the line stands.
# Exit:  0 line published (any status) · 1 line not published · 22 bad argument or setting (a fail line is published).
set -uo pipefail
ROOT="${CLAUDE_PLUGIN_ROOT:-$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)}"
# shellcheck disable=SC1091
. "$ROOT/scripts/lib/check-line.sh"

NAME="$(check_name interface-issues)"
OWNER="weekly, owner Sen"
DONE=0; W=""; SAID=0; CHECK_LINE_JSON=0; unset CHECK_LINE_ITEMS   # JSON only by the argument, never inherited
finish() {   # the one publisher of last resort: any exit before a judged line publishes a fail line
  local rc=$?
  if [ "$DONE" = 0 ]; then   # silent on stdout as a line; with --json the fail OBJECT is the answer (no rows), unless
    # the judged line already answered with its own object (published false): one object per run
    if [ "${CHECK_LINE_JSON:-0}" = 1 ] && [ "$SAID" = 0 ]; then check_line "$NAME" fail "${WHY:-the check ended before its line (exit $rc)}" "$OWNER" || rc=1
    else check_line "$NAME" fail "${WHY:-the check ended before its line (exit $rc)}" "$OWNER" >/dev/null || rc=1; fi
  fi
  [ -n "$W" ] && rm -rf -- "$W"
  exit "$rc"
}
trap finish EXIT
trap 'WHY="stopped by a signal (the unit timed out or was stopped)"; exit 143' TERM INT HUP
die() { WHY=$2; exit "$1"; }                                # publish fail with this reason, exit with this code
# a judged line counts only once it is PUBLISHED: a line that could not be written leaves the run failed, and nothing
# is sent after it (the last-resort publisher tries the fail line, which likely fails too: exit 1 says so)
judged() { SAID=1; if check_line "$NAME" "$1" "$2" "$3"; then DONE=1; return 0; fi; WHY="the line could not be published"; exit 1; }

umask 077
LIST=0
case "${1:-}" in
  --json) [ "$#" -eq 1 ] || die 22 "bad arguments"; CHECK_LINE_JSON=1 ;;   # one JSON object in place of the line
  "") [ "$#" -eq 0 ] || die 22 "bad arguments" ;;
  --list) [ "$#" -eq 1 ] || die 22 "bad arguments"; LIST=1 ;;
  --unit-result)
    [ "$#" -ge 2 ] && [ "$#" -le 3 ] || die 22 "bad arguments"   # systemd may pass an empty status as no word
    if [ "$2" = success ]; then DONE=1; exit 0; fi           # the run published its own line
    st=${3:-none}; die 0 "the unit failed (result ${2//[^a-z-]/}, status ${st//[^a-zA-Z0-9-]/})" ;;
  *) die 22 "bad arguments" ;;
esac
DAYS="${DREAMTEAM_IFACE_STALE_DAYS:-7}"
[[ "$DAYS" =~ ^[0-9]{1,3}$ ]] || die 22 "DREAMTEAM_IFACE_STALE_DAYS is not a whole number of days"
DAYS=$((10#$DAYS))                                         # "010" is ten days, never octal eight
NOW="${DREAMTEAM_NOW:-$(date +%s)}"
[[ "$NOW" =~ ^[0-9]{9,11}$ ]] || die 22 "DREAMTEAM_NOW is not epoch seconds"
lead="${DREAMTEAM_LEAD_MAIL:-sen}"
[[ "$lead" =~ ^[a-z0-9][a-z0-9-]{0,62}$ ]] || die 22 "DREAMTEAM_LEAD_MAIL is not a plain lane name"
case "${XDG_STATE_HOME:-/}" in /*) ;; *) die 22 "XDG_STATE_HOME is not absolute" ;; esac
read -r -a QUALS <<< "${DREAMTEAM_IFACE_QUALIFIERS:-user:jphein org:techempower-org}"
[ "${#QUALS[@]}" -gt 0 ] || die 22 "DREAMTEAM_IFACE_QUALIFIERS is empty"
for q in "${QUALS[@]}"; do [[ "$q" =~ ^(user|org):[A-Za-z0-9][A-Za-z0-9-]{0,38}$ ]] || die 22 "a qualifier is not user:<name> or org:<name>"; done
STATE="${XDG_STATE_HOME:-$HOME/.local/state}/dreamteam"
mkdir -p "$STATE" 2>/dev/null || die 1 "no state dir"
W=$(mktemp -d "$STATE/.interface-issues.XXXXXX") || die 1 "no scratch dir"
listf="$STATE/interface-issues.list"
command -v gh >/dev/null 2>&1 && command -v jq >/dev/null 2>&1 || die 1 "gh or jq not on PATH"

# 1. the owner map: a regular file that reads whole, or a fail
owners="${DREAMTEAM_REPO_OWNERS:-$HOME/.config/dreamteam/repo-owners.tsv}"
[ -L "$owners" ] && die 1 "the owner map is a symlink"
[ -f "$owners" ] || die 1 "the owner map is missing"
declare -A MAP=()
# a checked snapshot first (cat reports a read error), then every record of it, the last one too without a newline
cat -- "$owners" > "$W/map" 2>/dev/null || die 1 "the owner map could not be read"
mapfile -t MAPLINES < "$W/map" || die 1 "the owner map could not be read"
for rec in "${MAPLINES[@]}"; do
  IFS=$'\t' read -r k v _ <<< "$rec"
  [ -n "$k" ] && [ -z "${MAP[$k]+x}" ] && MAP[$k]=$v
done
owner_of() {   # owner/repo → lane: the full name's line, then the repo name's; a name not in the map → the lead
  local o="${MAP[$1]:-${MAP[${1#*/}]:-}}"
  [[ "$o" =~ ^[a-z0-9][a-z0-9-]{0,62}$ ]] && printf '%s' "$o" || printf '%s' "$lead"
}

# 2. read: every query whole and every item well-formed, or a fail
: > "$W/all"
for q in "${QUALS[@]}"; do
  gh api -X GET search/issues -f q="$q label:interface state:open" -f per_page=100 > "$W/page" 2>/dev/null \
    || die 0 "the issue search for $q did not answer"
  jq -e 'type == "object" and (.items | type == "array") and .incomplete_results == false and .total_count == (.items | length)' "$W/page" >/dev/null 2>&1 \
    || die 0 "the issue search for $q answered an incomplete or unexpected result"
  jq -e 'all(.items[];
           (.repository_url | type == "string" and test("^https://api\\.github\\.com/repos/[A-Za-z0-9._-]+/[A-Za-z0-9._-]+$"))
           and (.number | type == "number" and . >= 1 and . == floor)
           and (.updated_at | type == "string" and test("^[0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9]{2}:[0-9]{2}:[0-9]{2}Z$"))
           and (.title | type == "string"))' "$W/page" >/dev/null 2>&1 \
    || die 0 "the issue search for $q holds an item without a well-formed repository, number, update time or title"
  jq -r '.items[] | [(.repository_url | sub("^https://api\\.github\\.com/repos/"; "")), (.number | tostring), .updated_at,
           (.title | explode | map(if . < 32 or (. >= 127 and . < 160) then 32 else . end) | implode | .[0:80])] | @tsv' "$W/page" >> "$W/all" 2>/dev/null \
    || die 0 "the issue search for $q could not be read"
done

# 3. judge: stale = not updated for DAYS days; the time is GitHub's UTC form and a real calendar time, or a fail
cut=$(( NOW - DAYS * 86400 ))
N=0; S=0; : > "$W/stale"
while IFS=$'\t' read -r repo num upd title; do
  t=$(date -u -d "$upd" +%s 2>/dev/null) && [ "$(date -u -d "@$t" +%Y-%m-%dT%H:%M:%SZ 2>/dev/null)" = "$upd" ] \
    || die 0 "an issue's update time is not a real UTC time ($repo#$num)"
  N=$((N + 1))
  if [ "$t" -le "$cut" ]; then
    S=$((S + 1)); printf '%s\t%s#%s\t%s\t%s\n' "$(owner_of "$repo")" "$repo" "$num" "$(( (NOW - t) / 86400 ))" "$title" >> "$W/stale" \
      || die 0 "the stale list could not be written"
  fi
done < "$W/all"
sort -t $'\t' -k1,1 -k2,2 -o "$W/stale.sorted" "$W/stale" || die 0 "the stale list could not be sorted"
cp -- "$W/stale.sorted" "$W/publish" && mv -T -f -- "$W/publish" "$listf" || die 0 "the stale list could not be published"

# 4. the line (and, for --json, this run's rows: [lane, repo#n, days, title]; named for the judged line only)
if [ "$S" -eq 0 ]; then
  CHECK_LINE_ITEMS="$W/stale.sorted" judged ok "0 of $N open interface issues untouched ${DAYS} d or more" "$OWNER"; rc=0
else
  per=$(cut -f1 "$W/stale.sorted" | sort | uniq -c | sort -k1,1nr -k2 | awk '{ printf "%s%s %s", (NR > 1 ? ", " : ""), $2, $1 }')
  CHECK_LINE_ITEMS="$W/stale.sorted" judged warn "$S of $N open interface issues untouched ${DAYS} d or more: $per" "list: ${listf/#$HOME/\~}"; rc=0
fi
[ "$LIST" = 1 ] && cat -- "$W/stale.sorted"

# 5. tell each lane its own issues, once this run, from THIS run's list
[ "${DREAMTEAM_IFACE_TELL:-1}" = 0 ] && exit "$rc"
read -r -a mailcmd <<< "${DREAMTEAM_MAIL_CMD:-agent-mail send}"
for lane in $(cut -f1 "$W/stale.sorted" | sort -u); do
  items=$(awk -F '\t' -v l="$lane" '$1 == l { printf "%s%s \"%s\" (untouched %s d)", (n++ ? "; " : ""), $2, $4, $3 }' "$W/stale.sorted")
  k=$(awk -F '\t' -v l="$lane" '$1 == l' "$W/stale.sorted" | wc -l)
  msg="CHECK $NAME (weekly, no reply needed): $k open interface issue(s) in your repos untouched ${DAYS} d or more: $items. Each wants one of: a PR that closes the gap, a close with the reason, or a Flow row with a date."
  "${mailcmd[@]}" "$lane" "$msg" >/dev/null 2>&1 || echo "interface-issues-check: message to $lane not sent" >&2
done
exit "$rc"
