#!/usr/bin/env bash
# dreamteam — open-work.sh: the ONE instrument for open work (JP 2026-12-15 10:43 "close out all open work";
# docs/OPEN-WORK.md; STRATEGY.md Phase 0). Counts every kind of open item, each read by its own reader with a
# positive control (scripts/lib/open_work.py says exactly what each reader reads and when a count is not believed).
#
#   open-work.sh              measure, write the JSON, append today's snapshot, publish the CHECK line
#   open-work.sh --json       also print the full JSON (every item: id, title, owner, age, last touch, state)
#   open-work.sh --no-snapshot   measure and publish; do not append to the ledger (tests, dry looks)
#   open-work.sh --only a,b   only those sources (flow asks gh_prs gh_issues tooling_friction plan_friction
#                             deferrals branches handoffs); the snapshot is skipped, a partial count is no snapshot
#
# Line:  CHECK open-work ok   · N open: flow a, asks b, …; 0 untouched 14 d or more, 0 without an owner · daily, owner Sen
#        CHECK open-work warn · same, with items untouched 14 d or more or without an owner
#        CHECK open-work fail · K source(s) unreadable (names): their counts are unknown, not zero · daily, owner Sen
# FAIL CLOSED: a source that cannot be read (or whose reader cannot prove it sees) is an error and makes the line fail;
# it is never a zero. Any exit before a judged line publishes a fail line.
# Files (OPEN_WORK_DIR, default ~/.local/state/dreamteam/open-work): open-work.json (the last measurement, atomic
# rename) and snapshots.jsonl (one line per day: counts per source, total, stale, unowned; the burn-down ledger).
# Exit: 0 line published (any status) · 1 line not published · 22 bad arguments.
set -uo pipefail
export PATH="$HOME/.local/bin:$PATH"   # flow and ask live there; a timer or a non-login ssh does not have it
ROOT="${CLAUDE_PLUGIN_ROOT:-$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)}"
# shellcheck disable=SC1091
. "$ROOT/scripts/lib/check-line.sh"

NAME="$(check_name open-work)"
OWNER="daily, owner Sen"
DONE=0; WHY=""; W=""
finish() {
  local rc=$?
  if [ "$DONE" = 0 ]; then check_line "$NAME" fail "${WHY:-the measurement ended before its line (exit $rc)}" "$OWNER" >/dev/null || rc=1; fi
  [ -n "$W" ] && rm -rf -- "$W"
  exit "$rc"
}
trap finish EXIT
trap 'WHY="stopped by a signal"; exit 143' TERM INT HUP
die() { WHY=$2; exit "$1"; }

PRINT=0; SNAP=1; ONLY=""
while [ $# -gt 0 ]; do
  case "$1" in
    --json) PRINT=1 ;;
    --no-snapshot) SNAP=0 ;;
    --only) [ $# -ge 2 ] || die 22 "bad arguments"; ONLY=$2; SNAP=0; shift ;;
    *) die 22 "bad arguments" ;;
  esac
  shift
done

umask 077
export OPEN_WORK_NOW="${DREAMTEAM_NOW:-$(date +%s)}"
[[ "$OPEN_WORK_NOW" =~ ^[0-9]{9,11}$ ]] || die 22 "DREAMTEAM_NOW is not epoch seconds"
DIR="${OPEN_WORK_DIR:-$HOME/.local/state/dreamteam/open-work}"
mkdir -p -- "$DIR" || die 1 "cannot create $DIR"
W="$(mktemp -d "$DIR/.run.XXXXXX")" || die 1 "cannot create a scratch dir in $DIR"

args=(); [ -n "$ONLY" ] && args=(--only "$ONLY")
python3 -I "$ROOT/scripts/lib/open_work.py" "${args[@]}" > "$W/doc.json" 2> "$W/err" 9>&- \
  || die 1 "the measurement did not finish: $(head -c 160 "$W/err" | tr '\n' ' ')"
mapfile -t S < <(python3 -I "$ROOT/scripts/lib/open_work.py" --summarize "$W/doc.json") || die 1 "the summary did not finish"
[ "${#S[@]}" -eq 3 ] || die 1 "the summary is not three lines"
status=${S[0]}; fact=${S[1]}; snap=${S[2]}

mv -T -- "$W/doc.json" "$DIR/open-work.json" || die 1 "cannot publish $DIR/open-work.json"
if [ "$SNAP" = 1 ] && [ "$status" != fail ]; then
  today=$(date -d "@$OPEN_WORK_NOW" +%F)
  # one line per day: the first measurement of a day stands; a failed run is never a data point
  if ! grep -q "\"date\": \"$today\"" "$DIR/snapshots.jsonl" 2>/dev/null; then
    printf '%s\n' "$snap" >> "$DIR/snapshots.jsonl" || die 1 "cannot append to $DIR/snapshots.jsonl"
  fi
fi
[ "$PRINT" = 1 ] && cat "$DIR/open-work.json"
if check_line "$NAME" "$status" "$fact" "$OWNER"; then DONE=1; else WHY="the line could not be published"; exit 1; fi
exit 0
