#!/usr/bin/env bash
# dreamteam - scripts/lib/check-fail-follow.sh: follow THIS host's user journal and print each new CHECK fail once.
# Only this host's user journal is followed; other hosts' fails are out of scope here.
# Source: `journalctl --user -f -n 200 -o short-iso-precise`. There is NO cursor file: every restart re-reads the last
# 200 lines, and the deduper ignores any line older than the recorded one for its name (see its header for the rules and
# the KNOWN GAPS: a clock stepped backwards, no durable pending position, the 2000-name cap).
# One follower per state dir: an flock on fd 9 held by THIS shell only; every child (the source, the deduper, the
# backoff sleep) is started with 9>&- BEFORE any fifo redirection (bash applies them left to right, so a child blocked on
# opening the fifo has already dropped the lock) so a survivor never holds the lock (kill -9 of this shell frees it at once).
# Both halves are supervised: the source runs as a coprocess and when the deduper exits, for any reason, the source is
# ended, so the backoff and restart always run (journalctl alone would only notice a broken pipe on its next write).
# Stdout lines are "[check-fail] <CHECK line>", written by the deduper (no stage after it).
# Test seams, honoured ONLY with CHECK_FAIL_TEST_MODE=1 (sen-watch.sh unsets them otherwise): SEN_WATCH_CHECK_SRC (a
# command printing short-iso-precise lines), CHECK_FAIL_BACKOFF (seconds between restarts, default 5), CHECK_FAIL_ONCE=1
# (one pass), CHECK_FAIL_PRINT_CMD=1 (print the source command and exit), CHECK_FAIL_HOLD_READER=N (delay the deduper N s),
# CHECK_FAIL_KILL_SOURCE=1 (kill the source right after launch, before it opens the fifo). SEN_WATCH_STATE (the state dir) is not a hazard.
here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
STATE="${SEN_WATCH_STATE:-$HOME/.local/state/sen-watch}"; mkdir -p "$STATE" 2>/dev/null
# SETUP FAILS OPEN (a fail never goes silent): a setup problem is one stderr line per kind, never an exit. The runtime dir
# holding the single-follower lock and the fifo is the first of: $STATE, $XDG_RUNTIME_DIR, a fresh mktemp -d under
# ${TMPDIR:-/var/tmp} where the lock file can be opened. With none, the follower runs WITHOUT the lock and with a plain
# pipe instead of the fifo. The deduper is handed a state path that may be unwritable or missing: it prints regardless
# (it keeps its own state in memory; see its INVARIANT). Only a real second follower on the same lock makes this exit.
declare -A warned
warn1() { [ -n "${warned[$1]:-}" ] || { warned[$1]=1; echo "check-fail: $2" >&2; }; }
RT=; mkrt=
for d in "$STATE" "${XDG_RUNTIME_DIR:-}" @mktemp; do
  [ -n "$d" ] || continue
  if [ "$d" = @mktemp ]; then
    d=$(mktemp -d "${TMPDIR:-/var/tmp}/check-fail.XXXXXX" 2>/dev/null) || break
    mkrt=$d
  fi
  [ -d "$d" ] || continue
  if { exec 9>"$d/check-fail.lock"; } 2>/dev/null; then RT=$d; break; fi
done
if [ -z "$RT" ]; then warn1 lock "no directory can hold the follower lock; running without it"
else
  [ "$RT" = "$STATE" ] || warn1 rt "state dir unusable for the lock; using $RT"
  # -E 99: exit 99 means a real holder; any other failure (ENOLCK, an fs without locks) is an operational error and the
  # follower runs without the lock rather than treat it as a second follower.
  flock -n -E 99 9; frc=$?
  case $frc in
    0) ;;
    99) echo 'check-fail: another follower holds the lock' >&2; exit 1 ;;
    *) warn1 flock "flock failed (status $frc); running without the single-follower lock" ;;
  esac
fi
SRC='journalctl --user -f -n 200 -o short-iso-precise'; BACKOFF=5
if [ "${CHECK_FAIL_TEST_MODE:-}" = 1 ]; then
  SRC="${SEN_WATCH_CHECK_SRC:-$SRC}"; BACKOFF="${CHECK_FAIL_BACKOFF:-5}"
  if [ "${CHECK_FAIL_PRINT_CMD:-0}" = 1 ]; then echo "$SRC"; exit 0; fi
fi
# On exit, when this shell leads its own process group (sen-watch starts it under setsid), the whole group is ended.
fifo=
cleanup() { trap - EXIT TERM; [ -n "$fifo" ] && rm -f "$fifo"; [ -n "$mkrt" ] && rm -rf "$mkrt"; [ "$(ps -o pgid= -p $$ | tr -d ' ')" = "$$" ] && kill -TERM -- "-$$" 2>/dev/null; }
trap cleanup EXIT
trap 'exit 143' TERM
trap 'exit 130' INT
trap 'exit 129' HUP
[ -n "$RT" ] && rm -f "$RT"/check-fail.fifo.* 2>/dev/null     # we hold the lock: any other fifo is a stale one
while true; do
  # the source writes into a fifo the deduper reads, so this shell holds both pids (a pipeline would hide them); with
  # no usable fifo the plain pipe below is used (the deduper still ends the pipeline when its reader or writer goes)
  fifo=
  if [ -n "$RT" ]; then fifo="$RT/check-fail.fifo.$$"; rm -f "$fifo"; mkfifo -m 600 "$fifo" 2>/dev/null || fifo=; fi
  if [ -z "$fifo" ]; then
    warn1 fifo "no fifo can be created; following through a plain pipe"
    # same supervision as the fifo branch, bash only: the source is a process substitution that exec's the command, so $!
    # right after it is the source's own pid; the deduper is a separate background job. When the deduper exits for any
    # reason the source is ended and the backoff and restart run.
    exec 8< <(exec bash -c "$SRC" 2>/dev/null 9>&-)
    spid=$!
    python3 -I "$here/check-fail-dedupe.py" "$STATE/check-fail-state.json" <&8 8<&- 9>&- &
    dpid=$!
    exec 8<&-
    wait $dpid
    kill "$spid" 2>/dev/null; wait "$spid" 2>/dev/null
    [ "${CHECK_FAIL_TEST_MODE:-}" = 1 ] && [ "${CHECK_FAIL_ONCE:-0}" = 1 ] && exit 0
    sleep "$BACKOFF" 9>&- &
    wait $!
    continue
  fi
  bash -c "$SRC" 9>&- > "$fifo" 2>/dev/null &
  spid=$!
  # CHECK_FAIL_KILL_SOURCE=1 (test mode): the source dies before it has opened the fifo
  [ "${CHECK_FAIL_TEST_MODE:-}" = 1 ] && [ "${CHECK_FAIL_KILL_SOURCE:-0}" = 1 ] && kill -KILL "$spid" 2>/dev/null
  # CHECK_FAIL_HOLD_READER=N (test mode): wait N s before starting the deduper, so the source sits blocked on the fifo open
  if [ "${CHECK_FAIL_TEST_MODE:-}" = 1 ] && [ -n "${CHECK_FAIL_HOLD_READER:-}" ]; then sleep "$CHECK_FAIL_HOLD_READER" 9>&- & wait $!; fi
  # background + wait, so a TERM to this shell is handled at once, not after the deduper ends
  python3 -I "$here/check-fail-dedupe.py" "$STATE/check-fail-state.json" 9>&- < "$fifo" &
  dpid=$!
  # Whichever ends first. If it is the source, the deduper may be blocked opening the fifo for reading (the source died
  # before it opened for writing): open it for writing here, bounded, which lets the open complete and then gives EOF,
  # and let the deduper drain and end. If it is the deduper, the source is ended below.
  # (A source already gone and reaped is invisible to wait -n, so it is looked at first.)
  kill -0 "$spid" 2>/dev/null && wait -n "$spid" "$dpid" 2>/dev/null
  if kill -0 "$dpid" 2>/dev/null && ! kill -0 "$spid" 2>/dev/null; then
    timeout 2 bash -c ': > "$1"' _ "$fifo" 2>/dev/null
    wait "$dpid"
  fi
  kill "$spid" 2>/dev/null; wait "$spid" 2>/dev/null; rm -f "$fifo"
  [ "${CHECK_FAIL_TEST_MODE:-}" = 1 ] && [ "${CHECK_FAIL_ONCE:-0}" = 1 ] && exit 0
  sleep "$BACKOFF" 9>&- &
  wait $!
done
