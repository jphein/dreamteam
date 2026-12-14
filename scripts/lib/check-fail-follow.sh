#!/usr/bin/env bash
# dreamteam - scripts/lib/check-fail-follow.sh: follow THIS host's user journal and print each new CHECK fail once.
# Only this host's user journal is followed; other hosts' fails are out of scope here.
# Env seams: SEN_WATCH_CHECK_SRC (a command printing the lines; default the journal follow), SEN_WATCH_STATE (state
# dir), CHECK_FAIL_BACKOFF (seconds between follower restarts, default 5), CHECK_FAIL_ONCE=1 (one pass, for tests),
# CHECK_FAIL_PRINT_CMD=1 (print the source command and exit, for tests).
# Default source: `journalctl --user -f -o cat --cursor-file=$STATE/check-fail.cursor`. journalctl resumes AFTER the
# saved cursor on a restart (and writes it as it goes / at exit), so a restart never replays old lines (an old `ok`
# replayed over a persisted fail would re-announce it; -o cat carries no timestamp, so the cursor is the ordering).
# Only on the very first run, with no cursor file yet, `-n 50` seeds it. One follower per state dir (flock on fd 9,
# held by the whole process group); a second one exits at once. Stdout lines are "[check-fail] <CHECK line>".
here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
STATE="${SEN_WATCH_STATE:-$HOME/.local/state/sen-watch}"; mkdir -p "$STATE"
exec 9>"$STATE/check-fail.lock"
flock -n 9 || { echo 'check-fail: another follower holds the lock' >&2; exit 1; }
cursor="$STATE/check-fail.cursor"
source_cmd() {   # the command line for this pass
  if [ -n "${SEN_WATCH_CHECK_SRC:-}" ]; then printf '%s' "$SEN_WATCH_CHECK_SRC"; return; fi
  if [ -s "$cursor" ]; then printf 'journalctl --user -f -o cat --cursor-file=%q' "$cursor"
  else printf 'journalctl --user -f -n 50 -o cat --cursor-file=%q' "$cursor"; fi
}
if [ "${CHECK_FAIL_PRINT_CMD:-0}" = 1 ]; then source_cmd; echo; exit 0; fi
while true; do
  bash -c "$(source_cmd)" 2>/dev/null | python3 -I "$here/check-fail-dedupe.py" "$STATE/check-fail-state.json" | sed -u 's/^/[check-fail] /'
  [ "${CHECK_FAIL_ONCE:-0}" = 1 ] && exit 0
  sleep "${CHECK_FAIL_BACKOFF:-5}"
done
