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
#   - The socket lives in a private per-run directory under a SHORT root, so its length no longer depends on the
#     base (Flow 923f96dd: a base under a per-job mktemp TMPDIR passed 80 chars and no run got a master):
#       <parent>/dtmux-<uid>/<24 hex of sha256 of "<base>/<MUX_NS>">/run.XXXXXX/m
#     The parent is MUX_ROOT if set, else XDG_RUNTIME_DIR when the run dir under it fits 80 chars and it is trusted,
#     else /tmp; it must
#     pass mux_trusted. dtmux-<uid> and the namespace are 0700 dirs this library creates and owns (a symlink, a foreign
#     owner or any other mode = no mux). The base still names the namespace (96 bits of the hash of <base>/<MUX_NS>:
#     two bases share a namespace only through a sha256 collision on those bits), and is still required to be trusted
#     and of [A-Za-z0-9/._-], as before. Each run makes its own run dir (mktemp). The run dir is held to [A-Za-z0-9/._-]
#     and 80 chars, checked BEFORE it is made: rsync parses quotes and spaces in -e, and Unix sockets have a path limit.
#   - The master is opened explicitly (ControlMaster=yes, -f) with ControlPersist=no and the remote command
#     `sleep $MUX_SLEEP_S`, which the caller sets PAST the run's own deadline (the unit's TimeoutStartSec): the master
#     stays up for the whole run with no idle expiry, and one a killed run leaves behind still ends by itself;
#     ServerAlive ends it within ~60 s on a dead link.
#   - Sharing is switched on only after `-O check` answers. Clients use ControlMaster=no, so if the master dies
#     mid-run each call opens its own connection, as before.
#   - Every control exchange (-O check, -O exit) and the open run under timeout: a wedged master that accepts the
#     socket but never answers cannot hang the run or its EXIT trap.
#     That bounds the CONTROL calls only. An ordinary client riding a master that answered -O check and then wedges is
#     not covered by ConnectTimeout: the CALLER bounds every client (transcripts-push.sh `rssh`: outer timeout, one
#     retry without MUX, MUX dropped; rsync: its own --timeout, one retry without MUXE).
#   - The base must be a trusted path (mux_trusted: its own realpath, every ancestor ours or root's and not writable by
#     others, except a sticky root-owned dir) or there is no mux at all. The namespace's device+inode is read after the
#     check and compared again after mktemp, with the base re-checked and the new dir confirmed inside the namespace:
#     a swap in between means there is no mux, and the dir just made is removed only with rmdir, which takes an EMPTY
#     dir and never recurses (xreview r1 finding 2: a recursive remove would resolve its path through the replaced
#     component and could delete a same-named dir elsewhere, contents and all). With a trusted parent chain only this
#     user or root could swap anything, so this is a second line.
#   - Threat model: other users are kept out (the trusted parent chain, the 0700 dirs of this user). A hostile process
#     running as THIS user is not defended against: it can already edit ~/.ssh/config or the caller itself, and it can
#     race any path check here (r1 findings 1 and 3). The checks above guard against accidents and other users.
#   - mux_close (the caller's EXIT trap) closes the master and removes the directory. A SIGKILLed run cannot run its
#     trap, so mux_open first reclaims old run dirs, but ONLY inside its own namespace (the hashed dir under the short
#     root: a 0700 dir this library creates and owns; a symlink, a foreign owner or any mode but 0700 means no mux),
#     only entries named run.* that are directories of this user, and only when older than MUX_STALE_MIN minutes
#     (the caller sets it past the master's own sleep, so the master of a reclaimed dir is gone). The base, the short
#     root's other namespaces and anything else are never touched.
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
mux_seam_after_verify() { :; }   # a test seam only: tests/test-transcripts-push-mux.sh redefines it to race the check
mux_seam_after_mktemp() { :; }   # a test seam only: the same suite redefines it to swap the namespace after mktemp
# mux_trusted <abs path>: the path is its own realpath (no symlink component), and every component up to / is a
# directory owned by this user or root that nobody else can write to; a group/other-writable one passes only when it
# is sticky AND root's (like /tmp), where nobody can rename an entry that is not theirs. Else the base is not trusted.
# (ACLs are not read: a base on a filesystem with ACL grants to others is outside the claim.)
mux_trusted() {
  local p=$1 d o m me; me=$(id -u)
  case "$p" in /*) ;; *) return 1 ;; esac
  [ "$(realpath -e -- "$p" 2>/dev/null)" = "$p" ] || return 1
  d=$p
  while :; do
    [ -d "$d" ] || return 1
    read -r o m < <(stat -c '%u %a' -- "$d" 2>/dev/null) || return 1
    [ "$o" = "$me" ] || [ "$o" = 0 ] || return 1
    if [ $(( 8#$m & 8#022 )) -ne 0 ]; then { [ $(( 8#$m & 8#1000 )) -ne 0 ] && [ "$o" = 0 ]; } || return 1; fi
    [ "$d" = / ] && break
    d=$(dirname -- "$d")
  done
  return 0
}
# mux_private <dir>: a directory itself (not a symlink), owned by this user, mode exactly 0700
mux_private() { [ -d "$1" ] && [ ! -L "$1" ] && [ -O "$1" ] && [ "$(stat -c %a -- "$1" 2>/dev/null)" = 700 ]; }
# mux_root_parent: where the short root lives; its length is what bounds the socket path, never the base's
mux_root_parent() {
  if [ -n "${MUX_ROOT:-}" ]; then printf '%s' "$MUX_ROOT"; return 0; fi
  # <xdg>/dtmux-<uid>/<24 hex>/run.XXXXXX must fit 80 chars: 7 + uid + 1 + 24 + 11 past the parent
  if [ -n "${XDG_RUNTIME_DIR:-}" ] && [ $(( ${#XDG_RUNTIME_DIR} + $(id -u | wc -c) - 1 + 43 )) -le 80 ] \
     && mux_trusted "$XDG_RUNTIME_DIR"; then
    printf '%s' "$XDG_RUNTIME_DIR"; return 0
  fi
  printf '/tmp'
}
mux_open() {
  local base=${1:-${XDG_RUNTIME_DIR:-$HOME/.cache}} ns id1 rd par sr h
  MUX=(); MUXE=""; MUX_DIR=""
  [[ "$base" =~ ^[A-Za-z0-9/._-]+$ ]] || return 1   # as before: a base rsync's -e could not carry is refused
  [ -d "$base" ] || mkdir -p -- "$base" 2>/dev/null || return 1
  mux_trusted "$base" || return 1
  par=$(mux_root_parent) && mux_trusted "$par" || return 1
  sr="$par/dtmux-$(id -u)"
  [ -e "$sr" ] || [ -L "$sr" ] || mkdir -m 700 -- "$sr" 2>/dev/null || return 1
  mux_private "$sr" || return 1
  h=$(printf '%s' "$base/${MUX_NS:-dreamteam-ssh-mux}" | sha256sum 2>/dev/null) && h=${h:0:24} && [[ "$h" =~ ^[0-9a-f]{24}$ ]] || return 1
  ns="$sr/$h"
  # the run dir will be "$ns/run.XXXXXX": its charset and length are checked here, before anything is made
  [[ "$ns/run.XXXXXX/m" =~ ^[A-Za-z0-9/._-]+$ ]] && [ $(( ${#ns} + 11 )) -le 80 ] || return 1
  [ -e "$ns" ] || [ -L "$ns" ] || mkdir -m 700 -- "$ns" 2>/dev/null || return 1
  [ -d "$ns" ] && [ ! -L "$ns" ] && [ -O "$ns" ] && [ "$(stat -c %a -- "$ns" 2>/dev/null)" = 700 ] || return 1
  id1=$(stat -c %d:%i -- "$ns" 2>/dev/null) && [ -n "$id1" ] || return 1
  mux_seam_after_verify
  find "$ns" -mindepth 1 -maxdepth 1 -type d -name 'run.*' -user "$(id -u)" -mmin +"${MUX_STALE_MIN:-50}" -exec rm -rf -- {} + 2>/dev/null || true
  MUX_DIR=$(mktemp -d "$ns/run.XXXXXX" 2>/dev/null) || { MUX_DIR=""; return 1; }
  mux_seam_after_mktemp
  # the same namespace (device+inode), still under a trusted base, and the new dir really is inside it: otherwise
  # something was swapped between the check and the use. Use no mux, and remove the dir just made only with rmdir:
  # its path now resolves through the replaced component, so it may name a same-named dir elsewhere, which rmdir
  # leaves alone unless it is empty (r1 finding 2)
  rd=$(realpath -e -- "$MUX_DIR" 2>/dev/null)
  if [ "$(stat -c %d:%i -- "$ns" 2>/dev/null)" != "$id1" ] || ! mux_trusted "$base" || [ "$rd" != "$ns/${MUX_DIR##*/}" ] \
     || ! mux_trusted "$par" || ! mux_private "$sr"; then
    rmdir -- "$MUX_DIR" 2>/dev/null; MUX_DIR=""; return 1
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
