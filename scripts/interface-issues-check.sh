#!/usr/bin/env bash
# dreamteam — CHECK interface-issues: open `interface` issues nobody has touched for a week, per lane (docs/CHECKS.md).
#
#   interface-issues-check.sh            read the issues, publish the line, send each lane its one weekly line
#   interface-issues-check.sh --list     also print the stale issues (stdout), after the line
#
# Why (lead's pass step 3j, Flow row abd11c3e, 2026-12-01): lexicon files an `interface` issue per gap in a project's
# CLI (no --json, no --dry-run, no tests). The pass was meant to read them each week and was never run: on 12-01, 36
# were open and none had moved for 16 days. This check makes the read weekly and sends each owning lane its list.
#
# Line:  CHECK interface-issues ok   · 0 of N open interface issues untouched 7 d or more · weekly, owner Sen
#        CHECK …                warn · S of N open interface issues untouched 7 d or more: <lane> k, <lane> k, … · list: <file>
#        CHECK …                fail · <what could not be read> · owner Sen       (nothing is sent on a fail)
# Read:  GitHub's issue search, REST only (`gh api`), one query per entry of $DREAMTEAM_IFACE_QUALIFIERS (default
#        "user:jphein org:techempower-org"): `<qualifier> label:interface state:open`. A query that fails, answers
#        something that is not the search shape, or says its results are incomplete, makes the line fail: a partial
#        read is never a count.
# Stale: not updated for $DREAMTEAM_IFACE_STALE_DAYS days (default 7), on the clock $DREAMTEAM_NOW (epoch; default now).
# Owner: the lane named for the repo in $DREAMTEAM_REPO_OWNERS (default ~/.config/dreamteam/repo-owners.tsv,
#        `<key><TAB><lane>`), looked up first by `owner/repo`, then by the repo's name; else the lead
#        ($DREAMTEAM_LEAD_MAIL, default `sen`). The same map the unpushed-commits check reads.
# Tell:  each lane with a stale issue gets ONE message per run naming its issues (the timer runs weekly, so a weekly
#        line), sent with $DREAMTEAM_MAIL_CMD (default `agent-mail send`). DREAMTEAM_IFACE_TELL=0 sends nothing. A
#        message that cannot be sent is said on stderr; the line is published anyway.
# Exit:  0 line published (any status) · 1 line not published · 22 bad argument.
set -uo pipefail
ROOT="${CLAUDE_PLUGIN_ROOT:-$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)}"
# shellcheck disable=SC1091
. "$ROOT/scripts/lib/check-line.sh"

LIST=0
case "${1:-}" in
  "") ;;
  --list) LIST=1 ;;
  *) echo "usage: interface-issues-check.sh [--list]" >&2; exit 22 ;;
esac
[ "$#" -le 1 ] || { echo "usage: interface-issues-check.sh [--list]" >&2; exit 22; }

umask 077
NAME="$(check_name interface-issues)"
OWNER="weekly, owner Sen"
DAYS="${DREAMTEAM_IFACE_STALE_DAYS:-7}"
[[ "$DAYS" =~ ^[0-9]{1,3}$ ]] || { echo "DREAMTEAM_IFACE_STALE_DAYS must be a whole number of days" >&2; exit 22; }
NOW="${DREAMTEAM_NOW:-$(date +%s)}"
[[ "$NOW" =~ ^[0-9]{9,11}$ ]] || { echo "DREAMTEAM_NOW must be epoch seconds" >&2; exit 22; }
lead="${DREAMTEAM_LEAD_MAIL:-sen}"
[[ "$lead" =~ ^[a-z0-9][a-z0-9-]{0,62}$ ]] || lead=sen
case "${XDG_STATE_HOME:-/}" in /*) ;; *) echo "XDG_STATE_HOME must be absolute" >&2; exit 22 ;; esac
STATE="${XDG_STATE_HOME:-$HOME/.local/state}/dreamteam"
mkdir -p "$STATE" 2>/dev/null || { check_line "$NAME" fail "no state dir" "$OWNER"; exit $?; }
W=$(mktemp -d "$STATE/.interface-issues.XXXXXX") || { check_line "$NAME" fail "no scratch dir" "$OWNER"; exit $?; }
trap 'rm -rf -- "${W:?}"' EXIT
listf="$STATE/interface-issues.list"
command -v gh >/dev/null 2>&1 && command -v jq >/dev/null 2>&1 || { check_line "$NAME" fail "gh or jq not on PATH" "$OWNER"; exit $?; }

# 1. read: every query whole, or a fail
read -r -a QUALS <<< "${DREAMTEAM_IFACE_QUALIFIERS:-user:jphein org:techempower-org}"
[ "${#QUALS[@]}" -gt 0 ] || { echo "DREAMTEAM_IFACE_QUALIFIERS is empty" >&2; exit 22; }
: > "$W/all"
for q in "${QUALS[@]}"; do
  [[ "$q" =~ ^(user|org):[A-Za-z0-9][A-Za-z0-9-]{0,38}$ ]] || { echo "not a user:/org: qualifier: $q" >&2; exit 22; }
  if ! gh api -X GET search/issues -f q="$q label:interface state:open" -f per_page=100 > "$W/page" 2>/dev/null; then
    check_line "$NAME" fail "the issue search for $q did not answer" "$OWNER"; exit $?
  fi
  # the search shape, complete, and no more than one page holds (a second page would be a partial read)
  if ! jq -e 'type == "object" and (.items | type == "array") and .incomplete_results == false and .total_count == (.items | length)' "$W/page" >/dev/null 2>&1; then
    check_line "$NAME" fail "the issue search for $q answered an incomplete or unexpected result" "$OWNER"; exit $?
  fi
  jq -r '.items[] | [(.repository_url | sub(".*/repos/"; "")), (.number | tostring), .updated_at] | @tsv' "$W/page" >> "$W/all" 2>/dev/null \
    || { check_line "$NAME" fail "the issue search for $q could not be read" "$OWNER"; exit $?; }
done

# 2. judge: stale = not updated for DAYS days
owners="${DREAMTEAM_REPO_OWNERS:-$HOME/.config/dreamteam/repo-owners.tsv}"
owner_of() {   # owner/repo → lane: by the full name, then by the repo's name; else the lead
  local o=""
  if [ -f "$owners" ] && [ ! -L "$owners" ]; then
    o=$(LOOKUP_NAME="$1" awk -F '\t' '$1 == ENVIRON["LOOKUP_NAME"] { print $2; exit }' "$owners" 2>/dev/null)
    [ -n "$o" ] || o=$(LOOKUP_NAME="${1#*/}" awk -F '\t' '$1 == ENVIRON["LOOKUP_NAME"] { print $2; exit }' "$owners" 2>/dev/null)
  fi
  [[ "$o" =~ ^[a-z0-9][a-z0-9-]{0,62}$ ]] && printf '%s' "$o" || printf '%s' "$lead"
}
cut=$(( NOW - DAYS * 86400 ))
N=0; S=0; : > "$W/stale"
while IFS=$'\t' read -r repo num upd; do
  [ -n "$repo" ] || continue
  t=$(date -d "$upd" +%s 2>/dev/null) || { check_line "$NAME" fail "an issue's update time could not be read ($repo#$num)" "$OWNER"; exit $?; }
  N=$((N + 1))
  if [ "$t" -le "$cut" ]; then
    S=$((S + 1)); printf '%s\t%s#%s\t%s\n' "$(owner_of "$repo")" "$repo" "$num" "$(( (NOW - t) / 86400 ))" >> "$W/stale"
  fi
done < "$W/all"
sort -o "$W/stale" "$W/stale"
mv -T -f -- "$W/stale" "$listf" 2>/dev/null || cp -- "$W/stale" "$listf" 2>/dev/null || true

# 3. the line
if [ "$S" -eq 0 ]; then
  check_line "$NAME" ok "0 of $N open interface issues untouched ${DAYS} d or more" "$OWNER"; rc=$?
else
  per=$(cut -f1 "$listf" | sort | uniq -c | sort -k1,1nr -k2 | awk '{ printf "%s%s %s", (NR > 1 ? ", " : ""), $2, $1 }')
  check_line "$NAME" warn "$S of $N open interface issues untouched ${DAYS} d or more: $per" "list: ${listf/#$HOME/\~}"; rc=$?
fi
[ "$LIST" = 1 ] && cat -- "$listf"

# 4. tell each lane its own issues, once this run
[ "${DREAMTEAM_IFACE_TELL:-1}" = 0 ] && exit "$rc"
read -r -a mailcmd <<< "${DREAMTEAM_MAIL_CMD:-agent-mail send}"
for lane in $(cut -f1 "$listf" | sort -u); do
  items=$(awk -F '\t' -v l="$lane" '$1 == l { printf "%s%s (untouched %s d)", (n++ ? "; " : ""), $2, $3 }' "$listf")
  k=$(awk -F '\t' -v l="$lane" '$1 == l' "$listf" | wc -l)
  msg="CHECK $NAME (weekly, no reply needed): $k open interface issue(s) in your repos untouched ${DAYS} d or more: $items. Each wants one of: a PR that closes the gap, a close with the reason, or a Flow row with a date."
  "${mailcmd[@]}" "$lane" "$msg" >/dev/null 2>&1 || echo "interface-issues-check: message to $lane not sent" >&2
done
exit "$rc"
