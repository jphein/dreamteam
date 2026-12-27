#!/usr/bin/env bash
# lane-type.sh — type ONE line into the Claude Code pane of a tmux session and make sure it was SUBMITTED, not left in
# the input box. Sen 2026-12-17 15:1x; TOOLING-FRICTION rows 888589a (the lead's resume briefs) and 2026-12-17 09:19
# (the sweep's /compact): a long `send-keys -l` with Enter right after it is taken as a paste, the Enter is swallowed,
# and the line sits typed-not-sent while the sender logs it as sent.
#
#   lane-type.sh <session> <text…>      type the text, submit it, verify
#   lane-type.sh --compact <session>     type /compact, submit it, verify that compaction started
#   lane-type.sh --host HOST <any form above>   the same, on HOST over ssh (see "--host" below)
#   lane-type.sh --reason TEXT <any form above>  name why this line is typed by hand (the use log, below)
#   lane-type.sh --exit <session>        end the pane's Claude, answer the background-work dialog with 1, and prove
#                                        no process still carries its session (see "--exit" below)
#
# Why beside poke.sh: poke resolves a TEAMMATE's pane (roster, pane-peek, raven presence, ssh) and is the path for
# messages to agents; lane-type takes a tmux SESSION name (a lane's session, the lead's own) on this host, which is
# what the sweep and the lead's resume briefs have in hand. The typing itself is poke's one path (dreamteam #350,
# poke.sh:190-205): C-u, the text alone with `send-keys -l`, a pause, Enter as its OWN command, the box read back.
#
# The steps:
#   1. the session's active pane is resolved ONCE to its pane id (%N); every key and read goes to that pane, so a pane
#      made active meanwhile cannot redirect the keys;
#   2. C-u (clear the box), then the text with send-keys -l, then LANE_TYPE_PAUSE (1 s), then Enter;
#   3. the pane is read every LANE_TYPE_STEP (0.5 s) for LANE_TYPE_WAIT (8 s; Sen 15:3x, poke measured a 400-char line
#      still drawn ~3 s after a good Enter, dreamteam 350, so a shorter wait could send a needless second Enter):
#        tmux capture-pane -p -e -t <pane> | scripts/lib/pane_plain.py --typed / --state / (plain);
#   4. if the box still holds the text after the whole wait, Enter ONCE more and read again for LANE_TYPE_WAIT;
#      never a third Enter;
#   5. exit 0 only when the box is empty (state empty, ghost or queued: our text left it) AND the submission is
#      visible: "esc to interrupt" (a turn is running) or a NEW prompt line with the text in the transcript (more such
#      lines than before the text was typed, the box's own line never counted). --compact needs instead a "Compacting" line
#      that was not on screen before, read for up to LANE_TYPE_COMPACT_WAIT (25 s) in all, with no further Enter for it.
#   Otherwise exit 3 with "NOT submitted" and the box's text on stderr. Every tmux failure is 3, naming the step.
# The text is one line: a control character (newline, tab, ESC, CR) is refused (22) before any key is sent.
#
# --host HOST (friction row 85a9828: a lead fed a lane on another host its orders with raw `ssh HOST tmux send-keys`; two orders sat
# typed-not-sent in the lane's box for about 50 min and nobody saw). The WHOLE discipline runs on HOST, by HOST's own copy of this
# script ($HOME/Projects/dreamteam/scripts/lane-type.sh, synced there): C-u, the text with send-keys -l, the pause, Enter as its own
# command, the box read back through pane_plain.py, at most one second Enter. Here: the text and every argument reach the remote shell
# POSIX single-quoted inside one `bash -c` (no interpolation: quotes, $ and ; stay data); ssh runs as `timeout -k 5 N ssh … < /dev/null`
# (N = LANE_TYPE_SSH_TIMEOUT, 90 s). The remote verdict is relayed exactly: a COMPLETE (newline-terminated) stdout line
# `lane-type: <this session> (%N): submitted: …` (for --exit, `exited: …`; a submit never accepts `exited:` nor another session's line)
# AND remote exit 0 -> 0 (a verdict on stderr, an unterminated one, or one followed by a nonzero exit or a hang is not one); `NOT submitted …` -> the remote's stderr, 3; an ssh failure or timeout -> its own message, 3. A run with no
# verdict line is NOT sent (3), whatever its exit code: only a verdict line makes 0. HOST's login shell must be POSIX-sh compatible (only
# POSIX single quotes and `bash -c` are used; tested with bash and dash) and HOST must have bash and its own copy of this script. A remote usage error (22) stays 22.
# Env: LANE_TYPE_PAUSE (1), LANE_TYPE_WAIT (8), LANE_TYPE_STEP (0.5), LANE_TYPE_COMPACT_WAIT (25): seconds; DREAMTEAM_TMUX_SOCKET (tmux -L);
#   CLAUDE_PLUGIN_ROOT (where scripts/lib/pane_plain.py is).
# The use log (Sen 2026-12-26 11:1x, Flow a842ef11): every run past argument checking appends ONE line to
# LANE_TYPE_LOG (default ~/.local/state/dreamteam/lane-type.log, 0600): time, host (HOST for --host), session, op (type,
# compact or exit), exit code and reason (--reason TEXT or LANE_TYPE_REASON; "-" when none), tab-separated, a tab or
# other control character in the reason made a space. It is the before-and-after count of lines typed by hand instead
# of a raven delivery. A --host run is logged once, by the caller: the remote copy runs with LANE_TYPE_NESTED=1 and
# logs nothing. A log that cannot be written never changes the run's outcome or exit code; LANE_TYPE_LOG= (empty) is off.
# Exit: 0 submitted and seen · 3 not submitted, unconfirmed, or a tmux step failed · 22 usage.
set -uo pipefail
ROOT="${CLAUDE_PLUGIN_ROOT:-$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)}"
PANE_PLAIN="$ROOT/scripts/lib/pane_plain.py"
PAUSE="${LANE_TYPE_PAUSE:-1}"; WAIT="${LANE_TYPE_WAIT:-8}"; STEP="${LANE_TYPE_STEP:-0.5}"; CWAIT="${LANE_TYPE_COMPACT_WAIT:-25}"
num='^[0-9]+([.][0-9]+)?$'
for v in "$PAUSE" "$WAIT" "$STEP" "$CWAIT"; do [[ "$v" =~ $num ]] || { echo "lane-type: LANE_TYPE_PAUSE/WAIT/STEP/COMPACT_WAIT must be seconds (got '$v')" >&2; exit 22; }; done

usage() { echo "usage: lane-type.sh [--reason TEXT] [--host HOST] <session> <text…> | lane-type.sh --compact <session> | lane-type.sh --exit <session>" >&2; exit 22; }
REASON="${LANE_TYPE_REASON:-}"
if [ "${1:-}" = --reason ]; then [ "$#" -ge 3 ] || usage; REASON=$2; shift 2; fi
REMOTE=""
if [ "${1:-}" = --host ]; then
  [ "$#" -ge 2 ] || usage; REMOTE=$2; shift 2
  [[ "$REMOTE" =~ ^[A-Za-z0-9][A-Za-z0-9._@-]{0,127}$ ]] || { echo "lane-type: '$REMOTE' is not a plain host name: nothing typed" >&2; exit 22; }
fi
compact=0; exitmode=0
if [ "${1:-}" = --compact ]; then compact=1; shift; [ "$#" -eq 1 ] || usage; sess=$1; text=/compact
elif [ "${1:-}" = --exit ]; then exitmode=1; shift; [ "$#" -eq 1 ] || usage; sess=$1; text=/exit
else [ "$#" -ge 2 ] || usage; sess=$1; shift; text="$*"; fi
[[ "$sess" =~ ^[A-Za-z0-9][A-Za-z0-9._-]{0,63}$ ]] || { echo "lane-type: '$sess' is not a plain tmux session name" >&2; exit 22; }
[ -n "$text" ] || usage
case "$text" in *[[:cntrl:]]*) echo "lane-type: the text holds a control character (a newline, tab, ESC or CR): one line only, nothing typed" >&2; exit 22;; esac
# the use log (header): one line at exit, whatever the outcome; every step may fail without touching the exit code
LOG="${LANE_TYPE_LOG-$HOME/.local/state/dreamteam/lane-type.log}"
log_use() {
  local rc=$? op=type host why
  { [ "${LANE_TYPE_NESTED:-}" = 1 ] || [ -z "$LOG" ]; } && return 0
  [ "$compact" = 1 ] && op=compact; [ "$exitmode" = 1 ] && op=exit
  host=${REMOTE:-$(hostname -s 2>/dev/null || echo '?')}
  why=${REASON//[[:cntrl:]]/ }; why=${why:0:300}; [ -n "$why" ] || why=-
  ( umask 077; mkdir -p -- "${LOG%/*}" && printf '%s\t%s\t%s\t%s\t%s\t%s\n' "$(date +%Y-%m-%dT%H:%M:%S%z)" "$host" "$sess" "$op" "$rc" "$why" >> "$LOG" ) 2>/dev/null
  return 0
}
trap log_use EXIT
# a run ended by a signal exits 128 + its number, and the EXIT trap logs that code: without these, bash runs the EXIT
# trap with $? = 0 and a killed run reads as submitted (Oracle dreamteam#745 r1 L1: TERM gave exit 143, logged 0)
for s in HUP INT TERM; do trap "exit $((128 + $(kill -l "$s")))" "$s"; done
# --host: the same line, typed on HOST by HOST's own copy of this script
# sq: one word, POSIX single-quoted (every byte but ' is literal inside '...'; a ' becomes '\''), so ANY POSIX login shell on HOST, and the
# `bash -c` it starts, read it back as the same bytes (printf %q is bash-only syntax: $'...' for control or, in the C locale, non-ASCII bytes)
sq() { local s=$1; printf "'%s'" "${s//\'/\'\\\'\'}"; }
# verdict_ok FILE WORD: the FILE (the remote's stdout) holds a COMPLETE line (newline-terminated) of the form
# `lane-type: <this session> (%<pane>): <WORD>: …` for the session and the operation that were asked for. An unterminated last line is not a verdict.
verdict_ok() {
  # bash `read` drops NUL bytes, which would let `(%7<NUL>)` read as `(%7)`: a stdout holding ANY NUL is not a verdict (checked on the bytes, never stripped)
  # (each count's own exit status is checked: a failing wc or tr must not read as two equal counts; pipefail is set at the top)
  local nb_all nb_kept l rest re="^\(%[0-9]+\): $2: " nre='^[[:space:]]*([0-9]+)[[:space:]]*$'   # nre: a count as wc prints it (BSD wc pads)
  nb_all=$(wc -c < "$1") || return 1
  nb_kept=$(tr -d '\000' < "$1" | wc -c) || return 1
  # the digits of BOTH counts are captured, then compared
  [[ "$nb_all" =~ $nre ]] || return 1; nb_all=${BASH_REMATCH[1]}
  [[ "$nb_kept" =~ $nre ]] || return 1; nb_kept=${BASH_REMATCH[1]}
  [ "$nb_all" = "$nb_kept" ] || return 1           # the pane id is %digits and nothing else; the operation word is the one asked for
  while IFS= read -r l; do                       # read fails on a last line with no newline, so an unterminated line is never tested
    [[ "$l" == "lane-type: $sess "* ]] || continue     # the session as a LITERAL prefix (no glob, no regex: dots in a name are dots)
    rest=${l#"lane-type: $sess "}
    [[ "$rest" =~ $re ]] && return 0
  done < "$1"
  return 1
}
do_remote() {
  local inner v n out err rc want=submitted tmo="${LANE_TYPE_SSH_TIMEOUT:-90}" args=()
  [ "$exitmode" = 1 ] && want=exited
  [[ "$tmo" =~ ^[0-9]+$ ]] && [ "$tmo" -gt 0 ] || { echo "lane-type: LANE_TYPE_SSH_TIMEOUT must be whole seconds (got '$tmo')" >&2; exit 22; }
  inner=""
  for v in PAUSE WAIT STEP COMPACT_WAIT EXIT_WAIT EXIT_SETTLE; do
    n="LANE_TYPE_$v"; [ -n "${!n:-}" ] || continue
    [[ "${!n}" =~ $num ]] || { echo "lane-type: $n must be seconds (got '${!n}')" >&2; exit 22; }
    inner+="$n=$(sq "${!n}") "
  done
  inner+='LANE_TYPE_NESTED=1 exec bash "$HOME/Projects/dreamteam/scripts/lane-type.sh"'
  if [ "$compact" = 1 ]; then args=(--compact "$sess"); elif [ "$exitmode" = 1 ]; then args=(--exit "$sess"); else args=("$sess" "$text"); fi
  for v in "${args[@]}"; do inner+=" $(sq "$v")"; done
  out=$(mktemp) && err=$(mktemp) || { echo "lane-type: $sess@$REMOTE: no temp file: nothing sent" >&2; exit 3; }
  timeout -k 5 "$tmo" ssh -o BatchMode=yes -o ConnectTimeout=10 "$REMOTE" "bash -c $(sq "$inner")" < /dev/null > "$out" 2> "$err"; rc=$?
  if [ "$rc" = 0 ] && verdict_ok "$out" "$want"; then cat "$out"; cat "$err" >&2; rm -f "$out" "$err"; exit 0; fi
  case "$rc" in
    0)   echo "lane-type: $sess@$REMOTE: NOT submitted: the remote run gave no verdict line for this session and operation (exit 0), so the order counts as not sent: $(head -c 300 "$out" "$err" | tr '\n' ' ')" >&2; rm -f "$out" "$err"; exit 3 ;;
    124|137) echo "lane-type: $sess@$REMOTE: NOT submitted: ssh did not finish within ${tmo} s (timeout): the order counts as not sent" >&2; rm -f "$out" "$err"; exit 3 ;;
    255) echo "lane-type: $sess@$REMOTE: NOT submitted: ssh failed (exit 255): $(head -c 300 "$err" | tr '\n' ' '): the order was not sent" >&2; rm -f "$out" "$err"; exit 3 ;;
    3|22) cat "$out"; cat "$err" >&2; v=$rc; rm -f "$out" "$err"; exit "$v" ;;
    *)   echo "lane-type: $sess@$REMOTE: NOT submitted: the remote run exited $rc with no verdict (no copy of this script there? $(head -c 300 "$err" | tr '\n' ' ')): the order counts as not sent" >&2; rm -f "$out" "$err"; exit 3 ;;
  esac
}
[ -n "$REMOTE" ] && do_remote
[ -f "$PANE_PLAIN" ] || { echo "lane-type: no box reader at $PANE_PLAIN: nothing typed" >&2; exit 3; }

tm() { tmux ${DREAMTEAM_TMUX_SOCKET:+-L "$DREAMTEAM_TMUX_SOCKET"} "$@"; }
fail() { echo "lane-type: $sess: $1" >&2; exit 3; }

pane=$(tm display-message -p -t "=$sess:" '#{pane_id}' 2>/dev/null) || fail "tmux could not resolve the session's pane (step: resolve): no such session? nothing typed"
[[ "$pane" =~ ^%[0-9]+$ ]] || fail "tmux named no pane id for the session (step: resolve, got '$pane'): nothing typed"

# --exit <session> (Sen 2026-12-22 06:4x; TOOLING-FRICTION 2026-12-22 06:36): end the pane's Claude and PROVE it ended.
# On 2026-12-22 an /exit met Claude Code's "Background work is running" dialog; answering 2 ("Move to background and
# exit") re-homed the whole conversation into a resumed background session that went on beside the fresh lane. So:
#   1. the pane's Claude is found (the pane's process or its one child whose comm is claude or a version number) and
#      its session id read from its own sessions file (a plain file of this user's, checked on the open descriptor,
#      at most 64 KiB; scripts/lib/session_meta.py; its procStart must equal the process's start time; xreview r2 #6). No Claude, or no session id: nothing is typed (the end could not be proven).
#      That Claude must own the pane's input (its controlling terminal is the pane's terminal and its process group is
#      that terminal's foreground group; xreview r2 #3), and the screen
#      must show an input box and no dialog (pane_plain.py --state; no "enter to confirm"/"esc to cancel"); the pid,
#      start time and foreground are checked again just before the first key and before the answer (xreview r1 #3, #5).
#   2. /exit is typed as every line is (C-u, the text, LANE_TYPE_PAUSE, Enter).
#   3. for LANE_TYPE_EXIT_WAIT (20 s) the pane is read: the dialog "Background work is running" whose option 1 reads
#      "1. Exit and stop tasks" is answered with 1, ONCE, and only when the ACTIVE dialog (from the last title line to the
#      end of the screen) is exactly that one: the exact title, the task list, the three known options in order, the
#      one footer, nothing after it (dialog_ok; xreview r1 #4, r2 #5; fixture tests/fixtures/exit-dialog-pane.txt,
#      captured from 2.1.355); any other dialog with that title is never answered (exit 3); the run ends when that
#      process (pid and start time) is gone.
#   4. after LANE_TYPE_EXIT_SETTLE (3 s), who still holds the session (Sen 2026-12-22 08:0x, TOOLING-FRICTION 03fe151:
#      a command-line match named familiar's tmux SERVER, which keeps the argv of the first `new-session … claude
#      --resume <sid>` it forked; killing it ended every lane and the lead). The proof is an open fd on <sid>.jsonl
#      (/proc/<pid>/fd, a deleted one too) among this user's processes, each holder named with its comm, parent and
#      child count; a process whose open files (or status, or one descriptor) cannot be read for a reason other than
#      being gone, and that is younger than the Claude or of unknown age, is "not proven" (exit 3); an older one is named
#      in the clean line as not read (FDSCAN; xreview r1 #6, #7, r2 #2). So is a younger one whose cgroup is known and is
#      not the Claude's (read before /exit): an ssh login of the same user mid-settle, a non-dumpable sshd session in its
#      own logind scope (Flow 5adf9561). LIMIT: a leftover that moved itself to another cgroup AND made itself
#      non-dumpable is not counted; a readable holder is counted in every cgroup. A LIMIT, kept on purpose: a leftover of THIS
#      Claude is its descendant, so younger; an older unreadable process (ssh-agent, gpg-agent, sd-pam, an sshd session:
#      five on a lane host, measured 2026-12-22) is not its leftover, but could hold the transcript for another reason,
#      and that is not proven either way (xreview r2 #1, declined: counting them would make every exit "not clean"); one whose comm is Claude's is "a
#      leftover Claude". A command line carrying the id (lib/lead-record.sh lead_id_holders, this run's own processes
#      left out) is a clue, never the proof: it is printed the same way, and one whose comm is tmux or that has more
#      than one child is "infrastructure, not a leftover". Exit 0 only when there is none of either; any is exit 3,
#      "NOT clean", every one named. This script stops nothing it finds.
SESSIONS="${LANE_TYPE_SESSIONS:-$HOME/.claude/sessions}"
EWAIT="${LANE_TYPE_EXIT_WAIT:-20}"; SETTLE="${LANE_TYPE_EXIT_SETTLE:-3}"
proc_start() { local s rest; s=$(cat "/proc/$1/stat" 2>/dev/null) || return 1; rest=${s##*) }; set -- $rest; [[ "${20:-}" =~ ^[0-9]+$ ]] && printf '%s' "${20}"; }
proc_ppid()  { local s rest; s=$(cat "/proc/$1/stat" 2>/dev/null) || return 1; rest=${s##*) }; set -- $rest; [[ "${2:-}" =~ ^[0-9]+$ ]] && printf '%s' "$2"; }
proc_comm()  { local c=""; { read -r c < "/proc/$1/comm"; } 2>/dev/null; printf '%s' "${c//[^A-Za-z0-9_.: -]/_}"; }
# the whole of /proc/<pid>/cgroup (one line on cgroup v2, every hierarchy on v1), or fail when it cannot be read or is
# empty. LANE_TYPE_CGROUP_DIR/<pid>, when that file exists, stands in for it (tests: a process cannot be moved between
# real cgroups there)
proc_cgroup() {
  local f="/proc/$1/cgroup" c
  [ -n "${LANE_TYPE_CGROUP_DIR:-}" ] && [ -e "$LANE_TYPE_CGROUP_DIR/$1" ] && f="$LANE_TYPE_CGROUP_DIR/$1"
  c=$(cat -- "$f" 2>/dev/null) && [ -n "$c" ] && printf '%s' "$c"; }
# the process owns THE PANE's input: its controlling terminal is the pane's terminal (xreview r2 on PR 588 #3: a child
# that took another terminal can be foreground there while tmux keys still reach the pane's shell) and its process group
# is that terminal's foreground group (xreview r1 #5). PANE_TTYNR is the pane terminal's device number as /proc encodes it.
pane_ttynr() {  # <pane> -> the kernel's tty_nr for the pane's terminal, or fail
  local pt mm maj min
  pt=$(tm display-message -p -t "$1" '#{pane_tty}' 2>/dev/null); [[ "$pt" =~ ^/dev/pts/[0-9]+$ ]] || return 1
  mm=$(stat -L -c '%t %T' "$pt" 2>/dev/null) || return 1; read -r maj min <<< "$mm"
  [[ "$maj" =~ ^[0-9a-f]+$ ]] && [[ "$min" =~ ^[0-9a-f]+$ ]] || return 1
  maj=$((16#$maj)); min=$((16#$min)); printf '%s' $(( (min & 0xff) | (maj << 8) | ((min & ~0xff) << 12) )); }
fg_owns()    { local s rest; s=$(cat "/proc/$1/stat" 2>/dev/null) || return 1; rest=${s##*) }; set -- $rest; [[ "${3:-}" =~ ^[0-9]+$ ]] && [[ "${6:-}" =~ ^[0-9]+$ ]] && [ "$6" -gt 0 ] && [ "$3" = "$6" ] && [ -n "${PANE_TTYNR:-}" ] && [ "${5:-}" = "$PANE_TTYNR" ]; }
# the ACTIVE dialog, from the last title line to the end of the screen, is exactly the known one (captured from 2.1.355,
# tests/fixtures/exit-dialog-pane.txt): the title line exactly, then the task list (lines with no numbered option), then
# exactly "1. Exit and stop tasks", "2. Move to background and exit", "3. Stay" in that order with nothing between them,
# then only blank lines, the one footer "enter to confirm · esc to cancel", and nothing after it (xreview r1 on PR 588 #4:
# a known dialog left above must not lend its option 1; r2 #5: a changed title or a changed option 2 or 3 is not it)
dialog_ok() {
  printf '%s\n' "$1" | awk '
    function trim(s) { sub(/^[[:space:]]+/, "", s); sub(/[[:space:]]+$/, "", s); return s }
    function opt(s) { s = trim(s); sub(/^❯[[:space:]]*/, "", s); return s }
    { t = trim($0) }
    t == "Background work is running" { n = NR; k = 0; split("", L); next }
    n { L[++k] = $0 }
    END {
      if (!n) exit 1
      want[1] = "1. Exit and stop tasks"; want[2] = "2. Move to background and exit"; want[3] = "3. Stay"
      st = 0                                      # 0 task list, 1-3 seen that option, 4 footer seen
      for (i = 1; i <= k; i++) { s = opt(L[i])
        if (st == 0) { if (s ~ /^[0-9]+\./) { if (s != want[1]) exit 1; st = 1 } ; continue }
        if (st < 3)  { if (s != want[st + 1]) exit 1; st++; continue }
        if (st == 3) { if (s == "") continue; if (s != "enter to confirm · esc to cancel") exit 1; st = 4; continue }
        if (s != "") exit 1
      }
      exit !(st == 4)
    }'; }
# who holds <sid>.jsonl open, deleted or not, among THIS user's processes (real uid from /proc/<pid>/status); a live
# process of ours whose open files cannot be read is listed as unread, never as clean (xreview r1 on PR 588 #6, #7).
# Root's processes are not read. Prints "held <pids>" and "unread <pids>"; exit 2 when /proc itself cannot be listed.
FDSCAN='
import os, sys
sid, uid = sys.argv[1], os.getuid()
P = sys.argv[2] if len(sys.argv) > 2 else "/proc"   # another root only for the tests
ends = ("/" + sid + ".jsonl", "/" + sid + ".jsonl (deleted)")
held, unread = [], []
try:
    pids = [n for n in os.listdir(P) if n.isdigit()]
except OSError:
    sys.exit(2)
for n in pids:
    if int(n) == os.getpid():
        continue
    try:
        with open(P + "/%s/status" % n) as f:
            ruid = next((int(l.split()[1]) for l in f if l.startswith("Uid:")), None)
    except (FileNotFoundError, ProcessLookupError):
        continue                                   # it ended while we looked
    except (OSError, ValueError, IndexError):
        ruid = None
    if ruid is None:                               # an error that is not "gone": a gap, never clean (xreview r2 #2)
        if os.path.isdir(P + "/%s" % n):
            unread.append(n)
        continue
    if ruid != uid:
        continue
    try:
        fds = os.listdir(P + "/%s/fd" % n)
    except FileNotFoundError:
        continue
    except OSError:
        if os.path.isdir(P + "/%s" % n):
            unread.append(n)
        continue
    gap = False
    for fd in fds:
        try:
            t = os.readlink(P + "/%s/fd/%s" % (n, fd))
        except (FileNotFoundError, ProcessLookupError):
            continue                               # that descriptor was closed
        except OSError:
            gap = True                             # it could not be read: not "closed"
            continue
        if t.endswith(ends):
            held.append(n)
            break
    else:
        if gap and os.path.isdir(P + "/%s" % n):
            unread.append(n)
print("held", *held)
print("unread", *unread)
'
# one holder, described: "pid P (comm, parent Q comm, K children) <how>[: <what it is>]"
holder_line() {  # <pid> <fd|argv>
  local p=$1 c pa kids how what=""
  c=$(proc_comm "$p"); pa=$(proc_ppid "$p"); kids=$(pgrep -P "$p" 2>/dev/null | wc -l)
  case "$2" in fd) how="holds its transcript open" ;; unread) how="its open files cannot be read (not proven either way)" ;; *) how="carries its id in its command line" ;; esac
  if [[ "$c" == tmux* ]]; then what=": infrastructure, not a leftover (never stop it by this match)"
  elif [ "$2" = fd ] && [[ "$c" =~ ^(claude|[0-9]+\.[0-9]+\.[0-9]+)$ ]]; then what=": a leftover Claude"
  elif [ "$2" = argv ] && [ "$kids" -gt 1 ]; then what=": infrastructure, not a leftover (never stop it by this match)"; fi
  printf 'pid %s (%s, parent %s %s, %s children) %s%s' "$p" "$c" "${pa:-?}" "$(proc_comm "${pa:-0}")" "$kids" "$how" "$what"; }
# the Claude's own sessions file, read as the watchdog's session_meta() reads it (xreview r2 on PR 588 #6): a plain file,
# not a symlink, opened once; the OPEN descriptor must be a regular file of this user's, at most 64 KiB; the bytes go
# unchanged to lib/session_meta.py, a strict reader that prints the one validated line or nothing
sess_row() {  # <pid>
  local f="$SESSIONS/$1.json" size row
  [ -f "$f" ] && [ ! -L "$f" ] || return 1
  exec 4< "$f" 2>/dev/null || return 1
  if [ ! -f /dev/fd/4 ] || [ "$(stat -L -c %u /dev/fd/4 2>/dev/null)" != "$(id -u)" ]; then exec 4<&-; return 1; fi
  size=$(stat -L -c %s /dev/fd/4 2>/dev/null)
  if ! { [[ "$size" =~ ^[0-9]+$ ]] && [ "$size" -le 65536 ]; }; then exec 4<&-; return 1; fi
  row=$(timeout 2 head -c 65537 < /dev/fd/4 2>/dev/null | timeout 3 python3 -I "$ROOT/scripts/lib/session_meta.py" "$1" 2>/dev/null)
  exec 4<&-
  [ -n "$row" ] && printf '%s\n' "$row"; }
do_exit() {
  local pp k c cpid="" row sid pst st0 cg0 i polls answered=0 gone=0 holders fdh
  for v in "$EWAIT" "$SETTLE"; do [[ "$v" =~ $num ]] || { echo "lane-type: LANE_TYPE_EXIT_WAIT/EXIT_SETTLE must be seconds (got '$v')" >&2; exit 22; }; done
  # shellcheck source=lib/lead-record.sh
  . "$ROOT/scripts/lib/lead-record.sh" || fail "no lib/lead-record.sh: nothing typed"
  pp=$(tm display-message -p -t "$pane" '#{pane_pid}' 2>/dev/null); [[ "$pp" =~ ^[0-9]+$ ]] || fail "tmux named no pane pid (step: resolve): nothing typed"
  for k in "$pp" $(pgrep -P "$pp" 2>/dev/null); do
    c=$(cat "/proc/$k/comm" 2>/dev/null) || continue
    [[ "$c" =~ ^(claude|[0-9]+\.[0-9]+\.[0-9]+)$ ]] || continue
    [ -z "$cpid" ] || fail "more than one Claude in the pane (pids $cpid, $k): nothing typed"
    cpid=$k
  done
  [ -n "$cpid" ] || fail "no Claude in the pane: nothing typed"
  PANE_TTYNR=$(pane_ttynr "$pane") || fail "tmux named no terminal for the pane (step: resolve): nothing typed"
  row=$(sess_row "$cpid")
  read -r _ sid _ pst <<< "$row"
  st0=$(proc_start "$cpid")
  cg0=$(proc_cgroup "$cpid") || cg0=""   # read while it runs; checked again below with its start time (line "changed while")
  [[ "${sid:-}" =~ ^$LR_UUID$ ]] && [ -n "$st0" ] && [ "${pst:-}" = "$st0" ] || fail "the pane's Claude (pid $cpid) has no session id of its own in $SESSIONS: nothing typed (its end could not be proven)"
  fg_owns "$cpid" || fail "the pane's Claude (pid $cpid) does not own the pane's input (not its foreground process group): nothing typed"
  # the screen before any key (xreview r1 on PR 588 #3): an input box, and no dialog, or /exit and Enter could answer one
  CAP=$(tm capture-pane -p -e -t "$pane" 2>/dev/null) || fail "tmux capture-pane failed (step: look before /exit): nothing typed"
  k=$(printf '%s\n' "$CAP" | python3 -I "$PANE_PLAIN" --state 2>/dev/null || echo none)
  case "$k" in empty|typed|ghost) ;; *) fail "no input box on the pane's screen (state: $k; a dialog or a running turn?): nothing typed" ;; esac
  printf '%s\n' "$CAP" | tail -n 20 | grep -qE 'enter to confirm|esc to cancel' && fail "a dialog is on the pane's screen: nothing typed"
  [ "$(proc_start "$cpid")" = "$st0" ] && fg_owns "$cpid" || fail "the pane's Claude (pid $cpid) changed while the screen was read: nothing typed"
  tm send-keys -t "$pane" C-u || fail "tmux could not clear the box (step: C-u): nothing typed"
  tm send-keys -t "$pane" -l -- "/exit" || fail "tmux could not type /exit (step: type)"
  sleep "$PAUSE"
  tm send-keys -t "$pane" Enter || fail "/exit typed, NOT submitted: tmux could not send Enter"
  polls=$(python3 -I -c 'import sys, math; print(max(1, math.ceil(float(sys.argv[1]) / float(sys.argv[2]))) if float(sys.argv[2]) > 0 else 1)' "$EWAIT" "$STEP")
  for i in $(seq 1 "$polls"); do
    sleep "$STEP"
    [ "$(proc_start "$cpid")" = "$st0" ] || { gone=1; break; }
    CAP=$(tm capture-pane -p -t "$pane" 2>/dev/null) || continue
    if printf '%s\n' "$CAP" | grep -q 'Background work is running'; then
      dialog_ok "$CAP" \
        || fail "an exit dialog this script does not know (not exactly the known title, options 1-3 and footer) is on screen: nothing answered, the Claude (pid $cpid) still runs"
      if [ "$answered" = 0 ]; then
        [ "$(proc_start "$cpid")" = "$st0" ] && fg_owns "$cpid" || fail "the pane's Claude (pid $cpid) no longer owns the pane's input: the dialog not answered"
        tm send-keys -t "$pane" 1 || fail "tmux could not answer the exit dialog"; answered=1
      fi
    fi
    : "$i"
  done
  [ "$gone" = 1 ] || fail "/exit typed$([ "$answered" = 1 ] && echo ', the exit dialog answered 1'), but the Claude (pid $cpid) still runs after ${EWAIT} s: NOT exited"
  sleep "$SETTLE"
  local scan report="" p unread
  scan=$(timeout 20 python3 -I -c "$FDSCAN" "$sid") || { echo "lane-type: $sess ($pane): the Claude (pid $cpid) ended, but the open-file scan failed: NOT proven clean" >&2; exit 3; }
  fdh=$(sed -n 's/^held//p' <<< "$scan"); unread=$(sed -n 's/^unread//p' <<< "$scan")
  holders=$(lead_id_holders "$sid" | sed 's/(.*//' | tr '\n' ' ')
  for p in $fdh; do [ -d "/proc/$p" ] && report+="; $(holder_line "$p" fd)"; done
  # an unreadable process (non-dumpable: ssh-agent, gpg-agent, sd-pam, an sshd session, measured on a lane host 2026-12-22)
  # is a gap in the proof. A leftover of THIS session is younger than its Claude, so one that started after the Claude
  # counts against clean; an older one is named in the clean line as not read. A younger one is counted only when it is
  # in the Claude's own cgroup (read before /exit) or its cgroup is unknown: a leftover is the Claude's descendant and
  # stays in its cgroup, while an ssh login of the same user during the settle is an sshd session in its own logind
  # scope (Flow 5adf9561: full runs of PRs 562 and 598 went "NOT clean" on one). Outside it, it is named as not read.
  local older="" outside="" ps pcg
  for p in $unread; do
    [ -d "/proc/$p" ] || continue
    ps=$(proc_start "$p") || { [ -d "/proc/$p" ] && report+="; $(holder_line "$p" unread)"; continue; }   # its age unknown: a gap
    if [ "$ps" -lt "$st0" ]; then older+=" $p($(proc_comm "$p"))"; continue; fi
    pcg=$(proc_cgroup "$p") || pcg=""
    [ "$(proc_start "$p")" = "$ps" ] || continue                     # it ended (its pid maybe reused) while read: gone
    if [ -n "$cg0" ] && [ -n "$pcg" ] && [ "$pcg" != "$cg0" ]; then outside+=" $p($(proc_comm "$p"))"
    else report+="; $(holder_line "$p" unread)"; fi
  done
  for p in $holders; do [[ " $fdh " == *" $p "* ]] || { [ -d "/proc/$p" ] && report+="; $(holder_line "$p" argv)"; }; done
  if [ -n "$report" ]; then
    echo "lane-type: $sess ($pane): the Claude (pid $cpid) ended but NOT clean: session ${sid:0:8}: ${report#; }" >&2
    exit 3
  fi
  echo "lane-type: $sess ($pane): exited: session ${sid:0:8} ended (pid $cpid)$([ "$answered" = 1 ] && echo ', the exit dialog answered 1 (Exit and stop tasks)'); no process carries its id or holds its transcript${older:+ (not read, older than this Claude so not its leftover:$older)}${outside:+ (not read, younger but outside the cgroup of this Claude:$outside)}"
  exit 0
}
[ "$exitmode" = 1 ] && do_exit

probe="${text:0:24}"                                   # a fixed-string prefix: a long line wraps in the transcript
CAP=""
capture() { CAP=$(tm capture-pane -p -e -t "$pane" 2>/dev/null) || fail "tmux capture-pane failed (step: $1)"; }
state() { printf '%s\n' "$CAP" | python3 -I "$PANE_PLAIN" --state 2>/dev/null || echo none; }
typed() { printf '%s\n' "$CAP" | python3 -I "$PANE_PLAIN" --typed 2>/dev/null; }
plain() { printf '%s\n' "$CAP" | python3 -I "$PANE_PLAIN" 2>/dev/null; }
# echoes: prompt lines in the pane that carry the text, the input box's own line NOT counted (a line left typed by an
# earlier, swallowed send is in the box, not the transcript); compacting: lines that say "Compacting"
echoes() {
  local n; n=$(plain | grep -F -- "$probe" | grep -c '❯')
  if [ "$(state)" = typed ] && typed | grep -Fq -- "$probe"; then n=$((n - 1)); fi
  echo "$n"
}
compacting() { printf '%s\n' "$CAP" | grep -c 'Compacting'; }

# 1-2. clear, count the text's prompt lines already on screen (the baseline for "a new turn"), type, pause, Enter
tm send-keys -t "$pane" C-u || fail "tmux could not clear the box (step: C-u): nothing typed"
capture baseline; base=$(echoes); cbase=$(compacting)
tm send-keys -t "$pane" -l -- "$text" || fail "tmux could not type the text (step: type): part of it may be in the box"
sleep "$PAUSE"                                         # text and Enter in one burst are a paste, Enter a newline
tm send-keys -t "$pane" Enter || fail "typed, NOT submitted: tmux could not send Enter (step: Enter 1)"

# 3. read the box until it is decided or the wait is over. Sets RESULT: ok | stuck (our text still typed) | open
#    (box empty but nothing seen yet, or no box, or someone else's text)
look() {   # look SECONDS
  local polls i st
  polls=$(python3 -I -c 'import sys, math; print(max(1, math.ceil(float(sys.argv[1]) / float(sys.argv[2]))) if float(sys.argv[2]) > 0 else 1)' "$1" "$STEP")
  RESULT=open
  for i in $(seq 1 "$polls"); do
    sleep "$STEP"
    capture "read-back"
    st=$(state); BOX=$(typed)
    if [ "$st" = typed ]; then
      if printf '%s' "$BOX" | grep -Fq -- "$probe"; then RESULT=stuck; else RESULT=open; fi
      continue
    fi
    case "$st" in
      empty|ghost|queued)
        if [ "$compact" = 1 ]; then
          [ "$(compacting)" -gt "$cbase" ] && { RESULT=ok; return; }
        else
          printf '%s\n' "$CAP" | grep -qi 'esc to interrupt' && { RESULT=ok; return; }
          [ "$(echoes)" -gt "$base" ] && { RESULT=ok; return; }
        fi
        RESULT=open ;;
      *) RESULT=open ;;                                # no box on screen right now: look again
    esac
    : "$i"
  done
}
BOX=""
look "$WAIT"
if [ "$RESULT" = stuck ]; then                         # 4. still in the box after the whole wait: ONE more Enter
  tm send-keys -t "$pane" Enter || fail "typed, NOT submitted: tmux could not send Enter (step: Enter 2)"
  look "$WAIT"
fi
# 5. --compact: the box left the text but 'Compacting' is not drawn yet. Claude Code can take several seconds more before
#    it draws it (Sen 16:3x, serialhub: 'NOT submitted' at 8 s, 'Compacting' a few seconds later, the compact had taken).
#    Keep READING up to LANE_TYPE_COMPACT_WAIT (25 s) in all; never another Enter for it: a box that is empty has nothing
#    to submit, and a second /compact would queue a second compaction.
if [ "$compact" = 1 ] && [ "$RESULT" = open ]; then
  more=$(python3 -I -c 'import sys; print(max(0.0, float(sys.argv[1]) - float(sys.argv[2])))' "$CWAIT" "$WAIT")
  [ "$more" != 0.0 ] && look "$more"
fi
if [ "$RESULT" = ok ]; then
  echo "lane-type: $sess ($pane): submitted: $text"
  exit 0
fi
if [ "$RESULT" = stuck ]; then
  echo "lane-type: $sess ($pane): NOT submitted: the text is still in the input box after two Enters; box: $(printf '%s' "$BOX" | head -c 300)" >&2
elif [ "$compact" = 1 ]; then
  echo "lane-type: $sess ($pane): NOT submitted (unconfirmed): no 'Compacting' on screen within ${CWAIT} s; box: $(printf '%s' "$BOX" | head -c 300)" >&2
else
  echo "lane-type: $sess ($pane): NOT submitted (unconfirmed): neither 'esc to interrupt' nor the new prompt line is on screen, or the box holds other text; box: $(printf '%s' "$BOX" | head -c 300)" >&2
fi
exit 3
