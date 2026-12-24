#!/usr/bin/env bash
# dreamteam — LIVE probe, by hand, never under run.sh: CHECK srv-wt-stale refuses the base reached through a REAL bind
# mount (#642 post-merge r1, finding 1). The hermetic case in tests/test-srv-wt-stale.sh needs an unprivileged mount
# namespace, which a host with apparmor_restrict_unprivileged_userns=1 refuses, so it is skipped there; this probe is
# the proof on such a host.
#
#   SRVWT_PROBE_HOSTS="<host> …" bash tests/probe-srv-wt-stale-bind.sh
#
# What it does: a fixture base under ${TMPDIR:-/var/tmp}; then `sudo unshare -m --propagation private` starts a mount
# namespace of its own, mounts a tmpfs on an empty dir of the fixture (so the alias exists only inside the namespace),
# binds <base>/sub onto <tmpfs>/alias, and runs the CHECK as the calling user (setpriv: that user's uid, gid and
# groups) with the list file, the stderr file and the checks dir each in the alias, then a control with the list on
# the tmpfs. The namespace dies with the command. The host's mount table (target, source, type, options) is read
# before and after and the two reads must be equal: that is what it shows, not that nothing was mounted and removed
# in between (#648 r3 point 5; the private namespace is what keeps the host's table out of reach). It runs only on a
# host named in SRVWT_PROBE_HOSTS (the lane hosts; never the fleet host or a desktop).
# Round 1 of the PR's review (#648) added: a tmpfs hidden under a bind of <base>/sub laid over its parent (the visible
# mount is the bind); a base whose parent the user cannot search, with <base>/sub bound onto the checks dir; an
# overlay whose upper dir is <base>/sub; and a process whose leader holds a capability while a worker thread, with
# none, works in a candidate dir (the candidate is held). Round 2 made every overlay refused (its upper and work dirs
# cannot be tied to the base by the table): an overlay whose upper and work dirs are outside the base is refused too,
# and so is a base on an overlay with the list file in that overlay's upper tree. The host's mount table is compared
# whole (target, source, type; sorted), not counted.
# Exit 0: every assertion held · 1: one failed · 2: refused (host, sudo, tools).
set -uo pipefail
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
CHK="$HERE/scripts/srv-wt-stale-check.sh"

if [ "${1:-}" = --inner ]; then   # as root, inside the private namespace: --inner <fixture> <uid> <gid>
  d=$2 uid=$3 gid=$4
  mount -t tmpfs -o mode=0755,noswap probe-sws "$d/ns" || { echo "inner: tmpfs mount failed"; exit 1; }
  # ctl: the tmpfs itself; ctl2: a dir on the tmpfs whose place ON THE TMPFS is the base's path (another device: the
  # device is what tells them apart); over: a bind of <base>/sub with a tmpfs mounted over it (the top mount is what is
  # written: the later line of the table wins a tie)
  mkdir -p "$d/ns/alias" "$d/ns/ctl" "$d/ns$d/wt/sub" "$d/ns/over" && chown "$uid:$gid" "$d/ns/ctl" "$d/ns$d/wt/sub" || exit 1
  mount --bind "$d/wt/sub" "$d/ns/alias" || { echo "inner: bind failed"; exit 1; }
  mount --bind "$d/wt/sub" "$d/ns/over" && mount -t tmpfs -o mode=0755,noswap probe-sws-over "$d/ns/over" \
    && chown "$uid:$gid" "$d/ns/over" || { echo "inner: the over-mount failed"; exit 1; }
  # r1 point 1: a tmpfs on <ns>/hid/deep, then <base>/sub bound over <ns>/hid: the tmpfs is hidden, still in the table
  mkdir -p "$d/ns/hid/deep" && mount -t tmpfs -o mode=0777,noswap probe-sws-hid "$d/ns/hid/deep" \
    && mount --bind "$d/wt/sub" "$d/ns/hid" || { echo "inner: the hidden mount failed"; exit 1; }
  # r4 point 3: a tmpfs WITHOUT noswap (its pages can be swapped to a swap file under the base); every other tmpfs
  # here is noswap, so it is written
  mkdir -p "$d/ns/swp" && mount -t tmpfs -o mode=0777 probe-sws-swp "$d/ns/swp" || { echo "inner: the swap tmpfs failed"; exit 1; }
  # r1 point 2: the base's parent root's and 0700; <locked>/wt/sub bound onto <ns>/lalias
  chown root:root "$d/locked" && chmod 700 "$d/locked" && mkdir -p "$d/ns/lalias" \
    && mount --bind "$d/locked/wt/sub" "$d/ns/lalias" || { echo "inner: the locked bind failed"; exit 1; }
  # r1 point 3: an overlay whose upper dir is <base>/sub, and one whose upper and work dirs are outside the base;
  # r2 point 4: a base on an overlay (<ns>/ovb/wt), its upper tree (<bup>/wt/sub) reached directly
  mkdir -p "$d/ns/low" "$d/ns/ovl" "$d/ns/ovl2" "$d/ns/ovb" \
    && mount -t overlay probe-sws-ovl -o "lowerdir=$d/ns/low,upperdir=$d/wt/sub,workdir=$d/ovw" "$d/ns/ovl" \
    && mount -t overlay probe-sws-ovl2 -o "lowerdir=$d/ns/low,upperdir=$d/up2,workdir=$d/ovw2" "$d/ns/ovl2" \
    && mount -t overlay probe-sws-ovb -o "lowerdir=$d/ns/low,upperdir=$d/bup,workdir=$d/bw" "$d/ns/ovb" \
    || { echo "inner: the overlay mounts failed"; exit 1; }
  echo "inside: $(grep -F " $d/ns/alias " /proc/self/mountinfo | cut -d' ' -f3-5)"
  echo "inside: the base is $(stat -c 'dev %d ino %i' "$d/wt/sub"), the alias is $(stat -c 'dev %d ino %i' "$d/ns/alias")"
  as_user() {   # as_user [env…]: the CHECK as the calling user; prints rc and the line
    setpriv --reuid="$uid" --regid="$gid" --init-groups env -i PATH=/usr/bin:/bin HOME="$d/home" \
      DREAMTEAM_CHECKS_DIR="$d/checks" DREAMTEAM_CHECK_HOST=probe DREAMTEAM_SRVWT_BASE="$d/wt" \
      DREAMTEAM_SRVWT_PROC="$d/proc" DREAMTEAM_SRVWT_LANES="$d/lanes" DREAMTEAM_SRVWT_OWNERS="$d/owners" \
      DREAMTEAM_SRVWT_OUT="$d/list.tsv" DREAMTEAM_SRVWT_ERR="$d/err" "$@" bash "$CHK" 2>&1
    echo "rc=$?"
  }
  echo "case list:   $(as_user DREAMTEAM_SRVWT_OUT="$d/ns/alias/list.tsv" | tr '\n' ' ')"
  echo "case err:    $(as_user DREAMTEAM_SRVWT_ERR="$d/ns/alias/err" | tr '\n' ' ')"
  echo "case checks: $(as_user DREAMTEAM_CHECKS_DIR="$d/ns/alias/checks" | tr '\n' ' ')"
  echo "control:     $(as_user DREAMTEAM_SRVWT_OUT="$d/ns/ctl/list.tsv" | tr '\n' ' ')"
  echo "control2:    $(as_user DREAMTEAM_SRVWT_OUT="$d/ns$d/wt/sub/list.tsv" | tr '\n' ' ')"
  echo "control3:    $(as_user DREAMTEAM_SRVWT_OUT="$d/ns/over/list.tsv" | tr '\n' ' ')"
  echo "case swap:   $(as_user DREAMTEAM_SRVWT_OUT="$d/ns/swp/list.tsv" | tr '\n' ' ')"
  echo "case hidden: $(as_user DREAMTEAM_SRVWT_OUT="$d/ns/hid/deep/list.tsv" | tr '\n' ' ')"
  echo "case locked: $(as_user DREAMTEAM_SRVWT_BASE="$d/locked/wt" DREAMTEAM_CHECKS_DIR="$d/ns/lalias/checks" | tr '\n' ' ')"
  echo "case overlay: $(as_user DREAMTEAM_SRVWT_OUT="$d/ns/ovl/list.tsv" | tr '\n' ' ')"
  echo "case overlay2: $(as_user DREAMTEAM_SRVWT_OUT="$d/ns/ovl2/list.tsv" | tr '\n' ' ')"
  echo "inside: in the outside overlay's upper dir: $(find "$d/up2" -mindepth 1 | wc -l) entries"
  echo "case base-overlay: $(as_user DREAMTEAM_SRVWT_BASE="$d/ns/ovb/wt" DREAMTEAM_SRVWT_OUT="$d/bup/wt/sub/list.tsv" | tr '\n' ' ')"
  echo "inside: in the base overlay's upper <wt>/sub: $(find "$d/bup/wt/sub" -mindepth 1 | wc -l) entries"
  # r1 point 5: the leader keeps CAP_WAKE_ALARM (permitted), a worker thread with none works in <base>/held
  setpriv --reuid="$uid" --regid="$gid" --init-groups --inh-caps=+wake_alarm --ambient-caps=+wake_alarm \
    python3 -I "$HERE/tests/lib/probe_thread_holder.py" "$d/wt/held" "$d/thr.ready" & tp=$!
  for _ in $(seq 50); do [ -s "$d/thr.ready" ] && break; sleep 0.1; done
  ln -s "/proc/$tp" "$d/proc/$tp"
  tid=$(awk '{print $4}' "$d/thr.ready" 2>/dev/null)
  wcwd=$(readlink "/proc/$tp/task/$tid/cwd" 2>/dev/null); lcwd=$(readlink "/proc/$tp/cwd" 2>/dev/null)
  echo "inside: worker cwd $wcwd; leader cwd $lcwd; the leader's is the worker's: $([ "$wcwd" = "$lcwd" ] && echo yes || echo no)"
  echo "inside: thread holder $(cat "$d/thr.ready" 2>/dev/null | tr -d '\n'); leader CapPrm $(awk '/^CapPrm/{print $2}' "/proc/$tp/status"); leader cwd to the user: $(setpriv --reuid="$uid" --regid="$gid" --init-groups readlink "/proc/$tp/cwd" >/dev/null 2>&1 && echo readable || echo refused)"
  echo "case thread: $(as_user DREAMTEAM_SRVWT_MIN_MB=0 DREAMTEAM_SRVWT_OUT="$d/ns/ctl/thr.tsv" | tr '\n' ' ')"
  echo "inside: held listed: $(grep -q $'\theld\t' "$d/ns/ctl/thr.tsv" 2>/dev/null && echo yes || echo no); free listed: $(grep -q $'\tfree\t' "$d/ns/ctl/thr.tsv" 2>/dev/null && echo yes || echo no)"
  kill "$tp" 2>/dev/null; wait "$tp" 2>/dev/null; rm -f "$d/proc/$tp"
  echo "inside: in <base>/sub: $(find "$d/wt/sub" -mindepth 1 -not -path "$d/wt/sub/deep" | wc -l) entries"
  echo "inside: in <locked>/wt/sub: $(find "$d/locked/wt/sub" -mindepth 1 | wc -l) entries"
  umount "$d/ns/ovl" "$d/ns/ovl2" "$d/ns/ovb"; rm -rf "$d/ovw" "$d/ovw2" "$d/bw"; chown "$uid:$gid" "$d/locked"; chmod 755 "$d/locked"
  exit 0
fi

host=$(hostname)
case " ${SRVWT_PROBE_HOSTS:-} " in *" $host "*) ;; *) echo "refused: this host is not in SRVWT_PROBE_HOSTS"; exit 2 ;; esac
for t in sudo unshare setpriv findmnt; do command -v "$t" >/dev/null || { echo "refused: no $t"; exit 2; }; done
sudo -n true 2>/dev/null || { echo "refused: sudo needs a password here"; exit 2; }
d=$(mktemp -d "${TMPDIR:-/var/tmp}/probe-sws.XXXXXX") || exit 2
trap 'rm -rf "${d:?}"' EXIT
chmod 755 "$d"
mkdir -p "$d/wt/sub/deep" "$d/wt/held" "$d/wt/free" "$d/ns" "$d/proc" "$d/checks" "$d/home" "$d/locked/wt/sub" "$d/up2" "$d/ovw" "$d/ovw2" \
  "$d/bup/wt/sub" "$d/bw"
touch -d '5 days ago' "$d/wt/held" "$d/wt/free"
: > "$d/lanes"; : > "$d/owners"

# sudo's own PAM session (this script's `sudo -n true` above, or an earlier run's) mounts root's runtime dir
# (/run/user/0, and a portal on it) for some seconds: the table is taken once those are gone (up to 45 s), so the
# "before" is not a passing session's (a probe run straight after another once compared a dirty before)
for _ in $(seq 45); do findmnt -rn -o TARGET | awk '$1 == "/run/user/0" || index($1, "/run/user/0/") == 1 {f=1} END {exit !f}' || break; sleep 1; done
snap() {   # snap <file>: the host's mount table, sorted; fails when findmnt does (never compared then)
  findmnt -rn -o TARGET,SOURCE,FSTYPE,OPTIONS > "$1.raw" || return 1
  sort "$1.raw" > "$1"
}
snap "$d/mounts.before" || { echo "refused: findmnt failed (the table before)"; exit 2; }
before=$(wc -l < "$d/mounts.before")
echo "host mount table before: $before lines"
out=$(sudo -n unshare -m --propagation private bash "$0" --inner "$d" "$(id -u)" "$(id -g)" 2>&1); urc=$?
# sudo's own PAM session can mount root's runtime dir (/run/user/0, and a portal on it) for a few seconds after the
# command: the whole table (target, source, type, options; sorted) is read again each second, up to 30 s, until it
# is the same as before (a remount read-only changes the options); a count alone would pass one mount gone and another made (#648 r2). Any line that still differs is printed
# A failed read keeps the last good one (snap writes the sorted file only on success) and is never compared: `got`
# says a read succeeded, `same` is the state of the LAST attempt (#648 r4 point 6: an emptied file was diffed)
same=no; got=no
for _ in $(seq 30); do
  if snap "$d/mounts.after"; then got=yes; same=no; cmp -s "$d/mounts.before" "$d/mounts.after" && { same=yes; break; }
  else same=unread; fi
  sleep 1
done
if [ "$got" = yes ]; then after=$(wc -l < "$d/mounts.after"); else after=unread; fi
if [ "$same" != yes ]; then
  echo "host mount table not shown equal (last read: $same)"
  [ "$got" = yes ] && { echo "the last table read differs from the one before:"; diff "$d/mounts.before" "$d/mounts.after" | grep '^[<>]'; }
fi
printf '%s\n' "$out"
echo "namespace command: rc $urc"
echo "host mount table after: $after lines"

pass=0; fail=0
ok()  { pass=$((pass+1)); echo "PASS: $1"; }
bad() { fail=$((fail+1)); echo "FAIL: $1"; }
has() { case "$2" in *"$3"*) ok "$1" ;; *) bad "$1 (no '$3')" ;; esac; }
[ "$same" = yes ] && ok "the host's mount table read after equals the one read before (target, source, type, options; $before lines)" || bad "the host's mount table read after differs from before, or could not be read ($same; $before -> $after lines)"
[ "$urc" = 0 ] && ok "the namespace command ran" || bad "the namespace command failed (rc $urc)"
has "the alias is a real bind of <base>/sub" "$out" "inside: the base is $(stat -c 'dev %d' "$d/wt/sub")"
has "a list file in the alias: a fail, nothing written" "$out" "case list:   CHECK srv-wt-stale-probe fail · the list file $d/ns/alias/list.tsv: its dir is the base through another mount of it"
has "a stderr file in the alias: a fail" "$out" "case err:    CHECK srv-wt-stale-probe fail · the stderr file $d/ns/alias/err: its dir is the base through another mount of it"
has "a checks dir in the alias: not published, rc 1" "$out" "case checks: srv-wt-stale: the checks dir $d/ns/alias/checks: its dir is the base through another mount of it; not published rc=1"
has "the control on the namespace's tmpfs: the check runs (ok)" "$out" "control:     CHECK srv-wt-stale-probe ok · "
has "a dir on another device at the base's path there: the check runs (control: the device tells)" "$out" "control2:    CHECK srv-wt-stale-probe ok · "
has "a tmpfs over a bind of the base: the check runs (control: the top mount is written)" "$out" "control3:    CHECK srv-wt-stale-probe ok · "
has "a list file on a tmpfs without noswap: a fail (r4 point 3)" "$out" "case swap:   CHECK srv-wt-stale-probe fail · the list file $d/ns/swp/list.tsv: its dir is on a tmpfs mounted without noswap"
has "a list file in a tmpfs hidden under a bind of <base>/sub: a fail (r1 point 1)" "$out" "case hidden: CHECK srv-wt-stale-probe fail · the list file $d/ns/hid/deep/list.tsv: its dir is the base through another mount of it"
has "a base the user cannot stat, its sub bound onto the checks dir: not published, rc 1 (r1 point 2)" "$out" "case locked: srv-wt-stale: the checks dir $d/ns/lalias/checks: its dir is the base through another mount of it; not published rc=1"
has "a list file in an overlay whose upper dir is <base>/sub: a fail (r1 point 3)" "$out" "case overlay: CHECK srv-wt-stale-probe fail · the list file $d/ns/ovl/list.tsv: its dir is on an overlay mount"
has "an overlay whose upper and work dirs are outside the base: a fail too (r2 points 1-3)" "$out" "case overlay2: CHECK srv-wt-stale-probe fail · the list file $d/ns/ovl2/list.tsv: its dir is on an overlay mount"
has "and nothing landed in its upper dir" "$out" "inside: in the outside overlay's upper dir: 0 entries"
has "a base on an overlay, the list in its upper tree: not published, rc 1 (r2 point 4; the wrapper's guard refuses first, the measurer's own refusal is the hermetic suite's)" "$out" "case base-overlay: srv-wt-stale: the checks dir $d/checks: the base is on an overlay mount, whose backing dirs the mount table cannot tie to its dir; not published rc=1"
has "and nothing landed in that upper tree" "$out" "inside: in the base overlay's upper <wt>/sub: 0 entries"
has "the thread case is real: the leader holds a capability, its cwd is refused to the user" "$out" "leader cwd to the user: refused"
has "the worker's unshare and capset both returned 0 (r2)" "$out" "thread holder ready 0 0 "
has "the worker's cwd is its own: <base>/held, the leader's is not (r2)" "$out" "inside: worker cwd $d/wt/held;"
has "and the leader's cwd is not the worker's (r2: an unshare that failed would share it)" "$out" "the leader's is the worker's: no"
has "a dir a worker thread works in is held, though the leader's view is refused (r1 point 5)" "$out" "inside: held listed: no"
has "the same run lists an unheld dir (control: the run measured)" "$out" "free listed: yes"
has "nothing was made in <base>/sub" "$out" "inside: in <base>/sub: 0 entries"
has "nothing was made in <locked>/wt/sub" "$out" "inside: in <locked>/wt/sub: 0 entries"
[ -z "$(find "$d/wt/sub" -mindepth 1 -not -path "$d/wt/sub/deep")" ] && ok "nothing in <base>/sub on the host either" || bad "<base>/sub holds entries"
echo "probe-srv-wt-stale-bind: $pass passed, $fail failed"
[ "$fail" -eq 0 ]
