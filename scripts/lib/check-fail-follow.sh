#!/usr/bin/env bash
# dreamteam - scripts/lib/check-fail-follow.sh: follow ONE host's user journal and print each new CHECK fail once: this
# host's, or with CHECK_FAIL_HOST=<host> that host's over ssh (sen-watch.sh starts one of these per listed host).
# A HOST OVER SSH has a state dir of its own, $STATE/hosts/<host>: its own lock, fifo and state file, so one follower per
# host and no mixing of two hosts' records. " (on <host>)" ends its lines (at the end: watch-once.sh matches the start).
# It is tried again every 60 s. A host that cannot be read is SAID, once per outage, when it lasted
# CHECK_FAIL_UNREAD_AFTER s (600): unread-since and unread-said in its state dir hold that over a restart, and the deduper
# removes both at the first journal line it reads (CHECK_FAIL_READ_MARKS). A host that is back is no line.
# An ssh that connects and then says nothing is no reading either: without a journal line in CHECK_FAIL_FIRST_LINE s (30)
# the deduper ends, which ends the source, and the host counts as unread. A dead line later on is ServerAlive's (90 s).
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
STATE="${SEN_WATCH_STATE:-$HOME/.local/state/sen-watch}"
host="${CHECK_FAIL_HOST:-}"
if [ -n "$host" ]; then   # it becomes an ssh argument and a directory name
  [[ $host =~ ^[A-Za-z0-9][A-Za-z0-9._-]*$ ]] || { echo "check-fail: not a host name: $host" >&2; exit 22; }
  STATE="$STATE/hosts/$host"
  export CHECK_FAIL_READ_MARKS="$STATE/unread-since:$STATE/unread-said"
  [ "${CHECK_FAIL_TEST_MODE:-}" = 1 ] || CHECK_FAIL_FIRST_LINE=30
  export CHECK_FAIL_FIRST_LINE="${CHECK_FAIL_FIRST_LINE:-30}"
fi
mkdir -p "$STATE" 2>/dev/null
# SETUP FAILS OPEN (a fail never goes silent): a setup problem is one stderr line per kind, never an exit. The runtime dir
# lock and the fifo live ONLY in $STATE: ONE lock dir, no fallback, so two followers (and so two dedupers that could
# disagree about one name) cannot exist. If $STATE cannot hold the lock (missing and not creatable, unwritable) the
# follower warns once and runs WITHOUT the lock and through a plain pipe instead of the fifo: printing beats
# exclusivity. Only in that one degraded case are two followers possible; they can only double-print (each deduper keeps
# its own state in memory, see its INVARIANT). The deduper is handed a state path that may be unwritable or missing: it
# prints regardless. Only a real second follower on the same lock makes this exit.
declare -A warned
warn1() { [ -n "${warned[$1]:-}" ] || { warned[$1]=1; echo "check-fail: $2" >&2; }; }
RT=
if [ -d "$STATE" ] && { exec 9>"$STATE/check-fail.lock"; } 2>/dev/null; then RT=$STATE; fi
if [ -z "$RT" ]; then warn1 lock "state dir cannot hold the follower lock; running without it (two followers could double-print)"
else
  # -E 99: exit 99 means a real holder; any other failure (ENOLCK, an fs without locks) is an operational error and the
  # follower runs without the lock rather than treat it as a second follower.
  flock -n -E 99 9; frc=$?
  case $frc in
    0) ;;
    99) echo 'check-fail: another follower holds the lock' >&2; exit 1 ;;
    *) warn1 flock "flock failed (status $frc); running without the single-follower lock" ;;
  esac
fi
SRC='journalctl --user -f -n 200 -o short-iso-precise'; BACKOFF=5; UNREAD_AFTER=600
[ -z "$host" ] || { BACKOFF=60; REMOTE="exec ssh -n -o BatchMode=yes -o ConnectTimeout=8 -o ServerAliveInterval=30 -o ServerAliveCountMax=3 -- $host '$SRC'"; }
if [ "${CHECK_FAIL_TEST_MODE:-}" = 1 ]; then
  SRC="${SEN_WATCH_CHECK_SRC:-$SRC}"; BACKOFF="${CHECK_FAIL_BACKOFF:-$BACKOFF}"; UNREAD_AFTER="${CHECK_FAIL_UNREAD_AFTER:-$UNREAD_AFTER}"
  if [ "${CHECK_FAIL_PRINT_CMD:-0}" = 1 ]; then echo "$SRC"; exit 0; fi
fi
[ -z "$host" ] || SRC=$REMOTE
# On exit, when this shell leads its own process group (sen-watch starts it under setsid), the whole group is ended.
fifo=
cleanup() { trap - EXIT TERM; [ -n "$fifo" ] && rm -f "$fifo"; [ "$(ps -o pgid= -p $$ | tr -d ' ')" = "$$" ] && kill -TERM -- "-$$" 2>/dev/null; }
trap cleanup EXIT
trap 'exit 143' TERM
trap 'exit 130' INT
trap 'exit 129' HUP
unread() {   # the source ended: since when is the host unread; said once, printed before it is marked (a repeat beats a lost line)
  [ -n "$host" ] || return 0
  local since now; now=$(date +%s); since=$(cat "$STATE/unread-since" 2>/dev/null)
  case "$since" in ''|*[!0-9]*) since=$now; { echo "$now" > "$STATE/unread-since"; } 2>/dev/null || warn1 since "cannot write $STATE; how long $host is unread is not known" ;; esac
  [ $((now - since)) -ge "$UNREAD_AFTER" ] && [ ! -e "$STATE/unread-said" ] && [ -z "${warned[since]:-}" ] || return 0
  # watch-once.sh ends the watch on this very line: its TERM waits until the mark is written too
  trap '' TERM INT HUP
  printf '[check-fail] cannot read %s since %s: its CHECK fails are not seen (said once per outage)\n' "$host" "$(date -d "@$since" '+%m-%d %H:%M')" && : > "$STATE/unread-said"
  trap 'exit 143' TERM; trap 'exit 130' INT; trap 'exit 129' HUP
}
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
    unread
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
  unread
  [ "${CHECK_FAIL_TEST_MODE:-}" = 1 ] && [ "${CHECK_FAIL_ONCE:-0}" = 1 ] && exit 0
  sleep "$BACKOFF" 9>&- &
  wait $!
done
