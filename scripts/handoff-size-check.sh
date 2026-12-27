#!/usr/bin/env bash
# CHECK handoff-size: is every listed lane HANDOFF small enough to read whole after a compaction? (docs/CHECKS.md;
# Flow row 45b17c44)
#
#   scripts/handoff-size-check.sh [--json]
#
# Why (the lead, 2026-12-20): a lane resumes after a compaction by reading its HANDOFF whole, and three lane HANDOFFs
# were measured at 1.96 MB, 722 KB and 213 KB. The PreCompact rotation (scripts/lib/handoff_rotate.py) keeps a file
# to its RESUME block, but only a file whose first `## ` heading is a RESUME heading; this check shows the rest.
#
# Line:  CHECK handoff-size[-<host>] ok   · 3 HANDOFFs, largest <lane> <file> 40 KB, limit 150 KB · hourly, owner the lead; …
#        CHECK …                     warn · over the 150 KB limit: <lane> <file> 213 KB (no RESUME heading at the top: not rotated), … · …
#        CHECK …                     fail · <lane> <file> missing|symlink|not-a-file|not-yours|unreadable; … · …   (fail wins over warn)
# Files: `.handoffRotation.lanes` of the config and this host's overlay (lane → absolute HANDOFF paths), the same list
#        the rotation reads; nothing listed, or a config that cannot be used, is fail: an instrument that sees nothing
#        has measured nothing. Limit: `.handoffRotation.warnKB` (default 150; 1 KB = 1000 bytes); AT the limit is ok.
# The size is the bytes read from the opened file (no final symlink is followed), measured by handoff_rotate.py.
# What it writes: never a HANDOFF (each is opened read-only); only its own line, and with --json its sidecar, in the
# checks dir (scripts/lib/check-line.sh: a temp file there, then mv). No network.
# Env (tests): DREAMTEAM_CONFIG, DREAMTEAM_HOST (the overlay), DREAMTEAM_CHECKS_DIR, DREAMTEAM_CHECK_HOST.
# Exit: 0 line published (any status) · 1 line not published · 22 bad argument.
set -uo pipefail
ROOT="${CLAUDE_PLUGIN_ROOT:-$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)}"
# shellcheck disable=SC1091
. "$ROOT/scripts/lib/check-line.sh"
CHECK_LINE_JSON=0; unset CHECK_LINE_ITEMS   # set by the argument only, never inherited
case "$#:${1:-}" in
  0:) ;;
  1:--json) CHECK_LINE_JSON=1 ;;
  *) echo "usage: handoff-size-check.sh [--json]" >&2; exit 22 ;;
esac

NAME=$(check_name handoff-size)
OWNER="hourly, owner the lead; over the limit: put the live block under a RESUME heading at the top and the next compaction moves the rest to the archive"

out=$(CLAUDE_PLUGIN_ROOT="$ROOT" timeout -k 1 30 python3 -I -B "$ROOT/scripts/lib/handoff_rotate.py" measure 2>&1); rc=$?
if [ "$rc" != 0 ]; then
  check_line "$NAME" fail "the config or this host's overlay is not usable: $(printf '%s' "$out" | head -n 1 | cut -c1-200)" "$OWNER"; exit $?
fi
IFS=$'\t' read -r key LIMIT_KB <<< "$(printf '%s\n' "$out" | head -n 1)"
# the same range handoff_rotate.py takes for warnKB, 1 to 10000000 (xreview #556 r1 item 6: 8 digits were refused here)
if [ "$key" != warnKB ] || ! [[ "$LIMIT_KB" =~ ^[0-9]{1,8}$ ]] || (( 10#$LIMIT_KB < 1 || 10#$LIMIT_KB > 10000000 )); then
  check_line "$NAME" fail "the measurement gave no limit" "$OWNER"; exit $?
fi
LIMIT=$((10#$LIMIT_KB * 1000))

n=0; broken=""; over=""; big=-1; bigname=""
while IFS=$'\t' read -r lane path state bytes top; do
  [ -n "$lane" ] || continue
  n=$((n + 1)); b=$(basename -- "$path")
  if [ "$state" != ok ] || ! [[ "$bytes" =~ ^[0-9]+$ ]]; then
    broken="${broken:+$broken, }$lane $b ${state:-unknown}"; continue
  fi
  kb=$(( (bytes + 500) / 1000 ))
  if [ "$bytes" -gt "$big" ]; then big=$bytes; bigname="$lane $b ${kb} KB"; fi
  if [ "$bytes" -gt "$LIMIT" ]; then
    note=""; [ "$top" = resume ] || note=" (no RESUME heading at the top: not rotated)"
    over="${over:+$over, }$lane $b ${kb} KB$note"
  fi
done < <(printf '%s\n' "$out" | tail -n +2)

if [ "$n" = 0 ]; then
  check_line "$NAME" fail "no HANDOFF is listed for this host (handoffRotation.lanes in its overlay)" "$OWNER"; exit $?
fi
if [ -n "$broken" ]; then
  check_line "$NAME" fail "$broken${over:+; over the ${LIMIT_KB} KB limit: $over}" "$OWNER"; exit $?
fi
if [ -n "$over" ]; then
  check_line "$NAME" warn "over the ${LIMIT_KB} KB limit: $over" "$OWNER"; exit $?
fi
s=s; [ "$n" = 1 ] && s=""
check_line "$NAME" ok "$n HANDOFF$s, largest $bigname, limit ${LIMIT_KB} KB" "$OWNER"
exit $?
