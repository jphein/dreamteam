#!/bin/bash
# tests/probe-lead-watchdog-systemd.sh — by hand, NOT under tests/run.sh (Flow row 4fc22976): the lead watchdog and its
# launcher against the REAL user systemd manager. Moved verbatim out of tests/test-lead-watchdog.sh, where it was the
# last group before the unit-file check: run.sh's systemd-run shim now fails any --user call from a suite.
# What it checks: the cgroup the lead's process lands in (its named scope, ManagedOOMPreference=avoid and the mark
# oomd reads), an active named scope stopping the relaunch and the launcher, systemd refusing a second scope of the
# name, and the watchdog as a oneshot unit with no tmux server: what it starts outlives the unit.
# It starts real user-manager scopes and units (its own names: lead-lwtest<pid>, lwtest-wd-<pid>; --collect), never
# a dreamteam-* unit. Where there is no user systemd it prints a skip line and exits 0.
#   bash tests/probe-lead-watchdog-systemd.sh
# The harness below (private HOME, private tmux socket, stub claude and mailer, helpers) is the suite's own, copied as it is.
# The only session id used here is a made-up one: the suite also runs on the host where the real lead lives.
set -u
umask 077                        # as the real writer: a record others can write is no record
here=$(cd "$(dirname "$0")/.." && pwd)
WD="$here/scripts/lead-watchdog.sh"
LA="$here/scripts/lead-launch.sh"
T=$(mktemp -d "${TMPDIR:-/var/tmp}/lead-wd.XXXXXX")
# STANDALONE (Flow row df7eeb5f): no tmux server this suite starts, its own or the watchdog's, may read the caller's
# tmux configuration. A ~/.tmux.conf with `base-index 1` and `pane-base-index 1` (one host's) moves every pane address
# the suite uses: a direct run there on 2026-11-27 read 105 ok, 22 failed, while the same tree under tests/run.sh
# (which gives each suite a private HOME) read 127 ok. So the suite takes a private HOME itself.
export HOME="$T/tmuxhome" XDG_CONFIG_HOME="$T/tmuxhome/.config"; mkdir -p "$XDG_CONFIG_HOME"
reap_stubs() {  # end stub claudes of THIS run only: a pidfd first, then the command line must name our temp dir
    python3 -I - "$T" <<'PY' 2>/dev/null || true
import os, signal, sys
for n in os.listdir("/proc"):
    if not n.isdigit(): continue
    try: fd = os.pidfd_open(int(n))
    except OSError: continue
    try:
        if (sys.argv[1] + "/bin/claude").encode() in open(f"/proc/{n}/cmdline", "rb").read():
            signal.pidfd_send_signal(fd, signal.SIGKILL)
    except OSError: pass
    finally: os.close(fd)
PY
}
# ROW (2026-12-15): a PRIVATE tmux socket per run, so two suites at once (or a run beside a live `lwtest`) never
# share a server, a session or a pane. A fixed -L name made a second suite's sessions collide with the first's.
LW="lwtest-$$"
trap 'tmux -L $LW kill-server 2>/dev/null; reap_stubs; rm -rf "$T"' EXIT
mkdir -p "$T/bin" "$T/state" "$T/checks" "$T/leadcwd"
cat > "$T/bin/claude" <<'EOF'
#!/bin/bash
echo "stub claude $*" > "${STUB_OUT:?}/claude.args"; echo "$#" > "$STUB_OUT/claude.argc"; printf '%s' "${!#}" > "$STUB_OUT/claude.last"; pwd -P > "$STUB_OUT/claude.cwd"; printf '%s' "${AGENT_MAIL_FROM-<unset>}" > "$STUB_OUT/claude.mailfrom"; ls -l /proc/$$/fd > "$STUB_OUT/claude.fds" 2>&1; echo $$ > "$STUB_OUT/claude.pid"; echo x >> "$STUB_OUT/claude.starts"
got=""; IFS= read -r -t 3 got; printf '%s' "$got" > "$STUB_OUT/claude.stdin"; sleep 40
EOF
chmod +x "$T/bin/claude"
printf '#!/bin/bash\nexit 0\n' > "$T/bin/true-mail"; chmod +x "$T/bin/true-mail"
# the stub scope runner: logs its whole call, drops the runner's own options, runs the command in place
cat > "$T/bin/scope-run" <<EOF
#!/bin/bash
echo "\$*" >> "$T/scope-run.log"
while [ "\$#" -gt 0 ]; do case "\$1" in -p) shift 2 ;; -*) shift ;; *) break ;; esac; done
exec "\$@"
EOF
chmod +x "$T/bin/scope-run"
printf '#!/bin/bash\necho "$*" >> "%s/scope-fail.log"\nexit 1\n' "$T" > "$T/bin/scope-fail"; chmod +x "$T/bin/scope-fail"
# a process that is NOT named claude and carries the id in another argument form (reaped with the stubs: its path
# starts like theirs)
printf '#!/bin/bash\nsleep 40\n' > "$T/bin/claude-wrap"; chmod +x "$T/bin/claude-wrap"
: > "$T/env.sh"
CWDR=$(cd "$T/leadcwd" && pwd -P)
export STUB_OUT="$T" PATH="$T/bin:$PATH" LEAD_WATCHDOG_STATE="$T/state" CHECKS_DIR="$T/checks" \
       LEAD_LAUNCH_ENV="$T/env.sh" LEAD_WATCHDOG_MAIL="$T/bin/true-mail" LEAD_TMUX_SOCKET=$LW LEAD_WATCHDOG_WAIT=5 \
       LEAD_SHELL_CMD="bash --norc --noprofile" LEAD_SCOPE_RUN="$T/bin/scope-run" LEAD_SCOPE_UNIT="lead-lwtest$$"
pass=0; fail=0
ok()  { pass=$((pass+1)); echo "ok   $1"; }
bad() { fail=$((fail+1)); echo "FAIL $1"; }
run() { bash "$WD" 2>&1; }
S8=$(printf "%08x" $(( ($$ * 65537 + RANDOM * 32768 + RANDOM) & 0xffffffff )))   # ROW: the id is UNIQUE PER RUN: the watchdog refuses to start a lead while ANY process on the host carries it in its command line, so a second suite at once (every stub carried the same fixed id) collided through the process table
SID=${S8}-2222-3333-4444-555555555555
OTHER=99999999-8888-7777-6666-555555555555
reset() { reap_stubs; rm -f "$T/claude.args" "$T/claude.cwd" "$T/claude.pid" "$T/state/lead-watchdog.relaunches" "$T/state/lead-watchdog.off" "$T/scope-run.log" "$T/scope-fail.log" "$T/hook.count" "$T/hook.at" "$T/hook.send" "$T/hook.send-pane" "$T/hook.respawn" "$T/hook.pause" "$T/elsewhere.out" "$T/claude.fds" "$T/claude.stdin" "$T/claude.starts" "$T/claude.mailfrom" "$T/state/lead-launch.last"; }
sess_file() { printf 'session=%s\npane=%s\ncwd=%s\n' "$SID" "${1:-lwtest:0.0}" "${2:-$CWDR}" > "$T/state/lead.session"; }
fresh() {  # a server with one session `lwtest`, one pane at a bash prompt; $1 = text to print first
    tmux -L $LW kill-server 2>/dev/null; reset
    # kill-server returns before the old server has gone; start, then WAIT until the session is there
    for _try in 1 2 3 4 5 6 7 8 9 10; do
        tmux -L $LW new-session -d -s lwtest -x 160 -y 30 "bash --norc --noprofile" 2>/dev/null
        sleep 0.4
        tmux -L $LW has-session -t =lwtest 2>/dev/null && break
    done
    sleep 0.3
    [ -n "${1:-}" ] && { tmux -L $LW send-keys -t lwtest:0.0 -l "printf '%s\n' \"$1\""; tmux -L $LW send-keys -t lwtest:0.0 Enter; sleep 0.5; }
    rm -f "$T/state/lead.session"
}
resumed() { grep -q -- "--resume $SID --permission-mode bypassPermissions" "$T/claude.args" 2>/dev/null; }
typed_nothing() { [ ! -e "$T/claude.args" ] && [ ! -s "$T/state/lead-watchdog.relaunches" ]; }
panes() { tmux -L $LW list-panes -a -F '#{session_name}:#{window_index}.#{pane_index}' 2>/dev/null | sort | tr '\n' ' '; }
la() { ( cd "$T" && timeout 10 bash "$LA" ) 2>&1; }
# ── REAL user systemd, where there is one: the cgroup the lead lands in, and survival past the unit's end ───
if systemd-run --user --scope --quiet --collect true 2>/dev/null; then
  U="lead-lwtest$$r"; STUBRUN=$LEAD_SCOPE_RUN; STUBUNIT=$LEAD_SCOPE_UNIT; unset LEAD_SCOPE_RUN; export LEAD_SCOPE_UNIT="$U"
  fresh ""; sess_file; sleep 1.0; out=$(run); sleep 0.5
  cpid=$(cat "$T/claude.pid" 2>/dev/null); cg=$(cut -d: -f3- /proc/"$cpid"/cgroup 2>/dev/null)
  case "$cg" in */"$U.scope") ok "real systemd: the lead's process is in its named scope ($U.scope)" ;; *) bad "real scope: cgroup '$cg' out: $out" ;; esac
  [ "$(systemctl --user show "$U.scope" -p ManagedOOMPreference --value 2>/dev/null)" = avoid ] \
    && [ "$(python3 -I -c 'import os,sys; print(os.getxattr(sys.argv[1],"user.oomd_avoid").decode())' "/sys/fs/cgroup$cg" 2>/dev/null)" = 1 ] \
    && ok "real systemd: the scope carries ManagedOOMPreference=avoid AND the mark oomd reads (set at creation)" || bad "real scope: no avoid mark on $cg"
  # the named scope is ACTIVE (something of the lead's still lives in it) while the pane sits at a prompt with no
  # child and no claude process exists: the scope alone must stop the relaunch
  systemctl --user stop "$U.scope" 2>/dev/null; reap_stubs; fresh ""; sess_file; sleep 1.0
  systemd-run --user --scope --quiet --collect --unit="$U" sleep 30 > /dev/null 2>&1 &
  for _i in 1 2 3 4 5 6 7 8 9 10; do systemctl --user is-active --quiet "$U.scope" && break; sleep 0.2; done
  out=$(run)
  grep -q "the lead's scope $U.scope is active: nothing made, nothing typed" <<<"$out" && typed_nothing && ok "real systemd: while the named scope is active nothing is typed, though the pane is at a prompt and no claude runs" || bad "active scope: $out"
  # the launcher on its own against that live scope: refused, and systemd would refuse a second scope of that name too
  out=$(la); rc=$?
  [ "$rc" = 4 ] && grep -q "refused: a lead is already there: its scope $U.scope is active" <<<"$out" && [ ! -e "$T/claude.args" ] && ok "real systemd: the launcher refuses while the named scope is active (exit 4), no claude ran" || bad "launcher vs live scope: rc=$rc $out"
  ( cd "$T" && systemd-run --user --scope --quiet --collect --unit="$U" "$T/bin/claude" --resume "$OTHER" ) > /dev/null 2>&1; rc=$?
  [ "$rc" != 0 ] && [ ! -e "$T/claude.args" ] && ok "real systemd: a second scope of the lead's name cannot be created while the first lives (systemd-run exits $rc, the command never runs)" || bad "systemd let a second scope of the name start: rc=$rc"
  systemctl --user stop "$U.scope" 2>/dev/null; reap_stubs
  # the watchdog as a oneshot unit with NO tmux server: what it starts must outlive the unit
  tmux -L $LW kill-server 2>/dev/null; sleep 0.5; reset; sess_file lwtest:3.0
  systemd-run --user --quiet --wait --collect --unit="lwtest-wd-$$" -p Type=oneshot \
    -E STUB_OUT -E PATH -E LEAD_WATCHDOG_STATE -E CHECKS_DIR -E LEAD_LAUNCH_ENV -E LEAD_WATCHDOG_MAIL -E LEAD_TMUX_SOCKET -E LEAD_WATCHDOG_WAIT -E LEAD_SHELL_CMD \
    -E LEAD_SCOPE_UNIT="$U" -E HOME -E TMUX_TMPDIR="${TMUX_TMPDIR:-/tmp}" bash "$WD" > "$T/unit.out" 2>&1
  sleep 1.5
  if tmux -L $LW has-session -t =lwtest 2>/dev/null && kill -0 "$(cat "$T/claude.pid" 2>/dev/null)" 2>/dev/null && ! systemctl --user is-active --quiet "lwtest-wd-$$.service"; then
    ok "real systemd: the unit has ended; the tmux server it started and the lead in it are still alive"
  else bad "survival past the unit: session=$(tmux -L $LW has-session -t =lwtest 2>&1) line=$(cat "$T/checks/lead-liveness.line" 2>&1)"; fi
  case "$(cut -d: -f3- /proc/"$(cat "$T/claude.pid" 2>/dev/null)"/cgroup 2>/dev/null)" in */"$U.scope") ok "real systemd: …and that lead is in its named scope, not in the watchdog unit's cgroup" ;; *) bad "lead cgroup after unit run" ;; esac
  systemctl --user stop "$U.scope" 2>/dev/null; tmux -L $LW kill-server 2>/dev/null
  export LEAD_SCOPE_RUN="$STUBRUN" LEAD_SCOPE_UNIT="$STUBUNIT"
else
  echo "skip real-systemd cases: no user systemd here (systemd-run --user --scope failed)"
fi
echo "probe-lead-watchdog-systemd: $pass ok, $fail failed"; [ "$fail" = 0 ]
