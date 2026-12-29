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
  rm -rf "$T/root" "$T/home" "$T/bin" "$T/log" "$T/rt"; mkdir -p "$T/root/systemd" "$T/home/Projects/dreamteam/scripts" "$T/bin" "$T/home/.config" "$T/rt"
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
iu() { HOME="$T/home" XDG_CONFIG_HOME="$T/home/.config" XDG_RUNTIME_DIR="${XDG_RUNTIME_DIR_IU:-$T/rt}" CLAUDE_PLUGIN_ROOT="$T/root" PATH="$T/bin:$PATH" bash "$IU" "$@" > "$T/out" 2>&1; }   # the stage under $T/rt, never the real runtime dir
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

# 6. Oracle rows on #700 (12-29). Every Exec* line's script is found however it is written: quoted, spaces around =,
# a \ continuation, a last line with no newline, ExecStartPre/ExecStartPost; a glob in the line never expands
svc() { printf '[Unit]\nDescription=CHECK x\n[Service]\nType=oneshot\n%b' "$1" > "$T/root/systemd/dreamteam-x.service"; }
for form in 'ExecStart=/usr/bin/bash "%h/missing-q.sh"\n' 'ExecStart = /usr/bin/bash %h/missing-s.sh\n' \
            'ExecStart=/usr/bin/bash \\\n  %h/missing-c.sh\n' 'ExecStart=/usr/bin/bash %h/missing-n.sh' \
            'ExecStartPre=/usr/bin/bash %h/missing-p.sh\nExecStart=/usr/bin/bash %h/Projects/dreamteam/scripts/x-check.sh\n' \
            'ExecStart=/usr/bin/bash %h/Projects/dreamteam/scripts/x-check.sh\nExecStartPost=-/usr/bin/bash %h/missing-o.sh\n'; do
  fresh; svc "$form"; iu install x; rc=$?
  refused "$rc" && grep -q 'missing-' "$T/out" && pass "6 a missing script in [$(printf '%b' "$form" | head -c 48 | tr '\n' ' ')]: refused, named" || fail "6 form [$form]: rc $rc: $(cat "$T/out")"
done
fresh; svc 'ExecStart=/usr/bin/bash %h/Projects/dreamteam/scripts/*.sh\n'; iu install x; rc=$?
refused "$rc" && grep -q 'scripts/\*.sh' "$T/out" && pass "6 a glob in ExecStart is not expanded into an existing file: refused" || fail "6 glob: rc $rc: $(cat "$T/out")"
fresh; svc 'ExecStart=/usr/bin/bash "%h/Projects/dreamteam/scripts/x-check.sh"\n'; iu install x; rc=$?
[ "$rc" = 0 ] && pass "6 control: a quoted path that exists installs" || fail "6 quoted ok: rc $rc: $(cat "$T/out")"
# 7. placement never writes through a link and never lands inside a directory
fresh; mkdir -p "$UD"; printf 'victim\n' > "$T/victim"; ln -s "$T/victim" "$UD/.dreamteam-x.service.new"; iu install x; rc=$?
[ "$rc" = 0 ] && [ "$(cat "$T/victim")" = victim ] && [ -f "$UD/dreamteam-x.service" ] && [ ! -L "$UD/dreamteam-x.service" ] \
  && pass "7 a stale .new symlink: not written through, the unit placed as a regular file" || fail "7 stale link: rc $rc victim=[$(cat "$T/victim")] $(ls -la "$UD")"
fresh; mkdir -p "$UD/dreamteam-x.timer"; iu install x; rc=$?
[ "$rc" != 0 ] && [ -z "$(ls -A "$UD/dreamteam-x.timer")" ] && ! grep -q 'enable' "$T/log" \
  && pass "7 a directory where a unit goes: refused, nothing moved into it, nothing enabled" || fail "7 dir: rc $rc $(ls -laR "$UD" | head -12)"
# 8. after placement a failure puts the old state back: a failed reload, or a failed placement part way through a list
fresh; mkdir -p "$UD"; printf 'old service\n' > "$UD/dreamteam-x.service"; printf 'old timer\n' > "$UD/dreamteam-x.timer"
sed -i 's|^case " \$\* " in$|case " $* " in\n  *" daemon-reload "*) [ -e "'"$T"'/reload-fails" ] \&\& exit 1 ;;|' "$T/bin/systemctl"
: > "$T/reload-fails"; iu install x; rc=$?
[ "$rc" = 1 ] && [ "$(cat "$UD/dreamteam-x.service")" = 'old service' ] && [ "$(cat "$UD/dreamteam-x.timer")" = 'old timer' ] && ! grep -q 'enable' "$T/log" \
  && pass "8 a failed daemon-reload: the old units are put back, nothing enabled, exit 1" || fail "8 reload: rc $rc svc=[$(cat "$UD/dreamteam-x.service" 2>&1 | head -1)] log=[$(cat "$T/log")]"
fresh; printf '[Unit]\nDescription=y\n[Service]\nType=oneshot\nExecStart=/usr/bin/bash %%h/Projects/dreamteam/scripts/x-check.sh\n' > "$T/root/systemd/dreamteam-y.service"
printf '[Unit]\nDescription=y timer\n[Timer]\nOnCalendar=daily\n[Install]\nWantedBy=timers.target\n' > "$T/root/systemd/dreamteam-y.timer"
printf '#!/bin/bash\nfor a; do last=$a; done\ncase "$last" in */dreamteam-y.service) exit 1 ;; esac\nexec /usr/bin/mv "$@"\n' > "$T/bin/mv"; chmod +x "$T/bin/mv"
iu install x y; rc=$?
[ "$rc" != 0 ] && [ ! -e "$UD/dreamteam-x.service" ] && [ ! -e "$UD/dreamteam-x.timer" ] && ! grep -q 'daemon-reload\|enable' "$T/log" \
  && pass "8 a placement that fails part way through a list: the units already placed are taken back, no reload" || fail "8 partial: rc $rc $(ls -la "$UD")"
fresh; mkdir -p "$UD"; printf 'old timer\n' > "$UD/dreamteam-x.timer"; iu install x; rc=$?
[ "$rc" = 0 ] && cmp -s "$UD/dreamteam-x.timer" "$T/root/systemd/dreamteam-x.timer" && ! ls -A "$UD" | grep -q '^\.' \
  && pass "8 control: a good install replaces the old unit and leaves no backup or temp file behind" || fail "8 good: rc $rc $(ls -la "$UD")"
[ -z "$(ls -A "$T/rt")" ] && pass "8 control: the staging dir is removed after a good install (Oracle on #700 3b5dd543)" || fail "8 stage left: $(ls -A "$T/rt")"

# 9. a timer that starts another unit, or Also= in either file: refused (enable would reach past the pair)
fresh; printf 'Unit=dbus.service\n' >> "$T/root/systemd/dreamteam-x.timer"; iu install x; rc=$?
refused "$rc" && grep -q 'other than dreamteam-x.service' "$T/out" && pass "9 a timer with Unit= another unit: refused" || fail "9 Unit=: rc $rc: $(cat "$T/out")"
fresh; printf 'Unit=dreamteam-x.service\n' >> "$T/root/systemd/dreamteam-x.timer"; iu install x; rc=$?
[ "$rc" = 0 ] && pass "9 control: Unit= naming its own service installs" || fail "9 Unit= own: rc $rc: $(cat "$T/out")"
fresh; printf 'Also=pipewire.service\n' >> "$T/root/systemd/dreamteam-x.timer"; iu install x; rc=$?
refused "$rc" && grep -q 'Also=' "$T/out" && pass "9 Also= in the timer: refused" || fail "9 Also=: rc $rc: $(cat "$T/out")"

# 10. Oracle r2 on #700 (12-29): one unit named twice is installed once, never writes through the old unit's link, and a
# failed reload puts both old units back; a TERM during placement puts back what was placed
fresh; mkdir -p "$UD"; printf 'victim\n' > "$T/victim"; ln -s "$T/victim" "$UD/dreamteam-x.service"; printf 'old timer\n' > "$UD/dreamteam-x.timer"
iu install x dreamteam-x.service; rc=$?
[ "$rc" = 0 ] && [ "$(cat "$T/victim")" = victim ] && [ -f "$UD/dreamteam-x.service" ] && [ ! -L "$UD/dreamteam-x.service" ] \
  && [ "$(grep -c 'placed .*dreamteam-x.service' "$T/out")" = 1 ] \
  && pass "10 a unit named twice: placed once, the old link's target untouched" || fail "10 dup: rc $rc victim=[$(cat "$T/victim")] $(cat "$T/out")"
fresh; mkdir -p "$UD"; printf 'victim\n' > "$T/victim"; ln -s "$T/victim" "$UD/dreamteam-x.service"; printf 'old timer\n' > "$UD/dreamteam-x.timer"
sed -i 's|^case " \$\* " in$|case " $* " in\n  *" daemon-reload "*) exit 1 ;;|' "$T/bin/systemctl"
iu install x dreamteam-x.timer; rc=$?
[ "$rc" = 1 ] && [ -L "$UD/dreamteam-x.service" ] && [ "$(cat "$T/victim")" = victim ] && [ "$(cat "$UD/dreamteam-x.timer")" = 'old timer' ] \
  && pass "10 a unit named twice and a failed reload: both old units back (the link a link), nothing deleted" || fail "10 dup reload: rc $rc $(ls -la "$UD" | tail -n +2 | tr '\n' '|')"
fresh; mkdir -p "$UD"; printf 'old service\n' > "$UD/dreamteam-x.service"; printf 'old timer\n' > "$UD/dreamteam-x.timer"
printf '#!/bin/bash\nfor a; do last=$a; done\ncase "$last" in */dreamteam-x.timer) [ -e "%s" ] || { : > "%s"; kill -TERM "$PPID"; sleep 2; } ;; esac\nexec /usr/bin/mv "$@"\n' "$T/term-sent" "$T/term-sent" > "$T/bin/mv"; chmod +x "$T/bin/mv"
iu install x; rc=$?
[ "$rc" != 0 ] && [ "$(cat "$UD/dreamteam-x.service")" = 'old service' ] && [ "$(cat "$UD/dreamteam-x.timer")" = 'old timer' ] && ! grep -q 'daemon-reload\|enable' "$T/log" \
  && pass "10 a TERM during placement: the units placed so far are put back, no reload" || fail "10 TERM: rc $rc svc=[$(cat "$UD/dreamteam-x.service")] $(ls -A "$UD" | tr '\n' ' ')"

# 11. Oracle r3 on #700 (12-29): a second signal while the old units are put back, a TERM during daemon-reload, and a
# tmp from the environment never delete what was there before. Each TERM stub fires once (a marker file in $T/mk).
mk() { rm -rf "${T:?}/mk"; mkdir -p "$T/mk"; }
olds() { mkdir -p "$UD"; printf 'old service\n' > "$UD/dreamteam-x.service"; printf 'old timer\n' > "$UD/dreamteam-x.timer"; }
fresh; mk; olds
cat > "$T/bin/mv" <<EOS
#!/bin/bash
for a; do last=\$a; done
src=\${@: -2:1}
case "\$src" in
  */old/*) [ -e "$T/mk/t2" ] || { : > "$T/mk/t2"; kill -TERM "\$PPID"; sleep 1; } ;;
  *) case "\$last" in */dreamteam-x.timer) [ -e "$T/mk/t1" ] || { : > "$T/mk/t1"; kill -TERM "\$PPID"; sleep 1; } ;; esac ;;
esac
exec /usr/bin/mv "\$@"
EOS
chmod +x "$T/bin/mv"; iu install x; rc=$?
[ "$rc" != 0 ] && [ -e "$T/mk/t2" ] && [ "$(cat "$UD/dreamteam-x.service" 2>&1)" = 'old service' ] && [ "$(cat "$UD/dreamteam-x.timer" 2>&1)" = 'old timer' ] \
  && pass "11 a second TERM while the old units are put back: both old units stay" || fail "11 double TERM: rc $rc svc=[$(cat "$UD/dreamteam-x.service" 2>&1)] timer=[$(cat "$UD/dreamteam-x.timer" 2>&1)]"
fresh; mk; olds
cat > "$T/bin/systemctl" <<EOS
#!/bin/bash
echo "systemctl \$*" >> "$T/log"
case " \$* " in
  *" daemon-reload "*) [ -e "$T/mk/r1" ] || { : > "$T/mk/r1"; kill -TERM "\$PPID"; sleep 1; } ;;
esac
exit 0
EOS
iu install x; rc=$?
[ "$rc" != 0 ] && [ "$(cat "$UD/dreamteam-x.service" 2>&1)" = 'old service' ] && [ "$(cat "$UD/dreamteam-x.timer" 2>&1)" = 'old timer' ] \
  && ! grep -q 'enable' "$T/log" && [ "$(grep -c 'daemon-reload' "$T/log")" = 2 ] \
  && pass "11 a TERM during daemon-reload: the old units are put back and loaded again, nothing enabled" || fail "11 reload TERM: rc $rc svc=[$(cat "$UD/dreamteam-x.service" 2>&1)] log=[$(tr '\n' '|' < "$T/log")]"
fresh; mk; olds; printf 'precious\n' > "$T/mk/precious"
cat > "$T/bin/cp" <<EOS
#!/bin/bash
[ "\$1" = -P ] && { [ -e "$T/mk/c1" ] || { : > "$T/mk/c1"; kill -TERM "\$PPID"; sleep 1; }; }
exec /usr/bin/cp "\$@"
EOS
chmod +x "$T/bin/cp"; tmp="$T/mk/precious" iu install x; rc=$?
[ "$rc" != 0 ] && [ -e "$T/mk/c1" ] && [ "$(cat "$T/mk/precious" 2>&1)" = precious ] && [ "$(cat "$UD/dreamteam-x.service" 2>&1)" = 'old service' ] \
  && pass "11 tmp set in the environment and a TERM at the first backup: that file is not removed" || fail "11 env tmp: rc $rc precious=[$(cat "$T/mk/precious" 2>&1)]"

# 12. Oracle r4 on #700 (12-29): a TERM during a put-back that a failed reload started (not a signal) still never
# re-runs it; and an old copy that cannot be moved back is kept, named, never deleted with the staging dir
reloadfail() { cat > "$T/bin/systemctl" <<EOS
#!/bin/bash
echo "systemctl \$*" >> "$T/log"
case " \$* " in *" daemon-reload "*) exit 1 ;; esac
exit 0
EOS
}
fresh; mk; olds; reloadfail
cat > "$T/bin/mv" <<EOS
#!/bin/bash
src=\${@: -2:1}
case "\$src" in */old/*) [ -e "$T/mk/t2" ] || { : > "$T/mk/t2"; kill -TERM "\$PPID"; sleep 1; } ;; esac
exec /usr/bin/mv "\$@"
EOS
chmod +x "$T/bin/mv"; iu install x; rc=$?
[ "$rc" != 0 ] && [ -e "$T/mk/t2" ] && [ "$(cat "$UD/dreamteam-x.service" 2>&1)" = 'old service' ] && [ "$(cat "$UD/dreamteam-x.timer" 2>&1)" = 'old timer' ] \
  && pass "12 a TERM during the put-back after a failed reload: both old units stay" || fail "12 reload-fail TERM: rc $rc svc=[$(cat "$UD/dreamteam-x.service" 2>&1)] timer=[$(cat "$UD/dreamteam-x.timer" 2>&1)]"
fresh; mk; olds; reloadfail; mkdir -p "$T/rt"
cat > "$T/bin/mv" <<EOS
#!/bin/bash
src=\${@: -2:1}
case "\$src" in */old/*dreamteam-x.service) exit 1 ;; esac
exec /usr/bin/mv "\$@"
EOS
chmod +x "$T/bin/mv"; iu install x; rc=$?
kept=$(grep -o 'kept at [^ ]*' "$T/out" | head -1 | cut -c9-)
[ "$rc" != 0 ] && [ -n "$kept" ] && [ "$(cat "$kept" 2>&1)" = 'old service' ] && [ "$(cat "$UD/dreamteam-x.timer" 2>&1)" = 'old timer' ] \
  && pass "12 an old copy that cannot be moved back is kept and named, not deleted" || fail "12 kept: rc $rc kept=[$kept] out=[$(tr '\n' '|' < "$T/out")]"

echo "---"; echo "$PASS passed, $FAIL failed"
[ "$FAIL" = 0 ]
