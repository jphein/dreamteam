#!/usr/bin/env bash
# dreamteam — the CLIENT side of the fleet share (sync replacement, phase 1; server = ubox0-kit fleet-share).
#
#   sudo scripts/fleet-mount.sh install     write the two systemd units, enable the automount (idempotent)
#   scripts/fleet-mount.sh check            read only: units as shipped? automount active? rc 1 on drift
#   sudo scripts/fleet-mount.sh uninstall   stop and disable both units, then remove exactly the files written here
#                                           (a step that does not work leaves the files and exits 3);
#                                           the mount point directory and the package stay
#   scripts/fleet-mount.sh scratch-ignore   AS THE LANE USER (root is refused): for every ~/Projects/<p>/scratch that
#                                           is a symlink into the share, make sure ~/Projects/.stignore has the line
#                                           `/<p>/scratch` (idempotent: only missing lines are appended). install runs
#                                           it as the invoking user (SUDO_USER).
#   scripts/fleet-mount.sh scratch-check    CHECK scratch-ignore[-<host>]: ok when every such scratch has its line,
#                                           fail naming each one that has not (rc 1). Read only.
#
# ONE TRANSPORT FOR SCRATCH (Flow row 1777a3e4, Sen 12-22 08:2x). A project's scratch that lives on the share
# (`~/Projects/<p>/scratch -> <mount point>/scratch/<p>`) reaches a lane host over NFS and NEVER through Syncthing:
# ~/Projects is a Syncthing folder, and a symlink in it that Syncthing does not ignore is retried on every pull
# ("traverses symlink"; on a lane host 12-22 05:00-05:15: about 7k syslog lines a minute, 23 GB, / full). So each such
# scratch has its `/<p>/scratch` line in that host's ~/Projects/.stignore (a per-host file Syncthing never syncs),
# written by scratch-ignore and checked by scratch-check. Not a bind mount: a bind of the share into the folder
# would give the same files two transports (Syncthing and NFS), turn a soft-NFS error into an error storm in the
# Syncthing log, pin the automount (it could never go idle), and leave ESTALE handles across a server restart.
# The symlink is read with readlink and never resolved, so neither mode touches the share.
#
# What it installs: /etc/systemd/system/srv-fleet.mount and srv-fleet.automount for
#   10.0.6.11:/srv/fleet  on  /srv/fleet   (nfs4; override with FLEET_SHARE_SOURCE / FLEET_SHARE_MOUNTPOINT)
# - AUTOMOUNT, not a boot-time mount: a host that boots while the server is away boots normally, and the share is
#   mounted at first use and released after 10 idle minutes.
# - `soft,timeo=50,retrans=3`: when the server is away the client gives up after a bounded number of RPC retries
#   and the read or write gets an ERROR; with a hard mount every lane touching its scratch would hang until the
#   server returned. How long "bounded" is in seconds has not been measured here (it depends on the kernel's
#   backoff and on how many RPCs an operation needs); `TimeoutSec=30` bounds only the mount itself. The price: a write in flight during an
#   outage can be lost and the writer is told so. That is the right trade for scratch and reports, and the reason
#   nothing that must not lose a write (databases, git dirs) belongs on the share.
# - `nosuid,nodev,noexec`: every client can write here, so nothing on the share may gain privilege or be executed
#   directly; a script kept in scratch is run through its interpreter (`bash x.sh`, `python3 x.py`). The export
#   is sec=sys behind an address fence on the server (ubox0-kit); there is no Kerberos in this homelab.
# - A repaired or changed unit does NOT change a share that is already mounted: `check` compares the unit FILES,
#   and install says so when it rewrote a unit while the mount was active. The new options apply at the next mount.
# - It never installs a package: without mount.nfs4 it stops and names the apt line (apt is a visible, separate step).
# - It never writes over, stops, disables or removes a unit file it did not write (first line = its own header):
#   install and uninstall both check the two paths BEFORE any change and stop with exit 3 on a foreign file.
# - One run at a time (flock in the unit dir). A unit path that was absent is published with a hard link, which
#   never replaces: a file another administrator creates there mid-run survives and the run stops. Replacing or
#   removing one of OUR OWN files is check-then-act; another root process editing the same two unit files at the
#   same moment, outside this script, is outside what it guards against.
# Seams for the tests: FLEET_MOUNT_ROOT (a fake /), FLEET_MOUNT_SYSTEMCTL and FLEET_MOUNT_ESCAPE (stubs),
# FLEET_MOUNT_SKIP_ROOT=1.
# Exit: 0 ok · 1 drift (check) · 2 precondition (not root, no nfs client, bad argument) · 3 a step did not work.
set -uo pipefail
MODE="${1:-}"
USAGE="usage: fleet-mount.sh install|check|uninstall|scratch-ignore|scratch-check"
case "$MODE" in install|check|uninstall|scratch-ignore|scratch-check) ;; *) echo "$USAGE" >&2; exit 2 ;; esac
[ "$#" -eq 1 ] || { echo "$USAGE" >&2; exit 2; }

ROOT="${FLEET_MOUNT_ROOT:-}"
SRC="${FLEET_SHARE_SOURCE:-10.0.6.11:/srv/fleet}"
MP="${FLEET_SHARE_MOUNTPOINT:-/srv/fleet}"
SC="${FLEET_MOUNT_SYSTEMCTL:-systemctl}"
# the values go into unit files: one plain token each, nothing a unit parser could read as a second directive
case "$SRC" in *[!A-Za-z0-9._:/-]*|"") echo "fleet-mount: source has characters outside [A-Za-z0-9._:/-]" >&2; exit 2 ;; esac
case "$MP" in /*) ;; *) echo "fleet-mount: the mount point must be absolute" >&2; exit 2 ;; esac
case "$MP" in *[!A-Za-z0-9._/-]*|*/../*|*/..|*//*|*/./*|*/.|*/) echo "fleet-mount: the mount point must be a plain absolute path (no ., .., // or trailing /)" >&2; exit 2 ;; esac
# The unit NAME must be systemd's own escaping of the path (a hyphen in the path becomes \x2d): never guess it.
unit="$("${FLEET_MOUNT_ESCAPE:-systemd-escape}" --path "$MP" 2>/dev/null)" || unit=""
[ -n "$unit" ] || { echo "fleet-mount: systemd-escape could not name the unit for $MP" >&2; exit 2; }
[ "$unit" != - ] || { echo "fleet-mount: $MP is the root mount; refusing" >&2; exit 2; }   # -.mount is the root filesystem's unit
UDIR="$ROOT/etc/systemd/system"
MOUNT_U="$UDIR/$unit.mount"; AUTO_U="$UDIR/$unit.automount"

mount_text() {
  cat <<EOF
$HEADER
[Unit]
Description=Fleet share (shared scratch and state for lane hosts) from $SRC
After=network-online.target
Wants=network-online.target

[Mount]
What=$SRC
Where=$MP
Type=nfs4
Options=rw,soft,timeo=50,retrans=3,noatime,nosuid,nodev,noexec,_netdev
TimeoutSec=30
EOF
}
auto_text() {
  cat <<EOF
$HEADER
[Unit]
Description=Automount the fleet share at $MP on first use

[Automount]
Where=$MP
TimeoutIdleSec=600

[Install]
WantedBy=multi-user.target
EOF
}
# same <text> <file>: byte for byte (a command substitution would drop trailing newlines and hide appended lines)
same() { [ -f "$2" ] && [ ! -L "$2" ] && cmp -s <(printf '%s\n' "$1") "$2"; }
HEADER='# written by dreamteam scripts/fleet-mount.sh (sync replacement, phase 1); remove with: fleet-mount.sh uninstall'
# a regular file whose WHOLE first line is the line this script writes (a longer or shorter first line is foreign)
ours() { local first; [ -f "$1" ] && [ ! -L "$1" ] && IFS= read -r first < "$1" 2>/dev/null && [ "$first" = "$HEADER" ]; }
foreign() {   # 0 when either unit path holds something this script did not write (a file, a symlink, a directory)
  local f bad=1
  for f in "$MOUNT_U" "$AUTO_U"; do
    if { [ -e "$f" ] || [ -L "$f" ]; } && ! ours "$f"; then echo "fleet-mount: $f exists and was not written by this script" >&2; bad=0; fi
  done
  return "$bad"
}
lock() {   # one install/uninstall at a time on this host; the lock file lives in the root-owned unit dir
  local lf="$UDIR/.fleet-mount.lock"
  # never open THROUGH something: a symlink here (even a dangling one) would make root create or append its target
  if [ -L "$lf" ] || { [ -e "$lf" ] && [ ! -f "$lf" ]; }; then echo "fleet-mount: $lf is a symlink or not a regular file; nothing changed" >&2; exit 3; fi
  exec 8>> "$lf" || { echo "fleet-mount: cannot open the lock in $UDIR" >&2; exit 3; }
  flock -n 8 || { echo "fleet-mount: another fleet-mount run holds the lock; nothing changed" >&2; exit 3; }
}
# ── scratch on the share: the ignore lines (scratch-ignore, scratch-check) ──────────────────────────────────────
SELF="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/$(basename "${BASH_SOURCE[0]}")"
PROJ="${FLEET_MOUNT_PROJECTS:-$HOME/Projects}"
IGN="$PROJ/.stignore"
IGN_HEAD='// fleet-mount.sh scratch-ignore: scratch on the fleet share reaches this host over NFS only, never through Syncthing'
share_scratch() {   # one line per <p> whose scratch is a symlink into $MP: "ok <p>" or "bad <p>" (a name we cannot write)
  local d p t
  for d in "$PROJ"/*/; do
    p=$(basename -- "$d")
    [ -L "$PROJ/$p/scratch" ] || continue
    t=$(readlink -- "$PROJ/$p/scratch") || continue
    # a relative link is made absolute LEXICALLY (-s: no symlink is expanded, -m: nothing needs to exist), never resolved
    case "$t" in /*) ;; *) t=$(realpath -m -s -- "$PROJ/$p/$t") || continue ;; esac
    case "$t" in "$MP"/*) ;; *) continue ;; esac
    if [[ "$p" =~ ^[A-Za-z0-9._-]+$ ]]; then echo "ok $p"; else echo "bad $p"; fi
  done
}
# Syncthing's .stignore is FIRST MATCH WINS, and a pattern on a directory covers what is under it (review r1 of the PR):
# a `!` line above /<p>/scratch that can match a file under that scratch (`!.env.example`, `!/<p>/**/x`) wins, and
# that file is pulled through the symlink again. So a scratch line counts only ABOVE the first barrier: a negated
# line (a `!` anywhere in its leading prefixes `!`, `(?i)`, `(?d)`) or an `#include` (its file may hold one).
BARRIER_AWK='function barrier(l,   pre, neg) { if (l ~ /^#include/) return 1; pre = l; neg = 0
  while (match(pre, /^(!|\(\?i\)|\(\?d\))/)) { if (substr(pre, 1, 1) == "!") neg = 1; pre = substr(pre, RLENGTH + 1) }
  return neg }'
has_line() {   # /<p>/scratch, bare or with the (?d) prefix, trailing blanks ignored, ABOVE the first barrier
  [ -f "$IGN" ] && awk -v w="/$1/scratch" "$BARRIER_AWK"'
    { l = $0; sub(/[ \t\r]+$/, "", l); if (barrier(l)) exit; m = l; sub(/^\(\?d\)/, "", m); if (m == w) { f = 1; exit } }
    END { exit !f }' "$IGN"
}
first_barrier() {   # the line number of the first barrier, or 0
  [ -f "$IGN" ] || { echo 0; return; }
  awk "$BARRIER_AWK"'{ l = $0; sub(/[ \t\r]+$/, "", l); if (barrier(l)) { print NR; f = 1; exit } } END { if (!f) print 0 }' "$IGN"
}
need_root() {
  [ "${FLEET_MOUNT_SKIP_ROOT:-0}" = 1 ] || [ "$(id -u)" = 0 ] || { echo "fleet-mount: $MODE needs root (sudo)" >&2; exit 2; }
}

case "$MODE" in
  scratch-ignore)
    if [ "${FLEET_MOUNT_SKIP_ROOT:-0}" != 1 ] && [ "${FLEET_MOUNT_UID:-$(id -u)}" = 0 ]; then
      echo "fleet-mount: scratch-ignore runs as the lane user, not root (the .stignore is theirs)" >&2; exit 2
    fi
    if [ -L "$IGN" ] || { [ -e "$IGN" ] && [ ! -f "$IGN" ]; }; then echo "fleet-mount: $IGN is a symlink or not a regular file; nothing changed" >&2; exit 3; fi
    # one run at a time (install and a hand run): the lock and the temp files live outside ~/Projects (Syncthing walks it)
    TMPD="${FLEET_MOUNT_TMPDIR:-${XDG_RUNTIME_DIR:-$HOME/.cache}}"
    LOCKF="${FLEET_MOUNT_SCRATCH_LOCK:-$TMPD/fleet-mount-scratch.lock}"
    mkdir -p -- "$TMPD" "$(dirname -- "$LOCKF")" 2>/dev/null
    exec 7>> "$LOCKF" || { echo "fleet-mount: cannot open the lock $LOCKF; nothing changed" >&2; exit 3; }
    flock -w "${FLEET_MOUNT_LOCK_WAIT:-30}" 7 || { echo "fleet-mount: another scratch-ignore run holds the lock $LOCKF; nothing changed" >&2; exit 3; }
    add=(); n=0
    while read -r k p; do
      [ -n "$p" ] || continue
      if [ "$k" = bad ]; then echo "fleet-mount: $PROJ/$p/scratch links into the share but its name has characters outside [A-Za-z0-9._-]: no line written; rename it" >&2; continue; fi
      n=$((n + 1)); has_line "$p" || add+=("/$p/scratch")
    done < <(share_scratch)
    [ "${#add[@]}" -gt 0 ] || { echo "ok    $n share-backed scratch dir(s), each already has its line in $IGN (above every ! and #include line)"; exit 0; }
    # The new lines go ABOVE the first barrier (see has_line), or at the end when there is none. The new text is built
    # in a temp file OUTSIDE ~/Projects, then written over the file in place: its inode, owner and mode stay. That write
    # truncates first (review r2): so a full copy of the file is kept OUTSIDE ~/Projects before it, and a write that
    # fails (ENOSPC above all: a full disk is what this guards against) is answered by writing the copy back (the
    # truncate freed its blocks); the copy and the new text are then kept and named, never deleted.
    nt=$(mktemp "$TMPD/fleet-mount-stignore.XXXXXX") || { echo "fleet-mount: no temp file in $TMPD; nothing changed" >&2; exit 3; }
    fb=$(first_barrier)
    {
      if [ "$fb" -gt 0 ]; then head -n "$((fb - 1))" -- "$IGN"
      elif [ -s "$IGN" ]; then cat -- "$IGN"; [ -n "$(tail -c 1 -- "$IGN")" ] && printf '\n'; fi
      grep -qxF -- "$IGN_HEAD" "$IGN" 2>/dev/null || printf '%s\n' "$IGN_HEAD"
      printf '%s\n' "${add[@]}"
      if [ "$fb" -gt 0 ]; then tail -n "+$fb" -- "$IGN"; fi
    } > "$nt" || { rm -f -- "$nt"; echo "fleet-mount: could not build the new text in $TMPD; nothing changed" >&2; exit 3; }
    bk=""
    if [ -e "$IGN" ]; then
      bk=$(mktemp "$TMPD/fleet-mount-stignore-backup.XXXXXX") && cp -p -- "$IGN" "$bk" \
        || { rm -f -- "$nt" "${bk:-}"; echo "fleet-mount: could not keep a copy of $IGN in $TMPD; nothing changed" >&2; exit 3; }
    fi
    if ! ${FLEET_MOUNT_WRITE:-cat} -- "$nt" > "$IGN"; then
      if [ -n "$bk" ] && cat -- "$bk" > "$IGN"; then
        echo "fleet-mount: could not write $IGN; it is put back as it was (copy kept: $bk; the new text: $nt)" >&2
      else
        echo "fleet-mount: could not write $IGN, and could not put it back: restore it from $bk (the new text: $nt)" >&2
      fi
      exit 3
    fi
    rm -f -- "$nt" "${bk:-}"
    for l in "${add[@]}"; do echo "added $l to $IGN"; done
    echo "Syncthing reads the new lines at its next scan of the folder"
    exit 0
    ;;
  scratch-check)
    . "$(dirname "$SELF")/lib/check-line.sh"
    NAME=$(check_name scratch-ignore); n=0; miss=()
    while read -r k p; do
      [ -n "$p" ] || continue
      n=$((n + 1))
      if [ "$k" = bad ] || ! has_line "$p"; then miss+=("/$p/scratch"); fi
    done < <(share_scratch)
    if [ "$n" = 0 ]; then check_line "$NAME" ok "no scratch here links into the share ($MP)" "daily, owner Sen"; exit $?; fi
    if [ "${#miss[@]}" = 0 ]; then check_line "$NAME" ok "$n share-backed scratch dirs, each has its ignore line here (above every ! and #include line)" "daily, owner Sen"; exit $?; fi
    m=$(printf '%s, ' "${miss[@]}"); m=${m%, }
    check_line "$NAME" fail "${#miss[@]} of $n share-backed scratch dirs have no ignore line here above every ! and #include line: $m" "fleet-mount.sh scratch-ignore as the lane user, owner Sen"
    exit 1
    ;;
  check)
    drift=0
    same "$(mount_text)" "$MOUNT_U" && echo "ok    $MOUNT_U" || { echo "DRIFT $MOUNT_U (absent or not as shipped)"; drift=1; }
    same "$(auto_text)" "$AUTO_U" && echo "ok    $AUTO_U" || { echo "DRIFT $AUTO_U (absent or not as shipped)"; drift=1; }
    en=$("$SC" is-enabled "$unit.automount" 2>/dev/null); ac=$("$SC" is-active "$unit.automount" 2>/dev/null)
    [ "$en" = enabled ] && [ "$ac" = active ] && echo "ok    $unit.automount enabled and active" \
      || { echo "DRIFT $unit.automount is ${en:-unknown} / ${ac:-unknown}"; drift=1; }
    exit "$drift"
    ;;
  install)
    need_root
    command -v mount.nfs4 >/dev/null 2>&1 || [ -x "$ROOT/sbin/mount.nfs4" ] || [ -x "$ROOT/usr/sbin/mount.nfs4" ] \
      || { echo "fleet-mount: no NFS client on this host; first: sudo apt-get install -y nfs-common" >&2; exit 2; }
    mkdir -p "$UDIR" "$ROOT$MP" || exit 3
    lock
    # Preflight BOTH paths before changing either: only an absent path or a file we wrote may be (re)written.
    ! foreign || { echo "fleet-mount: nothing changed" >&2; exit 3; }
    rewrote=0
    for pair in "mount:$MOUNT_U" "auto:$AUTO_U"; do
      kind="${pair%%:*}"; dst="${pair#*:}"
      text="$([ "$kind" = mount ] && mount_text || auto_text)"
      if same "$text" "$dst"; then echo "ok    $dst"; continue; fi
      tmp="$(mktemp "$UDIR/.fleet-mount.XXXXXX")" && printf '%s\n' "$text" > "$tmp" && chmod 644 "$tmp" \
        || { rm -f -- "${tmp:-}"; echo "fleet-mount: could not write a temp file in $UDIR" >&2; exit 3; }
      if ours "$dst"; then
        mv -T -f -- "$tmp" "$dst" || { rm -f -- "$tmp"; echo "fleet-mount: could not replace $dst" >&2; exit 3; }
      else   # absent at preflight: a hard link never replaces, so a file that appeared since then survives
        ln -T -- "$tmp" "$dst" 2>/dev/null || { rm -f -- "$tmp"; echo "fleet-mount: $dst appeared during the install; nothing written there" >&2; exit 3; }
        rm -f -- "$tmp"
      fi
      echo "wrote $dst"; rewrote=1
    done
    # Reload on EVERY install: a reload that did not work last time must not leave stale definitions to be enabled.
    "$SC" daemon-reload || { echo "fleet-mount: daemon-reload did not work; nothing enabled" >&2; exit 3; }
    "$SC" enable --now "$unit.automount" >/dev/null 2>&1 || { echo "fleet-mount: could not enable $unit.automount" >&2; exit 3; }
    echo "enabled $unit.automount (the share mounts at first use of $MP)"
    # the ignore lines for scratch on the share, written AS the invoking user (their file; a root write would change
    # nothing about ownership on append, but root must not decide what the user's Syncthing folder holds by itself)
    if [ -n "${SUDO_USER:-}" ] && [ "$SUDO_USER" != root ]; then
      # runuser keeps root's environment (HOME, XDG_RUNTIME_DIR=/run/user/0 under some sudo setups): the projects dir,
      # the lock and the temp dir are therefore passed explicitly, all under the user's own home (review r2, 3)
      uhome="${FLEET_MOUNT_USER_HOME:-$(getent passwd "$SUDO_USER" | cut -d: -f6)}"
      if [ -n "$uhome" ]; then
        uproj="${FLEET_MOUNT_PROJECTS:-$uhome/Projects}"
        # shellcheck disable=SC2086
        ${FLEET_MOUNT_AS_USER:-runuser -u} "$SUDO_USER" -- env FLEET_SHARE_MOUNTPOINT="$MP" FLEET_MOUNT_PROJECTS="$uproj" \
          FLEET_MOUNT_TMPDIR="$uhome/.cache" FLEET_MOUNT_SCRATCH_LOCK="$uhome/.cache/fleet-mount-scratch.lock" bash "$SELF" scratch-ignore \
          || echo "fleet-mount: scratch-ignore as $SUDO_USER did not work; run 'fleet-mount.sh scratch-ignore' as $SUDO_USER" >&2
      else
        echo "scratch-ignore not run: no home directory for $SUDO_USER (getent); run 'fleet-mount.sh scratch-ignore' as that user"
      fi
    else
      echo "scratch-ignore not run: no invoking user (SUDO_USER); run 'fleet-mount.sh scratch-ignore' as the lane user"
    fi
    # A share that is mounted RIGHT NOW keeps the options it was mounted with: rewritten units apply at the next
    # mount. Say so; never remount under a lane that may be writing.
    if [ "$rewrote" = 1 ] && [ "$("$SC" is-active "$unit.mount" 2>/dev/null)" = active ]; then
      echo "note: $MP is mounted now and keeps its earlier options; the rewritten units apply at the next mount"
      echo "      (once the share has been unmounted and mounted again: it unmounts itself after 10 idle minutes)"
    fi
    ;;
  uninstall)
    need_root
    [ -d "$UDIR" ] || { echo "nothing installed by this script; nothing changed"; exit 0; }
    lock
    # Ownership first: a unit this script did not write is not stopped, disabled or removed.
    ! foreign || { echo "fleet-mount: nothing changed" >&2; exit 3; }
    if ! ours "$MOUNT_U" && ! ours "$AUTO_U"; then
      # still reload: an earlier uninstall may have removed the files and then seen its reload not work
      "$SC" daemon-reload || { echo "fleet-mount: daemon-reload did not work" >&2; exit 3; }
      echo "nothing installed by this script; reloaded"; exit 0
    fi
    failed=0
    step() { "$SC" "$@" >/dev/null 2>&1 || { echo "fleet-mount: 'systemctl $*' did not work" >&2; failed=1; }; }
    ours "$AUTO_U" && step disable --now "$unit.automount"
    if ours "$MOUNT_U"; then step stop "$unit.mount"; step disable "$unit.mount"; fi
    # a definition is removed only when its unit was stopped: a running unit without a file cannot be stopped later
    [ "$failed" = 0 ] || { echo "fleet-mount: units left in place; fix the step above and run uninstall again" >&2; exit 3; }
    for f in "$AUTO_U" "$MOUNT_U"; do
      ours "$f" || continue
      rm -f -- "$f" && [ ! -e "$f" ] && echo "removed $f" || { echo "fleet-mount: could not remove $f" >&2; failed=1; }
    done
    "$SC" daemon-reload || failed=1
    [ "$failed" = 0 ] || exit 3
    echo "uninstalled; $MP and the nfs client package are left in place"
    ;;
esac
