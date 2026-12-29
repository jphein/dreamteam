#!/bin/bash
# lead-watchdog.sh — bring the fleet lead's Claude Code back when it is gone from its tmux pane.
#
# Why (2026-11-18 05:51): a planned restart of the lead was run from the lead's OWN teammate; the SIGTERM to the
# lead killed the teammate and its script before the relaunch line, and the pane sat dead for 2.5 h.
# Why (2026-11-19 14:07): the lead died in a pane the watchdog did not watch and with no resume hint on screen.
# Why (2026-11-22 04:26): systemd-oomd killed the lead's pane scope; the session went with its only pane, and
# this script said "no tmux session, relaunch by hand" every 2 minutes for 37 hours.
#
# IDENTITY: lead.session, written by the lead's own SessionStart hook (scripts/lead-session-write.sh), is the ONLY
# source of who the lead is and where it lives: session id, pane, working directory. It is read by
# lib/lead-record.sh and must be COMPLETE and UNAMBIGUOUS (one session=, one pane=, one cwd=, nothing unknown, a
# plain file of ours, a directory that exists). There is NO default pane and NO default directory: without a valid
# record this script says fail and looks at nothing, makes nothing, types nothing. Nothing shown in a pane is ever
# used as an id.
#
# WHAT IT DOES, every tick, under ONE lock held from the first look to the last key:
#   the recorded pane has a running child                         → ok (a WARN, nothing typed, when its transcript has
#                                                                     had no new line for 45 min in 06-22: TURN AGE below)
#   ANY process on the host carries the lead's id in its command
#     line (any name, owner, argument form), or the lead's named
#     scope is active, or a launch is in progress                 → warn, nothing made, nothing typed
#   the lead's named scope is HELD (active, or loaded: systemd-run would refuse the name) and nothing else says a lead
#     is there, for 2 passes in a row (at most 10 min apart)      → a DEAD scope (Flow d3ab3264, 2026-12-25: a root
#     gpg-agent the lead had started kept the lead's scope loaded after the lead was gone, and every tick said "scope
#     is active"). Pass 1 warns and names what the scope holds. Pass 2 moves each process to a transient scope of its
#     own and stops the scope only once its cgroup.procs reads empty (lib/lead-scope.sh: every step logged in
#     <state>/lead-scope.log), then goes on to the relaunch. NOTHING IS KILLED: a process that cannot be moved is
#     named in a fail line and the scope is left as it is.
#   otherwise the lead is gone. The place is restored as recorded (the session, the window at its recorded index,
#     the working directory), a pane that is dead or not at a shell prompt is respawned, and ONE line is typed:
#         bash <this repo>/scripts/lead-launch.sh <the state directory this run locked>
#     The launcher reads lead.session itself and makes the LAST check at launch time, under the launch lock every
#     launch takes, then execs the lead inside its own named scope (lead-<session>.scope, oomd preference set at
#     creation). No scope runner → nothing is typed: the lead is never started outside its scope.
#
# NEVER TWO LEADS, AND NO ACT WITHOUT ITS GATE (the ruling after review round 3). There is ONE lock on this host
# for everything that can start or disturb the lead: <state>/lead.lock. This script takes it for its whole
# CHECK-AND-ACT section, and scripts/lead-launch.sh (the one way the lead is started, by this script or by a
# person) takes the SAME lock for its own check-and-exec. So while this script is between a gate and its act,
# no launch can start a lead: a launcher run at that moment waits for the lock. Inside the lock the gate (pane
# child, host-wide command-line search, named scope) runs again IMMEDIATELY before `respawn-pane` and
# IMMEDIATELY before `send-keys`; not one key reaches the pane before that last gate, and what is sent is one
# tmux call. The lock is released right after the keys: the launcher this script just typed takes it, makes
# its own look, discards anything typed at its terminal meanwhile, and execs the lead.
# What the lock cannot cover is a process that does not take it: a bare `claude --resume <id>` typed by hand.
# The contract is that the lead is started ONLY through lead-launch.sh (lead.session's launch= line names it).
#
# THE LOCK'S DESCRIPTOR REACHES NO CHILD: the check-and-act section runs as `act 9>&-`, so no program started
# there (tmux, systemctl, date, awk, a pipeline, a sleep, the mailer, a tmux server) ever holds it.
#
# Guards: a kill-switch file; no relaunch while a client typed in the session within 60 s; at most 3 an hour.
# A tmux SERVER this script has to start is started in a scope of its own (a child of this unit would be ended
# with the unit).
#
# CHECK lead-liveness <ok|warn|fail> · <detail> · every 2 min, owner Sen      (dreamteam docs/CHECKS.md)
#
# DRY RUN (Flow row f5640d41, 2026-12-22: prove the watchdog before the fleet host's reboot window):
#   lead-watchdog.sh --dry-run                 every look a real tick makes, and what it WOULD do now
#   lead-watchdog.sh --dry-run --as-if-down    the same, as if the lead's tmux session, pane and process were gone:
#                                              what it would make and the one line it would type
# A dry run reads and prints, and changes nothing: it makes no directory, opens and takes NO lock (so a real tick is
# never told "the lock is held" by it), writes no check line, sends no mail, keeps the relaunch history as it is,
# rewrites no lead.session, makes, respawns and types nothing. Every line it prints starts with "DRY ", so it is
# never taken for the check line. --as-if-down without --dry-run is refused (exit 2): it is a way to look, never to act.
set -u
DRY=0 ASIF=0
while [ "$#" -gt 0 ]; do
    case "$1" in
        --dry-run) DRY=1 ;;
        --as-if-down) ASIF=1 ;;
        *) echo "lead-watchdog: usage: lead-watchdog.sh [--dry-run [--as-if-down]]" >&2; exit 2 ;;
    esac
    shift
done
[ "$ASIF" = 1 ] && [ "$DRY" = 0 ] && { echo "lead-watchdog: --as-if-down is only for --dry-run" >&2; exit 2; }
dry() { printf 'DRY %s\n' "$*"; }
here=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd -P) || exit 0
STATE="${LEAD_WATCHDOG_STATE:-$HOME/.local/state/dreamteam}"
CHECKS="${CHECKS_DIR:-$HOME/.local/state/checks}"
OFF="$STATE/lead-watchdog.off"
HIST="$STATE/lead-watchdog.relaunches"      # one epoch per relaunch
LINE="$CHECKS/lead-liveness.line"
LAUNCHER="$here/lead-launch.sh"
LAUNCH_ENV="${LEAD_LAUNCH_ENV:-$HOME/.config/claude-code/env.sh}"
MAIL="${LEAD_WATCHDOG_MAIL:-agent-mail}"    # `agent-mail send sen "<text>"`; set to "true" in tests
MAX_PER_HOUR=3
PASSES="$STATE/lead-deadscope.passes"      # "<unit> <pass> <epoch>": a held scope with no lead in it, seen this many ticks
[ "$DRY" = 1 ] || mkdir -p "$STATE" "$CHECKS"

line() {  # <status> <detail>: the one fixed-shape line (a dry run prints what it would be and writes no file)
    if [ "$DRY" = 1 ]; then dry "would report: CHECK lead-liveness $1 · $2"; return 0; fi
    printf 'CHECK lead-liveness %s · %s · every 2 min, owner Sen\n' "$1" "$2" | tee "$LINE"
}
tell() {
    if [ "$DRY" = 1 ]; then dry "would mail sen: $1"; return 0; fi
    "$MAIL" send sen "lead-watchdog $(date +%H:%M): $1" >/dev/null 2>&1 || true
}
mail_rc() {  # as tell, but returns the mailer's status (the stall mail is retried when it fails)
    if [ "$DRY" = 1 ]; then dry "would mail sen: $1"; return 0; fi
    "$MAIL" send sen "lead-watchdog $(date +%H:%M): $1" >/dev/null 2>&1
}
# shellcheck source=lib/lead-record.sh
. "$here/lib/lead-record.sh" || { line fail "cannot read $here/lib/lead-record.sh: nothing done"; exit 0; }
# shellcheck source=lib/lead-scope.sh
. "$here/lib/lead-scope.sh" || { line fail "cannot read $here/lib/lead-scope.sh: nothing done"; exit 0; }

if [ "$DRY" = 1 ]; then
    dry "lead-watchdog dry run on $(hostname 2>/dev/null) at $(date '+%Y-%m-%d %H:%M:%S %Z')$([ "$ASIF" = 1 ] && echo ', as if the lead were down'): state $STATE; nothing is made, typed, written or mailed"
    [ -d "$STATE" ] || dry "the state directory $STATE does not exist (a real tick makes it)"
fi
[ -e "$OFF" ] && { line warn "watchdog off ($OFF present)"; exit 0; }

LOCK="$STATE/lead.lock"                     # the ONE lock: this script and lead-launch.sh (lib/lead-record.sh names it too)
if [ "$DRY" = 1 ]; then
    dry "lock: $LOCK not opened and not taken (a dry run takes no lock; a real tick holds it from the first look to the keys)"
else
    exec 9>"$LOCK" || { line fail "cannot open the lead lock in $STATE"; exit 0; }
    flock -n 9 || { exec 9>&-; line warn "the lead lock is held (a launch of the lead, or another lead-watchdog run): nothing done this tick"; exit 0; }
fi

tm() { tmux ${LEAD_TMUX_SOCKET:+-L "$LEAD_TMUX_SOCKET"} "$@"; }   # LEAD_TMUX_SOCKET: a private server (tests)
SHELL_CMD="${LEAD_SHELL_CMD:-}"                                    # what a pane made here runs (default: the user's shell)
budget_left() {
    local t n; t=$(date +%s)
    if [ "$DRY" = 1 ]; then   # counted, never rewritten
        n=$(awk -v t="$((t - 3600))" '$1 >= t' "$HIST" 2>/dev/null | wc -l)
        dry "relaunches in the last hour: $n of $MAX_PER_HOUR ($HIST read, not rewritten)"
        [ "$n" -lt "$MAX_PER_HOUR" ]; return
    fi
    touch "$HIST"; awk -v t="$((t - 3600))" '$1 >= t' "$HIST" > "$HIST.tmp" && mv "$HIST.tmp" "$HIST"
    [ "$(wc -l < "$HIST")" -lt "$MAX_PER_HOUR" ]
}
panes_of() { tm list-panes -s -t "=$SESSION" -F '#{session_name}:#{window_index}.#{pane_index}' 2>/dev/null; }
# The pane is looked up by EXACT name in the session's own list: `tmux display -t s:0.0` resolves a missing window
# loosely and answers for another pane.
pane_exists() { panes_of | grep -qxF "$PANE"; }
pane_child() { local pp; pp=$(tm display -p -t "$PANE" '#{pane_pid}' 2>/dev/null) && [ -n "$pp" ] && pgrep -P "$pp" 2>/dev/null | head -1; }
# The pane's OWN process is a Claude (claude_like, below): a session started with the command itself and no shell between,
# as a lane is (`bash -lc '…; claude …'` execs claude) and as a rotated-in lead is (docs/LEAD-ROTATION.md). Such a Claude has
# no child at some moments, and pane_child alone then saw no lead and respawned the pane over it (2026-12-19).
# This is process resemblance, not proof that the recorded lead session is healthy: it keeps the watchdog from
# respawning over a live Claude, the same conservative policy as pane_child (any child at all counts).
# Only a LIVE Claude in a LIVE pane counts (xreview r1 on PR 527): with remain-on-exit a dead pane keeps its pane_pid,
# and the kernel can give that pid to another process. So the pane must not be dead, the pid must not be a zombie
# (or dead), and after /proc is read the pane is asked again: the same pane id, still live, the same pid, and that pid
# still the process that was read (its start time unchanged).
pane_claude() {
    local a b pp s0 s1 st
    a=$(tm display -p -t "$PANE" '#{pane_id} #{pane_dead} #{pane_pid}' 2>/dev/null) || return 1
    set -- $a
    [ $# = 3 ] && [ "$2" = 0 ] && [[ "$3" =~ ^[0-9]+$ ]] || return 1
    pp=$3
    s0=$(proc_start "$pp") || return 1
    claude_like "$pp" || return 1
    st=$(proc_state "$pp") || return 1
    case $st in Z|X|x) return 1 ;; esac
    s1=$(proc_start "$pp") || return 1
    [ "$s0" = "$s1" ] || return 1
    b=$(tm display -p -t "$PANE" '#{pane_id} #{pane_dead} #{pane_pid}' 2>/dev/null) || return 1
    [ "$a" = "$b" ] || return 1
    echo "$pp"
}
prompt_now() {
    local l; l=$(tm capture-pane -p -t "$PANE" 2>/dev/null | grep -v '^[[:space:]]*$' | tail -1)
    case "$l" in *'$'|*'$ '|*'# '|*'#') return 0 ;; esac
    return 1
}
wait_prompt() { local i; for i in $(seq 1 25); do prompt_now && return 0; sleep 0.2; done; return 1; }
scope_active() { systemctl --user is-active --quiet "$UNIT.scope" 2>/dev/null; }
# Test seam (a plain path, tests only; unset in production, where it is one failed pattern match): called with
# `gate` before every gate, with `respawn` between the gate and respawn-pane, and with `send` between the LAST
# gate and the keys. It lets a test start a launch at exactly the moments the lock has to cover.
hook() { [ "$DRY" = 1 ] && return 0   # a dry run never runs the test seam: it can write and start (xreview r1 on PR 588)
    [[ "${LEAD_WATCHDOG_TEST_HOOK:-}" =~ $LR_PLAIN ]] && "$LEAD_WATCHDOG_TEST_HOOK" "$1" >/dev/null 2>&1; return 0; }
# THE GATE: is a lead alive, anywhere, in any form? Run inside the lock right before every step that creates,
# respawns or types.
alive=""; alive_scope=0
gate() {   # gate [label]: the label only names the gate in a dry run's lines
    hook gate
    local p
    if [ "$ASIF" = 1 ] && [ "$DRY" = 1 ]; then  # dry run, as if down (both, never ASIF alone): every look is made, and what it finds is SHOWN and set aside
        local seen=""
        if pane_exists && p=$(pane_child) && [ -n "$p" ]; then seen="pane $PANE has a running child (pid $p); "; fi
        if pane_exists && p=$(pane_claude) && [ -n "$p" ]; then seen="${seen}pane $PANE runs a Claude as its own process (pid $p); "; fi
        if p=$(lead_id_holders "$SID"); then seen="${seen}the lead's id ${SID:0:8} is in the command line of $(echo $p); "; fi
        if lead_scope_held "$UNIT"; then seen="${seen}the lead's scope $UNIT.scope is held (load ${LS_LOAD:-?}, active ${LS_ACTIVE:-?}); "; fi
        if [ -n "$seen" ]; then dry "gate${1:+ $1}: alive now, set aside as if down: ${seen%; }"
        else dry "gate${1:+ $1}: no lead alive (pane child, id holders, scope)"; fi
        return 0
    fi
    alive_scope=0
    if pane_exists && p=$(pane_child) && [ -n "$p" ]; then alive="pane $PANE has a running child (pid $p)"; return 1; fi
    if pane_exists && p=$(pane_claude) && [ -n "$p" ]; then alive="pane $PANE runs a Claude as its own process (pid $p)"; return 1; fi
    if p=$(lead_id_holders "$SID"); then alive="the lead's id ${SID:0:8} is in the command line of $(echo $p), outside $PANE"; return 1; fi
    # the scope ALONE: active, or loaded and not active (systemd-run refuses a name that is loaded). alive_scope=1 says
    # that nothing but the scope stood in the way, which is what dead_scope (below) acts on.
    if lead_scope_held "$UNIT"; then
        if [ "$LS_ACTIVE" = active ]; then alive="the lead's scope $UNIT.scope is active"
        else alive="the lead's scope $UNIT.scope is loaded (${LS_ACTIVE:-unknown})"; fi
        alive_scope=1; return 1
    fi
    [ "$DRY" = 1 ] && dry "gate${1:+ $1}: no lead alive (pane child, id holders, scope)"
    return 0
}
stop_alive() { line warn "$alive: nothing made, nothing typed${1:+ ($1)}"; tell "$alive; not relaunching"; exit 0; }

# DEAD SCOPE (Flow d3ab3264): the gate found the lead's scope held and NOTHING else of the lead: no child or Claude in
# its pane, no process with its id. Pass 1 says so and names what the scope holds. Pass 2 (the next tick, at most
# 10 min later) moves every process out (lib/lead-scope.sh), stops the emptied scope and returns, so the tick goes on
# to the relaunch. A move or a stop that cannot be made: fail, the cause by name, nothing killed, nothing relaunched;
# the pass record stays, so the next tick tries again. A dry run counts the passes it reads and writes, moves, stops nothing.
dead_scope() {
    local n=1 u pn pt t holds
    t=$(date +%s)
    lead_scope_state "$UNIT"; holds=$(lead_scope_list)
    if [ -f "$PASSES" ] && { read -r u pn pt < "$PASSES"; } 2>/dev/null && [ "$u" = "$UNIT" ] && [[ "$pn" =~ ^[0-9]{1,6}$ ]] && [[ "$pt" =~ ^[0-9]{1,12}$ ]] \
       && [ $((t - pt)) -ge 0 ] && [ $((t - pt)) -le 600 ]; then n=$((pn + 1)); fi
    if [ "$n" -lt 2 ]; then
        [ "$DRY" = 1 ] || printf '%s %s %s\n' "$UNIT" "$n" "$t" > "$PASSES"
        line warn "$alive: nothing made, nothing typed (no lead in it: dead-scope pass 1 of 2; it holds $holds)"
        tell "$alive with no lead in it (dead-scope pass 1 of 2); it holds $holds; not relaunching yet"
        exit 0
    fi
    if [ "$DRY" = 1 ]; then
        dry "dead scope, pass $n of 2: would move $holds out of $UNIT.scope (each to a transient scope of its own: busctl --user for this user's, sudo -n busctl on the system manager for another owner), stop the scope once its cgroup.procs reads empty, then go on to the relaunch"
        dry "verdict: would clear the dead scope $UNIT.scope; nothing was moved, stopped or typed"
        exit 0
    fi
    printf '%s %s %s\n' "$UNIT" "$n" "$t" > "$PASSES"
    if ! lead_scope_clear "$UNIT" "$STATE"; then
        line fail "$alive with no lead in it for $n passes: $LS_ERR; nothing killed, nothing relaunched"
        tell "dead lead scope $UNIT.scope: $LS_ERR; nothing killed, nothing relaunched (log $STATE/lead-scope.log)"
        exit 0
    fi
    rm -f "$PASSES"
    tell "dead lead scope $UNIT.scope cleared: $LS_DONE; relaunching"
    return 0
}

# RECONCILE (Flow row 0adf5ec4, 2026-12-08): the record is written by a hook at a session's start, and a hook can miss or
# be fooled (the record said spire:1.1 for three days while the lead ran in spire:0.0, so the watchdog guarded a worker's
# pane). Each tick, before the record is read for anything else, the lead's own pane is looked at: when a Claude runs in
# it and that process's own sessions file names a session id and a directory, and the record does not say exactly that,
# the record is rewritten (atomically, 0600) and Sen is told once. The lead's pane is ONE place, `$DREAMTEAM_LEAD_PANE`
# (default `<lead session>:0.0`), the same pane the writer hook accepts.
# What is believed (xreview round 1, gpt-6.1-sol, 2026-12-08): a process counts only when its comm is `claude` (or a version
# number, as on some installs) AND its sessions file (a plain file, opened once and read from the open descriptor, owned by
# us, at most 64 KB, read under a timeout, parsed by the strict lib/session_meta.py and every value validated again by bash) names this very pid AND carries
# a `procStart` equal to the process's own start time in /proc: a file left by a dead process, or written for a `sleep`,
# does not pass. The Claude NEAREST the pane's shell (the shell's own children, or the pane's process itself) decides: when
# that depth holds more than one Claude, or its one Claude has no valid file, nothing is rewritten, and a deeper Claude
# (a headless run the lead started) is never looked at. Same-uid processes are not isolated from each other (the record is
# a convenience for one user id, never an authorization boundary: docs/CHECKS.md); what this prevents is a stale or odd
# record, not a hostile user. The record is compared again just before it is replaced: a hook that wrote meanwhile wins,
# and the next tick looks again. Known limit: when the lead is DEAD and the record still names another pane, there is
# no live process to learn the session id from, so the record stands (the pane check can then take a worker's pane for the lead's).
SESSIONS_DIR="${LEAD_CLAUDE_SESSIONS:-$HOME/.claude/sessions}"
LEAD_HOME_PANE="${DREAMTEAM_LEAD_PANE:-${DREAMTEAM_LEAD_SESSION:-spire}:0.0}"
LV_UUID_RE='^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$'
claude_like() {   # claude_like <pid>: the process's comm is `claude` or a version number
    local c; c=$(cat "/proc/$1/comm" 2>/dev/null) || return 1
    [[ "$c" =~ ^(claude|[0-9]+\.[0-9]+\.[0-9]+)$ ]]
}
proc_state() {    # proc_state <pid> → field 3 of /proc/<pid>/stat, the state letter (read after the comm's closing parenthesis)
    local s rest; s=$(cat "/proc/$1/stat" 2>/dev/null) || return 1
    rest=${s##*) }; set -- $rest; [[ "${1:-}" =~ ^[A-Za-z]$ ]] && printf '%s' "$1"
}
proc_start() {    # proc_start <pid> → field 22 of /proc/<pid>/stat (read after the comm's closing parenthesis)
    local s rest; s=$(cat "/proc/$1/stat" 2>/dev/null) || return 1
    rest=${s##*) }; set -- $rest; [[ "${20:-}" =~ ^[0-9]+$ ]] && printf '%s' "${20}"
}
session_meta() {  # session_meta <pid> → 0 with LV_SID and LV_CWD set when its sessions file is whole and is this process's
    local k=$1 f row pid sid cwd pst now size
    f="$SESSIONS_DIR/$k.json"
    [ -f "$f" ] && [ ! -L "$f" ] || return 1
    exec 4< "$f" 2>/dev/null || return 1
    if [ ! -f /dev/fd/4 ] || [ "$(stat -L -c %u /dev/fd/4 2>/dev/null)" != "$(id -u)" ]; then exec 4<&-; return 1; fi
    # the whole file or nothing (xreview rounds 2 to 6): its size is asked of the OPEN descriptor and a file over the cap is
    # refused; at most cap+1 bytes go, unchanged and never through a shell variable (which drops NUL bytes), to
    # lib/session_meta.py, a strict reader (strict UTF-8, one JSON document, no NUL, plain values: jq and iconv each let one
    # more kind of malformed file through); it prints the one validated line or nothing
    size=$(stat -L -c %s /dev/fd/4 2>/dev/null)
    if ! { [[ "$size" =~ ^[0-9]+$ ]] && [ "$size" -le 65536 ]; }; then exec 4<&-; return 1; fi
    row=$(timeout 2 head -c 65537 < /dev/fd/4 2>/dev/null | timeout 3 python3 -I "$here/lib/session_meta.py" "$k" 2>/dev/null) || { exec 4<&-; return 1; }
    exec 4<&-
    [ -n "$row" ] && [ "$(printf '%s\n' "$row" | wc -l)" = 1 ] || return 1
    read -r pid sid cwd pst <<< "$row"
    [ "$pid" = "$k" ] && [[ "$sid" =~ $LV_UUID_RE ]] && [[ "$cwd" =~ $LR_PLAIN ]] && [ -d "$cwd" ] && [[ "$pst" =~ ^[0-9]+$ ]] || return 1
    now=$(proc_start "$k") && [ "$now" = "$pst" ] || return 1
    LV_SID=$sid; LV_CWD=$cwd
}
live_lead() {   # → 0 with LV_SID and LV_CWD set; else 1
    LV_SID=""; LV_CWD=""
    [[ "$LEAD_HOME_PANE" =~ ^[A-Za-z0-9_.-]+:[0-9]+\.[0-9]+$ ]] || return 1
    command -v python3 >/dev/null 2>&1 || return 1
    local ses=${LEAD_HOME_PANE%%:*} pp frontier next d p k seen
    pp=$(tm list-panes -s -t "=$ses" -F '#{session_name}:#{window_index}.#{pane_index} #{pane_pid}' 2>/dev/null \
         | while read -r nm pid; do [ "$nm" = "$LEAD_HOME_PANE" ] && { echo "$pid"; break; }; done)
    [[ "$pp" =~ ^[0-9]+$ ]] || return 1
    frontier=$pp
    for d in 0 1 2 3 4 5; do
        seen=0; LV_SID=""; LV_CWD=""
        for k in $frontier; do
            [[ "$k" =~ ^[0-9]+$ ]] && claude_like "$k" || continue
            seen=$((seen + 1))
            session_meta "$k" || { LV_SID=""; LV_CWD=""; }
        done
        # the nearest depth that holds a Claude decides: exactly one, with a whole sessions file of its own
        if [ "$seen" -gt 0 ]; then [ "$seen" -eq 1 ] && [ -n "$LV_SID" ] && return 0; LV_SID=""; LV_CWD=""; return 1; fi
        next=""; for p in $frontier; do next="$next $(pgrep -P "$p" 2>/dev/null | tr '\n' ' ')"; done
        frontier=$next; [ -n "${frontier// /}" ] || return 1
    done
    return 1
}
reconcile() {
    live_lead || return 0
    local was before sid=$LV_SID cwd=$LV_CWD tmp
    before=$(timeout 1 cat "$STATE/lead.session" 2>/dev/null)   # bounded: a FIFO there must not hold the lock (xreview round 2)
    if lead_record_read "$STATE/lead.session" && [ "$LR_SID" = "$sid" ] && [ "$LR_PANE" = "$LEAD_HOME_PANE" ] && [ "$LR_CWD" = "$cwd" ]; then return 0; fi
    was="${LR_ERR:-it said session ${LR_SID:0:8} in $LR_PANE, directory $LR_CWD}"
    if [ "$DRY" = 1 ]; then
        dry "would rewrite lead.session: $was; the live lead is ${sid:0:8} in $LEAD_HOME_PANE, directory $cwd (not written)"
        # the rest of the dry run decides from the record as the real run would have rewritten it: held here, never written
        DRY_SID=$sid; DRY_PANE=$LEAD_HOME_PANE; DRY_CWD=$cwd
        return 0
    fi
    tmp=$(mktemp "$STATE/.lead.session.XXXXXX" 2>/dev/null) || { line warn "lead.session does not match the live lead and could not be rewritten (no temp file)"; return 0; }
    # last look before the write: the same lead, and the record as read (a hook that wrote meanwhile wins; the next tick looks again)
    if live_lead && [ "$LV_SID" = "$sid" ] && [ "$LV_CWD" = "$cwd" ] && [ "$(timeout 1 cat "$STATE/lead.session" 2>/dev/null)" = "$before" ] \
       && printf 'session=%s\npane=%s\ncwd=%s\nlaunch=bash %s\n' "$sid" "$LEAD_HOME_PANE" "$cwd" "$LAUNCHER" > "$tmp" \
       && mv -T -f "$tmp" "$STATE/lead.session" 2>/dev/null; then
        tell "lead.session corrected: $was; the live lead is ${sid:0:8} in $LEAD_HOME_PANE, directory $cwd"
    else
        rm -f -- "$tmp"
    fi
    return 0
}

# DRY PLAN: steps 4 to 6 of act(), said and not done. Every look is the real one (has-session, list-sessions, the pane
# list, pane_dead, the prompt); every make, respawn and key is a line. Ends the run.
dry_plan() {
    local made=""
    if [ "$ASIF" = 1 ] || ! tm has-session -t "=$SESSION" 2>/dev/null; then
        if tm list-sessions >/dev/null 2>&1; then
            dry "step 4: would make session $SESSION: tmux new-session -d -s $SESSION -x 200 -y 50 -c $CWD${SHELL_CMD:+ $SHELL_CMD} (the tmux server is up)"
        else
            dry "step 4: no tmux server: would start one in a scope of its own: ${LR_RUN[*]} --unit=tmux-${UNIT#lead-}-$now tmux new-session -d -s $SESSION -x 200 -y 50 -c $CWD${SHELL_CMD:+ $SHELL_CMD}"
        fi
        dry "step 4: its first window would be moved to index $WIN if it is not there; the line goes to $PANE, or to the newest pane of window $WIN when that pane index cannot be given"
        made="session"
    elif ! pane_exists; then
        if tm list-windows -t "=$SESSION" -F '#{window_index}' 2>/dev/null | grep -qx "$WIN"; then
            dry "step 4: pane $PANE is gone, window $WIN is there: would split it (-c $CWD); the line goes to the newest pane of window $WIN"
        else
            dry "step 4: window $WIN is gone: would make it (-c $CWD); the line goes to its pane"
        fi
        made="pane"
    elif [ "$(tm display -p -t "$PANE" '#{pane_dead}' 2>/dev/null)" = 1 ] || ! prompt_now; then
        dry "step 5: pane $PANE is dead or not at a shell prompt: would respawn it (respawn-pane -k -c $CWD) and wait for the prompt"
        made="respawn"
    else
        dry "steps 4-5: pane $PANE is there, childless, at a prompt: nothing to make"
    fi
    gate "last, before the keys" || stop_alive "it started while the pane was being prepared"
    dry "step 6: would send ONE tmux call to the pane: C-e C-u, then the line: bash $LAUNCHER $STATE_REAL, then Enter"
    dry "then: $LAUNCHER reads lead.session itself, takes $STATE_REAL/lead.lock and starts the lead (${SID:0:8}) in $UNIT.scope; a real tick waits ${LEAD_WATCHDOG_WAIT:-20} s for it"
    dry "verdict: would relaunch ${SID:0:8} into $PANE${made:+ (made: $made)}; nothing was done"
    exit 0
}

typed=0
# TURN AGE (TOOLING-FRICTION 2026-12-18 13:21): the lead took no turn for 18 h while its process stayed alive (crons
# queued, followers ended) and this script said ok, because the process table is its instrument. So an alive pane is
# also measured by its OUTPUT: the age of the lead's transcript ($HOME/.claude/projects/<the recorded cwd, every
# character that is not a letter or digit as "-">/<the recorded session id>.jsonl, where Claude Code writes it). No new
# line for LEAD_STALL_MIN minutes (default 45; under 1 is the default) inside LEAD_STALL_WINDOW (local hours LO-HI,
# default 06-22; LO > HI wraps past midnight, 22-06 is 22:00-05:59; LO = HI is never) is a WARN and ONE
# mail per stall (the stalled mtime is kept in $STATE/lead-stall.told; a fresh line forgets it). Nothing is typed and
# nothing is relaunched: a live process is never disturbed from here. No transcript, a symlink, or outside the window:
# ok, as before (it fails toward the old verdict). Known gaps (r1 on #743): the clock is the file's mtime, so a lead that
# only collects API-error or queue lines counts as active; a transcript that is never found (a wrong derived path)
# leaves the check silently off; an idle night is mailed at the first tick after the window opens.
STALL_MIN=${LEAD_STALL_MIN:-45}; [[ "$STALL_MIN" =~ ^[0-9]{1,4}$ ]] && [ "$((10#$STALL_MIN))" -ge 1 ] && STALL_MIN=$((10#$STALL_MIN)) || STALL_MIN=45
STALL_WIN=${LEAD_STALL_WINDOW:-06-22}; [[ "$STALL_WIN" =~ ^[0-9]{2}-[0-9]{2}$ ]] || STALL_WIN=06-22
STALLS="$STATE/lead-stall.told"
stall_note() {  # prints "<minutes> <mtime>" when the alive lead's transcript is stale inside the window, else nothing
    local tr m now h lo hi age
    tr="$HOME/.claude/projects/${CWD//[^A-Za-z0-9]/-}/$SID.jsonl"
    [ -f "$tr" ] && [ ! -L "$tr" ] || return 0
    m=$(stat -c %Y -- "$tr" 2>/dev/null) && [[ "$m" =~ ^[0-9]+$ ]] || return 0
    now=$(date +%s); h=$((10#$(date +%H))); lo=$((10#${STALL_WIN%-*})); hi=$((10#${STALL_WIN#*-}))
    if [ "$lo" -le "$hi" ]; then [ "$h" -ge "$lo" ] && [ "$h" -lt "$hi" ] || return 0   # lo = hi: an empty window
    else [ "$h" -ge "$lo" ] || [ "$h" -lt "$hi" ] || return 0; fi                         # lo > hi wraps past midnight
    age=$(( (now - m) / 60 ))
    if [ "$age" -lt "$STALL_MIN" ]; then [ "$DRY" = 1 ] || rm -f "$STALLS"; return 0; fi
    printf '%s %s' "$age" "$m"
}
alive_ok() {  # <what makes it alive>: the ok line, or the turn-age warn (and its one mail); always ends the tick
    local s age m since
    s=$(stall_note)
    [ -n "$s" ] || { line ok "$1"; exit 0; }
    age=${s% *}; m=${s#* }; since=$(date -d "@$m" +%H:%M 2>/dev/null)
    local msg="lead ${SID:0:8} alive in $PANE but no turn for $age min (transcript since $since); look at the pane" note=""
    # ONE MAIL PER STALL, both ways (teamclaude-oracle-fg r1 on #743): the marker is written FIRST, and taken back when the
    # mail fails, so a failed mail is tried again next tick; a marker that cannot be written sends no mail at all (never
    # one per tick), and the line says which.
    if [ "$DRY" = 1 ]; then mail_rc "$msg"
    elif [ "$(cat "$STALLS" 2>/dev/null)" != "$m" ]; then
        if { printf '%s\n' "$m" > "$STALLS"; } 2>/dev/null; then
            mail_rc "$msg" || { rm -f "$STALLS"; note="; the mail failed (tried again next tick)"; }
        else note="; the stall marker $STALLS cannot be written, so no mail is sent"; fi
    fi
    line warn "$1, but the lead's transcript has had no new line for $age min (since $since): alive but taking no turns; nothing typed$note"
    exit 0
}

act() {
    DRY_SID=""; DRY_PANE=""; DRY_CWD=""
    reconcile
    # 0. THE RECORD FIRST. Not valid → fail, before any pane, session or process is looked at.
    if [ -n "$DRY_SID" ]; then
        LR_SID=$DRY_SID; LR_PANE=$DRY_PANE; LR_CWD=$DRY_CWD   # dry: the record the reconcile would have written
    elif ! lead_record_read "$STATE/lead.session"; then
        line fail "no valid lead.session ($LR_ERR): the record is the only source of the lead's id, pane and directory, so nothing is looked at, made or typed"
        tell "no valid lead.session ($LR_ERR); relaunch by hand"; exit 0
    fi
    SID=$LR_SID; PANE=$LR_PANE; CWD=$LR_CWD
    SESSION="${PANE%%:*}"; WIN="${PANE#*:}"; WIN="${WIN%%.*}"
    lead_unit "$PANE" || { line fail "the scope unit name is not in a plain form: nothing done"; exit 0; }
    UNIT=$LR_UNIT
    if [ "$DRY" = 1 ]; then
        local ln
        # never reopen a record the dry reconcile already replaced in memory (xreview r2 on PR 588 #4: a FIFO there
        # would block the read); the display-only read of a valid one is bounded
        if [ -n "$DRY_SID" ]; then ln="launch=bash $LAUNCHER (as the rewrite would write it)"
        else ln=$(timeout 2 grep -m1 '^launch=' "$STATE/lead.session" 2>/dev/null | cut -c1-300); fi
        dry "record: session ${SID:0:8} pane $PANE cwd $CWD scope $UNIT.scope; ${ln:-no launch= line} (read for a person, never run)"
    fi

    # 1. The recorded pane has a running child: alive. (The process table is the instrument on purpose: "is
    #    anything running in that shell", not "is it healthy".)
    if [ "$ASIF" = 1 ] && [ "$DRY" = 1 ]; then
        dry "step 1: as if down, the recorded pane is taken as gone (session $SESSION, pane $PANE)"
    elif tm has-session -t "=$SESSION" 2>/dev/null && pane_exists && c=$(pane_child) && [ -n "$c" ]; then
        [ "$DRY" = 1 ] || rm -f "$PASSES"; alive_ok "pane $PANE has a running child (pid $c)"
    elif tm has-session -t "=$SESSION" 2>/dev/null && pane_exists && c=$(pane_claude) && [ -n "$c" ]; then
        # an elif, so a dry run as if down (above) never ends here as ok: the pane is taken as gone
        [ "$DRY" = 1 ] || rm -f "$PASSES"; alive_ok "pane $PANE runs a Claude as its own process (pid $c)"
    fi

    # 2. The lead is not in its pane. What a relaunch needs must all be there BEFORE anything is made: the
    #    launcher, a plain launch-env path, and a scope runner (no runner → no launch, never a lead outside its scope).
    [[ "$LAUNCHER" =~ $LR_PLAIN ]] && [ -f "$LAUNCHER" ] || { line fail "the launcher ($LAUNCHER) is missing or its path is not plain: nothing typed"; tell "lead launcher missing; relaunch by hand"; exit 0; }
    # THE SAME LOCK, NOT BY LUCK (ruling after round 3): the launcher runs in the pane, with the PANE's environment,
    # which need not be this script's. So the state directory this run locked is passed on the typed line, and
    # the launcher refuses when it would derive another one.
    STATE_REAL=$(cd "$STATE" 2>/dev/null && pwd -P) || STATE_REAL=""
    [[ "$STATE_REAL" =~ $LR_PLAIN ]] || { line fail "the state directory ($STATE) is not a plain path: nothing typed"; tell "state dir not plain; relaunch by hand"; exit 0; }
    [[ "$LAUNCH_ENV" =~ $LR_PLAIN ]] || { line fail "the launch-env path is not in a plain form: nothing typed"; tell "launch env path not plain; relaunch by hand"; exit 0; }
    if ! lead_runner; then
        line fail "the lead (${SID:0:8}) is gone from $PANE and $LR_ERR: the lead is only ever started inside its named scope, so nothing is made or typed"
        tell "$LR_ERR; the lead is not relaunched outside its scope; relaunch by hand"; exit 0
    fi

    [ "$DRY" = 1 ] && dry "needs: launcher $LAUNCHER present; state $STATE_REAL plain; launch env $LAUNCH_ENV plain; scope runner ${LR_RUN[*]}"

    # 3. Is the lead alive somewhere else? Asked BEFORE anything is made.
    if ! gate "before anything is made"; then
        [ "$alive_scope" = 1 ] || { [ "$DRY" = 1 ] || rm -f "$PASSES"; stop_alive; }
        dead_scope                                    # returns only when the scope was cleared
        gate "after the dead scope was cleared" || stop_alive "the dead scope was cleared"
    fi

    # Someone typing in the session? (a human may be at the keys)
    now=$(date +%s)
    if [ "$ASIF" = 1 ] && [ "$DRY" = 1 ]; then
        dry "client activity: not asked (as if down, there is no session to type in)"
    elif tm has-session -t "=$SESSION" 2>/dev/null; then
        act=$(tm display -p -t "=$SESSION:" '#{client_activity}' 2>/dev/null || echo 0)
        if [ "${act:-0}" -gt 0 ] && [ $((now - act)) -lt 60 ]; then
            line warn "the lead (${SID:0:8}) is gone from $PANE but a client typed $((now - act)) s ago: retry next tick"; exit 0
        fi
    fi
    if ! budget_left; then
        line fail "the lead (${SID:0:8}) is gone from $PANE; $MAX_PER_HOUR relaunches already in the last hour: stopping (clear $HIST)"
        tell "lead relaunch loop: $MAX_PER_HOUR in an hour; not relaunching ${SID:0:8}"; exit 0
    fi
    [ "$DRY" = 1 ] && dry_plan

    # 4. Restore the place as recorded: the session, the window at its recorded index, the working directory.
    made=""
    if ! tm has-session -t "=$SESSION" 2>/dev/null; then
        gate || stop_alive
        if tm list-sessions >/dev/null 2>&1; then
            tm new-session -d -s "$SESSION" -x 200 -y 50 -c "$CWD" ${SHELL_CMD:+"$SHELL_CMD"} 2>/dev/null
        else
            # no server: it is started in a scope of its own, never as a child of this unit
            "${LR_RUN[@]}" --unit="tmux-${UNIT#lead-}-$now" tmux ${LEAD_TMUX_SOCKET:+-L "$LEAD_TMUX_SOCKET"} new-session -d -s "$SESSION" -x 200 -y 50 -c "$CWD" ${SHELL_CMD:+"$SHELL_CMD"} >/dev/null 2>&1
        fi
        for _ in 1 2 3 4 5 6 7 8 9 10; do tm has-session -t "=$SESSION" 2>/dev/null && break; sleep 0.3; done
        cur=$(tm list-windows -t "=$SESSION" -F '#{window_index}' 2>/dev/null | head -1)
        [ -n "$cur" ] || { line fail "no tmux session '$SESSION' and it could not be recreated"; tell "tmux session $SESSION could not be recreated; relaunch by hand"; exit 0; }
        [ "$cur" = "$WIN" ] || tm move-window -s "=$SESSION:$cur" -t "=$SESSION:$WIN" 2>/dev/null
        made="session recreated"
    elif ! pane_exists; then
        gate || stop_alive
        if tm list-windows -t "=$SESSION" -F '#{window_index}' 2>/dev/null | grep -qx "$WIN"; then
            tm split-window -d -t "=$SESSION:$WIN" -c "$CWD" ${SHELL_CMD:+"$SHELL_CMD"} 2>/dev/null; made="pane recreated in window $WIN"
        else
            tm new-window -d -t "=$SESSION:$WIN" -c "$CWD" ${SHELL_CMD:+"$SHELL_CMD"} 2>/dev/null; made="window $WIN recreated"
        fi
    fi
    if [ -n "$made" ] && ! pane_exists; then
        # the recorded pane index cannot be given to a fresh pane (a new window has one pane; a split takes the next
        # free index): the lead goes to the newest pane of the recorded window, and the line says so
        np=$(tm list-panes -t "=$SESSION:$WIN" -F '#{session_name}:#{window_index}.#{pane_index}' 2>/dev/null | tail -1)
        [[ "$np" =~ ^[A-Za-z0-9_.-]+:[0-9]+\.[0-9]+$ ]] || { line fail "the lead's place ($PANE) could not be restored in '$SESSION'"; tell "the lead's pane $PANE could not be restored; relaunch by hand"; exit 0; }
        made="$made (recorded $PANE, restored as $np)"; PANE="$np"
    fi
    [ -n "$made" ] && wait_prompt

    # 5. Nothing is typed into a pane that is dead (remain-on-exit) or whose childless shell does not show a prompt:
    #    it is respawned, which ends only that shell, and the fresh one is at a prompt in the recorded directory.
    if [ "$(tm display -p -t "$PANE" '#{pane_dead}' 2>/dev/null)" = 1 ] || ! prompt_now; then
        gate || stop_alive "before the respawn"; hook respawn
        tm respawn-pane -k -t "$PANE" -c "$CWD" ${SHELL_CMD:+"$SHELL_CMD"} 2>/dev/null || { line fail "pane $PANE is dead or not at a prompt and could not be respawned"; tell "lead pane $PANE could not be respawned; relaunch by hand"; exit 0; }
        wait_prompt || { line fail "pane $PANE was respawned but shows no shell prompt: nothing typed"; tell "lead pane $PANE respawned, no prompt; relaunch by hand"; exit 0; }
        made="${made:+$made, }pane respawned"
    fi

    # 6. THE LAST GATE, and immediately after it the keys. Not one key reaches the pane before this gate. What is
    #    sent is ONE tmux call: Ctrl-E Ctrl-U (the input line emptied, wherever the cursor was), the launcher's
    #    line, Enter; no wait, no check, no other step between them. The launcher makes the launch-time check.
    rm -f "$STATE/lead-launch.last"
    gate || stop_alive "it started while the pane was being prepared"
    hook send
    tm send-keys -t "$PANE" C-e C-u \; send-keys -t "$PANE" -l "bash $LAUNCHER $STATE_REAL" \; send-keys -t "$PANE" Enter \
        || { line fail "the keys could not be sent to $PANE: nothing typed"; tell "could not type into $PANE; relaunch by hand"; exit 0; }
    echo "$now" >> "$HIST"
    typed=1
}
act 9>&-
[ "$typed" = 1 ] || exit 0
# THE LOCK ENDS HERE, right after the keys: the launcher just typed needs it for its own check-and-exec.
exec 9>&-

await() {
    for i in $(seq 1 "${LEAD_WATCHDOG_WAIT:-20}"); do
        sleep 1
        # started = the pane's child carries the lead's id AND (with real systemd) the named scope is active
        if c=$(pane_child) && [ -n "$c" ] && grep -qaF -e "$SID" "/proc/$c/cmdline" 2>/dev/null && { [ -n "${LEAD_SCOPE_RUN+x}" ] || scope_active; }; then
            line ok "relaunched ${SID:0:8} in $PANE at $(date +%H:%M:%S) from lead.session${made:+, $made} in scope $UNIT.scope (child pid $c)"
            tell "relaunched the lead (${SID:0:8}) in $PANE${made:+ ($made)}"; exit 0
        fi
        [ -s "$STATE/lead-launch.last" ] && break
    done
    why=""; [ -s "$STATE/lead-launch.last" ] && { read -r _ why < "$STATE/lead-launch.last"; why=${why//[^A-Za-z0-9 _.,:()\/-]/_}; }
    if [ -n "$why" ] && ! gate; then
        line warn "$alive: the launcher refused to start a second lead ($why)"; tell "$alive; the launcher refused a second lead"; exit 0
    fi
    line fail "typed the launcher for ${SID:0:8} in $PANE but no lead started in ${LEAD_WATCHDOG_WAIT:-20} s${why:+: the launcher refused: $why}"
    tell "launch of ${SID:0:8} typed but nothing started${why:+ ($why)}; look at $PANE"
    exit 0
}
await
