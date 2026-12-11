#!/usr/bin/env bash
# LIVE probe, by hand (not under run.sh): the real bundle script run by `systemd-run --user` with the directives of
# systemd/dreamteam-unpushed-bundle.service, against a throwaway repo, bundle dir and state dir.
#   TMPDIR=<dir that is not /tmp> bash tests/probe-unpushed-bundle-unit.sh
# Proves: the unit's sandbox directives are really in force inside the run (NoNewPrivs, a seccomp filter, no
# AF_INET socket), and the script still bundles and verifies under them. REPORTS (never asserts) whether a mount
# namespace is available: if it is, ProtectSystem=/ReadWritePaths= could be added to the unit; if not (this host), they
# would be silently ignored. Exit non-zero on any assertion failing.
set -uo pipefail
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
U="$ROOT/systemd/dreamteam-unpushed-bundle.service"
case "${TMPDIR:-/tmp}" in /tmp|/tmp/*|/var/tmp|/var/tmp/*) echo "TMPDIR must not be /tmp or /var/tmp" >&2; exit 22 ;; esac
W=$(mktemp -d "${TMPDIR:?set TMPDIR}/probe-bundle-unit.XXXXXX") || exit 1
trap 'rm -rf -- "${W:?}"' EXIT
fail=0; bad() { echo "FAIL: $1"; fail=1; }
mkdir -p "$W/Projects" "$W/bundles" "$W/state" "$W/cfg"
git init -q -b main "$W/Projects/r"; git -C "$W/Projects/r" -c user.name=t -c user.email=t@x.invalid commit -q --allow-empty -m a
printf '%s\tprobe\t2026-12-10\tjp\n' "$(realpath "$W/Projects/r")" > "$W/cfg/lo.tsv"
props=()
while IFS= read -r l; do
  case "$l" in Type=*|WorkingDirectory=*|ExecStart=*) ;; [A-Za-z]*=*) props+=(-p "$l") ;; esac
done < <(sed -n '/^\[Service\]/,$p' "$U" | tail -n +2)
[ "${#props[@]}" -gt 0 ] || bad "no directives read from the unit"
env_=(-E "DREAMTEAM_UNPUSHED_ROOTS=$W/Projects" -E "DREAMTEAM_UNPUSHED_LOCAL_ONLY=$W/cfg/lo.tsv" -E "DREAMTEAM_BUNDLE_DIR=$W/bundles" -E "XDG_STATE_HOME=$W/state" -E GIT_CONFIG_GLOBAL=/dev/null)
inside=$(systemd-run --user --wait --pipe --collect -q "${props[@]}" bash -c 'grep -E "NoNewPrivs|Seccomp:" /proc/self/status; (exec 3<>/dev/tcp/127.0.0.1/22) 2>&1 | head -n 1' 2>&1)
printf '%s\n' "$inside" | grep -q 'NoNewPrivs:[[:space:]]*1' && ok=1 || bad "NoNewPrivileges not in force: $inside"
printf '%s\n' "$inside" | grep -q 'Seccomp:[[:space:]]*2' || bad "no seccomp filter in force: $inside"
printf '%s\n' "$inside" | grep -q 'Address family not supported' || bad "an AF_INET socket was possible: $inside"
systemd-run --user --wait --pipe --collect -q "${props[@]}" -p "WorkingDirectory=$ROOT" "${env_[@]}" bash scripts/unpushed-bundle.sh; rc=$?
[ "$rc" = 0 ] || bad "the script failed under the unit's directives (rc $rc)"
b=$(find "$W/bundles" -maxdepth 1 -name 'r-*-[0-9]*.bundle' | head -n 1)
[ -n "$b" ] && git -C "$W/Projects/r" bundle verify "$b" >/dev/null 2>&1 || bad "no verified bundle after the run: $(ls -A "$W/bundles")"
grep -q ' r ok ' "$W/state/dreamteam/unpushed-bundle.log" 2>/dev/null || bad "no ok line in the log"
mine=$(readlink /proc/self/ns/mnt); theirs=$(systemd-run --user --wait --pipe --collect -q -p ProtectSystem=strict bash -c 'readlink /proc/self/ns/mnt' 2>&1)
if [ "$mine" = "$theirs" ]; then echo "INFO: this host's user manager cannot make a mount namespace (ProtectSystem=strict left /proc/self/ns/mnt unchanged): no filesystem sandbox is possible here"
else echo "INFO: a mount namespace IS available here: ProtectSystem=strict + ReadWritePaths= could be added to the unit"; fi
[ "$fail" = 0 ] && echo "probe: pass" || echo "probe: FAIL"
exit "$fail"
