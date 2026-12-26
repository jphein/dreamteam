#!/bin/bash
# tests/test-lead-dead-scope.sh — a lead scope that holds NO lead (Flow d3ab3264, 2026-12-25).
#
# 2026-12-25: the lead's Claude was gone, but a root gpg-agent it had started stayed in the lead's scope. The watchdog saw
# "the lead's scope is active" every tick and typed nothing; a --fresh launch died in systemd-run's "already loaded" with
# nothing written. What must hold now:
#   • watchdog: a held scope (active, or loaded) with no lead anywhere is a DEAD scope after 2 passes. Pass 1 warns and
#     names what the scope holds. Pass 2 moves every process to a transient scope of its own (busctl --user for ours,
#     sudo -n busctl on the system manager for another owner), reads cgroup.procs again, stops the scope only when it
#     is empty, logs each step, says so, and goes on to the relaunch. A move that fails is refused BY NAME: nothing
#     killed, nothing stopped, nothing relaunched. A dry run says what it would move and calls nothing.
#   • launcher: a scope that is held refuses with its state and what it holds, in lead-launch.last too (exit 4 active,
#     exit 7 loaded but not active), never a silent systemd-run failure; --fresh the same.
# Hermetic: systemctl, busctl, sudo and the mailer are stubs on PATH; the scope's cgroup.procs and each pid's status and
# comm are files (LEAD_CGROUP_ROOT, LEAD_PROC_ROOT); the tmux socket is private and has no server.
set -u
umask 077
here=$(cd "$(dirname "$0")/.." && pwd)
WD="$here/scripts/lead-watchdog.sh"; LA="$here/scripts/lead-launch.sh"
T=$(mktemp -d "${TMPDIR:-/var/tmp}/lead-dsc.XXXXXX") || exit 2
trap 'rm -rf -- "$T"' EXIT
U="lead-dsc$$"; PANE="dsc$$:0.0"; ME=$(id -u)
mkdir -p "$T/bin" "$T/state" "$T/checks" "$T/leadcwd" "$T/hm/.config" "$T/sd" "$T/sessions" "$T/cg/user.slice/$U.scope"
CGP="$T/cg/user.slice/$U.scope/cgroup.procs"
SID=$(printf '%08x' $(( ($$ * 65537 + RANDOM) & 0xffffffff )))-2222-3333-4444-555555555555

cat > "$T/bin/systemctl" <<EOF
#!/bin/bash
echo "\$*" >> "$T/systemctl.log"
[ "\$1" = --user ] && shift
verb=\$1; shift; u=""; for a in "\$@"; do case "\$a" in -*) ;; *) u=\$a ;; esac; done
[ -n "\$u" ] || exit 1
ld=\$(cat "$T/sd/\$u.load" 2>/dev/null || echo not-found); ac=\$(cat "$T/sd/\$u.active" 2>/dev/null || echo inactive)
case "\$verb" in
  is-active) [ "\$ac" = active ] ;;
  show) printf 'LoadState=%s\nActiveState=%s\nControlGroup=%s\n' "\$ld" "\$ac" "\$(cat "$T/sd/\$u.cg" 2>/dev/null)" ;;
  stop) cgp="$T/cg\$(cat "$T/sd/\$u.cg" 2>/dev/null)/cgroup.procs"
        if [ -s "\$cgp" ]; then echo "KILLED \$(tr '\n' ' ' < "\$cgp")" >> "$T/killed.log"; : > "\$cgp"; fi
        [ -e "$T/stop.keeps" ] || { echo not-found > "$T/sd/\$u.load"; echo inactive > "$T/sd/\$u.active"; } ;;
  reset-failed) echo not-found > "$T/sd/\$u.load"; echo inactive > "$T/sd/\$u.active" ;;
  *) exit 1 ;;
esac
EOF
cat > "$T/bin/busctl" <<EOF
#!/bin/bash
echo "\${SUDO_STUB:+sudo }\$*" >> "$T/busctl.log"
[ -e "$T/busctl.fail" ] && { echo "Call failed: Access denied" >&2; exit 1; }
p=""; prev2=""; prev=""; for a in "\$@"; do [ "\$prev2" = au ] && [ "\$prev" = 1 ] && [ -z "\$p" ] && p=\$a; prev2=\$prev; prev=\$a; done
[ -e "$T/busctl.stay" ] || { grep -vx -- "\$p" "$CGP" > "$CGP.n"; cat "$CGP.n" > "$CGP"; rm -f "$CGP.n"; }
echo "o \"/org/freedesktop/systemd1/job/1\""
EOF
cat > "$T/bin/sudo" <<EOF
#!/bin/bash
echo "\$*" >> "$T/sudo.log"
[ -e "$T/sudo.fail" ] && { echo "sudo: a password is required" >&2; exit 1; }
[ "\$1" = -n ] && shift
SUDO_STUB=1 exec "\$@"
EOF
printf '#!/bin/bash\necho "$*" >> "%s/mail.log"\n' "$T" > "$T/bin/mail"
# the scope runner is systemd-run itself, found on PATH (LEAD_SCOPE_RUN is NOT set: with it the launcher skips the
# scope look, as the watchdog suite needs): a stub that logs and starts nothing
printf '#!/bin/bash\necho "$*" >> "%s/scope-run.log"\nexit 0\n' "$T" > "$T/bin/systemd-run"
chmod +x "$T/bin/"*
: > "$T/env.sh"
proc() { mkdir -p "$T/proc/$1"; printf 'Name:\t%s\nUid:\t%s\t%s\t%s\t%s\n' "$3" "$2" "$2" "$2" "$2" > "$T/proc/$1/status"; printf '%s\n' "$3" > "$T/proc/$1/comm"; }
proc 4242 0 gpg-agent; proc 5151 "$ME" sleep; proc 6161 "$ME" claude
CWDR=$(cd "$T/leadcwd" && pwd -P)
printf 'session=%s\npane=%s\ncwd=%s\n' "$SID" "$PANE" "$CWDR" > "$T/state/lead.session"
export PATH="$T/bin:$PATH" HOME="$T/hm" XDG_CONFIG_HOME="$T/hm/.config" LEAD_WATCHDOG_STATE="$T/state" CHECKS_DIR="$T/checks" \
       LEAD_LAUNCH_ENV="$T/env.sh" LEAD_WATCHDOG_MAIL="$T/bin/mail" LEAD_TMUX_SOCKET="dsc-$$" \
       LEAD_SCOPE_UNIT="$U" LEAD_CGROUP_ROOT="$T/cg" LEAD_PROC_ROOT="$T/proc" DREAMTEAM_LEAD_PANE="$PANE" \
       LEAD_CLAUDE_SESSIONS="$T/sessions" LEAD_WATCHDOG_WAIT=1
unset LEAD_SCOPE_RUN
pass=0; fail=0
ok()  { pass=$((pass+1)); echo "ok   $1"; }
bad() { fail=$((fail+1)); echo "FAIL $1"; }
held() {  # held <active|failed> <pid…>: the scope's state and what its cgroup holds
    local a=$1; shift
    echo loaded > "$T/sd/$U.scope.load"; echo "$a" > "$T/sd/$U.scope.active"; echo "/user.slice/$U.scope" > "$T/sd/$U.scope.cg"
    : > "$CGP"; for p in "$@"; do echo "$p" >> "$CGP"; done
}
reset() {
    rm -f "$T"/*.log "$T/state/lead-launch.log" "$T/busctl.fail" "$T/busctl.stay" "$T/sudo.fail" "$T/stop.keeps" "$T/state/lead-deadscope.passes" \
          "$T/state/lead-scope.log" "$T/state/lead-launch.last" "$T/state/lead-watchdog.off" "$T/checks/lead-liveness.line"
    t=$(date +%s); printf '%s\n%s\n%s\n' "$t" "$t" "$t" > "$T/state/lead-watchdog.relaunches"   # the budget is spent: a
}                                                       # cleared scope ends at the budget line, nothing is ever started
wd() { bash "$WD" "$@" 2>&1; }
stopped() { grep -q "^--user stop $U.scope" "$T/systemctl.log" 2>/dev/null; }
calls() { cat "$T/busctl.log" "$T/sudo.log" 2>/dev/null | wc -l; }

# ── watchdog: pass 1 names, pass 2 moves ────────────────────────────────────────────────────────────────────────
reset; held active 4242
out=$(wd)
grep -q "the lead's scope $U.scope is active: nothing made, nothing typed" <<<"$out" && grep -q 'pass 1 of 2' <<<"$out" \
  && grep -q '4242(gpg-agent, uid 0)' <<<"$out" && ok "pass 1: warn, names the scope, the pass and what it holds" || bad "pass 1: $out"
! grep -q 'No such file' <<<"$out" && ok "…and the missing pass record leaks no shell error into the line" || bad "pass 1 stderr: $out"
[ "$(calls)" = 0 ] && ! stopped && ok "…pass 1 moves and stops nothing" || bad "pass 1 acted: $(cat "$T/busctl.log" "$T/sudo.log" "$T/systemctl.log" 2>/dev/null)"
grep -q '4242(gpg-agent, uid 0)' "$T/mail.log" 2>/dev/null && ok "…and the tell names what the scope holds" || bad "pass 1 tell: $(cat "$T/mail.log" 2>&1)"

out=$(wd)
grep -q '^-n busctl call org.freedesktop.systemd1 /org/freedesktop/systemd1 org.freedesktop.systemd1.Manager StartTransientUnit ssa(sv)a(sa(sv)) lead-moved-gpg-agent-4242.scope fail 1 PIDs au 1 4242 0$' "$T/sudo.log" 2>/dev/null \
  && ok "pass 2: a root process is moved on the SYSTEM manager through sudo -n busctl, into a scope of its own" || bad "pass 2 move: sudo $(cat "$T/sudo.log" 2>&1) busctl $(cat "$T/busctl.log" 2>&1)"
! grep -q -- '--user' "$T/busctl.log" 2>/dev/null && ok "…not on the user manager" || bad "root move went to the user manager"
stopped && [ ! -e "$T/killed.log" ] && ok "…the scope is stopped, and only once it is empty (nothing killed)" || bad "stop: $(cat "$T/systemctl.log" "$T/killed.log" 2>&1)"
grep -q 'move 4242(gpg-agent, uid 0) → lead-moved-gpg-agent-4242.scope via sudo -n busctl' "$T/state/lead-scope.log" 2>/dev/null \
  && grep -q "stop $U.scope (empty): ok" "$T/state/lead-scope.log" && ok "…every step is in lead-scope.log" || bad "log: $(cat "$T/state/lead-scope.log" 2>&1)"
grep -q 'relaunches already in the last hour' <<<"$out" && ok "…and the watchdog goes on toward the relaunch (here it stops at the spent budget)" || bad "after the clear: $out"
grep -q "cleared" "$T/mail.log" && grep -q '4242(gpg-agent)' "$T/mail.log" && ok "…the tell says the scope was cleared and what was moved" || bad "clear tell: $(cat "$T/mail.log")"

# ── this user's process: the user manager, no sudo ──────────────────────────────────────────────────────────────
reset; held active 5151; wd >/dev/null; out=$(wd)
grep -q "^--user call .* lead-moved-sleep-5151.scope fail 1 PIDs au 1 5151 0$" "$T/busctl.log" 2>/dev/null && [ ! -e "$T/sudo.log" ] \
  && ok "a process of this user is moved on the USER manager (busctl --user), no sudo" || bad "own move: busctl $(cat "$T/busctl.log" 2>&1) sudo $(cat "$T/sudo.log" 2>&1)"
stopped && [ ! -e "$T/killed.log" ] && ok "…then the empty scope is stopped" || bad "own stop: $(cat "$T/systemctl.log" "$T/killed.log" 2>&1)"

# ── a move that cannot be made: refused by name, nothing stopped, nothing relaunched ───────────────────────────
reset; held active 4242; touch "$T/sudo.fail"; wd >/dev/null; out=$(wd)
grep -q 'CHECK lead-liveness fail' <<<"$out" && grep -q 'nothing killed, nothing relaunched' <<<"$out" && grep -q '4242(gpg-agent, uid 0) could not be moved' <<<"$out" \
  && ok "no sudo: fail, names the process that could not be moved, nothing killed, nothing relaunched" || bad "sudo fail: $out"
! stopped && [ ! -e "$T/killed.log" ] && ! grep -q 'relaunches already' <<<"$out" && ok "…the scope is not stopped and the watchdog stops there" || bad "sudo fail acted: $(cat "$T/systemctl.log" 2>&1)"
grep -q 'could not be moved' "$T/mail.log" && ok "…the tell carries the cause" || bad "sudo fail tell: $(cat "$T/mail.log" 2>&1)"

reset; held active 4242 5151; touch "$T/busctl.stay"; wd >/dev/null; out=$(wd)
! stopped && [ ! -e "$T/killed.log" ] && grep -q 'still holds' <<<"$out" && ok "a move that leaves the pid inside: the scope is NOT stopped (a stop would kill it), named" || bad "stay: $out $(cat "$T/systemctl.log" 2>&1)"

reset; held active 7777; wd >/dev/null; out=$(wd)
! grep -q 'No such file' <<<"$out" && grep -q '7777(?, uid ?)' <<<"$out" && [ "$(calls)" = 0 ] && ! stopped \
  && ok "a pid with no /proc entry (owner unknown): not moved, not stopped, named, no shell error" || bad "unknown owner: $out"

reset; held active 4242 6161; wd >/dev/null; out=$(wd)
[ "$(calls)" = 0 ] && ! stopped && [ ! -e "$T/killed.log" ] && ! grep -q 'relaunches already' <<<"$out" \
  && grep -q '^CHECK lead-liveness fail · .*a Claude runs in .*6161(claude, uid [0-9]*).*nothing killed, nothing relaunched' <<<"$out" \
  && ok "a Claude in the scope (the lead on an id the record does not name yet): a fail line naming it, nothing moved, stopped, killed or relaunched" || bad "claude in scope: $out"

# ── a scope that is loaded but not active is held too ───────────────────────────────────────────────────────────
reset; held failed 4242
out=$(wd)
grep -q "the lead's scope $U.scope is loaded (failed): nothing made, nothing typed" <<<"$out" && grep -q 'pass 1 of 2' <<<"$out" \
  && ok "a loaded, failed scope (systemd-run would say 'already loaded') is held: pass 1" || bad "loaded failed: $out"

# a failed scope whose cgroup is gone holds nothing: pass 2 stops it and reset-failed unloads it, no move at all
reset; held failed; rm -f "$T/sd/$U.scope.cg"; touch "$T/stop.keeps"; wd >/dev/null; out=$(wd)
[ "$(calls)" = 0 ] && grep -q "^--user reset-failed $U.scope" "$T/systemctl.log" 2>/dev/null && grep -q 'relaunches already in the last hour' <<<"$out" \
  && ok "a failed scope with no cgroup: nothing to move, reset-failed frees the name, the tick goes on" || bad "failed no cgroup: $out $(cat "$T/systemctl.log" 2>&1)"

# ── two passes means two in a row: a pass older than 10 min starts over ────────────────────────────────────────
reset; held active 4242; printf '%s 1 %s\n' "$U" "$(( $(date +%s) - 1200 ))" > "$T/state/lead-deadscope.passes"
out=$(wd)
grep -q 'pass 1 of 2' <<<"$out" && [ "$(calls)" = 0 ] && ok "a first pass 20 min old does not count: this is pass 1 again" || bad "stale pass: $out"

# ── a lead holding its id somewhere: alive, never moved ─────────────────────────────────────────────────────────
reset; held active 4242
( exec -a "holder $SID" sleep 20 ) & hp=$!; sleep 0.3
wd >/dev/null; out=$(wd); kill "$hp" 2>/dev/null; wait "$hp" 2>/dev/null
grep -q "the lead's id ${SID:0:8} is in the command line" <<<"$out" && [ "$(calls)" = 0 ] && ! stopped \
  && ok "a process carrying the lead's id: alive, nothing moved or stopped" || bad "id holder: $out"

# ── dry run: says, calls nothing ────────────────────────────────────────────────────────────────────────────────
reset; held active 4242; printf '%s 1 %s\n' "$U" "$(date +%s)" > "$T/state/lead-deadscope.passes"
out=$(wd --dry-run)
grep -q '^DRY .*would move 4242(gpg-agent, uid 0)' <<<"$out" && [ "$(calls)" = 0 ] && ! stopped \
  && ok "dry run at pass 2: says what it would move, calls nothing" || bad "dry: $out"

# ── launcher ─────────────────────────────────────────────────────────────────────────────────────────────────────
reset; held failed 4242
out=$(bash "$LA" 2>&1); rc=$?
[ "$rc" = 7 ] && grep -q "refused: the lead's scope $U.scope is still loaded (failed) and holds 4242(gpg-agent, uid 0)" <<<"$out" \
  && grep -q "still loaded (failed) and holds 4242(gpg-agent, uid 0)" "$T/state/lead-launch.last" 2>/dev/null && [ ! -e "$T/scope-run.log" ] \
  && ok "launcher, loaded scope: exit 7, the state and what it holds, in lead-launch.last too; no runner started" || bad "launcher loaded: rc $rc $out"
grep -q "exit 7: the lead's scope $U.scope is still loaded (failed)" "$T/state/lead-launch.log" 2>/dev/null && ok "…and appended to lead-launch.log (kept when the watchdog clears .last)" || bad "launch log: $(cat "$T/state/lead-launch.log" 2>&1)"
reset; held failed 4242
out=$(bash "$LA" --fresh 2>&1); rc=$?
[ "$rc" = 7 ] && grep -q "still loaded (failed) and holds 4242" "$T/state/lead-launch.last" 2>/dev/null && [ ! -e "$T/scope-run.log" ] \
  && grep -q "exit 7 (--fresh): " "$T/state/lead-launch.log" 2>/dev/null \
  && ok "launcher --fresh, loaded scope: refused and logged, not a silent systemd-run failure" || bad "launcher --fresh: rc $rc $out"
reset; held active 4242
out=$(bash "$LA" 2>&1); rc=$?
[ "$rc" = 4 ] && grep -q "refused: a lead is already there: its scope $U.scope is active; it holds 4242(gpg-agent, uid 0)" <<<"$out" && [ ! -e "$T/scope-run.log" ] \
  && ok "launcher, active scope: exit 4 as before, now naming what it holds" || bad "launcher active: rc $rc $out"
reset; rm -f "$T/sd/$U.scope."*
out=$(bash "$LA" 2>&1); rc=$?
[ "$rc" = 0 ] && grep -q -- "--unit=$U " "$T/scope-run.log" 2>/dev/null && ok "control: no scope of that name, the launcher starts the runner" || bad "launcher control: rc $rc $out"

echo "lead-dead-scope: $pass passed, $fail failed"
[ "$fail" -eq 0 ]
