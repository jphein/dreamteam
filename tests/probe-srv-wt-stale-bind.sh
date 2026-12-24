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
# the tmpfs. The namespace dies with the command. The host's mount table is counted (findmnt) before and after and
# must be equal. It runs only on a host named in SRVWT_PROBE_HOSTS (the lane hosts; never the fleet host or a desktop).
# Exit 0: every assertion held · 1: one failed · 2: refused (host, sudo, tools).
set -uo pipefail
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
CHK="$HERE/scripts/srv-wt-stale-check.sh"

if [ "${1:-}" = --inner ]; then   # as root, inside the private namespace: --inner <fixture> <uid> <gid>
  d=$2 uid=$3 gid=$4
  mount -t tmpfs -o mode=0755 probe-sws "$d/ns" || { echo "inner: tmpfs mount failed"; exit 1; }
  # ctl: the tmpfs itself; ctl2: a dir on the tmpfs whose place ON THE TMPFS is the base's path (another device: the
  # device is what tells them apart); over: a bind of <base>/sub with a tmpfs mounted over it (the top mount is what is
  # written: the later line of the table wins a tie)
  mkdir -p "$d/ns/alias" "$d/ns/ctl" "$d/ns$d/wt/sub" "$d/ns/over" && chown "$uid:$gid" "$d/ns/ctl" "$d/ns$d/wt/sub" || exit 1
  mount --bind "$d/wt/sub" "$d/ns/alias" || { echo "inner: bind failed"; exit 1; }
  mount --bind "$d/wt/sub" "$d/ns/over" && mount -t tmpfs -o mode=0755 probe-sws-over "$d/ns/over" \
    && chown "$uid:$gid" "$d/ns/over" || { echo "inner: the over-mount failed"; exit 1; }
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
  echo "inside: in <base>/sub: $(find "$d/wt/sub" -mindepth 1 | wc -l) entries"
  exit 0
fi

host=$(hostname)
case " ${SRVWT_PROBE_HOSTS:-} " in *" $host "*) ;; *) echo "refused: this host is not in SRVWT_PROBE_HOSTS"; exit 2 ;; esac
for t in sudo unshare setpriv findmnt; do command -v "$t" >/dev/null || { echo "refused: no $t"; exit 2; }; done
sudo -n true 2>/dev/null || { echo "refused: sudo needs a password here"; exit 2; }
d=$(mktemp -d "${TMPDIR:-/var/tmp}/probe-sws.XXXXXX") || exit 2
trap 'rm -rf "${d:?}"' EXIT
chmod 755 "$d"
mkdir -p "$d/wt/sub" "$d/ns" "$d/proc" "$d/checks" "$d/home"
: > "$d/lanes"; : > "$d/owners"

before=$(findmnt -rn | wc -l)
echo "host mount table before: $before lines"
out=$(sudo -n unshare -m --propagation private bash "$0" --inner "$d" "$(id -u)" "$(id -g)" 2>&1); urc=$?
after=$(findmnt -rn | wc -l)
printf '%s\n' "$out"
echo "namespace command: rc $urc"
echo "host mount table after: $after lines"

pass=0; fail=0
ok()  { pass=$((pass+1)); echo "PASS: $1"; }
bad() { fail=$((fail+1)); echo "FAIL: $1"; }
has() { case "$2" in *"$3"*) ok "$1" ;; *) bad "$1 (no '$3')" ;; esac; }
[ "$before" = "$after" ] && ok "the host's mount table is untouched ($before = $after)" || bad "the host's mount table changed ($before -> $after)"
[ "$urc" = 0 ] && ok "the namespace command ran" || bad "the namespace command failed (rc $urc)"
has "the alias is a real bind of <base>/sub" "$out" "inside: the base is $(stat -c 'dev %d' "$d/wt/sub")"
has "a list file in the alias: a fail, nothing written" "$out" "case list:   CHECK srv-wt-stale-probe fail · the list file $d/ns/alias/list.tsv: its dir is the base through another mount of it"
has "a stderr file in the alias: a fail" "$out" "case err:    CHECK srv-wt-stale-probe fail · the stderr file $d/ns/alias/err: its dir is the base through another mount of it"
has "a checks dir in the alias: not published, rc 1" "$out" "case checks: srv-wt-stale: the checks dir $d/ns/alias/checks: its dir is the base through another mount of it; not published rc=1"
has "the control on the namespace's tmpfs: the check runs (ok)" "$out" "control:     CHECK srv-wt-stale-probe ok · "
has "a dir on another device at the base's path there: the check runs (control: the device tells)" "$out" "control2:    CHECK srv-wt-stale-probe ok · "
has "a tmpfs over a bind of the base: the check runs (control: the top mount is written)" "$out" "control3:    CHECK srv-wt-stale-probe ok · "
has "nothing was made in <base>/sub" "$out" "inside: in <base>/sub: 0 entries"
[ -z "$(find "$d/wt/sub" -mindepth 1)" ] && ok "nothing in <base>/sub on the host either" || bad "<base>/sub holds entries"
echo "probe-srv-wt-stale-bind: $pass passed, $fail failed"
[ "$fail" -eq 0 ]
