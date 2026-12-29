#!/usr/bin/env bash
# tests/lib/second-user.sh: how a suite reaches a second local user (nobody) for a case. The root tool test-foreign-uid
# is tried first, then plain sudo while the host allows it. Neither: the case is skipped with the reason. Here sudo is
# a stand-in on PATH that logs its argv and answers as the case sets; the tool is a file the stand-in recognises.
# Nothing here needs real sudo. Covers:
# - the route chosen for each host shape, including one whose policy keeps a `sudo -n true` canary but refuses the
#   rest: no route, so a skip, not a red;
# - the exact argv of hold, release and chown by each route;
# - with no route they run nothing;
# - suites call the helper and never a `sudo -n true` canary or a direct second-user sudo.
set -uo pipefail
R="$(cd "$(dirname "$0")/.." && pwd)"; LIB="$R/tests/lib/second-user.sh"
pass=0; fail=0
ok()  { echo "PASS: $*"; pass=$((pass + 1)); }
bad() { echo "FAIL: $*"; fail=$((fail + 1)); }
T=$(mktemp -d "${TMPDIR:-/var/tmp}/test-second-user.XXXXXX") || { echo "FAIL: mktemp"; exit 1; }
trap 'rm -rf -- "$T"' EXIT
mkdir -p "$T/bin"
TOOLP="$T/test-foreign-uid"
cat > "$T/bin/sudo" <<EOF
#!/bin/sh
printf '%s\n' "\$*" >> "$T/sudo.log"
[ "\$1" = -n ] || exit 1; shift
case "\$1" in
  -u) [ "\$STUB_U" = allow ] || exit 1; shift 2; [ "\$1" = /usr/bin/id ] && printf '%s\n' "\$STUB_U_UID"; exit 0 ;;
  true) exit 0 ;;
  "$TOOLP") [ "\$STUB_TOOL" = allow ] || exit 1; [ "\$2" = probe ] && printf '%s\n' "\$STUB_TOOL_UID"; exit 0 ;;
  pkill|chown) [ "\$STUB_U" = allow ] || exit 1; exit 0 ;;
esac
exit 1
EOF
chmod 755 "$T/bin/sudo"
export PATH="$T/bin:$PATH" SECOND_USER_TOOL="$TOOLP"
# --- the suites
for f in "$R"/tests/test-*.sh; do
  case "$f" in "$R/tests/test-second-user.sh") continue ;; esac
  grep -HnE '^[^#]*sudo -n true' "$f"
done > "$T/canary"
[ ! -s "$T/canary" ] && ok "no suite gates a case on a 'sudo -n true' canary" || bad "canary in: $(tr '\n' ' ' < "$T/canary")"
W="$R/tests/test-lead-watchdog.sh"
grep -q '^\. "\$here/tests/lib/second-user.sh"' "$W" && grep -q 'second_user_pick' "$W" && ok "the watchdog suite reaches its second user through the helper" || bad "the watchdog suite does not use tests/lib/second-user.sh"
grep -nE '^[^#]*sudo -n (-u nobody|chown|pkill)' "$W" > "$T/direct"
[ ! -s "$T/direct" ] && ok "the watchdog suite runs no second-user sudo of its own" || bad "direct sudo: $(tr '\n' ' ' < "$T/direct")"
if [ ! -f "$LIB" ]; then bad "no $LIB"; echo "second-user: $pass passed, $fail failed"; exit 1; fi
# shellcheck source=lib/second-user.sh
. "$LIB"
# host <tool: yes|no> <tool access: allow|deny> <tool uid> <-u: allow|deny> <-u uid>
host() { : > "$T/sudo.log"; rm -f "$TOOLP"; [ "$1" = yes ] && { : > "$TOOLP"; chmod 755 "$TOOLP"; }
  export STUB_TOOL=$2 STUB_TOOL_UID=$3 STUB_U=$4 STUB_U_UID=$5; }
calls() { cat "$T/sudo.log"; }

host yes allow 65534 allow 65534; second_user_pick; rc=$?
[ "$rc" = 0 ] && [ "$SECOND_USER" = tool ] && [ "$(calls)" = "-n $TOOLP probe nobody" ] && ok "the tool answers 65534: route tool, by one exact probe" || bad "tool: rc=$rc via=$SECOND_USER calls=$(calls)"
host yes allow 1000 allow 65534; second_user_pick; rc=$?
[ "$rc" = 0 ] && [ "$SECOND_USER" = sudo ] && ok "a tool answering another uid is not taken: route sudo" || bad "tool wrong uid: rc=$rc via=$SECOND_USER"
host no deny 0 allow 65534; second_user_pick; rc=$?
[ "$rc" = 0 ] && [ "$SECOND_USER" = sudo ] && [ "$(calls)" = "-n -u nobody /usr/bin/id -u" ] && ok "no tool, sudo -u allowed: route sudo, by a real uid probe" || bad "sudo: rc=$rc via=$SECOND_USER calls=$(calls)"
host no deny 0 allow 1000; second_user_pick; rc=$?
[ "$rc" = 1 ] && [ -z "$SECOND_USER" ] && ok "sudo -u that is not really nobody: no route" || bad "sudo wrong uid: rc=$rc via=$SECOND_USER"
host no deny 0 deny 0; second_user_pick; rc=$?
[ "$rc" = 1 ] && [ -z "$SECOND_USER" ] && grep -q "is not installed; sudo -n -u nobody id -u answered 'nothing'" <<<"$SECOND_USER_WHY" && ok "neither route: no route, and the reason names both" || bad "neither: rc=$rc why=$SECOND_USER_WHY"
host yes deny 0 deny 0; second_user_pick; rc=$?
[ "$rc" = 1 ] && grep -q "probe nobody answered 'nothing'" <<<"$SECOND_USER_WHY" && ok "a tool sudo refuses: the reason says so" || bad "tool refused: why=$SECOND_USER_WHY"
host no deny 0 deny 0; sudo -n true && canary=pass || canary=fail; : > "$T/sudo.log"; second_user_pick; rc=$?
[ "$canary" = pass ] && [ "$rc" = 1 ] && ! grep -qx -- '-n true' "$T/sudo.log" && ok "a host that allows 'sudo -n true' but nothing else: no route (a skip, not a red), and true is never asked" || bad "canary host: canary=$canary rc=$rc calls=$(calls)"
U=0a1b2c3d-2222-3333-4444-555555555555
host yes allow 65534 deny 0; second_user_pick; : > "$T/sudo.log"
second_user_hold "$U" 25; second_user_release "$U"; second_user_chown "$T/f"
[ "$(calls)" = "-n $TOOLP hold nobody $U 25
-n $TOOLP release nobody $U
-n $TOOLP chown-test nobody $T/f" ] && ok "route tool: hold, release and chown-test, each one exact tool line" || bad "tool argv: $(calls)"
host no deny 0 allow 65534; second_user_pick; : > "$T/sudo.log"
second_user_hold "$U" 25; second_user_release "$U"; second_user_chown "$T/f"
[ "$(calls)" = "-n -u nobody setsid bash -c sleep 25; : lw-other --resume=$U
-n pkill -u nobody -f -- lw-other --resume=$U
-n chown nobody $T/f" ] && ok "route sudo: the same three by plain sudo" || bad "sudo argv: $(calls)"
second_user_hold "$U" '5; id'; rc=$?
[ "$rc" = 2 ] && ok "hold: SECONDS that is not a number runs nothing" || bad "hold bad seconds: rc=$rc"
host no deny 0 deny 0; second_user_pick; : > "$T/sudo.log"
second_user_hold "$U" 25; r1=$?; second_user_release "$U"; r2=$?; second_user_chown "$T/f"; r3=$?
[ "$r1$r2$r3" = 111 ] && [ ! -s "$T/sudo.log" ] && ok "no route: hold, release and chown run nothing (1)" || bad "no route: $r1$r2$r3 $(calls)"
# --- second_user_dir: the root tool takes only files in the caller's runtime dir (dreamteam#769 r3), so a file given away
# sits in a fresh private dir there; no runtime dir, and the case is skipped with the reason
mkdir -m 700 "$T/rt"
d=$(XDG_RUNTIME_DIR="$T/rt" second_user_dir); rc=$?
[ "$rc" = 0 ] && [ "${d%/*}" = "$T/rt" ] && [ -d "$d" ] && [ "$(stat -c '%u %a' "$d")" = "$(id -u) 700" ] \
  && ok "second_user_dir: a fresh 0700 dir of this user's in XDG_RUNTIME_DIR" || bad "second_user_dir: rc=$rc d=$d"
d2=$(XDG_RUNTIME_DIR="$T/rt" second_user_dir); [ -n "$d2" ] && [ "$d2" != "$d" ] && ok "second_user_dir: a new dir each call" || bad "second_user_dir twice: $d $d2"
out=$(XDG_RUNTIME_DIR="$T/none" second_user_dir 2>&1); rc=$?
[ "$rc" = 1 ] && [ ! -e "$T/none" ] && grep -q "no runtime dir $T/none" <<<"$out" && ok "second_user_dir: a missing runtime dir is no dir (1), with the reason, and it is not made" || bad "second_user_dir missing: rc=$rc $out"
chmod 750 "$T/rt"; out=$(XDG_RUNTIME_DIR="$T/rt" second_user_dir 2>&1); rc=$?; chmod 700 "$T/rt"
[ "$rc" = 1 ] && grep -q "not this user's private" <<<"$out" && ok "second_user_dir: a runtime dir others can enter is no dir (1)" || bad "second_user_dir 750: rc=$rc $out"
grep -qE '^[^#]*second_user_chown "\$[A-Za-z_]+/lead\.session"' "$W" && grep -q 'second_user_dir' "$W" \
  && ok "the watchdog suite gives away a file in a dir from second_user_dir" || bad "the watchdog suite does not use second_user_dir"
echo "second-user: $pass passed, $fail failed"
[ "$fail" = 0 ]
