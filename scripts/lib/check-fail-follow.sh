#!/usr/bin/env bash
# dreamteam - scripts/lib/check-fail-follow.sh: follow THIS host's user journal and print each new CHECK fail once.
# Only this host's user journal is followed; other hosts' fails are out of scope here.
# Env seams: SEN_WATCH_CHECK_SRC (a command printing the lines; default the journal follow), SEN_WATCH_STATE (state
# dir), CHECK_FAIL_BACKOFF (seconds between follower restarts, default 5), CHECK_FAIL_ONCE=1 (one pass, for tests).
# Stdout lines are "[check-fail] <CHECK line>". The follower restarts after a short sleep if the source exits.
here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
STATE="${SEN_WATCH_STATE:-$HOME/.local/state/sen-watch}"; mkdir -p "$STATE"
SRC="${SEN_WATCH_CHECK_SRC:-journalctl --user -f -n 50 -o cat}"
while true; do
  bash -c "$SRC" 2>/dev/null | python3 -I "$here/check-fail-dedupe.py" "$STATE/check-fail-state.json" | sed -u 's/^/[check-fail] /'
  [ "${CHECK_FAIL_ONCE:-0}" = 1 ] && exit 0
  sleep "${CHECK_FAIL_BACKOFF:-5}"
done
