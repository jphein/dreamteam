#!/usr/bin/env bash
# CHECK tmp-usage: how full this host's /tmp is, and which name shapes fill it (docs/CHECKS.md).
#
#   scripts/tmp-usage-check.sh [--json]
#
# Why (the lead, 2026-12-20): the lead host's /tmp is a 512 MB tmpfs (RAM). At 79% it failed the offsite restic backup
# with ENOSPC. The space went to about 13,000 temp entries that test runs and a publish script left behind. Nothing
# watched it until something broke.
#
# Line: `CHECK tmp-usage <ok|warn|fail> · <mount> <pct>% of <size> (<used> used, du sees <d>), <n> entries;
#   last 3: <used> <used> <used> [rising]; biggest: <shape> <size> (<n>), … · <next>`
#   fail above DREAMTEAM_TMP_FAIL_PCT (default 80); above DREAMTEAM_TMP_WARN_PCT (default 50) fail only when the
#   used bytes rose at each of the last DREAMTEAM_TMP_RISE_N samples (default 3, this run included), else warn;
#   ok at or below the warn line. Why (Sen 2026-12-23 08:1x, Flow cf9bed6f): familiar's /tmp read 276 -> 309 ->
#   290 MB in 10 min with no open file over 10 MB and under 10 MB visible to a listing: churn, not a leak, and a
#   single sample over 50% failed the line on it.
#   Samples: one `<epoch> <used KiB>` line per run in DREAMTEAM_TMP_STATE (default
#   ${XDG_STATE_HOME:-~/.local/state}/dreamteam/<name>.samples), the last RISE_N kept; a sample older than
#   DREAMTEAM_TMP_RISE_WINDOW seconds (default 3600) does not count. A samples file it cannot write makes the line
#   at least warn and says so: growth would go unseen.
#   A shape is an entry's name with its random or numeric tail replaced by `*` (tmp.Ab3dEf9 → tmp.*,
#   events-bundle-1234.json → events-bundle-*), so the line itself names the writer to chase. The three biggest
#   shapes BY SIZE (du -x of each depth-1 entry, this filesystem only, idle I/O class) are listed, each with its
#   entry count. `du sees` is the sum du could read: far below `used` means the space sits where this user cannot
#   read (another user's private dir) or in deleted files still held open, not in the shapes listed.
# Fails closed: a df answer it cannot read, a missing path or a threshold that is not a whole number publishes fail.
# Name: tmp-usage on the lead host, tmp-usage-<host> elsewhere (check_name).
# Env (tests): DREAMTEAM_TMP_PATH (default /tmp), DREAMTEAM_TMP_DF_FILE (a file holding `df -Pk` output, read instead
# of running df), DREAMTEAM_TMP_NOW (epoch seconds), DREAMTEAM_CHECKS_DIR, DREAMTEAM_CHECK_HOST.
# Exit: 0 line published (any status) · 1 line not published · 22 bad argument.
# It makes no temp file in TMPDIR: the listing, du and df are read straight into variables; the samples file is
# rewritten through <samples>.new beside it.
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
OWNER="every 15 min, owner the lead; on fail (over 80%, or over 50% and rising 3 samples) remove the biggest shape's leftovers and fix its writer"
P="${DREAMTEAM_TMP_PATH:-/tmp}"
FP="${DREAMTEAM_TMP_FAIL_PCT:-80}"; WP="${DREAMTEAM_TMP_WARN_PCT:-50}"
RN="${DREAMTEAM_TMP_RISE_N:-3}"; RW="${DREAMTEAM_TMP_RISE_WINDOW:-3600}"
STATE="${DREAMTEAM_TMP_STATE:-${XDG_STATE_HOME:-$HOME/.local/state}/dreamteam/$NAME.samples}"
now="${DREAMTEAM_TMP_NOW:-$(date +%s)}"
[[ "$FP" =~ ^[0-9]{1,3}$ ]] && [[ "$WP" =~ ^[0-9]{1,3}$ ]] && [[ "$RN" =~ ^[2-9]$ ]] && [[ "$RW" =~ ^[0-9]{1,7}$ ]] \
  && [[ "$now" =~ ^[0-9]{1,12}$ ]] \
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

human() { awk -v k="$1" 'BEGIN { if (k >= 1048576) printf "%.1fG", k / 1048576; else if (k >= 1024) printf "%dM", int(k / 1024 + 0.5); else printf "%dK", k }'; }

# the samples: earlier ones inside the window, then this one; the last RN are kept
prev=$(awk -v now="$now" -v rw="$RW" 'NF == 2 && $1 ~ /^[0-9]+$/ && $2 ~ /^[0-9]+$/ && $1 <= now && now - $1 <= rw' \
  "$STATE" 2>/dev/null | tail -n $((RN - 1)))
samples=$(printf '%s\n%s %s\n' "$prev" "$now" "$used" | awk 'NF == 2')
saved=1
{ mkdir -p -- "$(dirname -- "$STATE")" && printf '%s\n' "$samples" > "$STATE.new" && mv -f -- "$STATE.new" "$STATE"; } 2>/dev/null \
  || { saved=0; rm -f -- "$STATE.new" 2>/dev/null; }
rising=$(printf '%s\n' "$samples" | awk -v rn="$RN" '{ u[NR] = $2 } END { r = (NR >= rn); for (i = 2; i <= NR; i++) if (u[i] <= u[i - 1]) r = 0; print r }')
trend=$(printf '%s\n' "$samples" | while read -r _ u; do printf '%s ' "$(human "$u")"; done)
trend="${trend% }"

# entries at depth 1 (names, count); du -x of each depth-1 entry (sizes); shapes by size, biggest first
names=$(find "$P" -mindepth 1 -maxdepth 1 -printf '%f\n' 2>/dev/null)
n=0; [ -n "$names" ] && n=$(printf '%s\n' "$names" | wc -l)
dus=$(ionice -c3 nice -n 15 timeout 60 du -x -a -k -d 1 -- "$P" 2>/dev/null)
seen=$(printf '%s\n' "$dus" | awk -F '\t' -v p="$P" 'NF >= 2 && $2 != p { s += $1 } END { print s + 0 }')
TAB=$(printf '\t')
shapes=$(awk -F '\t' -v p="$P/" '
  FNR == NR { if (NF >= 2 && index($2, p) == 1) kb[substr($2, length(p) + 1)] = $1; next }
  NF == 0 { next }
  {
    s = $0; k = kb[s] + 0; sh = ""
    if (s ~ /^tmp[a-z0-9_]{8}$/) sh = "tmp*"                         # Python mkdtemp/mkstemp
    else {
      out = ""; rest = s
      while (match(rest, /[._-]/)) {
        seg = substr(rest, 1, RSTART - 1)
        if (seg ~ /[0-9]/ || (length(seg) >= 6 && seg ~ /[a-z]/ && seg ~ /[A-Z]/)) { sh = out "*"; break }
        out = out seg substr(rest, RSTART, 1); rest = substr(rest, RSTART + 1)
      }
      if (sh == "") {
        if (rest ~ /[0-9]/ || (length(rest) >= 6 && rest ~ /[a-z]/ && rest ~ /[A-Z]/)) sh = out "*"; else sh = out rest
      }
    }
    size[sh] += k; cnt[sh]++
  }
  END { for (sh in cnt) printf "%d\t%d\t%s\n", size[sh], cnt[sh], sh }' <(printf '%s\n' "$dus") <(printf '%s\n' "$names") \
  | sort -t "$TAB" -k1,1nr -k2,2nr -k3,3 | head -3 \
  | while IFS="$TAB" read -r k c sh; do printf '%s %s (%s), ' "$sh" "$(human "$k")" "$c"; done)
shapes="${shapes%, }"

st=ok
if [ "$pct" -gt "$FP" ]; then st=fail
elif [ "$pct" -gt "$WP" ]; then if [ "$rising" = 1 ]; then st=fail; else st=warn; fi
fi
ns=$(printf '%s\n' "$samples" | wc -l)
fact="$mnt $pct% of $(human "$size") ($(human "$used") used, du sees $(human "$seen")), $n entries; last $ns: $trend"
[ "$rising" = 1 ] && fact="$fact rising"
[ "$saved" = 1 ] || { fact="$fact (samples NOT SAVED to $STATE: growth goes unseen)"; [ "$st" = ok ] && st=warn; }
[ -n "$shapes" ] && fact="$fact; biggest: $shapes"
check_line "$NAME" "$st" "$fact" "$OWNER"
exit $?
