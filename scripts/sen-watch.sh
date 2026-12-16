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
# HEARTBEAT (friction row 320, 12-11: 30 quiet minutes could not be told from a dead watch). A file, not a line, so
# the lead's Monitor gets no event: "$STATE/heartbeat" holds "<epoch> <pid>" and is replaced whole every
# SEN_WATCH_HEARTBEAT_EVERY s (default 60); a reader that sees it older than a few minutes knows the watch is dead.
heartbeat_once() { printf '%s %s\n' "$(date +%s)" "$$" > "$STATE/heartbeat.tmp.$$" 2>/dev/null && mv -f "$STATE/heartbeat.tmp.$$" "$STATE/heartbeat" 2>/dev/null; }
HB_WATCH=$$
( trap 'kill $(jobs -p) 2>/dev/null; exit 0' TERM; while kill -0 "$HB_WATCH" 2>/dev/null; do heartbeat_once; sleep "${SEN_WATCH_HEARTBEAT_EVERY:-60}" & wait $!; done ) &
HB_PID=$!
# PLAN-CHAT CHILD RESTART (friction row 361, 12-04 18:01: the watch was re-armed at once, the new child found watch.lock
# still held by the dying old watcher, printed "another watch is already running" and exited; JP's plan-chat lines went
# unwatched for 7 minutes). The child now restarts whenever it ends while this watch lives, after a backoff:
# PLAN_CHAT_BACKOFF_MIN (5 s) doubling to PLAN_CHAT_BACKOFF_MAX (300 s); a run that lasted PLAN_CHAT_HEALTHY (60 s) or
# more resets it. A streak of exits is said once ("[plan-chat] watch ended ...") and then at most hourly; within a
# streak the lock-held line is not repeated. No line is lost in the gap: plan-chat keeps its cursor in watch.json and
# the next start replays from it ("listening for JP (after #N)").
# Lifetime (xreview r1 and r2 on #473): each run (plan-chat, the filter and the line writer) is ONE process group in its
# own session (setsid; as for the CHECK-fail follower below, this subshell is never a group leader, so setsid does not
# fork and the run's pid is its group). The run is looked at every second; when the watch is gone (gone or a zombie)
# or the loop has had a TERM, the whole group gets TERM, then KILL after 5 s, so a descendant that kept the output
# pipe open goes with it (one that makes its own session leaves the group: out of scope). A TERM or a HUP to the loop
# (r4: a HUP to the watch's group reaches the loop, never the run in its own session) only sets a flag, so it can never
# land between starting a run and recording it, and never ends the loop with its run left behind; the loop acts on it
# within a second. A group-wide signal can also kill the loop's own `ps` probe, which then reads as "the run is gone"
# (r5): so a stopping loop always stops its run before it lets go of it, and the stop always ends with KILL. The
# backoff looks at the watch and the flag every second. A run is alive while its pid OR its group is (r3: before setsid
# has run there is no group yet, and the loop must not fall into a blocking wait then); the loop's wait only reaps a run
# that has ended or been stopped. The "watch ended" line is bounded (5 s, then KILL): a full output pipe nobody reads
# cannot hold the loop past the watch. The three timings are whole seconds without a leading zero
# (bash arithmetic would read 010 as octal) in range (MIN and MAX 1..3600, HEALTHY 1..86400, MIN <= MAX), else their
# defaults. Seams for the test only: PLAN_CHAT, the three timings, PC_PARENT.
PLAN_CHAT="${PLAN_CHAT:-$HOME/.local/bin/plan-chat}"
pc_int() {        # pc_int <value> <lo> <hi> <default>: the value when it is a whole number in lo..hi, else the default
  case "$1" in ''|0*|*[!0-9]*) echo "$4"; return ;; esac
  if [ "${#1}" -le 6 ] && [ "$1" -ge "$2" ] && [ "$1" -le "$3" ]; then echo "$1"; else echo "$4"; fi
}
pc_alive() {      # pc_alive <pid>: the process exists and is not a zombie
  local s; s=$(ps -o stat= -p "$1" 2>/dev/null) || return 1
  case "$s" in ""|Z*) return 1 ;; esac
}
pc_group_alive() {   # pc_group_alive <pgid>: a live (not zombie) process is in that group
  ps -eo pgid=,stat= 2>/dev/null | awk -v g="$1" '$1 == g && $2 !~ /^Z/ { f = 1 } END { exit !f }'
}
pc_run_alive() {  # pc_run_alive <pid>: the run lives, by its pid (before setsid has made its group) or by its group
  pc_alive "$1" || pc_group_alive "$1"
}
pc_done() {       # the loop should stop: the watch is gone (or a zombie), or the loop has had a TERM
  [ -n "${pc_term:-}" ] || ! pc_alive "$parent"
}
plan_chat_loop() {
  local parent=${PC_PARENT:-$$} min max healthy delay streak=0 said=0 t0 rc dur skip i
  cpid=""; pc_term=""; pcj=$(mktemp "${XDG_RUNTIME_DIR:-${TMPDIR:-/tmp}}/sen-watch-pcjobs.XXXXXX" 2>/dev/null) || pcj=""
  min=$(pc_int "${PLAN_CHAT_BACKOFF_MIN:-}" 1 3600 5); max=$(pc_int "${PLAN_CHAT_BACKOFF_MAX:-}" 1 3600 300)
  healthy=$(pc_int "${PLAN_CHAT_HEALTHY:-}" 1 86400 60); [ "$min" -le "$max" ] || max=$min
  delay=$min
  export -f lineout
  trap 'pc_term=1' TERM HUP
  while ! pc_done; do
    skip='^plan-chat watch: listening'
    [ "$streak" -eq 0 ] || skip="$skip|^plan-chat watch: another watch is already running"
    t0=$(date +%s)
    setsid bash -c '"$0" watch 2>&1 | grep -E --line-buffered -v "$1" | lineout "[plan-chat] "; exit "${PIPESTATUS[0]}"' "$PLAN_CHAT" "$skip" &
    cpid=$!
    while pc_run_alive "$cpid"; do
      pc_done && break
      sleep 1
    done
    pc_done && pc_stop   # r5: the ONE stop; a probe cut short by a signal to the watch's group reads as "gone", so a stopping loop stops its run anyway
    wait "$cpid" 2>/dev/null; rc=$?; cpid=""   # the run has ended (or been stopped): this only reaps it
    pc_done && break
    dur=$(( $(date +%s) - t0 ))
    if [ "$dur" -ge "$healthy" ]; then delay=$min; streak=0; fi
    streak=$((streak + 1))
    if [ "$streak" -eq 1 ] || [ $(( $(date +%s) - said )) -ge 3600 ]; then
      echo "watch ended (exit $rc after ${dur}s); restarting it in ${delay}s, then backing off to ${max}s until it holds" \
        | timeout -k 1 5 bash -c 'lineout "$0"' '[plan-chat] '
      said=$(date +%s)
    fi
    for ((i = 0; i < delay; i++)); do pc_done && break 2; sleep 1; done
    delay=$(( delay * 2 )); [ "$delay" -le "$max" ] || delay=$max
  done
  rm -f -- "${pcj:-}"
  [ -z "$pc_term" ] || exit 143
}
pc_job_running() {   # pc_job_running <pid>: bash's own job table still holds this run as running (r6)
  # Read without a fork (a builtin into a file, read back by a builtin), so a signal to the group cannot cut it short.
  # Until bash has reaped the run its pid is not free; once bash has, the number may be handed out again. A table
  # that cannot be read answers "running" (the r5 rule: when in doubt, the stop is sent).
  local p
  { [ -n "${pcj:-}" ] && jobs -rp > "$pcj"; } 2>/dev/null || return 0
  while IFS= read -r p; do [ "$p" = "$1" ] && return 0; done < "$pcj"
  return 1
}
pc_stop() {       # end the running run: TERM, then KILL (after 5 s, or at once when it reads as gone)
  [ -n "${cpid:-}" ] || return 0
  local g="-$cpid" i
  # r6: the PID first, and only while bash's job table holds it (a reaped run's number may belong to someone else by
  # now); then the GROUP. Pid first closes the window before setsid: a run killed before it has made its session cannot
  # fork any more, and whatever it forked after setsid is in the group the next signal reaches. The group signal needs
  # no table: a group number stays taken while any member lives, and Linux hands numbers out cyclically, so one freed
  # in the last few seconds comes back only after pid_max (4194304 on these hosts) further processes.
  ! pc_job_running "$cpid" || kill -TERM "$cpid" 2>/dev/null; kill -TERM -- "$g" 2>/dev/null
  for i in 1 2 3 4 5 6 7 8 9 10; do pc_run_alive "$cpid" || break; sleep 0.5; done
  ! pc_job_running "$cpid" || kill -KILL "$cpid" 2>/dev/null; kill -KILL -- "$g" 2>/dev/null   # always (r5): a probe a signal cut short proves nothing
}
( plan_chat_loop ) &
( agent-mail watch sen | lineout '[agent-mail] ' ) &
( while true; do out=$(ssh -o ConnectTimeout=8 katana 'tail -n 10 ~/Projects/money/scratch/webagent-queue/dispatch.log 2>/dev/null | grep -E "DONE|CLAIM|ASK|FAIL|NEEDS|READY|NOTE|SIGNED-OUT|BLOCKED|ABSENT|CANCEL|BAD|SWEPT|VERDICT"; p=$(tmux capture-pane -pt ember 2>/dev/null); printf "%s\n" "$p" | grep -vE "^\s*$" | tail -3 | grep -E "ASK|JP|needs you|blocked|NEEDS-JP|READY-FOR-JP|VERDICT" | sed "s/^/Squire: /"' 2>/dev/null || echo "squire-watch: ssh katana failed $(date +%H:%M)"); printf '%s\n' "$out" | while IFS= read -r l; do [ -z "$l" ] && continue; if ! grep -qxF -- "$l" "$seen"; then printf '[squire] %s\n' "$l" | lineout '' && printf '%s\n' "$l" >> "$seen"; fi; done; sleep 60; done ) &
# Gmail Sent watcher (JP 2026-11-07 12:29 "you really are stale": his own sends must reach the lead within minutes, not at the hourly pass)
( sentseen="$STATE/sen-watch.sent-seen"; touch "$sentseen"; while true; do ~/.local/bin/gmail-fetch search 'in:sent newer_than:1d' 2>/dev/null | python3 -c "
import sys,json
try: d=json.load(sys.stdin)
except Exception: d={}
for m in d.get('messages',[]): print(m.get('id'), (m.get('date') or '')[:22], '->', (m.get('to') or '')[:40], '|', (m.get('subject') or '')[:60])" | while IFS= read -r l; do [ -z "$l" ] && continue; id=${l%% *}; if ! grep -qxF -- "$id" "$sentseen"; then printf '[sent] %s\n' "$l" | lineout '' && printf '%s\n' "$id" >> "$sentseen"; fi; done; sleep 120; done ) &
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
# only (other hosts' fails are out of scope) and prints each NEW `CHECK <name> fail` state once as "[check-fail] ...";
# state in $STATE/check-fail-state.json survives a restart (scripts/lib/check-fail-dedupe.py). Own session, so the EXIT
# trap kills the whole pipeline (journalctl included), not just a subshell.
# A bash EXIT trap does not run on a fatal signal, so TERM/INT/HUP are routed to `exit` (status kept: 128+n) and
# through the one EXIT cleanup. The siblings above are not touched.
# CF-BEGIN
export -f lineout
CF_DIR="${CF_DIR:-$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/lib}"
# The follower's test seams are honoured only with CHECK_FAIL_TEST_MODE=1; without it they are removed here too.
[ "${CHECK_FAIL_TEST_MODE:-}" = 1 ] || unset SEN_WATCH_CHECK_SRC CHECK_FAIL_PRINT_CMD CHECK_FAIL_FAULT_AFTER_PRINT CHECK_FAIL_ONCE CHECK_FAIL_BACKOFF
# CHECK_FAIL_SETSID_DELAY=N (test mode only) holds the child N s before it becomes a session leader, to test a shutdown in that window.
if [ "${CHECK_FAIL_TEST_MODE:-}" = 1 ] && [ -n "${CHECK_FAIL_SETSID_DELAY:-}" ]; then
  ( sleep "$CHECK_FAIL_SETSID_DELAY"; exec setsid bash -c 'bash "$0" | lineout ""' "$CF_DIR/check-fail-follow.sh" ) &
else
  setsid bash -c 'bash "$0" | lineout ""' "$CF_DIR/check-fail-follow.sh" &
fi
CF_PID=$!
# Before the child has made its session there is no group -$CF_PID yet, so the PID itself is signalled too; then wait
# (bounded, 2 s) for it to go, so the lock is free when this returns.
cf_cleanup() {
  [ -z "${HB_PID:-}" ] || { kill "$HB_PID" 2>/dev/null; HB_PID=; }
  [ -n "${CF_PID:-}" ] || return 0
  kill -TERM -- "-$CF_PID" 2>/dev/null; kill -TERM "$CF_PID" 2>/dev/null
  local i st; for i in $(seq 1 20); do st=$(ps -o stat= -p "$CF_PID" 2>/dev/null); case "$st" in ""|Z*) break;; esac; sleep 0.1; done
  CF_PID=
}
trap cf_cleanup EXIT
trap 'exit 143' TERM
trap 'exit 130' INT
trap 'exit 129' HUP
# CF-END
wait
