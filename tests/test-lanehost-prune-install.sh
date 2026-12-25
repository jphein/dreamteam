#!/usr/bin/env bash
# dreamteam tests — scripts/host/lanehost-prune-install and scripts/host/lanehost-prune-accept (xreview r2 of #667; the
# shape of io-shield-install/accept). The installer: needs root; copies the orchestrator (sha256 read back: a copy that
# differs is exit 1), the acceptance script and the two units; never enables the timer without --enable AND an
# acceptance flag of root's (here: this caller's, under a test root) that nobody else can write and that holds the
# installed orchestrator's sha256 (3 otherwise, and the timer is disabled). The acceptance: needs root; refuses a unit
# whose [Service] it cannot reproduce; writes the flag only after the throwaway run removed the eligible clone and kept
# the unmarked, dirty and busy ones, the positive control reached the user manager outside the sandbox, and every IPC
# probe inside was refused. systemctl, systemd-run and setpriv are fakes here; the sandbox itself is only emulated.
set -uo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
INS="$ROOT/scripts/host/lanehost-prune-install"; ACC="$ROOT/scripts/host/lanehost-prune-accept"
T="$(mktemp -d)"; trap 'chmod -R u+rwx "$T" 2>/dev/null; rm -rf "$T"' EXIT
pass=0; fail=0
ok()  { echo "PASS: $*"; pass=$((pass + 1)); }
bad() { echo "FAIL: $*"; fail=$((fail + 1)); }
WHO=$(id -un)
mkdir -p "$T/bin"
cat > "$T/bin/systemctl" <<EOF
#!/usr/bin/env bash
echo "\$*" >> "$T/systemctl.log"
EOF
chmod +x "$T/bin/systemctl"
unset LANEHOST_PRUNE_ASSUME_ROOT LANEHOST_PRUNE_INSTALL_ROOT
ins() { LANEHOST_PRUNE_ASSUME_ROOT=1 LANEHOST_PRUNE_INSTALL_ROOT="$T/root" LANEHOST_PRUNE_SYSTEMCTL="$T/bin/systemctl" bash "$INS" "$@" > "$T/out" 2>&1; RC=$?; }
O="$T/root/usr/local/libexec/dreamteam/lanehost-prune"; F="$T/root/var/lib/dreamteam/lanehost-prune.accepted"
SHA=$(sha256sum "$ROOT/scripts/host/lanehost-prune" | cut -d' ' -f1)

# --- installer --------------------------------------------------------------------------------------------------------
bash "$INS" "$WHO" > /dev/null 2>&1; [ $? = 2 ] && ok "i1 not root (no seam): 2" || bad "i1 rc $?"
ins; r1=$RC; ins "$WHO" --now; r2=$RC; ins 'Bad;User'; r3=$RC
[ "$r1" = 22 ] && [ "$r2" = 22 ] && [ "$r3" = 22 ] && ok "i2 usage: no user, a bad flag, a bad name: 22" || bad "i2 rc $r1 $r2 $r3"
rm -f "$T/systemctl.log"; ins "$WHO"
[ "$RC" = 0 ] && [ "$(stat -c %a "$O")" = 755 ] && [ "$(stat -c %a "$T/root/usr/local/sbin/dreamteam-lanehost-prune-accept")" = 755 ] \
  && [ "$(stat -c %a "$T/root/etc/systemd/system/dreamteam-lanehost-cache-prune@.service")" = 644 ] && [ "$(stat -c %a "$T/root/etc/systemd/system/dreamteam-lanehost-cache-prune@.timer")" = 644 ] \
  && grep -qx "read back: $O sha256 $SHA" "$T/out" && grep -qx daemon-reload "$T/systemctl.log" && ! grep -q '^enable' "$T/systemctl.log" && grep -q 'NOT ACCEPTED' "$T/out" \
  && ok "i3 installs four files with their modes, reads the orchestrator's sha256 back, reloads, enables nothing" || bad "i3 rc=$RC out: $(head -c 400 "$T/out")"
rm -f "$T/systemctl.log"; ins "$WHO" --enable
[ "$RC" = 3 ] && ! grep -q '^enable' "$T/systemctl.log" && grep -q "^disable --now dreamteam-lanehost-cache-prune@$WHO.timer" "$T/systemctl.log" && ok "i4 --enable with no flag: 3, the timer disabled" || bad "i4 rc=$RC log: $(cat "$T/systemctl.log")"
mkdir -p "${F%/*}"; ( umask 077; printf 'sha256=%s\n' "$SHA" > "$F" ); rm -f "$T/systemctl.log"; ins "$WHO" --enable
[ "$RC" = 0 ] && grep -qx "enable --now dreamteam-lanehost-cache-prune@$WHO.timer" "$T/systemctl.log" && ok "i5 --enable with the flag for this orchestrator: the timer enabled" || bad "i5 rc=$RC out: $(head -c 300 "$T/out")"
chmod 620 "$F"; rm -f "$T/systemctl.log"; ins "$WHO" --enable
[ "$RC" = 3 ] && ! grep -q '^enable' "$T/systemctl.log" && ok "i6 a flag the group can write is no flag: 3" || bad "i6 rc=$RC"
( umask 077; printf 'sha256=%s\n' "$(printf '%064d' 0)" > "$F" ); rm -f "$T/systemctl.log"; ins "$WHO" --enable
[ "$RC" = 3 ] && grep -q '^disable --now' "$T/systemctl.log" && ok "i7 a flag for another orchestrator (an update): 3, the timer disabled" || bad "i7 rc=$RC"
cat > "$T/bin/install" <<'EOF'
#!/usr/bin/env bash
/usr/bin/install "$@" || exit
for a; do last=$a; done
case "$last" in *lanehost-prune.new.*) echo '# tampered' >> "$last" ;; esac
EOF
chmod +x "$T/bin/install"; PATH="$T/bin:$PATH" ins "$WHO"
[ "$RC" = 1 ] && grep -q 'read-back FAILED' "$T/out" && ok "i8 an installed copy that differs from the repo's: the read-back fails, 1" || bad "i8 rc=$RC out: $(head -c 300 "$T/out")"
rm -f "$T/bin/install"

# --- acceptance -------------------------------------------------------------------------------------------------------
bash "$ACC" "$WHO" throwaway > /dev/null 2>&1; a1=$?; LANEHOST_PRUNE_ASSUME_ROOT=1 bash "$ACC" "$WHO" apply > /dev/null 2>&1; a2=$?
[ "$a1" = 2 ] && [ "$a2" = 22 ] && ok "a1 not root: 2; a verb other than throwaway: 22" || bad "a1 rc $a1 $a2"
ins "$WHO"   # a fresh install under the test root: the orchestrator and the unit the acceptance reads
H="$T/home"; mkdir -p "$H/srv/wt" "$H/Projects" "$T/rohome" "$T/checks"; ln -sfn "$ROOT" "$H/Projects/dreamteam"; chmod 555 "$T/rohome"; : > "$T/lanes"
cat > "$T/bin/setpriv" <<'EOF'
#!/usr/bin/env bash
while [ $# -gt 0 ] && [ "$1" != -- ]; do shift; done; shift
exec "$@"
EOF
# systemd-run: --user is the user manager (works outside the sandbox, refused inside unless FAKE_LEAK); otherwise run
# what follows -- as the transient unit would, with the sandbox emulated (a read-only HOME for the probes)
cat > "$T/bin/systemd-run" <<EOF
#!/usr/bin/env bash
for a; do [ "\$a" = --user ] && { [ -z "\${LCP_SANDBOX-}" ] || [ -n "\${FAKE_LEAK-}" ] || exit 1; exit "\$(cat "$T/user-rc" 2>/dev/null || echo 0)"; }; done
[ -z "\${FAKE_RUN_NOTHING-}" ] || exit 0
printf '%s\n' "\$*" >> "$T/sdrun.log"
while [ \$# -gt 0 ] && [ "\$1" != -- ]; do shift; done; shift
export LCP_SANDBOX=1
for a; do [ "\$a" = --probe-sandbox ] && export HOME="$T/rohome"; done
exec "\$@"
EOF
chmod +x "$T/bin/setpriv" "$T/bin/systemd-run"
acc() { rm -f "$F"; PATH="$T/bin:$PATH" HOME="$H" LANEHOST_PRUNE_ASSUME_ROOT=1 LANEHOST_PRUNE_ORCH="$O" LANEHOST_PRUNE_UNIT="${UNIT:-$T/root/etc/systemd/system/dreamteam-lanehost-cache-prune@.service}" \
  LANEHOST_PRUNE_ACCEPTED="$F" LANEHOST_PRUNE_SETPRIV="$T/bin/setpriv" LANEHOST_PRUNE_SYSTEMD_RUN="$T/bin/systemd-run" LANEHOST_PRUNE_HOME="$H" \
  LANEHOST_PRUNE_REPO="$ROOT" LANEHOST_PRUNE_SETPRIV_ORCH="$T/bin/setpriv" LANEHOST_PRUNE_SCAN_UNDER=$$ LANEHOST_PRUNE_PROBE_RUN="$T/norun" \
  PRUNE_LANES="$T/lanes" DREAMTEAM_CHECKS_DIR="$T/checks" DREAMTEAM_CHECK_HOST=gpu9 GIT_CONFIG_NOSYSTEM=1 GIT_CONFIG_GLOBAL=/dev/null \
  bash "$ACC" "$WHO" throwaway > "$T/aout" 2>&1; RC=$?; }
LANEHOST_PRUNE_ASSUME_ROOT=1 LANEHOST_PRUNE_ORCH="$T/none" bash "$ACC" "$WHO" throwaway > /dev/null 2>&1
[ $? = 2 ] && ok "a2 no orchestrator installed: 2" || bad "a2 rc $?"
acc
[ "$RC" = 0 ] && grep -q '^ACCEPT (throwaway' "$T/aout" && grep -qx "sha256=$(sha256sum "$O" | cut -d' ' -f1)" "$F" && [ "$(stat -c %a "$F")" = 600 ] \
  && [ ! -e "$H/srv/wt/.lanehost-prune-throwaway" ] && ok "a3 the throwaway passes: ACCEPT, the flag (0600) holds the installed orchestrator's sha256, the fixture is gone" || bad "a3 rc=$RC: $(grep -E 'REJECT|CHECK|probe|removed' "$T/aout" | head -6)"
grep -q -- '-p ProtectSystem=strict' "$T/sdrun.log" && grep -q -- "-p InaccessiblePaths=/run/user /run/dbus" "$T/sdrun.log" && grep -q -- "-p ReadWritePaths=/home/$WHO/srv/wt" "$T/sdrun.log" \
  && grep -q -- '-p CapabilityBoundingSet=CAP_SETUID' "$T/sdrun.log" && grep -q -- '-p UnsetEnvironment=DBUS_SESSION_BUS_ADDRESS XDG_RUNTIME_DIR' "$T/sdrun.log" \
  && ok "a4 the throwaway runs with the unit's own sandbox lines (%i filled in)" || bad "a4 sdrun: $(head -c 300 "$T/sdrun.log")"
grep -q "^   removed .*/go " "$T/aout" && grep -q '^   probe systemd-run --user: refused' "$T/aout" && ok "a5 it says what it removed and what each probe met" || bad "a5 out: $(head -c 300 "$T/aout")"
echo 1 > "$T/user-rc"; acc; rm -f "$T/user-rc"
[ "$RC" = 1 ] && [ ! -e "$F" ] && grep -q 'REJECT: systemd-run --user does not work' "$T/aout" && ok "a6 the positive control fails: REJECT, no flag" || bad "a6 rc=$RC"
FAKE_LEAK=1 acc
[ "$RC" = 1 ] && [ ! -e "$F" ] && grep -q 'REACHED' "$T/aout" && grep -q '^REJECT: a user-mode step' "$T/aout" && ok "a7 a probe that reaches the user manager: REJECT, no flag" || bad "a7 rc=$RC"
FAKE_RUN_NOTHING=1 acc
[ "$RC" = 1 ] && [ ! -e "$F" ] && grep -q 'REJECT: the throwaway run printed no CHECK line' "$T/aout" && ok "a8 a throwaway run that says nothing: REJECT, no flag" || bad "a8 rc=$RC"
cp "$T/root/etc/systemd/system/dreamteam-lanehost-cache-prune@.service" "$T/unit-extra"; printf 'PrivateDevices=yes\n' >> "$T/unit-extra"
UNIT="$T/unit-extra" acc
[ "$RC" = 1 ] && [ ! -e "$F" ] && grep -q 'REJECT: the unit has \[Service\] PrivateDevices' "$T/aout" && ok "a9 a unit line the throwaway cannot reproduce: REJECT, no flag" || bad "a9 rc=$RC"

echo "--- $pass passed, $fail failed"
[ "$fail" = 0 ]
