#!/usr/bin/env bash
# dreamteam — CHECK lane-transcript-size: is every registered lane's CURRENT session transcript still small enough?
# (docs/CHECKS.md; the rotation it asks for: docs/LANE-ROTATION.md.) READ-ONLY: nothing is written but the CHECK line.
#
#   lane-transcript-size-check.sh [--json]
#
# Why: Claude Code re-reads a session's whole transcript at some turns. A lane session runs for days or weeks; on
# 2026-12-19 four transcripts on the fleet host were over 1 GB each, and each re-read fed an NVMe stall. The lead has
# its own check (scripts/lead-transcript-size-check.sh); this one covers the lanes, which the lead check never sees.
#
# WHICH LANES: every record of THIS host in the lane registry (`scripts/lane-registry.sh list`), parked or not: a
# parked lane that is resumed re-reads its transcript the same way. WHICH TRANSCRIPT: the record's session id in the
# record's directory, through scripts/lib/transcript-size.sh, the measurer the lead check shares (by id, never "the
# newest or biggest file"; the opened file's length by fstat, no byte read; a symlink, a non-regular file or another
# user's file is refused).
#
# Limits, in MB (1 MB = 1000000 bytes), each a whole number 1..10000000; over a limit means strictly more bytes:
#   warn over  $DREAMTEAM_LANE_TRANSCRIPT_WARN_MB, else config .laneTranscript.warnMB, else 300
#   fail over  $DREAMTEAM_LANE_TRANSCRIPT_FAIL_MB, else config .laneTranscript.failMB, else 500
# config = $DREAMTEAM_CONFIG (default <repo>/config.json) with this host's config.<host>.json merged over it
# (scripts/lib/config.sh). A bad value, a warn limit not below the fail limit, or an overlay that is not one JSON
# object is a fail.
#
# Status: fail when any lane is over the fail limit, or any lane could not be judged (no session id in its record, no
# transcript of its id, two of them, a refused file), or the registry's listing failed or did not finish; else warn when any
# lane is over the warn limit or any record was refused by the registry; else ok. Unknown is never ok. No lane
# registered on this host is ok ("0 lanes registered"): the registry is the list of lanes, and it says none.
#
# Line:  CHECK lane-transcript-size[-<host>] ok   · 8 lanes, largest 120 MB (<lane>), warn over 300 MB, fail over 500 MB · hourly, owner Sen
#        CHECK …                              warn · 2 of 8 lanes over the 300 MB warn limit: <lane> 420 MB, <lane> 310 MB (fail over 500 MB); rotate each at its next quiet point: docs/LANE-ROTATION.md · …
#        CHECK …                              fail · 3 of 8 lanes over the 500 MB limit: <lane> 1318 MB, …; 1 over the 300 MB warn limit: …; not judged: <lane> (<why>); rotate each at its first quiet point: docs/LANE-ROTATION.md · …
# Lanes are named largest first. --json also writes the sidecar (docs/CHECKS.md "The JSON sidecar"): items
# [[lane, session id or -, bytes or -, warn MB, fail MB, state]], state ok|warn|fail|unknown; only the argument turns
# it on (an inherited CHECK_LINE_JSON or CHECK_LINE_ITEMS is ignored).
# Seams: DREAMTEAM_LANE_REGISTRY (read by lane-registry.sh), DREAMTEAM_CLAUDE_PROJECTS (default ~/.claude/projects),
# DREAMTEAM_CONFIG, DREAMTEAM_CHECKS_DIR, DREAMTEAM_CHECK_HOST, DREAMTEAM_LANE_REGISTRY_CMD (the registry script; tests).
# Exit: 0 line published (any status) · 1 line not published · 22 bad argument.
set -uo pipefail
ROOT="${CLAUDE_PLUGIN_ROOT:-$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)}"
# shellcheck disable=SC1091
. "$ROOT/scripts/lib/check-line.sh"
# shellcheck disable=SC1091
. "$ROOT/scripts/lib/config.sh"
# shellcheck disable=SC1091
. "$ROOT/scripts/lib/transcript-size.sh"
CHECK_LINE_JSON=0; unset CHECK_LINE_ITEMS   # set by the argument only, never inherited
case "$#:${1:-}" in
  0:) ;;
  1:--json) CHECK_LINE_JSON=1 ;;
  *) echo "usage: lane-transcript-size-check.sh [--json]" >&2; exit 22 ;;
esac

NAME=$(check_name lane-transcript-size)
OWNER="hourly, owner Sen"
PROJECTS="${DREAMTEAM_CLAUDE_PROJECTS:-$HOME/.claude/projects}"
CFG="${DREAMTEAM_CONFIG:-$ROOT/config.json}"
REG="${DREAMTEAM_LANE_REGISTRY_CMD:-$ROOT/scripts/lane-registry.sh}"
RUNBOOK="docs/LANE-ROTATION.md"
items=""; errs=""
# shellcheck disable=SC2329  # run by the EXIT trap
cleanup() { [ -z "$items" ] || rm -f -- "$items"; [ -z "$errs" ] || rm -f -- "$errs"; }
trap cleanup EXIT
say() { check_line "$NAME" "$1" "$2" "$OWNER"; exit $?; }

# the limits: env, else config, else the default; each a whole number of MB, 1..10000000
CFGJSON=$(dreamteam_config "$CFG") || say fail "the config overlay of this host is not one JSON object; limits unknown"
limit() {   # limit <env value or empty> <config key> <default> <env name> → LIM, or rc 1 and LIM_WHY
  local v="$1" src="\$$4"
  if [ -z "$v" ]; then
    v=$(dreamteam_int "$CFGJSON" laneTranscript "$2" "$3" 2>&1) || { LIM_WHY="config $v"; return 1; }
    src="config .laneTranscript.$2"
  fi
  if ! { [[ "$v" =~ ^[0-9]{1,8}$ ]] && [ "$((10#$v))" -ge 1 ] && [ "$((10#$v))" -le 10000000 ]; }; then
    LIM_WHY="$src is not a whole number of MB from 1 to 10000000"; return 1
  fi
  LIM=$((10#$v))
}
limit "${DREAMTEAM_LANE_TRANSCRIPT_WARN_MB:-}" warnMB 300 DREAMTEAM_LANE_TRANSCRIPT_WARN_MB || say fail "$LIM_WHY"; WARN_MB=$LIM
limit "${DREAMTEAM_LANE_TRANSCRIPT_FAIL_MB:-}" failMB 500 DREAMTEAM_LANE_TRANSCRIPT_FAIL_MB || say fail "$LIM_WHY"; FAIL_MB=$LIM
[ "$WARN_MB" -lt "$FAIL_MB" ] || say fail "the warn limit ($WARN_MB MB) must be below the fail limit ($FAIL_MB MB)"

# the lanes: this host's records. The registry's ONE partial answer is exit 1 after listing every record it accepts,
# having named each refused one on stderr. Any other exit (a timeout, a crash), or an exit 1 that names no refused
# record, is a listing that may be cut short: nothing is judged from it.
errs=$(mktemp "${TMPDIR:-/tmp}/lane-transcript-errs.XXXXXX") || say fail "no temp file; no lane judged"
listing=$(timeout --kill-after=2 30 bash "$REG" list 2>"$errs"); lrc=$?
cat -- "$errs" >&2
refused=$(sed -n 's#^lane-registry: .*/\([A-Za-z0-9_.-]*\)\.lane[ :].*refused$#\1#p' "$errs" | LC_ALL=C sort -u | paste -sd, - | sed 's/,/, /g')
if [ "$lrc" -ne 0 ]; then
  if [ -z "$listing" ]; then
    say fail "the lane registry could not be listed (lane-registry.sh list exit $lrc); no lane judged"
  elif [ "$lrc" -ne 1 ] || [ -z "$refused" ]; then
    say fail "the lane registry listing did not finish (lane-registry.sh list exit $lrc); no lane judged"
  fi
fi

if [ "$CHECK_LINE_JSON" = 1 ]; then
  items=$(mktemp "${TMPDIR:-/tmp}/lane-transcript-items.XXXXXX") || items=""
fi
row() { [ -z "$items" ] || printf '%s\t%s\t%s\t%s\t%s\t%s\n' "$1" "$2" "$3" "$WARN_MB" "$FAIL_MB" "$4" >> "$items"; }

# shown <bytes> <limit MB>: whole MB, or the bytes when rounding would print an over-limit size as the limit itself
shown() { local mb=$(( ($1 + 500000) / 1000000 )); if [ "$mb" -gt "$2" ]; then echo "$mb MB"; else echo "$1 bytes"; fi; }
total=0; over_fail=(); over_warn=(); unknown=(); best_b=-1; best_mb=0; best_lane=""
while IFS=$'\t' read -r lane _ _ sid cwd _; do
  [ -n "$lane" ] || continue
  total=$((total + 1))
  if [ -z "$sid" ] || [ "$sid" = - ]; then
    unknown+=("$lane (no session id in its record)"); row "$lane" - - unknown; continue
  fi
  short=${sid:0:8}
  if ! transcript_measure "$PROJECTS" "$cwd" "$sid"; then
    case "$TS_CODE" in
      none)    why="no transcript of session $short" ;;
      many)    why="$TS_N transcripts of session $short in different project dirs" ;;
      link)    why="session $short: a symlink, not a plain file or unreadable" ;;
      baddir)  why="session $short: its project dir is not this user's alone to write" ;;
      notreg)  why="session $short: not a regular file" ;;
      notmine) why="session $short: not this user's" ;;
      *)       why="session $short: could not be measured" ;;
    esac
    unknown+=("$lane ($why)"); row "$lane" "$sid" - unknown; continue
  fi
  b=$TS_BYTES; mb=$(( (b + 500000) / 1000000 ))
  if [ "$b" -gt $((FAIL_MB * 1000000)) ]; then over_fail+=("$b $lane $(shown "$b" "$FAIL_MB")"); row "$lane" "$sid" "$b" fail
  elif [ "$b" -gt $((WARN_MB * 1000000)) ]; then over_warn+=("$b $lane $(shown "$b" "$WARN_MB")"); row "$lane" "$sid" "$b" warn
  else row "$lane" "$sid" "$b" ok; fi
  if [ "$b" -gt "$best_b" ]; then best_b=$b; best_mb=$mb; best_lane=$lane; fi
done <<<"$listing"

# "<lane> <MB> MB, …", largest first
named() { [ "$#" -gt 0 ] || return 0; printf '%s\n' "$@" | sort -k1,1nr -k2,2 | awk '{ printf "%s%s %s %s", (NR > 1 ? ", " : ""), $2, $3, $4 }'; }
# shellcheck disable=SC2034  # CHECK_LINE_ITEMS is read by check_line (scripts/lib/check-line.sh)
[ -z "$items" ] || CHECK_LINE_ITEMS=$items

ref=""; [ -z "$refused" ] || ref="; records refused by the registry: $refused"
nf=${#over_fail[@]}; nw=${#over_warn[@]}; nu=${#unknown[@]}
if [ "$nf" -gt 0 ] || [ "$nu" -gt 0 ]; then
  fact=""
  [ "$nf" = 0 ] || fact="$nf of $total lanes over the $FAIL_MB MB limit: $(named "${over_fail[@]}")"
  [ "$nw" = 0 ] || fact="$fact${fact:+; }$nw over the $WARN_MB MB warn limit: $(named "${over_warn[@]}")"
  if [ "$nu" -gt 0 ]; then
    u=$(printf '%s, ' "${unknown[@]}"); fact="$fact${fact:+; }not judged: ${u%, }"
  fi
  [ "$nf" = 0 ] && [ "$nw" = 0 ] || fact="$fact; rotate each at its first quiet point: $RUNBOOK"
  say fail "$fact$ref"
fi
if [ "$nw" -gt 0 ]; then
  say warn "$nw of $total lanes over the $WARN_MB MB warn limit: $(named "${over_warn[@]}") (fail over $FAIL_MB MB); rotate each at its next quiet point: $RUNBOOK$ref"
fi
[ -z "$refused" ] || say warn "$total lanes judged, none over the $WARN_MB MB warn limit$ref"
[ "$total" -gt 0 ] || say ok "0 lanes registered on this host, warn over $WARN_MB MB, fail over $FAIL_MB MB"
say ok "$total lanes, largest $best_mb MB ($best_lane), warn over $WARN_MB MB, fail over $FAIL_MB MB"
