#!/usr/bin/env bash
# dreamteam — CHECK claude-md-size: is the instructions file of this repo still small enough to read every turn?
# (docs/CHECKS.md; Flow row 741afec2)
#
#   claude-md-size-check.sh
#
# Every turn of every session in this repo carries the project's instructions file. On 2026-12-08 it was 101 KB
# (about 25k tokens a turn) because its `## Testing` section had become a per-PR log; the log now lives in
# docs/TESTING-LOG.md. This check warns before it grows back.
#
# Line:  CHECK claude-md-size[-<host>] ok   · <file> 19 KB, limit 30 KB · daily, owner Sen
#        CHECK …                       warn · over the 30 KB limit: <file> 41 KB (about 10k tokens a turn); move per-PR detail to docs/ … · …
#        CHECK …                       fail · <file> unreadable | bad setting · daily, owner Sen     (unknown is never ok)
#
# Files:  $DREAMTEAM_CLAUDE_MD_FILES (colon-separated paths), else <repo>/CLAUDE.md. A listed file that is missing,
#         a symlink, not a plain file or unreadable is a fail, never a zero: an instrument that cannot see has
#         measured nothing.
# Limit:  $DREAMTEAM_CLAUDE_MD_WARN_KB, a whole number of KB (1 KB = 1000 bytes), default 30.
# The size is the bytes read from the opened file (`wc -c` on the open descriptor), not a stat of a name.
# Exit:   0 line published (any status) · 1 line not published · 22 bad argument.
set -uo pipefail
ROOT="${CLAUDE_PLUGIN_ROOT:-$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)}"
# shellcheck disable=SC1091
. "$ROOT/scripts/lib/check-line.sh"
[ "$#" -eq 0 ] || { echo "usage: claude-md-size-check.sh" >&2; exit 22; }

NAME=$(check_name claude-md-size)
OWNER="daily, owner Sen"
LIMIT_KB="${DREAMTEAM_CLAUDE_MD_WARN_KB-30}"
if ! { [[ "$LIMIT_KB" =~ ^[0-9]{1,6}$ ]] && [ "$((10#$LIMIT_KB))" -gt 0 ]; }; then
  check_line "$NAME" fail "the limit setting is not a whole number of KB above zero" "$OWNER"; exit $?
fi
LIMIT_KB=$((10#$LIMIT_KB)); LIMIT=$((LIMIT_KB * 1000))

files="${DREAMTEAM_CLAUDE_MD_FILES-$ROOT/CLAUDE.md}"
[ -n "$files" ] || { check_line "$NAME" fail "no file to measure (the file list setting is empty)" "$OWNER"; exit $?; }

status=ok; parts=""; over=""
IFS=: read -r -a list <<< "$files"
for f in "${list[@]}"; do
  [ -n "$f" ] || continue
  b=$(basename -- "$f")
  if [ -L "$f" ] || [ ! -f "$f" ] || ! exec 3< "$f" 2>/dev/null; then
    check_line "$NAME" fail "$b is missing, a symlink, not a plain file or unreadable" "$OWNER"; exit $?
  fi
  bytes=$(wc -c <&3 2>/dev/null | tr -d ' '); exec 3<&-
  [[ "$bytes" =~ ^[0-9]+$ ]] || { check_line "$NAME" fail "could not count the bytes of $b" "$OWNER"; exit $?; }
  kb=$(( (bytes + 500) / 1000 ))
  parts="${parts:+$parts, }$b ${kb} KB"
  if [ "$bytes" -gt "$LIMIT" ]; then
    status=warn; over="${over:+$over, }$b ${kb} KB (about $((bytes / 4000))k tokens a turn)"
  fi
done
[ -n "$parts" ] || { check_line "$NAME" fail "no file to measure" "$OWNER"; exit $?; }
if [ "$status" = ok ]; then
  check_line "$NAME" ok "$parts, limit ${LIMIT_KB} KB" "$OWNER"
else
  check_line "$NAME" warn "over the ${LIMIT_KB} KB limit: $over; move per-PR detail to docs/ and leave a pointer" "$OWNER"
fi
exit $?
