#!/usr/bin/env bash
# dreamteam — tests/test-install-units.sh: scripts/install-units.sh installs a dreamteam CHECK timer pair from the tree
# in one step and says when it differs (friction row 2026-12-14 01:49 "dreamteam user units (deployed infra, by hand per
# host)": each new CHECK timer was a hand procedure per host, so a host could lag silently).
# Hermetic: a fake tree (CLAUDE_PLUGIN_ROOT), a fake HOME and XDG_CONFIG_HOME, stub systemctl and systemd-analyze on PATH
# that log their calls. Nothing touches the real user manager.
set -uo pipefail
R="$(cd "$(dirname "$0")/.." && pwd)"; IU="$R/scripts/install-units.sh"
T="$(mktemp -d "${XDG_RUNTIME_DIR:-$HOME/.cache}/install-units.XXXXXX")" || exit 2; trap 'rm -rf "$T"' EXIT
PASS=0; FAIL=0
pass() { echo "PASS: $1"; PASS=$((PASS + 1)); }
fail() { echo "FAIL: $1"; FAIL=$((FAIL + 1)); }
[ -f "$IU" ] || { fail "scripts/install-units.sh does not exist"; echo "---"; echo "$PASS passed, $FAIL failed"; exit 1; }

fresh() {
  rm -rf "$T/root" "$T/home" "$T/bin" "$T/log"; mkdir -p "$T/root/systemd" "$T/home/Projects/dreamteam/scripts" "$T/bin" "$T/home/.config"
  : > "$T/log"
  printf '#!/bin/sh\necho ok\n' > "$T/home/Projects/dreamteam/scripts/x-check.sh"
  printf '[Unit]\nDescription=CHECK x\n[Service]\nType=oneshot\nExecStart=/usr/bin/bash %%h/Projects/dreamteam/scripts/x-check.sh\n' > "$T/root/systemd/dreamteam-x.service"
  printf '[Unit]\nDescription=x timer\n[Timer]\nOnCalendar=*-*-* 06:00:00\n[Install]\nWantedBy=timers.target\n' > "$T/root/systemd/dreamteam-x.timer"
  printf '[Unit]\nDescription=no timer\n[Service]\nType=simple\nExecStart=/usr/bin/bash %%h/Projects/dreamteam/scripts/x-check.sh\n' > "$T/root/systemd/dreamteam-solo.service"
  cat > "$T/bin/systemctl" <<EOS
#!/bin/bash
echo "systemctl \$*" >> "$T/log"
case " \$* " in
  *" enable "*) [ -e "$T/enable-fails" ] && exit 1 ;;
  *" show "*) echo "Wed 2026-12-30 06:00:00 PST" ;;
esac
exit 0
EOS
  cat > "$T/bin/systemd-analyze" <<EOS
#!/bin/bash
echo "systemd-analyze \$*" >> "$T/log"
[ -e "$T/verify-fails" ] && { echo "bad unit" >&2; exit 1; }
exit 0
EOS
  chmod +x "$T/bin/systemctl" "$T/bin/systemd-analyze"; rm -f "$T/enable-fails" "$T/verify-fails"
}
iu() { HOME="$T/home" XDG_CONFIG_HOME="$T/home/.config" CLAUDE_PLUGIN_ROOT="$T/root" PATH="$T/bin:$PATH" bash "$IU" "$@" > "$T/out" 2>&1; }
UD="$T/home/.config/systemd/user"

# 1. install: both files copied (regular files equal to the tree's), verified first, reload, enable --now, next fire said
fresh; iu install x; rc=$?
[ "$rc" = 0 ] && pass "install x: exit 0" || fail "install x: rc $rc: $(cat "$T/out")"
[ -f "$UD/dreamteam-x.service" ] && [ ! -L "$UD/dreamteam-x.service" ] && cmp -s "$UD/dreamteam-x.service" "$T/root/systemd/dreamteam-x.service" \
  && cmp -s "$UD/dreamteam-x.timer" "$T/root/systemd/dreamteam-x.timer" && pass "both units copied as regular files equal to the tree's" || fail "units not copied: $(ls -la "$UD" 2>&1)"
v=$(grep -n 'systemd-analyze --user verify' "$T/log" | head -1 | cut -d: -f1); r=$(grep -n 'systemctl --user daemon-reload' "$T/log" | head -1 | cut -d: -f1)
[ -n "$v" ] && [ -n "$r" ] && [ "$v" -lt "$r" ] && pass "verified before the reload" || fail "verify/reload order: $(cat "$T/log")"
grep -q 'systemctl --user enable --now dreamteam-x.timer' "$T/log" && pass "the timer is enabled --now" || fail "no enable --now: $(cat "$T/log")"
grep -q 'systemctl --user enable.*dreamteam-x.service' "$T/log" && fail "the oneshot service was enabled too" || pass "the service itself is not enabled (its timer starts it)"
grep -q 'next: Wed 2026-12-30 06:00:00 PST' "$T/out" && pass "the next fire is said" || fail "no next fire: $(cat "$T/out")"
fresh; iu install dreamteam-x.timer; [ "$?" = 0 ] && [ -f "$UD/dreamteam-x.service" ] && pass "a full unit name is accepted (dreamteam-x.timer)" || fail "full name: $(cat "$T/out")"

# 2. refusals: nothing copied, no reload, a nonzero exit
refused() { [ "$1" != 0 ] && [ ! -e "$UD/dreamteam-x.service" ] && [ ! -e "$UD/dreamteam-x.timer" ] && ! grep -q 'daemon-reload\|enable' "$T/log"; }
fresh; rm "$T/home/Projects/dreamteam/scripts/x-check.sh"; iu install x; rc=$?
refused "$rc" && grep -q 'x-check.sh' "$T/out" && pass "the script the unit runs is missing: refused, named, nothing installed" || fail "missing script: rc $rc: $(cat "$T/out")"
fresh; : > "$T/verify-fails"; iu install x; rc=$?
refused "$rc" && grep -qi 'verify' "$T/out" && pass "systemd-analyze verify fails: refused, nothing installed" || fail "verify fails: rc $rc: $(cat "$T/out")"
fresh; iu install nosuch; rc=$?; [ "$rc" = 3 ] && ! grep -q 'daemon-reload' "$T/log" && pass "no such unit in the tree: exit 3" || fail "no such unit: rc $rc"
fresh; iu install solo; rc=$?; [ "$rc" = 3 ] && [ ! -e "$UD/dreamteam-solo.service" ] && pass "a service with no timer is refused (not a CHECK timer pair)" || fail "solo: rc $rc: $(cat "$T/out")"
fresh; iu install '../x'; rc=$?; [ "$rc" = 22 ] && pass "a name with a path in it: usage, exit 22" || fail "path name: rc $rc"
fresh; iu; rc=$?; [ "$rc" = 22 ] && pass "no verb: exit 22" || fail "no verb: rc $rc"
fresh; ln -sf /etc/hostname "$T/root/systemd/dreamteam-x.timer"; iu install x; rc=$?; refused "$rc" && pass "a symlinked unit in the tree is refused" || fail "symlink: rc $rc"
fresh; iu install x nosuch; rc=$?; [ "$rc" = 3 ] && [ ! -e "$UD/dreamteam-x.service" ] && pass "one bad name in a list: nothing installed (all checked first)" || fail "list: rc $rc"

# 3. enable fails: said, exit 1 (the files are in place, the reload ran)
fresh; : > "$T/enable-fails"; iu install x; rc=$?
[ "$rc" = 1 ] && grep -qi 'enable' "$T/out" && pass "enable fails: said, exit 1" || fail "enable fails: rc $rc: $(cat "$T/out")"

# 4. --dry-run: says what it would do, copies nothing, runs no systemctl that changes state
fresh; iu --dry-run install x; rc=$?
[ "$rc" = 0 ] && [ ! -e "$UD/dreamteam-x.service" ] && ! grep -q 'daemon-reload\|enable' "$T/log" && grep -qi 'would' "$T/out" && pass "--dry-run: nothing copied or enabled" || fail "dry-run: rc $rc: $(cat "$T/out") / $(cat "$T/log")"

# 5. check: every installed dreamteam unit equals the tree's copy
fresh; iu install x; iu check; rc=$?; [ "$rc" = 0 ] && grep -q 'dreamteam-x.timer' "$T/out" && pass "check: installed units equal the tree: exit 0" || fail "check equal: rc $rc: $(cat "$T/out")"
printf '# hand edit\n' >> "$UD/dreamteam-x.timer"; iu check; rc=$?
[ "$rc" = 1 ] && grep -q 'differs.*dreamteam-x.timer\|dreamteam-x.timer.*differs' "$T/out" && pass "check: a unit that differs from the tree: named, exit 1" || fail "check differs: rc $rc: $(cat "$T/out")"
fresh; mkdir -p "$UD"; printf '[Unit]\n' > "$UD/dreamteam-gone.service"; iu check; rc=$?
[ "$rc" = 1 ] && grep -q 'dreamteam-gone.service' "$T/out" && pass "check: an installed unit with no tree copy: named, exit 1" || fail "check orphan: rc $rc: $(cat "$T/out")"
fresh; mkdir -p "$UD"; ln -s "$T/root/systemd/dreamteam-x.timer" "$UD/dreamteam-x.timer"; iu check; rc=$?
[ "$rc" = 0 ] && pass "check: a unit LINKED to the tree (timers-ctl's way) is equal" || fail "check link: rc $rc: $(cat "$T/out")"
fresh; mkdir -p "$UD"; printf 'x\n' > "$UD/other.service"; iu check; rc=$?; [ "$rc" = 0 ] && ! grep -q other.service "$T/out" && pass "check: units not named dreamteam-* are not ours" || fail "check others: rc $rc"

echo "---"; echo "$PASS passed, $FAIL failed"
[ "$FAIL" = 0 ]
