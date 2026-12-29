#!/bin/bash
# shellcheck disable=SC2034  # the LS_* results are read by the scripts that source this file
# lib/lead-scope.sh — the lead's named scope when NO lead is in it (Flow d3ab3264, 2026-12-25).
# Sourced by scripts/lead-watchdog.sh and scripts/lead-launch.sh; defines functions only; needs lib/lead-record.sh first.
#
# Why: on 2026-12-25 the lead's Claude was gone, but a root gpg-agent it had started stayed in
# the lead's scope. The scope stayed loaded, so the watchdog saw "the lead's scope is active" every tick and typed
# nothing, a --fresh launch died in systemd-run's "already loaded" with nothing written, and the watchdog looped with
# no cause named. Fixed by hand: `sudo busctl call … StartTransientUnit` with the agent's pid on the SYSTEM manager
# (a scope of its own for the agent), then `systemctl --user stop` on the emptied lead scope.
#
# THE RULE: a foreign process in a dead lead scope is MOVED to a transient scope of its own, or the move is refused and
# the process is NAMED. Nothing here ever kills anything. The scope is stopped only when its cgroup.procs, read again
# right before the stop, is EMPTY (a stop with a process inside would end that process). Every step is one line in
# <state>/lead-scope.log (time, step, result) and the caller says the outcome in its own line.
#
# A process owned by this user is moved on the USER manager (busctl --user); any other owner (root, as today) needs
# the SYSTEM manager, through `sudo -n` (never a prompt): no sudo, no move, and the refusal names the process.
# Seams (tests only): LEAD_CGROUP_ROOT (default /sys/fs/cgroup) and LEAD_PROC_ROOT (default /proc) are where
# cgroup.procs and each pid's status and comm are read. systemctl, busctl and sudo are found on PATH.

# lead_scope_state <unit> → LS_LOAD, LS_ACTIVE, LS_CG (the scope's cgroup path); always 0 (unknown reads as empty)
lead_scope_state() {
    local k v
    LS_LOAD=""; LS_ACTIVE=""; LS_CG=""
    while IFS='=' read -r k v; do
        case "$k" in
            LoadState) LS_LOAD=$v ;;
            ActiveState) LS_ACTIVE=$v ;;
            ControlGroup) LS_CG=$v ;;
        esac
    done < <(systemctl --user show -p LoadState -p ActiveState -p ControlGroup "$1.scope" 2>/dev/null)
    [[ "$LS_LOAD" =~ ^[a-z-]{1,20}$ ]] || LS_LOAD=""
    [[ "$LS_ACTIVE" =~ ^[a-z-]{1,20}$ ]] || LS_ACTIVE=""
    [[ "$LS_CG" =~ ^/[A-Za-z0-9_.@/\\-]+$ ]] || LS_CG=""
    return 0
}

# lead_scope_held <unit>: the name is taken (loaded) or the scope is active: systemd-run cannot make a scope of that name
lead_scope_held() {
    lead_scope_state "$1"
    [ "$LS_LOAD" = loaded ] || [ "$LS_ACTIVE" = active ] || [ "$LS_ACTIVE" = activating ] || [ "$LS_ACTIVE" = deactivating ]
}

# lead_scope_procs → one "pid uid comm" per process in the scope's cgroup.procs (LS_CG from lead_scope_state). 1 when
# the cgroup cannot be read (no path, no file): unknown is never "empty".
# A scope that is NOT running (failed, inactive) and has no cgroup left holds nothing: that reads as empty, never as
# unreadable (a failed scope keeps its name loaded until reset-failed, and systemd-run refuses the name meanwhile).
lead_scope_procs() {
    local cg="${LEAD_CGROUP_ROOT:-/sys/fs/cgroup}$LS_CG" pr="${LEAD_PROC_ROOT:-/proc}" p uid comm k v
    case "$LS_ACTIVE" in failed|inactive) { [ -z "$LS_CG" ] || [ ! -e "$cg" ]; } && return 0 ;; esac
    [ -n "$LS_CG" ] && [ -f "$cg/cgroup.procs" ] && [ -r "$cg/cgroup.procs" ] || return 1
    while IFS= read -r p; do
        [[ "$p" =~ ^[0-9]+$ ]] || continue
        uid="?"; comm=""
        { while read -r k v _; do [ "$k" = "Uid:" ] && { uid=$v; break; }; done < "$pr/$p/status"; } 2>/dev/null
        { read -r comm < "$pr/$p/comm"; } 2>/dev/null
        comm=${comm//[^A-Za-z0-9_.-]/_}; [ -n "$comm" ] || comm="?"
        [[ "$uid" =~ ^[0-9]+$ ]] || uid="?"
        printf '%s %s %s\n' "$p" "$uid" "${comm:0:32}"
    done < "$cg/cgroup.procs"
    return 0
}

# lead_scope_list → the procs as one short phrase: "pid(comm, uid N) …", or "nothing" / "an unreadable cgroup"
lead_scope_list() {
    local out p u c s=""
    out=$(lead_scope_procs) || { printf 'an unreadable cgroup'; return 0; }
    while read -r p u c; do [ -n "$p" ] && s="$s $p($c, uid $u)"; done <<< "$out"
    s=${s# }; printf '%s' "${s:-nothing}"
}

ls_log() { printf '%s %s\n' "$(date '+%Y-%m-%d %H:%M:%S')" "$*" >> "$LS_LOG" 2>/dev/null; }

# lead_scope_move <pid> <uid> <comm> → 0 when busctl started the transient scope with that pid; LS_ERR on 1.
lead_scope_move() {
    local p=$1 u=$2 c=$3 name how out rc
    name="lead-moved-${c//[^A-Za-z0-9_-]/_}-$p.scope"
    if [ "$u" = "$(id -u)" ]; then
        how="busctl --user (this user's manager)"
        out=$(busctl --user call org.freedesktop.systemd1 /org/freedesktop/systemd1 org.freedesktop.systemd1.Manager \
              StartTransientUnit 'ssa(sv)a(sa(sv))' "$name" fail 1 PIDs au 1 "$p" 0 2>&1 < /dev/null); rc=$?
    elif [[ "$u" =~ ^[0-9]+$ ]]; then
        how="sudo -n busctl (the system manager, owner uid $u)"
        out=$(sudo -n busctl call org.freedesktop.systemd1 /org/freedesktop/systemd1 org.freedesktop.systemd1.Manager \
              StartTransientUnit 'ssa(sv)a(sa(sv))' "$name" fail 1 PIDs au 1 "$p" 0 2>&1 < /dev/null); rc=$?
    else
        LS_ERR="$p($c, uid $u): its owner could not be read, so it is not moved"; ls_log "move $p($c, uid $u) refused: owner unreadable"; return 1
    fi
    out=${out//[^A-Za-z0-9 _.,:()\/=-]/_}
    if [ "$rc" = 0 ]; then ls_log "move $p($c, uid $u) → $name via $how: ok"; return 0; fi
    LS_ERR="$p($c, uid $u) could not be moved via $how (rc $rc: ${out:0:120})"
    ls_log "move $p($c, uid $u) → $name via $how: FAILED rc $rc: ${out:0:200}"
    return 1
}

# lead_scope_clear <unit> <state dir> → 0 when every process in the scope was moved out, cgroup.procs read empty,
# and the scope was stopped and is no longer held; LS_DONE says what was done. 1 and LS_ERR otherwise: then nothing
# was stopped, and whatever was not moved is still where it was (moved processes stay in their own scopes).
lead_scope_clear() {
    local unit=$1 p u c procs left moved=""
    LS_LOG="$2/lead-scope.log"; LS_ERR=""; LS_DONE=""
    lead_scope_state "$unit"
    procs=$(lead_scope_procs) || { LS_ERR="the cgroup of $unit.scope cannot be read (${LS_CG:-no ControlGroup}): nothing moved, nothing stopped"; ls_log "$unit.scope: $LS_ERR"; return 1; }
    # a CLAUDE in the scope (comm `claude`, or a version number as some installs show) is never moved: it may be the
    # lead on a session id the record does not name yet (a --fresh start before its hook ran). Not a dead scope.
    while read -r p u c; do
        if [[ "$c" =~ ^(claude|[0-9]+\.[0-9]+\.[0-9]+)$ ]]; then
            LS_ERR="a Claude runs in $unit.scope ($p($c, uid $u)): it may be the lead on an id the record does not name, so nothing is moved or stopped"
            ls_log "$LS_ERR"; return 1
        fi
    done <<< "$procs"
    ls_log "$unit.scope dead (load ${LS_LOAD:-?}, active ${LS_ACTIVE:-?}, cgroup $LS_CG): holds $(lead_scope_list)"
    while read -r p u c; do
        [ -n "$p" ] || continue
        lead_scope_move "$p" "$u" "$c" || { LS_ERR="$LS_ERR; scope not stopped"; LS_ERR=${LS_ERR#; }; return 1; }
        moved="$moved $p($c)"
    done <<< "$procs"
    # read again RIGHT BEFORE the stop: a stop with anything inside would end it
    left=$(lead_scope_procs) || { LS_ERR="the cgroup of $unit.scope cannot be read after the moves: scope not stopped"; ls_log "$LS_ERR"; return 1; }
    if [ -n "$left" ]; then
        LS_ERR="$unit.scope still holds $(lead_scope_list) after the moves: scope not stopped"; ls_log "$LS_ERR"; return 1
    fi
    if ! systemctl --user stop "$unit.scope" 2>/dev/null; then
        LS_ERR="$unit.scope is empty but systemctl --user stop failed"; ls_log "$LS_ERR"; return 1
    fi
    ls_log "stop $unit.scope (empty): ok"
    # a failed scope stays loaded after a stop: reset-failed unloads it (it ends nothing; the cgroup was read empty)
    if lead_scope_held "$unit" && [ "$LS_ACTIVE" != active ]; then
        systemctl --user reset-failed "$unit.scope" 2>/dev/null && ls_log "reset-failed $unit.scope (empty, ${LS_ACTIVE:-?}): ok"
    fi
    if lead_scope_held "$unit"; then
        LS_ERR="$unit.scope was stopped but is still held (load ${LS_LOAD:-?}, active ${LS_ACTIVE:-?})"; ls_log "$LS_ERR"; return 1
    fi
    LS_DONE="moved${moved:- nothing} out of $unit.scope, then stopped it (log $LS_LOG)"
    return 0
}
