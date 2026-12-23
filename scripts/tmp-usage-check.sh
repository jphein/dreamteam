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
#   DREAMTEAM_TMP_RISE_WINDOW seconds (default 3600) does not count, and the line says how many it dropped. History
#   that is damaged, out of order or dated after now (a clock step) is reset and the line says so, at least warn.
#   The samples live in a directory of this user's own that no one else can write; a samples file it cannot write
#   makes the line at least warn and says why: growth would go unseen (xreview #625 r1 #1-#3).
#   What this is (r1 #7): a SAMPLING POLICY, not a promise that /tmp will not fill. A flat 79% stays warn, on
#   purpose (Sen: a steady level is not a leak); growth with a flat or falling sample in it stays warn below 80%;
#   and a writer can fill /tmp between two 15-minute runs. The lead host failed a backup with ENOSPC at 79%.
#   A shape is an entry's name with its random or numeric tail replaced by `*` (tmp.Ab3dEf9 → tmp.*,
#   events-bundle-1234.json → events-bundle-*), so the line itself names the writer to chase. The three biggest
#   shapes BY SIZE (du -x of each depth-1 entry, this filesystem only, idle I/O class) are listed, each with its
#   entry count; names are read NUL-separated, control bytes become "?", a shape is cut at 40 characters (r1 #5);
#   a du that timed out or could not read an entry is named on the line (r1 #6). `du sees` is the sum du could read: far below `used` means the space sits where this user cannot
#   read (another user's private dir) or in deleted files still held open, not in the shapes listed.
# Fails closed: a df answer it cannot read, a missing path or a threshold that is not a whole number publishes fail.
# Name: tmp-usage on the lead host, tmp-usage-<host> elsewhere (check_name).
# Env (tests): DREAMTEAM_TMP_PATH (default /tmp), DREAMTEAM_TMP_DF_FILE (a file holding `df -Pk` output, read instead
# of running df), DREAMTEAM_TMP_NOW (epoch seconds), DREAMTEAM_CHECKS_DIR, DREAMTEAM_CHECK_HOST.
# Exit: 0 line published (any status) · 1 line not published · 22 bad argument · 75 another run held the lock
# for DREAMTEAM_TMP_LOCK_WAIT s (default 120) (nothing published; the measurement, history and line are one locked transaction, r1 #2).
# It makes no temp file in TMPDIR: the listing, du and df are read straight into variables; the samples file is
# rewritten through an exclusively created temp file beside it (mktemp in its own directory, then mv -T).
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
now="${DREAMTEAM_TMP_NOW:-0}"   # 0: read the clock once the lock is held (below)
LW="${DREAMTEAM_TMP_LOCK_WAIT:-120}"
[[ "$FP" =~ ^[0-9]{1,3}$ ]] && [[ "$WP" =~ ^[0-9]{1,3}$ ]] && [[ "$RN" =~ ^[2-9]$ ]] && [[ "$RW" =~ ^[0-9]{1,7}$ ]] \
  && [[ "$now" =~ ^[0-9]{1,12}$ ]] && [[ "$LW" =~ ^[0-9]{1,4}$ ]] \
  || { check_line "$NAME" fail "a threshold is not a whole number" "$OWNER"; exit $?; }
# in range and in order (xreview #625 r1 #4): 0 <= WARN < FAIL <= 100, and a window of at least a minute. 999/999
# would read ok at 100%, WARN above FAIL would drop the trend band, a zero window would never keep a sample.
FP=$((10#$FP)); WP=$((10#$WP)); RW=$((10#$RW)); now=$((10#$now))
[ "$FP" -ge 1 ] && [ "$FP" -le 100 ] && [ "$WP" -lt "$FP" ] && [ "$RW" -ge 60 ] \
  || { check_line "$NAME" fail "a threshold is out of range (WARN_PCT $WP, FAIL_PCT $FP, RISE_WINDOW $RW: need 0 <= WARN < FAIL <= 100 and a window of 60 s or more)" "$OWNER"; exit $?; }
[ -d "$P" ] || { check_line "$NAME" fail "$P is not a directory" "$OWNER"; exit $?; }

# The samples' home (r1 #1): a real directory of this user's own that no one else can write (others never; the group
# only when it is this user's own private group), so nobody else can plant a link or a FIFO where the run writes.
# Made 0700 when absent. Anything else: the samples are not read or written, and the line says why (at least warn).
SD=$(dirname -- "$STATE"); SB=$(basename -- "$STATE")
me=$(id -un)
sd_ok() {
  [ -d "$SD" ] && [ ! -L "$SD" ] && [ -O "$SD" ] || return 1
  local m g; m=$(stat -c %a -- "$SD" 2>/dev/null) && g=$(stat -c %G -- "$SD" 2>/dev/null) || return 1
  [ $((8#$m & 8#002)) -eq 0 ] || return 1
  [ $((8#$m & 8#020)) -eq 0 ] || [ "$g" = "$me" ]
}
# shellcheck disable=SC2174 # only the samples directory itself must be 0700; parents keep the umask
[ -e "$SD" ] || [ -L "$SD" ] || mkdir -p -m 700 -- "$SD" 2>/dev/null
nosave=""
sd_ok || nosave="its directory is not this user's own (or others can write it)"

# One run at a time (r1 #2): the measurement, the history and the line are one transaction under a lock in that
# directory, so two runs never read the same history, overwrite each other's samples or publish out of order.
if [ -z "$nosave" ]; then
  if [ -L "$SD/$SB.lock" ] || ! exec 8>> "$SD/$SB.lock"; then nosave="cannot open its lock"
  elif ! flock -w "$LW" 8; then echo "tmp-usage-check: another run held the lock for $LW s; nothing done" >&2; exit 75
  fi
fi
# a run killed between its temp file and the rename leaves the temp behind: ours, a regular file, removed here
if [ -z "$nosave" ]; then
  for f in "$SD/.$SB".??????; do [ -f "$f" ] && [ ! -L "$f" ] && [ -O "$f" ] && rm -f -- "$f"; done
fi

# the clock is read after the lock, so runs that waited on each other still record their samples in order
[ "$now" -gt 0 ] || now=$(date +%s)
if [ -n "${DREAMTEAM_TMP_DF_FILE:-}" ]; then
  dfo=$(cat -- "$DREAMTEAM_TMP_DF_FILE" 2>/dev/null) || dfo=""
else
  dfo=$(df -Pk -- "$P" 2>/dev/null) || dfo=""
fi
read -r size used pct mnt < <(printf '%s\n' "$dfo" | awk 'NR == 2 { c = $5; sub(/%$/, "", c); print $2, $3, c, $6 }') || true
[[ "${size:-}" =~ ^[0-9]+$ ]] && [[ "${used:-}" =~ ^[0-9]+$ ]] && [[ "${pct:-}" =~ ^[0-9]{1,3}$ ]] && [ -n "${mnt:-}" ] \
  || { check_line "$NAME" fail "df gave no usable answer for $P" "$OWNER"; exit $?; }

human() { awk -v k="$1" 'BEGIN { if (k >= 1048576) printf "%.1fG", k / 1048576; else if (k >= 1024) printf "%dM", int(k / 1024 + 0.5); else printf "%dK", k }'; }

# The history, read whole (r1 #3). A line that is not two whole numbers, timestamps that do not rise, or a sample
# after now (the clock stepped back) RESETS it: the line says "history reset (<why>)" and is at least warn, never
# a silent fresh start. A sample at this very second is replaced by this run's. Samples older than the window
# are dropped and counted on the line ("N older than the window"), so a forward clock step is visible too.
prev="" hist="" old=0
if [ -n "$nosave" ]; then :
elif [ -e "$STATE" ] || [ -L "$STATE" ]; then
  if [ -L "$STATE" ] || [ ! -f "$STATE" ] || [ ! -O "$STATE" ]; then nosave="the samples path is not a regular file of this user's own"
  elif ! raw=$(cat -- "$STATE" 2>/dev/null); then hist="unreadable"
  else
    chk=$(printf '%s\n' "$raw" | awk -v now="$now" -v rw="$RW" '
      NF == 0 { next }
      bad != "" { next }
      !(NF == 2 && $1 ~ /^[0-9]+$/ && $2 ~ /^[0-9]+$/ && length($1) <= 12 && length($2) <= 15) { bad = "a damaged line"; next }
      $1 + 0 > now + 0 { bad = "a sample after now: the clock stepped back"; next }
      k > 0 && $1 + 0 <= last + 0 { bad = "timestamps out of order"; next }
      { k++; last = $1 }
      $1 + 0 == now + 0 { next }
      now - $1 > rw { old++; next }
      { keep[++n] = $0 }
      END { if (bad != "") { print "BAD " bad; exit } print "OLD " old + 0; for (i = 1; i <= n; i++) print keep[i] }')
    case "$chk" in
      "BAD "*) hist="${chk#BAD }" ;;
      *) old=$(printf '%s\n' "$chk" | awk 'NR == 1 { print $2 }')
         prev=$(printf '%s\n' "$chk" | awk 'NR > 1' | tail -n $((RN - 1))) ;;
    esac
  fi
fi
samples=$(printf '%s\n%s %s\n' "$prev" "$now" "$used" | awk 'NF == 2')
saved=0
if [ -z "$nosave" ]; then
  # an exclusively created temp beside it (mktemp: O_EXCL, never a planted name), then a rename that replaces the
  # samples file itself (-T: never "into" a directory); the old file stays whole until the rename
  tf=$(mktemp -- "$SD/.$SB.XXXXXX" 2>/dev/null) \
    && printf '%s\n' "$samples" > "$tf" 2>/dev/null && mv -f -T -- "$tf" "$STATE" 2>/dev/null && saved=1
  [ "$saved" = 1 ] || { [ -n "${tf:-}" ] && rm -f -- "$tf"; nosave="the write failed"; }
fi
rising=$(printf '%s\n' "$samples" | awk -v rn="$RN" '{ u[NR] = $2 } END { r = (NR >= rn); for (i = 2; i <= NR; i++) if (u[i] <= u[i - 1]) r = 0; print r }')
trend=$(printf '%s\n' "$samples" | while read -r _ u; do printf '%s ' "$(human "$u")"; done)
trend="${trend% }"

# Entries at depth 1 and du -x of each, both read NUL-separated (r1 #5): a name in /tmp is chosen by any local user,
# so newlines, tabs and control bytes become "?" before any parsing, and a shape is cut at 40 characters on the line.
# du's exit is kept (r1 #6): a timeout or an unreadable entry marks the sizes as partial instead of passing them off.
names=() dul=() durc=""
while IFS= read -r -d '' f; do names+=("${f//[[:cntrl:]]/?}"); done < <(find "$P" -mindepth 1 -maxdepth 1 -printf '%f\0' 2>/dev/null)
n=${#names[@]}
while IFS= read -r -d '' rec; do
  case "$rec" in "RC "*) durc=${rec#RC }; continue ;; esac
  k=${rec%%$'\t'*}; f=${rec#*$'\t'}
  [[ "$k" =~ ^[0-9]+$ ]] || continue
  [ "$f" = "$P" ] && continue
  f=${f#"$P"/}; dul+=("$k"$'\t'"${f//[[:cntrl:]]/?}")
done < <(ionice -c3 nice -n 15 timeout 60 du -0 -x -a -k -d 1 -- "$P" 2>/dev/null; printf 'RC %s\0' "$?")
case "$durc" in
  0) dunote="" ;;
  124|137) dunote="du timed out after 60 s: sizes PARTIAL" ;;
  *) dunote="du rc ${durc:-?}: entries it could not read are not counted" ;;
esac
seen=$(printf '%s\n' "${dul[@]}" | awk -F '\t' 'NF >= 2 { s += $1 } END { print s + 0 }')
TAB=$(printf '\t')
shapes=$(awk -F '\t' '
  FNR == NR { if (NF >= 2) kb[$2] += $1; next }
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
    if (length(sh) > 40) sh = substr(sh, 1, 39) "~"
    size[sh] += k; cnt[sh]++
  }
  END { for (sh in cnt) printf "%d\t%d\t%s\n", size[sh], cnt[sh], sh }' <(printf '%s\n' "${dul[@]}") <(printf '%s\n' "${names[@]}") \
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
[ "${old:-0}" -gt 0 ] && fact="$fact ($old older than the ${RW} s window dropped)"
[ -z "$hist" ] || { fact="$fact (history reset: $hist; the trend starts over)"; [ "$st" = ok ] && st=warn; }
[ -z "$nosave" ] || { fact="$fact (samples NOT SAVED to $STATE: $nosave; growth goes unseen)"; [ "$st" = ok ] && st=warn; }
[ -z "$dunote" ] || fact="$fact; $dunote"
[ -n "$shapes" ] && fact="$fact; biggest${dunote:+ of what du read}: $shapes"
check_line "$NAME" "$st" "$fact" "$OWNER"
exit $?
