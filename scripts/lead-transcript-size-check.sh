#!/usr/bin/env bash
# dreamteam — CHECK lead-transcript-size: is the fleet lead's CURRENT session transcript still small enough?
# (docs/CHECKS.md; the rotation it asks for: docs/LEAD-ROTATION.md.) READ-ONLY: nothing is written but the CHECK line.
#
#   lead-transcript-size-check.sh [--json]
#
# Why: Claude Code re-reads a session's whole transcript at some turns. The lead's session runs for weeks, and on
# 2026-12-19 its transcript was 510 MB; an I/O stall report that morning measured 547 MB a minute read from the
# NVMe. A transcript only grows, so the fix is a fresh lead session at a quiet point; this check says when.
#
# WHICH TRANSCRIPT: the lead's, by its SESSION ID, never "the newest or biggest file in a directory". The id comes from
# the lead record (<state>/lead.session, written by the lead's own SessionStart hook, scripts/lead-session-write.sh),
# read by scripts/lib/lead-record.sh, the one reader the watchdog and the launcher share. The lead is never a lane, so
# the lane registry holds no record of it. The transcript is <projects>/<key>/<id>.jsonl, where <key> is the record's
# directory with every character that is not a letter or a digit turned into - (the key Claude Code derives, as
# lane-launch-lib.sh's resumable() does). When that file is not there (a session resumed in another directory), the
# ONE file <projects>/*/<id>.jsonl is measured; two or more are a fail (which one Claude Code reads is not known here).
# No record, an invalid one, or no transcript of its id: fail, with the reason. Unknown is never ok.
#
# The size is the length of the OPENED file (fstat through the descriptor, never a stat of a name and never a read of
# its bytes: reading 500 MB to measure it would be the very load this check exists to prevent). A symlink at the name,
# a non-regular file or a file of another user is refused.
#
# Limits, in MB (1 MB = 1000000 bytes), each a whole number 1..10000000; over a limit means strictly more bytes:
#   warn over  $DREAMTEAM_LEAD_TRANSCRIPT_WARN_MB, else config .leadTranscript.warnMB, else 300
#   fail over  $DREAMTEAM_LEAD_TRANSCRIPT_FAIL_MB, else config .leadTranscript.failMB, else 500
# config = $DREAMTEAM_CONFIG (default <repo>/config.json) with this host's config.<host>.json merged over it
# (scripts/lib/config.sh). A bad value, a warn limit not below the fail limit, or an overlay that is not one JSON
# object is a fail.
#
# Line:  CHECK lead-transcript-size[-<host>] ok   · lead transcript 120 MB (session 1a2b3c4d), warn over 300 MB, fail over 500 MB · hourly, owner Sen
#        CHECK …                              warn · lead transcript 320 MB (session …), over the 300 MB warn limit (fail over 500 MB); rotate the lead at its next quiet point: docs/LEAD-ROTATION.md · …
#        CHECK …                              fail · lead transcript 520 MB (session …), over the 500 MB limit; the lead rotates itself now, at its first quiet point: docs/LEAD-ROTATION.md · …
#        CHECK …                              fail · no valid lead record: <why> | no transcript of the lead's session … | … · …
# --json also writes the sidecar (docs/CHECKS.md "The JSON sidecar"): items [[session id, bytes, warn MB, fail MB]];
# only the argument turns it on (an inherited CHECK_LINE_JSON or CHECK_LINE_ITEMS is ignored).
# Seams: LEAD_WATCHDOG_STATE (the record's dir, default ~/.local/state/dreamteam), DREAMTEAM_CLAUDE_PROJECTS (default
# ~/.claude/projects), DREAMTEAM_CONFIG, DREAMTEAM_CHECKS_DIR, DREAMTEAM_CHECK_HOST.
# Exit: 0 line published (any status) · 1 line not published · 22 bad argument.
set -uo pipefail
ROOT="${CLAUDE_PLUGIN_ROOT:-$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)}"
# shellcheck disable=SC1091
. "$ROOT/scripts/lib/check-line.sh"
# shellcheck disable=SC1091
. "$ROOT/scripts/lib/config.sh"
# shellcheck disable=SC1091
. "$ROOT/scripts/lib/lead-record.sh"
CHECK_LINE_JSON=0; unset CHECK_LINE_ITEMS   # set by the argument only, never inherited
case "$#:${1:-}" in
  0:) ;;
  1:--json) CHECK_LINE_JSON=1 ;;
  *) echo "usage: lead-transcript-size-check.sh [--json]" >&2; exit 22 ;;
esac

NAME=$(check_name lead-transcript-size)
OWNER="hourly, owner Sen"
STATE="${LEAD_WATCHDOG_STATE:-$HOME/.local/state/dreamteam}"
PROJECTS="${DREAMTEAM_CLAUDE_PROJECTS:-$HOME/.claude/projects}"
CFG="${DREAMTEAM_CONFIG:-$ROOT/config.json}"
RUNBOOK="docs/LEAD-ROTATION.md"
say() { check_line "$NAME" "$1" "$2" "$OWNER"; exit $?; }

# the limits: env, else config, else the default; each a whole number of MB, 1..10000000
CFGJSON=$(dreamteam_config "$CFG") || say fail "the config overlay of this host is not one JSON object; limits unknown"
limit() {   # limit <env value or empty> <config key> <default> → LIM, or rc 1 and LIM_WHY
  local v="$1" src="\$$4"
  if [ -z "$v" ]; then
    v=$(dreamteam_int "$CFGJSON" leadTranscript "$2" "$3" 2>&1) || { LIM_WHY="config $v"; return 1; }
    src="config .leadTranscript.$2"
  fi
  if ! { [[ "$v" =~ ^[0-9]{1,8}$ ]] && [ "$((10#$v))" -ge 1 ] && [ "$((10#$v))" -le 10000000 ]; }; then
    LIM_WHY="$src is not a whole number of MB from 1 to 10000000"; return 1
  fi
  LIM=$((10#$v))
}
limit "${DREAMTEAM_LEAD_TRANSCRIPT_WARN_MB:-}" warnMB 300 DREAMTEAM_LEAD_TRANSCRIPT_WARN_MB || say fail "$LIM_WHY"; WARN_MB=$LIM
limit "${DREAMTEAM_LEAD_TRANSCRIPT_FAIL_MB:-}" failMB 500 DREAMTEAM_LEAD_TRANSCRIPT_FAIL_MB || say fail "$LIM_WHY"; FAIL_MB=$LIM
[ "$WARN_MB" -lt "$FAIL_MB" ] || say fail "the warn limit ($WARN_MB MB) must be below the fail limit ($FAIL_MB MB)"

# who the lead is: the record, through the one reader
lead_record_read "$STATE/lead.session" || say fail "no valid lead record: $LR_ERR"
SHORT=${LR_SID:0:8}

# which file: the record's own project dir first, else the ONE file of that id anywhere under projects
key=$(printf '%s' "$LR_CWD" | LC_ALL=C sed 's/[^A-Za-z0-9]/-/g')
t="$PROJECTS/$key/$LR_SID.jsonl"
if [ ! -e "$t" ] && [ ! -L "$t" ]; then
  found=()
  for x in "$PROJECTS"/*/"$LR_SID.jsonl"; do [ -e "$x" ] || [ -L "$x" ] || continue; found+=("$x"); done
  [ "${#found[@]}" -gt 0 ] || say fail "no transcript of the lead's session $SHORT under the projects dir"
  [ "${#found[@]}" -eq 1 ] || say fail "${#found[@]} transcripts of the lead's session $SHORT in different project dirs; which one is read is not known"
  t=${found[0]}
fi

# the size of what is OPENED: no symlink followed, a regular file of this user, length by fstat, no byte read
if [ -L "$t" ] || [ ! -f "$t" ] || ! exec 3< "$t" 2>/dev/null; then
  say fail "the lead's transcript (session $SHORT) is a symlink, not a plain file or unreadable"
fi
# /dev/fd/3 is the descriptor opened above: what is judged is the file that was opened, whatever the name says now
isreg=no; [ -f /dev/fd/3 ] && isreg=yes
meta=$(stat -L -c '%u %s' /dev/fd/3 2>/dev/null); exec 3<&-
read -r uid bytes <<<"$meta"
[ "$isreg" = yes ] || say fail "the lead's transcript (session $SHORT) is not a regular file"
[ "$uid" = "$(id -u)" ] || say fail "the lead's transcript (session $SHORT) is not this user's"
[[ "$bytes" =~ ^[0-9]+$ ]] || say fail "could not measure the lead's transcript (session $SHORT)"
mb=$(( (bytes + 500000) / 1000000 ))

if [ "$CHECK_LINE_JSON" = 1 ]; then
  # shellcheck disable=SC2034  # CHECK_LINE_ITEMS is read by check_line (scripts/lib/check-line.sh)
  items=$(mktemp "${TMPDIR:-/tmp}/lead-transcript-items.XXXXXX") \
    && trap 'rm -f -- "${items:?}"' EXIT \
    && printf '%s\t%s\t%s\t%s\n' "$LR_SID" "$bytes" "$WARN_MB" "$FAIL_MB" > "$items" \
    && CHECK_LINE_ITEMS=$items   # read by check_line (scripts/lib/check-line.sh)
fi
if [ "$bytes" -gt $((FAIL_MB * 1000000)) ]; then
  say fail "lead transcript $mb MB (session $SHORT), over the $FAIL_MB MB limit; the lead rotates itself now, at its first quiet point: $RUNBOOK"
elif [ "$bytes" -gt $((WARN_MB * 1000000)) ]; then
  say warn "lead transcript $mb MB (session $SHORT), over the $WARN_MB MB warn limit (fail over $FAIL_MB MB); rotate the lead at its next quiet point: $RUNBOOK"
fi
say ok "lead transcript $mb MB (session $SHORT), warn over $WARN_MB MB, fail over $FAIL_MB MB"
