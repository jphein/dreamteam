# shellcheck shell=bash
# ssh-mux.sh: ONE ssh login per run (Flow row fca5321c). Sourced by transcripts-push.sh. Ported from the plan-feed-sync
# library of jphein/ubox0 (scripts/plan-move/ssh-mux.sh, ubox0#257) WITHOUT its plan-box-ssh shared-master branch,
# which does not apply here.
#
# Why: a transcripts-push pass logged in to its destination host once per rsync batch plus once per at_dest call:
# 34 logins a pass, 1,790 a day from serialhub (278 from katana), each one a sshd, logind and session-scope journal
# burst on the destination.
#
# Contract: the caller sets SSH (the ssh binary), BOX (the host), MUX_SLEEP_S (how long the master's remote command
# sleeps) and, optionally, MUX_NS (the namespace dir name) and MUX_STALE_MIN, then calls `mux_open <base dir>`. On
# success it returns 0 and sets MUX (ssh options, an array) and MUXE (the same as a string with a leading space, for
# rsync -e). On any failure it returns 1 with MUX empty and MUXE "", so every call runs exactly as it did before.
#   - The socket lives in a private per-run directory (mktemp under <base>/<MUX_NS>/): no other run shares or closes
#     it. The path is held to [A-Za-z0-9/._-] and 80 chars: rsync parses quotes and spaces in -e, and Unix sockets
#     have a path limit.
#   - The master is opened explicitly (ControlMaster=yes, -f) with ControlPersist=no and the remote command
#     `sleep $MUX_SLEEP_S`, which the caller sets PAST the run's own deadline (the unit's TimeoutStartSec): the master
#     stays up for the whole run with no idle expiry, and one a killed run leaves behind still ends by itself;
#     ServerAlive ends it within ~60 s on a dead link.
#   - Sharing is switched on only after `-O check` answers. Clients use ControlMaster=no, so if the master dies
#     mid-run each call opens its own connection, as before.
#   - Every control exchange (-O check, -O exit) and the open run under timeout: a wedged master that accepts the
#     socket but never answers cannot hang the run or its EXIT trap.
#   - mux_close (the caller's EXIT trap) closes the master and removes the directory. A SIGKILLed run cannot run its
#     trap, so mux_open first reclaims old run dirs, but ONLY inside its own namespace <base>/<MUX_NS>/ (a 0700 dir
#     this library creates and owns; a symlink, a foreign owner or any mode but 0700 there means no mux at all),
#     only entries named run.* that are directories of this user, and only when older than MUX_STALE_MIN minutes
#     (the caller sets it past the master's own sleep, so the master of a reclaimed dir is gone). The base itself and
#     anything else in it are never touched.
MUX=(); MUXE=""; MUX_DIR=""
mux_ctl() {   # mux_ctl check|exit
  "${MUX_TIMEOUT:-timeout}" -k 2 "${MUX_CTL_SECS:-10}" "$SSH" -o BatchMode=yes -o "ControlPath=$MUX_DIR/m" -O "$1" "$BOX" \
    < /dev/null > /dev/null 2>&1
}
mux_close() {
  [ -n "$MUX_DIR" ] || return 0
  mux_ctl exit || true
  rm -rf -- "$MUX_DIR"; MUX_DIR=""; MUX=(); MUXE=""
}
mux_open() {
  local base=${1:-${XDG_RUNTIME_DIR:-$HOME/.cache}} ns
  MUX=(); MUXE=""; MUX_DIR=""
  ns="$base/${MUX_NS:-dreamteam-ssh-mux}"
  [ -d "$base" ] || mkdir -p -- "$base" 2>/dev/null || return 1
  [ -e "$ns" ] || [ -L "$ns" ] || mkdir -m 700 -- "$ns" 2>/dev/null || return 1
  [ -d "$ns" ] && [ ! -L "$ns" ] && [ -O "$ns" ] && [ "$(stat -c %a -- "$ns" 2>/dev/null)" = 700 ] || return 1
  find "$ns" -mindepth 1 -maxdepth 1 -type d -name 'run.*' -user "$(id -u)" -mmin +"${MUX_STALE_MIN:-50}" -exec rm -rf -- {} + 2>/dev/null || true
  MUX_DIR=$(mktemp -d "$ns/run.XXXXXX" 2>/dev/null) || { MUX_DIR=""; return 1; }
  # no master has been opened yet, so a path that fails the guard needs no -O exit: just drop the dir
  if ! [[ "$MUX_DIR/m" =~ ^[A-Za-z0-9/._-]+$ ]] || [ "${#MUX_DIR}" -gt 80 ]; then
    rm -rf -- "$MUX_DIR"; MUX_DIR=""; return 1
  fi
  if "${MUX_TIMEOUT:-timeout}" -k 2 30 "$SSH" -o BatchMode=yes -o ConnectTimeout=10 -o ControlMaster=yes \
          -o ControlPersist=no -o ServerAliveInterval=15 -o ServerAliveCountMax=4 -o "ControlPath=$MUX_DIR/m" \
          -f -- "$BOX" sleep "${MUX_SLEEP_S:?}" < /dev/null > /dev/null 2>&1 \
     && mux_ctl check; then
    MUX=(-o ControlMaster=no -o "ControlPath=$MUX_DIR/m"); MUXE=" -o ControlMaster=no -o ControlPath=$MUX_DIR/m"
    return 0
  fi
  mux_close; return 1
}
