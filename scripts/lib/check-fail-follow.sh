#!/usr/bin/env bash
# dreamteam - scripts/lib/check-fail-follow.sh: follow THIS host's user journal and print each new CHECK fail once.
# Only this host's user journal is followed; other hosts' fails are out of scope here.
# Source: `journalctl --user -f -n 200 -o short-iso-precise`. There is NO cursor file: every restart re-reads the last
# 200 lines, and the deduper ignores any line whose timestamp is not newer than the recorded one for its name, so a
# replay can neither overwrite a newer state nor re-announce a recorded fail (a fail never recorded, e.g. after a
# crash, prints once: correct).
# One follower per state dir: an flock on fd 9 held by THIS shell only; every child is started with 9>&- so a
# surviving journalctl never holds the lock (kill -9 of this shell frees it at once). Stdout lines are
# "[check-fail] <CHECK line>", written by the deduper (no stage after it).
# Test seams, honoured ONLY with CHECK_FAIL_TEST_MODE=1 (sen-watch.sh unsets them otherwise): SEN_WATCH_CHECK_SRC (a
# command printing short-iso-precise lines), CHECK_FAIL_BACKOFF (seconds between restarts, default 5), CHECK_FAIL_ONCE=1
# (one pass), CHECK_FAIL_PRINT_CMD=1 (print the source command and exit). SEN_WATCH_STATE (the state dir) is not a hazard.
here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
STATE="${SEN_WATCH_STATE:-$HOME/.local/state/sen-watch}"; mkdir -p "$STATE"
exec 9>"$STATE/check-fail.lock"
flock -n 9 || { echo 'check-fail: another follower holds the lock' >&2; exit 1; }
SRC='journalctl --user -f -n 200 -o short-iso-precise'; BACKOFF=5
if [ "${CHECK_FAIL_TEST_MODE:-}" = 1 ]; then
  SRC="${SEN_WATCH_CHECK_SRC:-$SRC}"; BACKOFF="${CHECK_FAIL_BACKOFF:-5}"
  if [ "${CHECK_FAIL_PRINT_CMD:-0}" = 1 ]; then echo "$SRC"; exit 0; fi
fi
# On exit, when this shell leads its own process group (sen-watch starts it under setsid), the whole group is ended.
cleanup() { trap - EXIT TERM; [ "$(ps -o pgid= -p $$ | tr -d ' ')" = "$$" ] && kill -TERM -- "-$$" 2>/dev/null; }
trap cleanup EXIT
trap 'exit 143' TERM
trap 'exit 130' INT
trap 'exit 129' HUP
while true; do
  # background + wait, so a TERM to this shell is handled at once, not after the pipeline ends
  { bash -c "$SRC" 2>/dev/null | python3 -I "$here/check-fail-dedupe.py" "$STATE/check-fail-state.json"; } 9>&- &
  wait $!
  [ "${CHECK_FAIL_TEST_MODE:-}" = 1 ] && [ "${CHECK_FAIL_ONCE:-0}" = 1 ] && exit 0
  sleep "$BACKOFF"
done
