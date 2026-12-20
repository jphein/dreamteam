#!/usr/bin/env bash
# CHECK tmp-usage: how full this host's /tmp is, and which name shapes fill it (docs/CHECKS.md).
#
#   scripts/tmp-usage-check.sh [--json]
#
# Why (the lead, 2026-12-20): the lead host's /tmp is a 512 MB tmpfs (RAM). At 79% it failed the offsite restic backup
# with ENOSPC. The space went to about 13,000 temp entries that test runs and a publish script left behind. Nothing
# watched it until something broke.
#
# Line: `CHECK tmp-usage <ok|warn|fail> · <mount> <pct>% of <size> (<used> used), <n> entries; most: <shape> <n>, … · <next>`
#   fail above DREAMTEAM_TMP_FAIL_PCT (default 50), warn above DREAMTEAM_TMP_WARN_PCT (default 40), else ok.
#   A shape is an entry's name with its random or numeric tail replaced by `*` (tmp.Ab3dEf9 → tmp.*,
#   events-bundle-1234.json → events-bundle-*), so the line itself names the writer to chase. The three biggest
#   shapes are listed.
# Fails closed: a df answer it cannot read, a missing path or a threshold that is not a whole number publishes fail.
# Name: tmp-usage on the lead host, tmp-usage-<host> elsewhere (check_name).
# Env (tests): DREAMTEAM_TMP_PATH (default /tmp), DREAMTEAM_TMP_DF_FILE (a file holding `df -Pk` output, read instead
# of running df), DREAMTEAM_CHECKS_DIR, DREAMTEAM_CHECK_HOST.
# Exit: 0 line published (any status) · 1 line not published · 22 bad argument.
# It makes no temp file: the listing and df are read straight into variables.
set -uo pipefail
ROOT="${CLAUDE_PLUGIN_ROOT:-$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)}"
# shellcheck disable=SC1091
. "$ROOT/scripts/lib/check-line.sh"
CHECK_LINE_JSON=0; unset CHECK_LINE_ITEMS   # set by the argument only, never inherited
case "$#:${1:-}" in
  0:) ;;
  1:--json) CHECK_LINE_JSON=1 ;;
  *) echo "usage: tmp-usage-check.sh [--json]" >&2; exit 22 ;;
esac

NAME=$(check_name tmp-usage)
OWNER="every 15 min, owner the lead; above 50% remove the biggest shape's leftovers and fix its writer"
P="${DREAMTEAM_TMP_PATH:-/tmp}"
FP="${DREAMTEAM_TMP_FAIL_PCT:-50}"; WP="${DREAMTEAM_TMP_WARN_PCT:-40}"
[[ "$FP" =~ ^[0-9]{1,3}$ ]] && [[ "$WP" =~ ^[0-9]{1,3}$ ]] \
  || { check_line "$NAME" fail "a threshold is not a whole number" "$OWNER"; exit $?; }
[ -d "$P" ] || { check_line "$NAME" fail "$P is not a directory" "$OWNER"; exit $?; }

if [ -n "${DREAMTEAM_TMP_DF_FILE:-}" ]; then
  dfo=$(cat -- "$DREAMTEAM_TMP_DF_FILE" 2>/dev/null) || dfo=""
else
  dfo=$(df -Pk -- "$P" 2>/dev/null) || dfo=""
fi
read -r size used pct mnt < <(printf '%s\n' "$dfo" | awk 'NR == 2 { c = $5; sub(/%$/, "", c); print $2, $3, c, $6 }') || true
[[ "${size:-}" =~ ^[0-9]+$ ]] && [[ "${used:-}" =~ ^[0-9]+$ ]] && [[ "${pct:-}" =~ ^[0-9]{1,3}$ ]] && [ -n "${mnt:-}" ] \
  || { check_line "$NAME" fail "df gave no usable answer for $P" "$OWNER"; exit $?; }

human() { awk -v k="$1" 'BEGIN { if (k >= 1048576) printf "%.1fG", k / 1048576; else printf "%dM", int(k / 1024 + 0.5) }'; }

# entries at depth 1 only (never a tree walk), then their shapes, biggest first
names=$(find "$P" -mindepth 1 -maxdepth 1 -printf '%f\n' 2>/dev/null)
n=0; [ -n "$names" ] && n=$(printf '%s\n' "$names" | wc -l)
shapes=$(printf '%s\n' "$names" | awk '
  NF == 0 { next }
  {
    s = $0
    if (s ~ /^tmp[a-z0-9_]{8}$/) { print "tmp*"; next }             # Python mkdtemp/mkstemp
    out = ""; rest = s
    while (match(rest, /[._-]/)) {
      seg = substr(rest, 1, RSTART - 1)
      if (seg ~ /[0-9]/ || (length(seg) >= 6 && seg ~ /[a-z]/ && seg ~ /[A-Z]/)) { print out "*"; next }
      out = out seg substr(rest, RSTART, 1); rest = substr(rest, RSTART + 1)
    }
    if (rest ~ /[0-9]/ || (length(rest) >= 6 && rest ~ /[a-z]/ && rest ~ /[A-Z]/)) print out "*"; else print out rest
  }' | sort | uniq -c | sort -k1,1nr -k2,2 | head -3 | awk '{ printf "%s%s %s", (NR > 1 ? ", " : ""), $2, $1 }')

st=ok
if [ "$pct" -gt "$FP" ]; then st=fail; elif [ "$pct" -gt "$WP" ]; then st=warn; fi
fact="$mnt $pct% of $(human "$size") ($(human "$used") used), $n entries"
[ -n "$shapes" ] && fact="$fact; most: $shapes"
check_line "$NAME" "$st" "$fact" "$OWNER"
exit $?
