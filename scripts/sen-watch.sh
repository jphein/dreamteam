#!/usr/bin/env bash
STATE="${SEN_WATCH_STATE:-$HOME/.local/state/sen-watch}"; mkdir -p "$STATE"
# One combined watch: plan-chat (JP), Squire's dispatch/pane, agent-mail inbox. Lines prefixed by source.
seen=$STATE/squire-seen.txt; touch "$seen"
command -v python3 >/dev/null 2>&1 || { echo "[watch] python3 is missing: sen-watch cannot write its lines; not started"; exit 1; }
# LINE-ATOMIC OUTPUT (friction row 372, 12-12: a sweep line reached the Monitor as 7 bytes "[sweep]" with no newline).
# Every background writer below shares this script's ONE stdout pipe. POSIX keeps a write of at most PIPE_BUF (4096)
# bytes whole on a pipe, and nothing longer: two writers' long lines interleave, and a writer that issues the prefix
# and the line as two writes can be cut between them. lineout PREFIX is the one writer: it puts PREFIX before each input
# line, cuts a line to LINEOUT_MAX bytes (default 4000, "[cut]" says so) and flushes each line as ONE write. C locale:
# lengths are bytes. Every sen-watch writer ends in it; test-sen-watch-lineatomic.sh pins that and races two writers.
lineout() {
  # Python, not awk: os.write(1, <whole line>) is ONE write(2) by construction (awk's print+fflush is not specified to be).
  # Prefix in $LINEOUT_P; the cap LINEOUT_MAX is clamped to 5..4095 so a line and its newline are at most PIPE_BUF (4096,
  # Linux; POSIX's floor is 512) whatever the environment says; a cut keeps a valid UTF-8 end (an incomplete trailing
  # sequence is dropped before "[cut]"); a last line without a newline gets one; a closed output pipe ends the writer with exit 1 (delivery lost: a caller that records the line as seen must not).
  LINEOUT_P="$1" python3 -I -c 'import os, select, sys
p = os.environ.get("LINEOUT_P", "").encode()
try:
    mx = int(os.environ.get("LINEOUT_MAX", "4000"))
except ValueError:
    mx = 4000
mx = max(5, min(mx, 4095))
try:
    for raw in sys.stdin.buffer:
        s = p + (raw[:-1] if raw.endswith(b"\n") else raw)
        if len(s) > mx:
            s = s[:mx - 5].decode("utf-8", "ignore").encode() + b"[cut]"
        s += b"\n"
        while s:
            try:
                s = s[os.write(1, s):]
            except BlockingIOError:
                select.select([], [1], [])
except BrokenPipeError:
    sys.exit(1)
except KeyboardInterrupt:
    sys.exit(130)'
}
export -f lineout
# emit_seen <seen file> <key> <line>: print <line> through lineout and, only if that print succeeded, append <key> to the
# seen file; TERM, HUP and INT are IGNORED across the pair (Sen 12-17 13:5x: the watch exited twice on one [sent] mail).
# watch-once.sh ends the watch on its FIRST line: the TERM came between this loop's print and its append, so the mark was
# never written and the next watch printed the same mail again. Marking first would trade that duplicate for a LOST line
# (killed after the mark, before the print, and nothing can roll a mark back from a dead process); a lost line costs more
# than a duplicate (Sen). Ignoring the signals keeps the print and the mark together; the watch still ends, because every
# sweep sends KILL a second later (watch-once.sh, die-with-parent.py --grace 1). An ignored signal is inherited by the
# lineout child, so the print it is writing finishes too. A print that fails (the reader is gone) writes no mark.
emit_seen() {
  trap '' TERM HUP INT
  if printf '%s\n' "$3" | lineout ''; then printf '%s\n' "$2" >> "$1"; fi
  trap - TERM HUP INT
}
# HEARTBEAT (friction row 320, 12-11: 30 quiet minutes could not be told from a dead watch). A file, not a line, so
# the lead's Monitor gets no event: "$STATE/heartbeat" holds "<epoch> <pid>" and is replaced whole every
# SEN_WATCH_HEARTBEAT_EVERY s (default 60); a reader that sees it older than a few minutes knows the watch is dead.
heartbeat_once() { printf '%s %s\n' "$(date +%s)" "$$" > "$STATE/heartbeat.tmp.$$" 2>/dev/null && mv -f "$STATE/heartbeat.tmp.$$" "$STATE/heartbeat" 2>/dev/null; }
HB_WATCH=$$
( trap 'kill $(jobs -p) 2>/dev/null; exit 0' TERM; while kill -0 "$HB_WATCH" 2>/dev/null; do heartbeat_once; sleep "${SEN_WATCH_HEARTBEAT_EVERY:-60}" & wait $!; done ) &
HB_PID=$!
# NO ORPHANS (fix/watch-orphans, Sen 12-17): the two long-lived watches and the check-fail follower below run under
# lib/die-with-parent.py: when THIS script dies, by any signal including SIGKILL, the kernel tells each wrapper
# (PR_SET_PDEATHSIG) and it ends its whole pipeline. A leftover plan-chat watch or follower outlived its watch twice on
# 12-17 (one 42 h, holding the follower lock). DIE_WITH_PARENT_PPID=$$ names this shell as the parent to watch.
# The timer loops below are this shell's own subshells: under watch-once.sh (the lead's way) its wrapper sweeps them.
DWP="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/lib/die-with-parent.py"
# RELAUNCH (friction row 361; Flow 2f2ca743): a plan-chat watch that ended left the messages unwatched until the next
# event restarted this whole script. plan_chat_loop <plan-chat> <state dir> runs it again for as long as this watch lives
# (its die-with-parent wrapper ends the loop with the watch):
#   * it ended, whatever its exit: run again after PC_RESTART_MIN s (5), doubling to PC_RESTART_MAX (60) while each run
#     lasts under PC_RESTART_QUICK s (60), so a dead one is back within a minute;
#   * another watch holds watch.lock (plan-chat waits 30 s for it first): asked again every PC_LOCK_RETRY s (5), and
#     "listening again" says when it was taken, only if this run said that it was held;
#   * the watch is ended (TERM): the loop and plan-chat die, the two stages behind plan-chat ignore the TERM and end at the
#     end of their input, because plan-chat has marked what it wrote as seen (Flow eca2f44a: 2 waiting messages were lost);
#   * nobody reads the output any more (lineout failed): the loop ends. Running plan-chat again would tell the plan that
#     someone is listening, and mark messages as seen that nobody got.
# Each of the two is said once per PC_TELL_EVERY s (3600), by a stamp file in the state dir and not a variable: the
# line ends watch-once.sh, whose next run would say it again, so a plan-chat that dies at every start would be an event
# every few seconds. The "listening" line stays dropped. Seams for the test only: PLAN_CHAT and the PC_* numbers.
plan_chat_loop() {
  local pc=$1 stamps=$2 told="" delay=${PC_RESTART_MIN:-5} t0 st
  tell() {   # tell <stamp> <line>: 0 printed, 1 the reader is gone, 2 the same kind was said within PC_TELL_EVERY s
    local f="$stamps/plan-chat-$1.said" at
    at=$(stat -c %Y "$f" 2>/dev/null || echo 0)
    [ $(($(date +%s) - at)) -ge "${PC_TELL_EVERY:-3600}" ] || return 2
    printf '%s\n' "$2" | lineout '[plan-chat] ' || return 1
    { : > "$f"; } 2>/dev/null || true
  }
  while true; do
    t0=$(date +%s)
    "$pc" watch 2>&1 | {   # a bash read passes each line on at once; mawk keeps a pipe's lines until the writer ends
      trap '' TERM; held=0
      while IFS= read -r l || [ -n "$l" ]; do
        case $l in
          "plan-chat watch: another watch is already running"*) held=1 ;;
          "plan-chat watch: listening"*) [ -z "$told" ] || printf '%s\n' "watch.lock taken; listening again" || exit 1 ;;
          *) printf '%s\n' "$l" || exit 1 ;;
        esac
      done
      [ "$held" -eq 0 ] || exit 3
    } | { trap '' TERM; lineout '[plan-chat] '; }
    st=("${PIPESTATUS[@]}")   # one copy: the next command resets it
    [ "${st[2]}" -eq 0 ] || return 1
    if [ "${st[1]}" -eq 3 ]; then
      tell held "watch.lock is still held by another watch; asking again every ${PC_LOCK_RETRY:-5} s"
      case $? in 0) told=1 ;; 1) return 1 ;; esac
      sleep "${PC_LOCK_RETRY:-5}"; continue
    fi
    told=""
    [ $(($(date +%s) - t0)) -lt "${PC_RESTART_QUICK:-60}" ] || delay=${PC_RESTART_MIN:-5}
    tell ended "watch ended (rc ${st[0]}); running it again in $delay s (said at most once an hour)"
    [ $? -ne 1 ] || return 1
    sleep "$delay"
    delay=$((delay * 2)); [ "$delay" -le "${PC_RESTART_MAX:-60}" ] || delay=${PC_RESTART_MAX:-60}
  done
}
export -f plan_chat_loop
DIE_WITH_PARENT_PPID=$$ python3 -I "$DWP" -- bash -c 'plan_chat_loop "$0" "$1"' "${PLAN_CHAT:-$HOME/.local/bin/plan-chat}" "$STATE" &
PC_PID=$!
# The mailbox is followed FROM WHERE THE LAST WATCH STOPPED (friction 9a9bf5b, 12-19 10:39: `agent-mail watch` starts at the
# end of the file, so mail appended between two watch-once runs was never printed); lib/mailbox_follow.py writes each
# line as one write itself, so no lineout here.
DIE_WITH_PARENT_PPID=$$ python3 -I "$DWP" -- python3 -I "${DWP%/*}/mailbox_follow.py" --state "$STATE/agent-mail.cursor" \
  --prefix '[agent-mail] ' "${AGENT_MAIL_DIR:-$HOME/.local/state/agent-mail}/sen.md" &
AM_PID=$!
( while true; do out=$(ssh -o ConnectTimeout=8 katana 'tail -n 10 ~/Projects/money/scratch/webagent-queue/dispatch.log 2>/dev/null | grep -E "DONE|CLAIM|ASK|FAIL|NEEDS|READY|NOTE|SIGNED-OUT|BLOCKED|ABSENT|CANCEL|BAD|SWEPT|VERDICT"; p=$(tmux capture-pane -pt ember 2>/dev/null); printf "%s\n" "$p" | grep -vE "^\s*$" | tail -3 | grep -E "ASK|JP|needs you|blocked|NEEDS-JP|READY-FOR-JP|VERDICT" | sed "s/^/Squire: /"' 2>/dev/null || echo "squire-watch: ssh katana failed $(date +%H:%M)"); printf '%s\n' "$out" | while IFS= read -r l; do [ -z "$l" ] && continue; if ! grep -qxF -- "$l" "$seen"; then emit_seen "$seen" "$l" "[squire] $l"; fi; done; sleep 60; done ) &
# Gmail Sent watcher (JP 2026-11-07 12:29 "you really are stale": his own sends must reach the lead within minutes, not at the hourly pass)
( sentseen="$STATE/sen-watch.sent-seen"; touch "$sentseen"; while true; do ~/.local/bin/gmail-fetch search 'in:sent newer_than:1d' 2>/dev/null | python3 -c "
import sys,json
try: d=json.load(sys.stdin)
except Exception: d={}
for m in d.get('messages',[]): print(m.get('id'), (m.get('date') or '')[:22], '->', (m.get('to') or '')[:40], '|', (m.get('subject') or '')[:60])" | while IFS= read -r l; do [ -z "$l" ] && continue; id=${l%% *}; if ! grep -qxF -- "$id" "$sentseen"; then emit_seen "$sentseen" "$id" "[sent] $l"; fi; done; sleep 120; done ) &
# Dispatcher liveness (2026-11-10, money: "alive" = the wz-dispatch.sh process is running; STATE DOWN [Steward] is the held wakizashi lane, expected while .hold-1 exists; the log is event-only, so its age means nothing overnight): once an hour, 07–22, say so if the process is gone.
( lastwarn=""; while true; do h=$(date +%H); if [ "$h" -ge 7 ] && [ "$h" -le 22 ]; then n=$(ps -C bash -o args= 2>/dev/null | grep -c 'wz-dispatch.sh'); if [ "$n" -eq 0 ] && [ "$lastwarn" != "$h" ]; then lastwarn=$h; printf '[dispatch] DOWN: no wz-dispatch.sh process on familiar (money owns it; tmux wz-dispatch)\n'; fi; fi; sleep 600; done ) &
# sen-sweep (token plan item 1, JP 2026-11-12): the sweep + mail pass as a script, every 15 min, actionable lines only.
# Its stderr is the instrument itself failing, never noise: 2026-11-12→12-05 three SyntaxErrors in the sweep's inline
# python went to /dev/null here and 23 days of silence read as "no mail, no languishing ask" (Flow 16c8a7f9, friction
# f9011fc). sweep_once: the sweep runs under a timeout, its stdout flowing as before (every line newline-terminated),
# its stderr collected to a file; when the sweep has ended the file is emitted as records, then a non-zero exit as a
# record of its own (exit 124 = the timeout). ONE record per Python error group (a Traceback or File header, its
# indented lines, and the line that closes it: the exception line or any other non-indented line) and ONE record per
# other stderr LINE (a two-line bash diagnostic is two records); nothing is dropped, a group cut off by a kill is
# still emitted. Every non-printable byte in a record becomes visible text (^M ^[ ^H ^?) before it is emitted, so
# stderr can never repaint a [sweep] line. The records reach the watch ([sweep] stderr: …) and the plan's
# sweep-last.txt. Seams for the test only: SEN_SWEEP, SWEEP_LAST, SWEEP_TIMEOUT.
SEN_SWEEP="${SEN_SWEEP:-$HOME/.claude/scripts/sen-sweep.sh}"; SWEEP_LAST="${SWEEP_LAST:-$HOME/srv/plan.realm.watch/data/sweep-last.txt}"; SWEEP_TIMEOUT="${SWEEP_TIMEOUT:-600}"
fold_stderr() {   # stdin: the sweep's stderr after the run; stdout: "stderr: <record>" lines, controls made visible
  sed -e 's/\r/^M/g' -e 's/\x1b/^[/g' -e 's/\x08/^H/g' -e 's/[\x01-\x07\x0b\x0c\x0e-\x1f\x7f]/^?/g' \
  | awk 'function flush() { if (buf != "") { print "stderr: " buf; buf = "" } }
         { raw = $0; line = raw; sub(/^[ \t]+/, "", line); sub(/[ \t]+$/, "", line) }
         raw ~ /^Traceback \(most recent call last\):/ { flush(); buf = line; next }
         raw ~ /^  File "/ { buf = (buf == "" ? line : buf " · " line); next }
         buf != "" && raw ~ /^[ \t]/ { buf = buf " · " line; next }
         buf != "" { buf = buf " · " line; flush(); next }
         { print "stderr: " line }
         END { flush() }'
}
sweep_once() {    # stdout as it comes; then the stderr records; then the exit record; all into sweep-last.txt and the watch
  local err="${STATE:-${TMPDIR:-/tmp}}/sweep-stderr.$$" rc
  { timeout -k 10 "$SWEEP_TIMEOUT" bash "$SEN_SWEEP" 2> "$err" | awk '{ print; fflush() }'; rc=${PIPESTATUS[0]}
    fold_stderr < "$err"; [ "$rc" -eq 0 ] || echo "stderr: sen-sweep.sh exited $rc"; rm -f "$err"; } \
    | tee >(sed "s/^/$(date +%H:%M) /" > "$SWEEP_LAST") | lineout '[sweep] '
}
# item 2 for lanes on OTHER hosts (Flow 19f0b211, friction a5db679): the sweep above walks this host's panes only; this
# reads each registered lane of another host over ssh and keys /compact through poke.sh (scripts/sweep-remote-compact.sh).
# Its lines go to the watch like the sweep's; a failure or a timeout is a line, never silence.
REMOTE_COMPACT="${REMOTE_COMPACT:-$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/sweep-remote-compact.sh}"
remote_compact_once() {
  local rc; { timeout -k 10 "${REMOTE_COMPACT_TIMEOUT:-240}" bash "$REMOTE_COMPACT" 2>&1; rc=$?; [ "$rc" -eq 0 ] || echo "stderr: sweep-remote-compact.sh exited $rc"; } | lineout '[sweep] '
}
( sleep 20; while true; do sweep_once; remote_compact_once; sleep 900; done ) &
# Hearth's lane requests (plan FRICTION d6bdefa; shape Sen 12-12 20:24): since the plan moved to ubox0, Park, Resume and
# "Run the sweep now" on Hearth queue a request there; every 60 s the plan's own scripts/lane_requests.py takes them,
# applies each HERE with the plan's lanectl (the files the sweep reads) and answers. A sweep request touches sweep-now,
# which the next sweep tick notes, as before. Its output: one [lanes] line when it took something or failed, request
# ids and kinds only (never a device id, never the key). A non-zero exit is a line of its own, never silence; the same
# failure repeats at most hourly (before the key is installed it would say so every minute). Seams for the test only:
# LANE_PY, LANE_REQUESTS, LANES_TIMEOUT, LANES_CAP.
LANE_PY="${LANE_PY:-$HOME/srv/plan.realm.watch/.venv/bin/python}"; LANE_REQUESTS="${LANE_REQUESTS:-$HOME/srv/plan.realm.watch/scripts/lane_requests.py}"
lane_requests_once() {   # stdout: the run's lines, each "[lanes] ...", then its exit as a line of its own if non-zero
  # The run writes to a file, not a pipe: the bound ends the wait even if a stray child keeps the descriptor (xreview
  # r1 #3); at most LANES_CAP bytes are read back (#4); every byte outside printable ASCII becomes "?", a tab a space,
  # a NUL nothing (#2); awk ends every record with a newline, so the exit line is always its own (#1).
  local f rc pid size cap=${LANES_CAP:-8192} kb=${LANES_FILE_KB:-64}
  # No setup step writes to the watch's stderr: each failure is one fixed [lanes] line, held hourly like an exit (r5 #1)
  f=$(mktemp "${STATE:-${TMPDIR:-/tmp}}/lanes.XXXXXX" 2>/dev/null) || { echo "[lanes] cannot make a temp file"; return 0; }
  { : > "$f"; } 2>/dev/null || { echo "[lanes] cannot write its temp file"; rm -f -- "$f" 2>/dev/null; return 0; }
  ( ulimit -f "$kb" ) 2>/dev/null || { echo "[lanes] cannot set the file limit; nothing was run"; rm -f -- "$f" 2>/dev/null; return 0; }
  # ulimit -f bounds what the run (and any child it leaves) can write to the file, not only what is read back (r2 #1).
  # The run is its own session and process group (setsid; timeout leads it): when the wait ends, however it ends (the
  # timeout supervisor itself killed included), the whole group is killed, so no worker or child of it outlives the
  # run (r5 #2). A child that makes its own session leaves the group; the file limit still bounds it. A shell notice
  # about a killed job goes to /dev/null, never the watch.
  { ( ulimit -f "$kb" || exit 125; exec setsid timeout -k 5 "${LANES_TIMEOUT:-30}" "$LANE_PY" "$LANE_REQUESTS" ) > "$f" 2>&1 < /dev/null &
    pid=$!; wait "$pid"; rc=$?; kill -KILL -- "-$pid"; } 2>/dev/null
  size=$(stat -c %s "$f" 2>/dev/null || echo 0)
  head -c "$cap" "$f" 2>/dev/null | LC_ALL=C tr -d '\000' | LC_ALL=C tr '\011' ' ' | LC_ALL=C tr '\001-\010\013-\037\177-\377' '?' \
    | awk '{ sub(/^\[lanes\] /, ""); print "[lanes] " $0 }'
  [ "$size" -le "$cap" ] || echo "[lanes] output cut at $cap bytes (it wrote $size)"
  [ "$rc" -eq 0 ] || echo "[lanes] lane_requests.py exited $rc"
  rm -f -- "$f" 2>/dev/null
}
lanes_emit() {           # $1: one run's output. Its "took" lines always print (r1 #5, r2 #2); the rest, a failure that
  # ends "exited N" or is a setup failure ("cannot ..."), is held when it repeats the last printed failure within the
  # hour. A run with no failure resets.
  local out=$1 now acts rest; now=$(date +%s)
  acts=$(printf '%s\n' "$out" | grep '^\[lanes\] took ' || true)
  rest=$(printf '%s\n' "$out" | grep -v '^\[lanes\] took ' | grep -v '^$' || true)
  [ -z "$acts" ] || printf '%s\n' "$acts" | lineout ''
  [ -n "$rest" ] || { LANES_LAST=""; return 0; }
  case "$rest" in
    *"lane_requests.py exited "*|"[lanes] cannot "*)
      if [ "$rest" = "${LANES_LAST:-}" ] && [ $((now - ${LANES_AT:-0})) -lt 3600 ]; then return 0; fi ;;
  esac
  printf '%s\n' "$rest" | lineout '' || return 1   # a lost delivery is not recorded: a recurring failure is announced again on the next run; the one-shot output of an already-consumed request is not kept
  LANES_LAST=$rest; LANES_AT=$now
}
( sleep 30; while true; do lanes_emit "$(lane_requests_once)"; sleep 60; done ) &
# CHECK fail watcher (friction a30cd43/3e8416e: a lane-liveness fail ran 17 h unseen). Follows THIS host's user journal
# and, over ssh, that of each host in ~/.config/dreamteam/check-fail-hosts (SEN_WATCH_CHECK_HOSTS_FILE; one name per line,
# "#" starts a comment; no file, no other host), one follower and one state dir per host, and prints each NEW `CHECK <name> fail` state once as "[check-fail] ...";
# state in $STATE/check-fail-state.json survives a restart (scripts/lib/check-fail-dedupe.py). Own session, so the EXIT
# trap kills the whole pipeline (journalctl included), not just a subshell.
# A bash EXIT trap does not run on a fatal signal, so TERM/INT/HUP are routed to `exit` (status kept: 128+n) and
# through the one EXIT cleanup. The siblings above are not touched.
# CF-BEGIN
export -f lineout
CF_DIR="${CF_DIR:-$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/lib}"
unset CHECK_FAIL_HOST CHECK_FAIL_READ_MARKS      # set per follower below, never taken from the caller
# The follower's test seams are honoured only with CHECK_FAIL_TEST_MODE=1; without it they are removed here too.
[ "${CHECK_FAIL_TEST_MODE:-}" = 1 ] || unset SEN_WATCH_CHECK_SRC CHECK_FAIL_PRINT_CMD CHECK_FAIL_FAULT_AFTER_PRINT CHECK_FAIL_ONCE CHECK_FAIL_BACKOFF CHECK_FAIL_UNREAD_AFTER CHECK_FAIL_FIRST_LINE
# CHECK_FAIL_SETSID_DELAY=N (test mode only) holds the child N s before it becomes a session leader, to test a shutdown in that window.
# The follower runs under die-with-parent.py, which makes its own session (as setsid did) and ends that session when
# this shell dies, SIGKILL included (the EXIT trap below covers only the signals a trap can catch).
CF_PARENT=$$
# The deduper records a fail once it is written to this pipe, so lineout must pass it on although the watch is ended: it
# ignores TERM and ends at the end of its input, which the follower's own TERM brings (die-with-parent.py KILLs after 1 s).
CF_RUN='bash "$0" | { trap "" TERM; lineout ""; }'
if [ "${CHECK_FAIL_TEST_MODE:-}" = 1 ] && [ -n "${CHECK_FAIL_SETSID_DELAY:-}" ]; then
  ( sleep "$CHECK_FAIL_SETSID_DELAY"; DIE_WITH_PARENT_PPID=$CF_PARENT exec python3 -I "$CF_DIR/die-with-parent.py" -- bash -c "$CF_RUN" "$CF_DIR/check-fail-follow.sh" ) &
else
  DIE_WITH_PARENT_PPID=$CF_PARENT python3 -I "$CF_DIR/die-with-parent.py" -- bash -c "$CF_RUN" "$CF_DIR/check-fail-follow.sh" &
fi
CF_PID=$!
CFH_PIDS=(); cf_hosts=" $(hostname -s 2>/dev/null || hostname) "      # the names that need no follower (more): this host first
while read -r h _ || [ -n "$h" ]; do
  h=${h%%#*}
  case "$cf_hosts" in *" $h "*) continue;; esac
  [ -n "$h" ] || continue
  [[ $h =~ ^[A-Za-z0-9][A-Za-z0-9._-]*$ ]] || { echo "check-fail-hosts: not a host name: $h" >&2; continue; }
  cf_hosts="$cf_hosts$h "
  CHECK_FAIL_HOST=$h DIE_WITH_PARENT_PPID=$CF_PARENT python3 -I "$CF_DIR/die-with-parent.py" -- bash -c "$CF_RUN" "$CF_DIR/check-fail-follow.sh" < /dev/null &
  CFH_PIDS+=("$!")
done < <(cat "${SEN_WATCH_CHECK_HOSTS_FILE:-$HOME/.config/dreamteam/check-fail-hosts}" 2>/dev/null)
# CF_PID is the wrapper (its TERM ends the follower's session); -$CF_PID is kept for a follower that leads its own
# group. The PID itself is signalled too; then wait (bounded, 2 s) for it to go, so the lock is free when this returns.
# Everything is TOLD FIRST, then the follower is waited for (Flow 8876a395): waiting on the follower before telling the
# others added every slow step (a follower in its 1 s grace, a fork of ps on a loaded host) to plan-chat's and
# agent-mail's lifetime, which put them past 2 s and the run past 10 s on a gate host. Leading its own process group
# (under watch-once.sh's wrapper, which made it a session leader), this shell TERMs the whole group, the timer loops
# included, with TERM ignored for itself: a TERM from the kernel when that wrapper itself was SIGKILLed
# (PR_SET_PDEATHSIG) then still leaves nothing. Never in a direct run: the group there is the caller's; the two
# watches' wrappers are told by pid in both.
cf_cleanup() {
  [ -z "${HB_PID:-}" ] || { kill "$HB_PID" 2>/dev/null; HB_PID=; }
  [ -z "${PC_PID:-}" ] || { kill -TERM "$PC_PID" 2>/dev/null; PC_PID=; }
  [ -z "${AM_PID:-}" ] || { kill -TERM "$AM_PID" 2>/dev/null; AM_PID=; }
  if [ "$(ps -o pgid= -p $$ 2>/dev/null | tr -d ' ')" = "$$" ]; then trap '' TERM; kill -TERM -- "-$$" 2>/dev/null; fi
  local p; for p in "${CFH_PIDS[@]}"; do kill -TERM -- "-$p" 2>/dev/null; kill -TERM "$p" 2>/dev/null; done
  [ -n "${CF_PID:-}" ] || return 0
  kill -TERM -- "-$CF_PID" 2>/dev/null; kill -TERM "$CF_PID" 2>/dev/null
  # then wait (bounded, 2 s) for the followers, so their locks are free when this returns
  local i st; for i in $(seq 1 20); do st=$(ps -o stat= -p "$(IFS=,; echo "$CF_PID${CFH_PIDS[*]:+,${CFH_PIDS[*]}}")" 2>/dev/null | grep -v '^Z'); [ -n "$st" ] || break; sleep 0.1; done
  CF_PID=; CFH_PIDS=()
}
trap cf_cleanup EXIT
trap 'exit 143' TERM
trap 'exit 130' INT
trap 'exit 129' HUP
# CF-END
wait
