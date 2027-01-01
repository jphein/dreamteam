#!/bin/bash
# tests/test-lead-watchdog.sh — the lead watchdog against a throwaway tmux server (-L lwtest), a stub `claude`, a
# stub mailer and a stub scope runner; one group at the end uses the REAL user systemd where there is one.
#
# What the watchdog must hold (xreview #281 round 1, Sen 2026-11-23):
#   • lead.session is the ONLY identity: text in a pane is never an id;
#   • the place is restored as recorded: session, window index, working directory;
#   • never two leads: a lead alive anywhere on the host stops everything, also one that starts BETWEEN the
#     check and the act (a hook the script calls before each gate starts one at a chosen moment);
#   • one lock for the whole look-and-act, not leaked to a tmux server it starts;
#   • the lead runs in its own named scope, with the oomd preference set when the scope is created.
# Round 2 (xreview 7125502061), final:
#   • "alive" is ANY process on the host whose command line contains the recorded id (any name, any argument form);
#   • not one key reaches the pane before the last gate; after it one tmux call types the launcher's line, and the
#     launcher (scripts/lead-launch.sh) makes the launch-time check under the launch lock: a lead that starts
#     AFTER the watchdog's last gate is refused there (the `send` hook starts one at exactly that moment);
#   • no program the watchdog or the launcher starts holds a lock descriptor (PATH wrappers look at their own fds);
#   • the record is complete and unambiguous or nothing is looked at, made or typed: no default pane, no default
#     directory; a running child in a pane does not make a missing record ok;
#   • no scope runner, a runner that fails, a directory that cannot be entered, no env file: no lead is started.
# The only session id used here is a made-up one: the suite also runs on the host where the real lead lives.
set -u
umask 077                        # as the real writer: a record others can write is no record
here=$(cd "$(dirname "$0")/.." && pwd)
WD="$here/scripts/lead-watchdog.sh"
LA="$here/scripts/lead-launch.sh"
T=$(mktemp -d "${TMPDIR:-/var/tmp}/lead-wd.XXXXXX")
# STANDALONE (Flow row df7eeb5f): no tmux server this suite starts, its own or the watchdog's, may read the caller's
# tmux configuration. A ~/.tmux.conf with `base-index 1` and `pane-base-index 1` (katana) moves every pane address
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
# ROW (Sen 2026-12-15 03:38): a PRIVATE tmux socket per run, so two suites at once (or a run beside a live `lwtest`) never
# share a server, a session or a pane. A fixed -L name made a second suite's sessions collide with the first's.
LW="lwtest-$$"
trap 'tmux -L $LW kill-server 2>/dev/null; reap_stubs; rm -rf "$T"' EXIT
mkdir -p "$T/bin" "$T/state" "$T/checks" "$T/leadcwd"
# The stub writes claude.args FIRST and claude.starts LAST, with a fixed 0.3 s gap after claude.args (Flow dbac72ef): a
# check that waits on claude.args and then reads any other claude.* file fails every run, not only on a loaded host.
# Wait on claude.starts (started) before reading the others; the 12-25 head-3 red read claude.mailfrom too early.
cat > "$T/bin/claude" <<'EOF'
#!/bin/bash
echo "stub claude $*" > "${STUB_OUT:?}/claude.args"; sleep 0.3; echo "$#" > "$STUB_OUT/claude.argc"; printf '%s' "${!#}" > "$STUB_OUT/claude.last"; pwd -P > "$STUB_OUT/claude.cwd"; printf '%s' "${AGENT_MAIL_FROM-<unset>}" > "$STUB_OUT/claude.mailfrom"; ls -l /proc/$$/fd > "$STUB_OUT/claude.fds" 2>&1; echo $$ > "$STUB_OUT/claude.pid"; echo x >> "$STUB_OUT/claude.starts"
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
# started: wait (up to 10 s) for claude.starts, the stub's LAST write, so every claude.* file is complete (Flow dbac72ef)
started() { local _i; for _i in $(seq 1 33); do [ -s "$T/claude.starts" ] && return 0; sleep 0.3; done; return 1; }
typed_nothing() { [ ! -e "$T/claude.args" ] && [ ! -s "$T/state/lead-watchdog.relaunches" ]; }
panes() { tmux -L $LW list-panes -a -F '#{session_name}:#{window_index}.#{pane_index}' 2>/dev/null | sort | tr '\n' ' '; }

# ── alive, and the plain relaunch ───────────────────────────────────────────────────────────────────────────
fresh ""; sess_file; tmux -L $LW send-keys -t lwtest:0.0 -l "sleep 15"; tmux -L $LW send-keys -t lwtest:0.0 Enter; sleep 0.5
out=$(run); grep -q '^CHECK lead-liveness ok · pane lwtest:0.0 has a running child' <<<"$out" && typed_nothing && ok "alive → ok, nothing typed" || bad "alive: $out"

fresh ""; sess_file; sleep 1.2
out=$(run)
grep -q "^CHECK lead-liveness ok · relaunched ${S8} in lwtest:0.0 .* from lead.session in scope lead-lwtest$$.scope" <<<"$out" && resumed && ok "dead at a prompt + lead.session → the lead is resumed from the file" || bad "relaunch: $out $(cat "$T/claude.args" 2>&1)"
# Flow row e57241c9: the lead's mail must carry its name; agent-mail falls back to `agent` with AGENT_MAIL_FROM unset
[ "$(cat "$T/claude.mailfrom" 2>/dev/null)" = sen ] && ok "…and the relaunched lead's claude carries AGENT_MAIL_FROM=sen (its mail is from=sen, not from=agent)" || bad "relaunched lead's AGENT_MAIL_FROM: $(cat "$T/claude.mailfrom" 2>&1)"
[ "$(wc -l < "$T/state/lead-watchdog.relaunches")" = 1 ] && ok "relaunch recorded once" || bad "relaunch history"
grep -q -- "^--unit=lead-lwtest$$ -p ManagedOOMPreference=avoid claude --resume $SID --permission-mode bypassPermissions --model claude-mythos-5-1 relaunched by lead-watchdog at " "$T/scope-run.log" 2>/dev/null \
  && ok "the lead is launched through the scope runner: its own named unit, the oomd preference set at creation, the lead's model" || bad "scope call: $(cat "$T/scope-run.log" 2>&1)"
[ "$(cat "$T/claude.cwd" 2>/dev/null)" = "$CWDR" ] && ok "…in the RECORDED working directory, though the pane stood elsewhere" || bad "cwd: $(cat "$T/claude.cwd" 2>&1) want $CWDR"

# ── identity: lead.session only ─────────────────────────────────────────────────────────────────────────────
fresh "Resume this session with: claude --resume $OTHER"; sleep 1.0; out=$(run)
grep -q '^CHECK lead-liveness fail · no valid lead.session (there is no lead.session)' <<<"$out" && typed_nothing \
  && ok "a resume hint in the pane's history and NO lead.session: fail, nothing typed (history is never an id)" || bad "history used as id: $out"
fresh "Resume this session with: claude --resume $OTHER"; sess_file; sleep 1.0; out=$(run)
resumed && ! grep -q "$OTHER" "$T/claude.args" && ok "history names another id, the file names the lead: the FILE's id is resumed" || bad "history overrode the file: $(cat "$T/claude.args" 2>&1)"
fresh ""; printf 'session=not-a-uuid; rm -rf x\npane=lwtest:0.0\n' > "$T/state/lead.session"; out=$(run)
grep -q 'no valid lead.session' <<<"$out" && typed_nothing && ok "a bad id in lead.session → fail, nothing typed" || bad "bad id: $out"
fresh ""; sess_file; mv "$T/state/lead.session" "$T/real.session"; ln -s "$T/real.session" "$T/state/lead.session"; out=$(run)
grep -q 'no valid lead.session' <<<"$out" && typed_nothing && ok "a symlinked lead.session is not read" || bad "symlinked file: $out"
rm -f "$T/state/lead.session"
fresh ""; printf 'session=%s\npane=lwtest:0.0\ncwd=%s\nlaunch=touch %s/PWNED; claude --resume %s\n' "$SID" "$CWDR" "$T" "$SID" > "$T/state/lead.session"; out=$(run); sleep 0.4
[ ! -e "$T/PWNED" ] && resumed && ok "a tampered launch= line is never typed; the command is built by the watchdog" || bad "tampered launch: $out"
case "$(cat "$T/claude.last" 2>/dev/null)" in *PWNED*|*"touch "*) bad "the brief carries text from the record: $(cat "$T/claude.last")" ;; "relaunched by lead-watchdog at "*) ok "…and the brief is the launcher's own text, nothing from the record's launch= line" ;; *) bad "brief after a tampered record: $(cat "$T/claude.last" 2>&1)" ;; esac
fresh ""; printf 'touch %s/SOURCED\n' "$T" > "$T/evil-env.sh"
printf 'session=%s\npane=lwtest:0.0\ncwd=%s\nlaunch=. %s/evil-env.sh; claude --resume %s --permission-mode bypassPermissions\n' "$SID" "$CWDR" "$T" "$SID" > "$T/state/lead.session"; out=$(run); sleep 0.4
[ ! -e "$T/SOURCED" ] && resumed && ok "a right-shaped launch= naming another env file is not typed either" || bad "evil env: $out"
# the launcher must be there before anything is typed: a copy of the watchdog with no launcher beside it
mkdir -p "$T/nolaunch/lib"; cp "$WD" "$T/nolaunch/"; cp "$here/scripts/lib/lead-record.sh" "$here/scripts/lib/lead-scope.sh" "$T/nolaunch/lib/"
fresh ""; sess_file; sleep 1.0; out=$(bash "$T/nolaunch/lead-watchdog.sh" 2>&1); sleep 0.4
grep -q "^CHECK lead-liveness fail · the launcher (.*/nolaunch/lead-launch.sh) is missing" <<<"$out" && typed_nothing && ! tmux -L $LW capture-pane -p -t lwtest:0.0 | grep -q 'lead-launch' \
  && ok "no launcher beside the watchdog: fail, nothing typed (not a command that cannot run)" || bad "missing launcher: $out"
fresh ""; sess_file; out=$(LEAD_LAUNCH_ENV='/x; touch /nope' run)
grep -q 'not in a plain form' <<<"$out" && typed_nothing && ok "a launch-env setting that is not a plain path: nothing typed" || bad "launch env: $out"
fresh ""; printf 'session=%s\npane=lwtest:0.0\ncwd=/x; touch /nope\n' "$SID" > "$T/state/lead.session"; out=$(run); sleep 0.3
grep -q '^CHECK lead-liveness fail · no valid lead.session (its cwd= line is not a plain absolute path)' <<<"$out" && typed_nothing && ok "a cwd line that is not a plain path: fail, nothing typed (NO fallback to home)" || bad "bad cwd: $out $(cat "$T/claude.cwd" 2>&1)"
# the record is COMPLETE and UNAMBIGUOUS or it is no record (xreview r2 finding 5)
badrec() {  # <name> <expected reason, a grep pattern> <record text>
    fresh ""; printf '%b' "$3" > "$T/state/lead.session"; sleep 0.6; out=$(run); sleep 0.3
    grep -q "^CHECK lead-liveness fail · no valid lead.session ($2" <<<"$out" && typed_nothing && [ -z "$(pgrep -P "$(tmux -L $LW display -p -t lwtest:0.0 '#{pane_pid}')")" ] \
      && ok "record: $1 → fail, nothing typed" || bad "record: $1: $out"
}
badrec "no cwd line (no default directory)" "session, pane and cwd must each be there exactly once" "session=$SID\npane=lwtest:0.0\n"
badrec "no pane line (no default pane)" "session, pane and cwd must each be there exactly once" "session=$SID\ncwd=$CWDR\n"
badrec "a pane line that is not a pane" "its pane= line is not session:window.pane" "session=$SID\npane=lwtest\ncwd=$CWDR\n"
badrec "two session lines, both valid" "session, pane and cwd must each be there exactly once" "session=$SID\nsession=$OTHER\npane=lwtest:0.0\ncwd=$CWDR\n"
badrec "a valid session line, then a corrupt one" "its session= line is not a session id" "session=$SID\npane=lwtest:0.0\ncwd=$CWDR\nsession=zzz\n"
badrec "two cwd lines" "session, pane and cwd must each be there exactly once" "session=$SID\npane=lwtest:0.0\ncwd=$CWDR\ncwd=$T\n"
badrec "two pane lines" "session, pane and cwd must each be there exactly once" "session=$SID\npane=lwtest:0.0\npane=lwtest:0.0\ncwd=$CWDR\n"
badrec "a line of an unknown kind" "it has a line that is none of session, pane, cwd, launch" "session=$SID\npane=lwtest:0.0\ncwd=$CWDR\nextra=1\n"
badrec "a working directory that does not exist" "its working directory does not exist" "session=$SID\npane=lwtest:0.0\ncwd=$T/nowhere\n"
fresh ""; sess_file; chmod 666 "$T/state/lead.session"; sleep 0.6; out=$(run)
grep -q 'no valid lead.session (lead.session can be written by others' <<<"$out" && typed_nothing && ok "record: a file others can write → fail, nothing typed" || bad "writable record: $out"
rm -f "$T/state/lead.session"
# a running child in the default-looking pane does NOT make a missing or corrupt record ok
fresh ""; tmux -L $LW send-keys -t lwtest:0.0 -l "sleep 15"; tmux -L $LW send-keys -t lwtest:0.0 Enter; sleep 0.5; out=$(run)
grep -q '^CHECK lead-liveness fail · no valid lead.session (there is no lead.session)' <<<"$out" && ! grep -q ' ok · ' <<<"$out" && ok "something runs in a pane but there is NO record: fail, never ok" || bad "ok without a record: $out"
printf 'session=%s\npane=lwtest:0.0\ncwd=/x; touch /nope\n' "$SID" > "$T/state/lead.session"; out=$(run)
grep -q '^CHECK lead-liveness fail · no valid lead.session' <<<"$out" && ! grep -q ' ok · ' <<<"$out" && ok "something runs in the recorded pane but the record is corrupt: fail, never ok" || bad "ok with a corrupt record: $out"

# ── the prompt: pending text, continuation prompts, dead panes, live panes ──────────────────────────────────
fresh ""; sess_file; tmux -L $LW send-keys -t lwtest:0.0 -l "touch $T/UNINTENDED #"; sleep 1.2; out=$(run); sleep 0.5
[ ! -e "$T/UNINTENDED" ] && resumed && ok "pending text at the prompt is discarded (Ctrl-U); only the relaunch runs" || bad "pending input ran: $out"
fresh ""; sess_file; tmux -L $LW send-keys -t lwtest:0.0 -l "; touch $T/UNINTENDED2 #"; tmux -L $LW send-keys -t lwtest:0.0 C-a; sleep 1.2; out=$(run); sleep 0.5
[ ! -e "$T/UNINTENDED2" ] && resumed && ok "pending text with the cursor at its start is discarded too (Ctrl-E, then Ctrl-U)" || bad "pending suffix ran: $out"
fresh ""; sess_file; tmux -L $LW send-keys -t lwtest:0.0 -l "if true; then touch $T/PS2RAN"; tmux -L $LW send-keys -t lwtest:0.0 Enter; sleep 1.2; out=$(run); sleep 0.5
grep -q 'pane respawned' <<<"$out" && [ ! -e "$T/PS2RAN" ] && resumed && ok "a pane at a continuation prompt is respawned and the lead resumed; the unfinished command never runs" || bad "not-a-prompt: $out"
[ "$(cat "$T/claude.cwd" 2>/dev/null)" = "$CWDR" ] && ok "…the respawned pane is in the recorded directory" || bad "respawn cwd: $(cat "$T/claude.cwd" 2>&1)"
fresh ""; sess_file; tmux -L $LW set-option -t lwtest remain-on-exit on; tmux -L $LW send-keys -t lwtest:0.0 -l "exit"; tmux -L $LW send-keys -t lwtest:0.0 Enter; sleep 0.8
[ "$(tmux -L $LW display -p -t lwtest:0.0 '#{pane_dead}')" = 1 ] && ok "fixture: the pane is dead and kept" || bad "fixture: pane not dead"
out=$(run); grep -q 'from lead.session, pane respawned' <<<"$out" && resumed && ok "a dead pane (remain-on-exit) is respawned and the lead resumed" || bad "dead pane: $out"
fresh ""; sess_file; tmux -L $LW send-keys -t lwtest:0.0 -l "sleep 20; echo not-a-prompt-line"; tmux -L $LW send-keys -t lwtest:0.0 Enter; sleep 0.6
pid_before=$(tmux -L $LW display -p -t lwtest:0.0 '#{pane_pid}'); out=$(run)
grep -q 'has a running child' <<<"$out" && [ "$(tmux -L $LW display -p -t lwtest:0.0 '#{pane_pid}')" = "$pid_before" ] && typed_nothing && ok "a pane with something running is left alone (no respawn, nothing typed)" || bad "live pane touched: $out"

# ── guards ──────────────────────────────────────────────────────────────────────────────────────────────────
fresh ""; sess_file; touch "$T/state/lead-watchdog.off"; out=$(run)
grep -q '^CHECK lead-liveness warn · watchdog off' <<<"$out" && [ ! -e "$T/claude.args" ] && ok "kill-switch → warn, nothing typed" || bad "kill-switch: $out"
fresh ""; sess_file; now=$(date +%s); printf '%s\n%s\n%s\n' "$((now-100))" "$((now-200))" "$((now-300))" > "$T/state/lead-watchdog.relaunches"; out=$(run)
grep -q '^CHECK lead-liveness fail · .*3 relaunches already' <<<"$out" && [ ! -e "$T/claude.args" ] && ok "loop guard → fail after 3 in an hour" || bad "loop: $out"
fresh ""; sess_file; ( exec 8>"$T/state/lead.lock"; flock 8; sleep 4 ) & holder=$!; sleep 0.4; out=$(run); wait "$holder" 2>/dev/null
grep -q '^CHECK lead-liveness warn · the lead lock is held (a launch of the lead, or another lead-watchdog run): nothing done this tick' <<<"$out" && typed_nothing \
  && ok "THE lead lock is held (another run, or a launch in progress: it is one lock): nothing done this tick" || bad "lock: $out"
grep -q 'exec 9>"\$LOCK"' "$WD" && grep -q '^LOCK="\$STATE/lead.lock"' "$WD" && grep -q 'exec 8>"\$STATE/lead.lock"' "$LA" && ! grep -q 'lead-launch.lock\|lead-watchdog.lock' "$WD" "$LA" \
  && ok "the watchdog and the launcher name the SAME lock file, <state>/lead.lock, and no other" || bad "lock path"

# ── the place is restored as recorded ───────────────────────────────────────────────────────────────────────
tmux -L $LW kill-server 2>/dev/null; sleep 0.5; reset; sess_file lwtest:3.0
out=$(run)
grep -q '^CHECK lead-liveness ok · relaunched '"$S8"' in lwtest:3.0 .* from lead.session, session recreated' <<<"$out" && resumed && ok "no tmux server: the session is recreated and the lead resumed in the RECORDED window (lwtest:3.0)" || bad "recreate, no server: $out panes=$(panes)"
[ "$(cat "$T/claude.cwd" 2>/dev/null)" = "$CWDR" ] && ok "…in the recorded working directory" || bad "recreate cwd: $(cat "$T/claude.cwd" 2>&1)"
grep -q -- '--unit=tmux-lwtest.* tmux -L '"$LW"' new-session -d -s lwtest' "$T/scope-run.log" 2>/dev/null && ok "a tmux server the watchdog starts goes through the scope runner (never a child of the unit)" || bad "server scope: $(cat "$T/scope-run.log" 2>&1)"
[ "$(wc -l < "$T/state/lead-watchdog.relaunches")" = 1 ] && ok "a recreation counts as one relaunch" || bad "recreate history"
reset; sess_file lwtest:3.0; out=$(run)
! grep -q 'holds the lock' <<<"$out" && grep -q 'has a running child\|relaunched' <<<"$out" && ok "the lock is not leaked to the tmux server the watchdog started (the next tick runs)" || bad "lock leaked: $out"

tmux -L $LW kill-server 2>/dev/null; sleep 0.5
for _try in 1 2 3 4 5; do tmux -L $LW new-session -d -s other "bash --norc --noprofile" 2>/dev/null; sleep 0.4; tmux -L $LW has-session -t =other 2>/dev/null && break; done
reset; sess_file lwtest:3.0; out=$(run)
grep -q 'relaunched '"$S8"' in lwtest:3.0 .* session recreated' <<<"$out" && ! grep -q 'new-session' "$T/scope-run.log" && tmux -L $LW has-session -t =other 2>/dev/null \
  && ok "server alive, session gone: recreated by the running server at the recorded window; the other session untouched" || bad "recreate, server alive: $out $(cat "$T/scope-run.log" 2>&1)"

# windows 0 and 5 exist; the lead is recorded in window 3, which is gone. The lowest free index is 1, so a
# window made "anywhere" would not be 3.
fresh ""; tmux -L $LW new-window -d -t lwtest:5 "bash --norc --noprofile"; sleep 0.4; sess_file lwtest:3.0
out=$(run)
grep -q 'relaunched '"$S8"' in lwtest:3.0 .* window 3 recreated' <<<"$out" && resumed && ok "window gone, session alive: the window is made again AT ITS RECORDED INDEX (3, not the lowest free) and the lead resumed there" || bad "window recreate: $out panes=$(panes)"
[ -z "$(pgrep -P "$(tmux -L $LW display -p -t lwtest:5.0 '#{pane_pid}')")" ] && [ -z "$(pgrep -P "$(tmux -L $LW display -p -t lwtest:0.0 '#{pane_pid}')")" ] && ok "…the session's other windows were not typed into" || bad "another window was touched"
fresh ""; tmux -L $LW split-window -d -t lwtest:0 "bash --norc --noprofile"; sleep 0.4; tmux -L $LW kill-pane -t lwtest:0.1; sleep 0.4; sess_file lwtest:0.1
out=$(run)
grep -q 'relaunched '"$S8"' in lwtest:0.1 .* pane recreated in window 0' <<<"$out" && resumed && [ -z "$(pgrep -P "$(tmux -L $LW display -p -t lwtest:0.0 '#{pane_pid}')")" ] \
  && ok "pane gone from a window that still has another pane: a pane is made in that window; the other pane is not typed into" || bad "pane recreate: $out panes=$(panes)"

for why in "no id" "bad id" "kill-switch" "loop guard"; do
  tmux -L $LW kill-session -t =lwtest 2>/dev/null; tmux -L $LW has-session -t =other 2>/dev/null || tmux -L $LW new-session -d -s other "bash --norc --noprofile"; reset; sess_file lwtest:3.0
  case "$why" in
    "no id") rm -f "$T/state/lead.session" ;;
    "bad id") printf 'session=zzz; touch %s/BADID\npane=lwtest:3.0\n' "$T" > "$T/state/lead.session" ;;
    "kill-switch") touch "$T/state/lead-watchdog.off" ;;
    "loop guard") now=$(date +%s); printf '%s\n%s\n%s\n' "$((now-100))" "$((now-200))" "$((now-300))" > "$T/state/lead-watchdog.relaunches" ;;
  esac
  out=$(run)
  ! tmux -L $LW has-session -t =lwtest 2>/dev/null && [ ! -e "$T/claude.args" ] && [ ! -e "$T/BADID" ] && ! grep -q '· ok ·\| ok · relaunched' <<<"$out" \
    && ok "session gone, $why: nothing is made" || bad "session gone, $why: $out"
done
fresh ""; tmux -L $LW new-window -d -t lwtest:5 "bash --norc --noprofile"; sleep 0.3; tmux -L $LW kill-pane -t lwtest:0.0; sleep 0.3
sess_file lwtest:0.0; now=$(date +%s); printf '%s\n%s\n%s\n' "$((now-100))" "$((now-200))" "$((now-300))" > "$T/state/lead-watchdog.relaunches"
nw=$(tmux -L $LW list-windows -t =lwtest | wc -l); out=$(run)
grep -q '3 relaunches already' <<<"$out" && [ "$(tmux -L $LW list-windows -t =lwtest | wc -l)" = "$nw" ] && ok "window gone, loop guard: no window made" || bad "loop, window: $out"
rm -f "$T/state/lead.session" "$T/state/lead-watchdog.relaunches"; out=$(run)
grep -q 'fail · no valid lead.session (there is no lead.session)' <<<"$out" && [ "$(tmux -L $LW list-windows -t =lwtest | wc -l)" = "$nw" ] && ok "window gone, no id: no window made" || bad "no id, window: $out"

# ── NEVER TWO LEADS ─────────────────────────────────────────────────────────────────────────────────────────
elsewhere() { ( cd "$T" && setsid "$T/bin/claude" --resume "${1:-$SID}" > /dev/null 2>&1 < /dev/null & ) 2>/dev/null; for _i in 1 2 3 4 5 6 7 8 9 10; do [ -s "$T/claude.pid" ] && break; sleep 0.2; done; rm -f "$T/claude.args"; }
tmux -L $LW kill-server 2>/dev/null; sleep 0.4; reset; sess_file lwtest:3.0; elsewhere
out=$(run)
grep -q "^CHECK lead-liveness warn · the lead's id ${S8} is in the command line of $(cat "$T/claude.pid")(claude), outside lwtest:3.0: nothing made, nothing typed" <<<"$out" \
  && ! tmux -L $LW has-session -t =lwtest 2>/dev/null && typed_nothing && ok "session gone but the lead is ALIVE elsewhere on the host: no session made, nothing typed" || bad "lead elsewhere, session gone: $out"
fresh ""; sess_file; elsewhere; sleep 0.8; out=$(run)
grep -q "the lead's id ${S8} is in the command line of" <<<"$out" && typed_nothing && [ -z "$(pgrep -P "$(tmux -L $LW display -p -t lwtest:0.0 '#{pane_pid}')")" ] \
  && ok "the lead's pane sits at a prompt but the lead is alive in another place: nothing typed" || bad "lead elsewhere, pane at prompt: $out"
fresh ""; sess_file; elsewhere "$OTHER"; sleep 0.8; out=$(run)
resumed && ok "a claude resuming ANOTHER id is not the lead: the relaunch goes ahead" || bad "other id blocked the relaunch: $out"
# host-wide means ANY process whose command line holds the id: not named claude, the id in another argument form
fresh ""; sess_file; ( cd "$T" && setsid "$T/bin/claude-wrap" "--session=$SID" > /dev/null 2>&1 < /dev/null & ); sleep 0.8; out=$(run)
grep -q "the lead's id ${S8} is in the command line of [0-9]*(claude-wrap), outside lwtest:0.0: nothing made, nothing typed" <<<"$out" && typed_nothing \
  && ok "a process NOT named claude carrying the id as --session=<id>: it is the lead, nothing typed" || bad "another name / argument form: $out"
fresh ""; sess_file; ( cd "$T" && setsid "$T/bin/claude-wrap" "prefix${SID}suffix" > /dev/null 2>&1 < /dev/null & ); sleep 0.8; out=$(run)
grep -q "the lead's id ${S8} is in the command line of" <<<"$out" && typed_nothing && ok "…the id anywhere inside an argument counts too" || bad "id inside an argument: $out"
# host-wide is not uid-wide: needs a second user, so only where sudo works without a password
if sudo -n true 2>/dev/null; then
  fresh ""; sess_file; sudo -n -u nobody setsid bash -c 'sleep 25; :' lw-other "--resume=$SID" > /dev/null 2>&1 < /dev/null &
  sleep 1.2; out=$(run)
  grep -q "the lead's id ${S8} is in the command line of" <<<"$out" && typed_nothing && ok "a process of ANOTHER USER carrying the id counts: nothing typed" || bad "another user's process: $out"
  sudo -n pkill -u nobody -f -- "lw-other --resume=$SID" 2>/dev/null; sleep 0.3
  fresh ""; sess_file; chmod 644 "$T/state/lead.session"; sudo -n chown nobody "$T/state/lead.session"; sleep 0.6; out=$(run)
  grep -q 'no valid lead.session (lead.session is not owned by this user)' <<<"$out" && typed_nothing && ok "record: a file owned by another user → fail, nothing typed" || bad "foreign-owned record: $out"
  rm -f "$T/state/lead.session"
else
  echo "skip the two second-user cases: no passwordless sudo here"
fi
# a lead that starts BETWEEN the first check and the act: the hook runs before every gate and starts one on call N
cat > "$T/bin/hook" <<EOF
#!/bin/bash
start() { ( cd "$T" && setsid "$T/bin/claude" --resume $SID > /dev/null 2>&1 < /dev/null & ); for i in 1 2 3 4 5 6 7 8 9 10; do [ -s "$T/claude.pid" ] && break; sleep 0.2; done; rm -f "$T/claude.args"; }
case "\$1" in
  gate) n=\$(( \$(cat "$T/hook.count" 2>/dev/null || echo 0) + 1 )); echo "\$n" > "$T/hook.count"; [ "\$n" = "\$(cat "$T/hook.at" 2>/dev/null)" ] && start
        # hold THIS watchdog run inside its locked section for a while (the first gate only)
        [ -e "$T/hook.pause" ] && { rm -f "$T/hook.pause"; sleep 4; } ;;
  send) echo sent >> "$T/hook.count"
        [ -e "$T/hook.send" ] && start
        # a LAUNCH typed into the lead's own pane at this very moment (a person, or another tool, using the launcher)
        [ -e "$T/hook.send-pane" ] && { tmux -L $LW send-keys -t "\$(cat "$T/hook.send-pane")" -l "bash $LA"; tmux -L $LW send-keys -t "\$(cat "$T/hook.send-pane")" Enter; sleep 1; } ;;
  respawn) echo respawn >> "$T/hook.count"
        # a launch started ELSEWHERE between the gate and respawn-pane: it must wait for the lock
        [ -e "$T/hook.respawn" ] && { ( cd "$T" && setsid bash "$LA" > "$T/elsewhere.out" 2>&1 < /dev/null & ); sleep 1; } ;;
esac
exit 0
EOF
chmod +x "$T/bin/hook"
# …at the LAST gate, with text waiting on the pane's input line: not one key may reach the pane (a Ctrl-U sent
# before the gate would erase the text, so the text still being there is the proof)
fresh ""; sess_file; tmux -L $LW send-keys -t lwtest:0.0 -l 'PENDINGTEXT $'; echo 2 > "$T/hook.at"; sleep 1.0; out=$(LEAD_WATCHDOG_TEST_HOOK="$T/bin/hook" run)
grep -q "the lead's id ${S8} is in the command line of .* nothing typed (it started while the pane was being prepared)" <<<"$out" && typed_nothing \
  && ! tmux -L $LW capture-pane -p -t lwtest:0.0 | grep -q 'lead-launch' && ok "RACE: a lead starts after the first check, before the keys: the last gate sees it, nothing is typed" || bad "race before typing: $out"
tmux -L $LW capture-pane -p -t lwtest:0.0 | grep -q 'PENDINGTEXT' && ! grep -q sent "$T/hook.count" && ok "…and NOT ONE key reached the pane before that gate: the text on its input line is still there" || bad "keys before the last gate: $(tmux -L $LW capture-pane -p -t lwtest:0.0 | tail -3)"
# AFTER the last gate (the window no repeated check can close): the launcher's own look refuses the second lead
holders() { pgrep -f -- "$SID" | wc -l; }   # pgrep leaves itself out
fresh ""; sess_file; touch "$T/hook.send"; sleep 1.0; out=$(LEAD_WATCHDOG_TEST_HOOK="$T/bin/hook" run); sleep 0.5
grep -q "^CHECK lead-liveness warn · the lead's id ${S8} is in the command line of .*: the launcher refused to start a second lead (a lead is already there" <<<"$out" \
  && [ ! -e "$T/claude.args" ] && [ "$(holders)" = 1 ] && [ -z "$(pgrep -P "$(tmux -L $LW display -p -t lwtest:0.0 '#{pane_pid}')")" ] \
  && ok "RACE: a lead starts AFTER the last gate, before the keys land: the launcher refuses; exactly ONE lead on the host" || bad "race after the last gate: holders=$(holders) $out"
grep -q sent "$T/hook.count" && tmux -L $LW capture-pane -p -t lwtest:0.0 | grep -q 'lead-launch: refused: a lead is already there' && ok "…the hook ran between the gate and the keys, and the pane shows the launcher's refusal" || bad "after-gate fixture: $(cat "$T/hook.count" 2>&1)"

# ── TWO WATCHDOG RUNS AT ONCE, one dead lead (ruling 7139682014 item 1) ──────────────────────────────────────
# (i) run A is held inside its locked check-and-act section; run B starts meanwhile. B must find the lock held and
#     do nothing; A then relaunches. Exactly one launch, one history line, one lock holder at a time.
reap_stubs; fresh ""; sess_file; touch "$T/hook.pause"; sleep 1.0
( LEAD_WATCHDOG_TEST_HOOK="$T/bin/hook" bash "$WD" > "$T/A.out" 2>&1 ) & wa=$!
sleep 1.5; outB=$(run); wait "$wa"; sleep 0.5
grep -q '^CHECK lead-liveness warn · the lead lock is held (a launch of the lead, or another lead-watchdog run): nothing done this tick' <<<"$outB" \
  && ok "TWO WATCHDOGS: while run A is inside its locked section, run B finds the lock held and does NOTHING" || bad "second watchdog: $outB"
grep -q '^CHECK lead-liveness ok · relaunched '"$S8"' in lwtest:0.0' "$T/A.out" && [ "$(wc -l < "$T/claude.starts")" = 1 ] && [ "$(wc -l < "$T/state/lead-watchdog.relaunches")" = 1 ] && [ "$(holders)" = 1 ] \
  && ok "…run A relaunches: exactly ONE lead start, ONE history line, ONE process carrying the id" || bad "two watchdogs, A: $(cat "$T/A.out") starts=$(cat "$T/claude.starts" 2>/dev/null | wc -l)"
# (ii) both started in the same instant, no hook, three times over: whichever wins, one launch
for round in 1 2 3; do
  reap_stubs; fresh ""; sess_file; sleep 1.0
  ( bash "$WD" > "$T/A.out" 2>&1 ) & wa=$!; ( bash "$WD" > "$T/B.out" 2>&1 ) & wb=$!; wait "$wa" "$wb"; sleep 0.5
  if [ "$(wc -l < "$T/claude.starts" 2>/dev/null)" = 1 ] && [ "$(wc -l < "$T/state/lead-watchdog.relaunches")" = 1 ] && [ "$(holders)" = 1 ] && [ "$(cat "$T/A.out" "$T/B.out" | grep -c ' ok · relaunched ')" = 1 ]; then
    ok "TWO WATCHDOGS started together (round $round): one relaunch, one history line, one lead; the other run: $(cat "$T/A.out" "$T/B.out" | grep -v ' ok · relaunched ' | sed 's/^CHECK lead-liveness //' | cut -c1-60)"
  else bad "simultaneous watchdogs round $round: starts=$(cat "$T/claude.starts" 2>/dev/null | wc -l) A=$(cat "$T/A.out") B=$(cat "$T/B.out")"; fi
done

# ── THE SAME LOCK, NOT BY LUCK (ruling item 2): the pane's environment points at ANOTHER state directory ──────
# The tmux server (and so the pane's shell) was started with LEAD_WATCHDOG_STATE=<other>, which even holds a valid
# record of the same lead. The watchdog runs with the real one. The launcher must refuse: it would lock another file.
reap_stubs; tmux -L $LW kill-server 2>/dev/null; sleep 0.5; reset; mkdir -p "$T/otherstate"
for _try in 1 2 3 4 5; do LEAD_WATCHDOG_STATE="$T/otherstate" tmux -L $LW new-session -d -s lwtest -x 160 -y 30 "bash --norc --noprofile" 2>/dev/null; sleep 0.4; tmux -L $LW has-session -t =lwtest 2>/dev/null && break; done
sess_file; cp "$T/state/lead.session" "$T/otherstate/lead.session"; sleep 1.0; out=$(run); sleep 0.5
grep -q "^CHECK lead-liveness fail · typed the launcher for ${S8} in lwtest:0.0 but no lead started .*the launcher refused: state mismatch" <<<"$out" && [ ! -e "$T/claude.args" ] && [ "$(holders)" = 0 ] \
  && ok "a pane whose environment gives ANOTHER state directory: the launcher REFUSES (state mismatch), no lead is started" || bad "state mismatch: $out"
tmux -L $LW capture-pane -p -t lwtest:0.0 | grep -q "refused: the caller.s state directory" && [ ! -e "$T/otherstate/lead.lock" ] \
  && ok "…the pane shows the refusal, and the launcher opened NO lock in the other directory" || bad "state mismatch, pane: $(tmux -L $LW capture-pane -p -t lwtest:0.0 | tail -3) lock=$(ls "$T/otherstate")"
grep -q -- "-l bash $here/scripts/lead-launch.sh \$STATE_REAL\|bash \$LAUNCHER \$STATE_REAL" "$WD" && ok "the watchdog's typed line carries the state directory it locked" || bad "typed line"
out=$( cd "$T" && timeout 10 bash "$LA" "$T/otherstate" 2>&1 ); rc=$?
[ "$rc" = 3 ] && grep -q "refused: the caller.s state directory" <<<"$out" && [ ! -e "$T/claude.args" ] && ok "launcher alone, given a state directory that is not its own: exit 3, nothing started" || bad "launcher mismatch: rc=$rc $out"
out=$( cd "$T" && timeout 10 bash "$LA" '/x; touch /nope' 2>&1 ); rc=$?
[ "$rc" = 3 ] && [ ! -e "$T/claude.args" ] && ok "launcher alone, given something that is not a plain path: exit 3, nothing started" || bad "launcher bad arg: rc=$rc $out"
out=$( cd "$T" && timeout 10 bash "$LA" "$T/state" extra 2>&1 ); rc=$?
[ "$rc" = 3 ] && [ ! -e "$T/claude.args" ] && ok "launcher alone, with two arguments: exit 3" || bad "launcher two args: rc=$rc"
reap_stubs; reset; sess_file; ( cd "$T" && setsid bash "$LA" "$T/state" > /dev/null 2>&1 < /dev/null & ); started
resumed && ok "launcher alone, given ITS OWN state directory: it starts the lead" || bad "launcher own state: $(cat "$T/claude.args" 2>&1)"
[ "$(cat "$T/claude.mailfrom" 2>/dev/null)" = sen ] && ok "launcher alone, AGENT_MAIL_FROM unset where it ran: the lead's claude carries AGENT_MAIL_FROM=sen" || bad "launcher alone, mail sender: $(cat "$T/claude.mailfrom" 2>&1)"
reap_stubs; reset; sess_file; cp "$T/env.sh" "$T/env.sh.keep"; echo 'export AGENT_MAIL_FROM=agent' > "$T/env.sh"
( cd "$T" && export AGENT_MAIL_FROM=luna && setsid bash "$LA" "$T/state" > /dev/null 2>&1 < /dev/null & ); for _i in 1 2 3 4 5 6 7 8 9 10; do [ -s "$T/claude.mailfrom" ] && break; sleep 0.3; done
mv "$T/env.sh.keep" "$T/env.sh"
[ "$(cat "$T/claude.mailfrom" 2>/dev/null)" = sen ] && ok "launcher: a sender name inherited by the pane (luna) or set by the env file (agent) is replaced by sen" || bad "launcher, inherited or env-file sender kept: $(cat "$T/claude.mailfrom" 2>&1)"
reap_stubs

# ── THE RULING'S RACE (PR comment 7128795764): a launch appears BETWEEN the gate and the act ─────────────────
# (a) …in the lead's OWN pane, between the last gate and the keys. Someone runs the launcher there. It cannot start
#     a lead while the watchdog holds the lock: it waits. The watchdog's keys then land in a pane where that
#     launcher is waiting; when the lock is free the launcher starts the lead and must have DISCARDED those keys.
#     Exactly one lead, started once, and not one character of the watchdog's line reached it.
reap_stubs; fresh ""; sess_file; echo lwtest:0.0 > "$T/hook.send-pane"; sleep 1.0; out=$(LEAD_WATCHDOG_TEST_HOOK="$T/bin/hook" run); sleep 4.5
[ "$(holders)" = 1 ] && [ "$(wc -l < "$T/claude.starts" 2>/dev/null)" = 1 ] && ok "RACE in the pane, between the gate and the keys: exactly ONE lead, started once" || bad "race in the pane: holders=$(holders) starts=$(cat "$T/claude.starts" 2>/dev/null | wc -l) $out"
[ -e "$T/claude.stdin" ] && [ ! -s "$T/claude.stdin" ] && ok "…and NOTHING was typed into it: the lead read no input (the launcher discarded the watchdog's line)" || bad "typed into the lead: '$(cat "$T/claude.stdin" 2>&1)'"
grep -q "^CHECK lead-liveness ok · relaunched ${S8} in lwtest:0.0" <<<"$out" && ok "…the line reports the one lead in the pane" || bad "race in the pane, line: $out"
! tmux -L $LW capture-pane -p -t lwtest:0.0 | grep -q 'refused' && ok "…no second launch ran in that pane afterwards (the typed line was not left for a shell either)" || bad "a second launch ran: $(tmux -L $LW capture-pane -p -t lwtest:0.0 | tail -3)"
# (b) …elsewhere, between the gate and respawn-pane. The pane is at a continuation prompt, so it is respawned. A
#     launch started at that moment waits for the lock; afterwards two launchers want to start the lead, one after
#     the other under the lock: exactly one does.
reap_stubs; fresh ""; sess_file; tmux -L $LW send-keys -t lwtest:0.0 -l "if true; then echo x"; tmux -L $LW send-keys -t lwtest:0.0 Enter; sleep 1.0
touch "$T/hook.respawn"; out=$(LEAD_WATCHDOG_TEST_HOOK="$T/bin/hook" run); sleep 3
grep -q respawn "$T/hook.count" && [ "$(holders)" = 1 ] && [ "$(wc -l < "$T/claude.starts" 2>/dev/null)" = 1 ] && ok "RACE before the respawn: a launch started between the gate and respawn-pane waited; exactly ONE lead, started once" || bad "race before respawn: holders=$(holders) starts=$(cat "$T/claude.starts" 2>/dev/null | wc -l) $out"
grep -q 'refused: a lead is already there' "$T/elsewhere.out" 2>/dev/null || tmux -L $LW capture-pane -p -t lwtest:0.0 | grep -q 'refused: a lead is already there' \
  && ok "…the other launcher was refused by name (a lead is already there)" || bad "no refusal seen: $(cat "$T/elsewhere.out" 2>&1 | head -2)"
reap_stubs
fresh ""; sess_file; tmux -L $LW send-keys -t lwtest:0.0 -l "if true; then echo x"; tmux -L $LW send-keys -t lwtest:0.0 Enter; sleep 1.0
pid_before=$(tmux -L $LW display -p -t lwtest:0.0 '#{pane_pid}'); echo 2 > "$T/hook.at"; out=$(LEAD_WATCHDOG_TEST_HOOK="$T/bin/hook" run)
grep -q 'nothing typed (before the respawn)' <<<"$out" && [ "$(tmux -L $LW display -p -t lwtest:0.0 '#{pane_pid}')" = "$pid_before" ] && typed_nothing \
  && ok "RACE: a lead starts before the respawn: the pane is NOT respawned" || bad "race before respawn: $out"
tmux -L $LW kill-server 2>/dev/null; sleep 0.4; reset; sess_file lwtest:3.0; echo 2 > "$T/hook.at"
out=$(LEAD_WATCHDOG_TEST_HOOK="$T/bin/hook" run)
grep -q "the lead's id ${S8} is in the command line of" <<<"$out" && ! tmux -L $LW has-session -t =lwtest 2>/dev/null && typed_nothing \
  && ok "RACE: a lead starts before the session is recreated: no session is made" || bad "race before recreation: $out"
reap_stubs; fresh ""; sess_file; sleep 1.0; out=$(run)
! grep -q 'holds the lock' <<<"$out" && resumed && ok "a process started while the lock was held does not keep it: the next tick runs (found by this suite)" || bad "lock kept by a child: $out"

# ── the lock's descriptor reaches NO program the watchdog starts (xreview r2 finding 4) ──────────────────────
# Every program it calls is wrapped: the wrapper looks at ITS OWN descriptors (what the real program would have
# inherited), notes its name, and notes a leak when one of them is a lock file.
mkdir -p "$T/fdbin"
for prog in tmux systemctl date awk sleep tee grep mv touch wc seq tail head pgrep stat cat rm; do
  real=$(command -v "$prog") || continue
  printf '#!/bin/bash\necho %s >> "%s/fd.seen"\nfor f in /proc/$$/fd/*; do case "$(readlink "$f" 2>/dev/null)" in *lead.lock) echo "%s $f" >> "%s/fd.leak" ;; esac; done\nexec %s "$@"\n' "$prog" "$T" "$prog" "$T" "$real" > "$T/fdbin/$prog"
  chmod +x "$T/fdbin/$prog"
done
reap_stubs; fresh ""; sess_file; sleep 1.0; rm -f "$T/fd.seen" "$T/fd.leak"; out=$(PATH="$T/fdbin:$PATH" run)
resumed && [ ! -s "$T/fd.leak" ] && ok "a whole relaunch: no program the watchdog started had the lock's descriptor" || bad "lock descriptor leaked to: $(sort -u "$T/fd.leak" 2>/dev/null | head -5 | tr '\n' ' ') $out"
seen=$(sort -u "$T/fd.seen" 2>/dev/null | tr '\n' ' ')
for prog in tmux systemctl date awk sleep tee grep pgrep; do case " $seen " in *" $prog "*) : ;; *) bad "fd fixture: $prog was never called through its wrapper (seen: $seen)" ;; esac; done
ok "fd fixture: the wrappers were really called (tmux systemctl date awk sleep tee grep pgrep among: $seen)"
! grep -q 'lead.lock' "$T/claude.fds" 2>/dev/null && [ -s "$T/claude.fds" ] && ok "the lead itself does not hold the lock (it ends at the launcher's exec)" || bad "the lead holds the lock: $(grep lock "$T/claude.fds" 2>&1)"
flock -n "$T/state/lead.lock" true && ok "…and the lock is free while the lead runs (the watchdog let go of it right after the keys)" || bad "the lead lock is still held while the lead runs"

# ── the launcher alone: every refusal starts nothing ────────────────────────────────────────────────────────
la() { ( cd "$T" && timeout 10 bash "$LA" ) 2>&1; }
reap_stubs; fresh ""; reset; rm -f "$T/state/lead.session"; out=$(la); rc=$?
[ "$rc" = 3 ] && grep -q 'refused: no valid lead.session: there is no lead.session' <<<"$out" && [ ! -e "$T/claude.args" ] && ok "launcher: no record → exit 3, nothing started" || bad "launcher no record: rc=$rc $out"
sess_file; elsewhere; out=$(la); rc=$?
[ "$rc" = 4 ] && grep -q "refused: a lead is already there: the session id is in the command line of $(cat "$T/claude.pid")(claude)" <<<"$out" && [ ! -e "$T/claude.args" ] && [ "$(holders)" = 1 ] && ok "launcher: a lead is alive → exit 4, no second lead" || bad "launcher with a live lead: rc=$rc $out"
reap_stubs; reset; sess_file; ( exec 7>"$T/state/lead.lock"; flock 7; sleep 4 ) & lh=$!; sleep 0.4; out=$(LEAD_LAUNCH_LOCK_WAIT=1 la); rc=$?
[ "$rc" = 75 ] && [ ! -e "$T/claude.args" ] && grep -q 'the lead lock is still held after 1 s' <<<"$out" && ok "launcher: the lead lock stays held past its wait → exit 75, nothing started" || bad "launcher lock: rc=$rc $out"
wait "$lh" 2>/dev/null
# …and while the lock is held it WAITS: it starts nothing before the holder lets go, and starts the lead after
reap_stubs; reset; sess_file; ( exec 7>"$T/state/lead.lock"; flock 7; sleep 3 ) & lh=$!; sleep 0.4
( cd "$T" && LEAD_LAUNCH_LOCK_WAIT=20 setsid bash "$LA" > /dev/null 2>&1 < /dev/null & ); sleep 1.5
[ ! -e "$T/claude.args" ] && ok "launcher: while the lock is held (the watchdog between a gate and its act) it has started NOTHING" || bad "launcher did not wait for the lock"
wait "$lh" 2>/dev/null; for _i in 1 2 3 4 5 6 7 8 9 10 11 12; do [ -s "$T/claude.args" ] && break; sleep 0.3; done
resumed && ok "…and once the lock is free it starts the lead" || bad "launcher after the lock: $(cat "$T/claude.args" 2>&1)"
reap_stubs; reset; sess_file
( exec 7>"$T/state/lead.lock"; flock 7; sleep 3 ) & lh=$!; sleep 0.4; rm -f "$T/fd.seen" "$T/fd.leak"; out=$(LEAD_LAUNCH_LOCK_WAIT=1 PATH="$T/fdbin:$PATH" la); rc=$?; wait "$lh" 2>/dev/null
[ "$rc" = 75 ] && [ ! -s "$T/fd.leak" ] && grep -qx date "$T/fd.seen" && ok "…and nothing that refusal started (its date) had the launch lock's descriptor" || bad "launcher refusal leaked the lock: rc=$rc $(cat "$T/fd.leak" 2>&1) seen=$(sort -u "$T/fd.seen" 2>/dev/null | tr '\n' ' ')"
reset; sess_file; out=$(LEAD_SCOPE_RUN= la); rc=$?
[ "$rc" = 5 ] && grep -q 'no systemd-run here: the lead is never started outside its named scope' <<<"$out" && [ ! -e "$T/claude.args" ] && ok "launcher: no scope runner → exit 5, the lead is NOT started outside a scope" || bad "launcher no runner: rc=$rc $out"
reset; sess_file; out=$(LEAD_SCOPE_RUN="$T/bin/scope-fail" la); rc=$?
[ "$rc" != 0 ] && [ -s "$T/scope-fail.log" ] && [ ! -e "$T/claude.args" ] && [ "$(holders)" = 0 ] && ok "launcher: the scope runner FAILS (scope not created) → no claude ran (exit $rc)" || bad "launcher failing runner: rc=$rc $out"
reset; mkdir -p "$T/locked"; sess_file lwtest:0.0 "$(cd "$T/locked" && pwd -P)"; chmod 000 "$T/locked"; out=$(la); rc=$?; chmod 755 "$T/locked"
[ "$rc" = 6 ] && grep -q 'refused: cannot enter the recorded directory' <<<"$out" && [ ! -e "$T/claude.args" ] && [ ! -e "$T/scope-run.log" ] && ok "launcher: the recorded directory cannot be entered → exit 6, nothing started (no launch from another directory)" || bad "launcher cd: rc=$rc $out"
reset; sess_file; printf 'export LEAD_MODEL="claude; rm -rf /"\n' > "$T/env-badmodel.sh"; out=$(LEAD_LAUNCH_ENV="$T/env-badmodel.sh" la)
grep -q "lead-launch: LEAD_MODEL from $T/env-badmodel.sh is not in a plain form; using claude-mythos-5-1" <<<"$out" && grep -q -- "--model claude-mythos-5-1 " "$T/claude.args" 2>/dev/null \
  && ok "a LEAD_MODEL not in a plain form says so on stderr, once, and the default is used" || bad "bad-model stderr: $out / $(cat "$T/claude.args" 2>&1)"
reset; sess_file; out=$(LEAD_LAUNCH_ENV="$T/no-such-env.sh" la); rc=$?
[ "$rc" = 6 ] && grep -q 'refused: the launch-env file is not readable' <<<"$out" && [ ! -e "$T/claude.args" ] && ok "launcher: no launch-env file → exit 6, nothing started" || bad "launcher env: rc=$rc $out"
reset; sess_file; printf 'export FROM_ENV=1\nfalse\n' > "$T/env-false.sh"; ( cd "$T" && LEAD_LAUNCH_ENV="$T/env-false.sh" setsid bash "$LA" > /dev/null 2>&1 < /dev/null & ); started
resumed && [ "$(cat "$T/claude.cwd")" = "$CWDR" ] && ok "launcher: a good record → the lead starts in the recorded directory (an env file whose last command is false is still an env file)" || bad "launcher success: $(cat "$T/claude.args" 2>&1)"
out=$(la); rc=$?; [ "$rc" = 4 ] && [ "$(holders)" = 1 ] && ok "launcher: run a second time while that lead lives → refused, still one" || bad "second launch: rc=$rc holders=$(holders)"
reap_stubs

# ── no systemd-run ──────────────────────────────────────────────────────────────────────────────────────────
tmux -L $LW kill-server 2>/dev/null; sleep 0.4; reset; sess_file lwtest:3.0; out=$(LEAD_SCOPE_RUN= run)
grep -q "is gone from lwtest:3.0 and no systemd-run here: the lead is only ever started inside its named scope" <<<"$out" && ! tmux -L $LW has-session -t =lwtest 2>/dev/null && typed_nothing && ok "no server and no scope runner: no tmux server is started under the unit" || bad "no runner: $out"
fresh ""; sess_file; sleep 1.0; out=$(LEAD_SCOPE_RUN= run); sleep 0.4
grep -q '^CHECK lead-liveness fail · the lead ('"$S8"') is gone from lwtest:0.0 and no systemd-run here: the lead is only ever started inside its named scope' <<<"$out" && typed_nothing \
  && ! tmux -L $LW capture-pane -p -t lwtest:0.0 | grep -q 'lead-launch' && ok "a live server and no scope runner: fail, NOTHING typed (the lead is never started outside its scope)" || bad "no runner, live server: $out"
fresh ""; sess_file; out=$(LEAD_SCOPE_RUN='/x; touch /nope' run); grep -q 'the scope runner is not a plain path to a program' <<<"$out" && typed_nothing && ok "a scope runner that is not a plain path: nothing typed" || bad "runner form: $out"

# The REAL user systemd cases (the named scope's cgroup, survival past the unit) are tests/probe-lead-watchdog-systemd.sh,
# run by hand: tests/run.sh fails any suite that calls systemd-run --user (Flow row 4fc22976).
grep -q '^Type=oneshot$' "$here/systemd/dreamteam-lead-watchdog.service" && ! grep -qE '^KillMode=' "$here/systemd/dreamteam-lead-watchdog.service" && grep -q '^TimeoutStartSec=90$' "$here/systemd/dreamteam-lead-watchdog.service" \
  && ok "the unit is a plain oneshot with the default KillMode (nothing may be left in its cgroup) and a start timeout" || bad "unit file"
rm -f "$T/state/lead.session"; SID2=$SID

# 11. the writer hook: only the lead's session (tmux session name + cwd = HOME) writes the file
WR="$here/scripts/lead-session-write.sh"
fresh ""; pane_id=$(tmux -L $LW display -p -t lwtest:0.0 '#{pane_id}')
hook() { ( cd "$1" && printf '{"session_id":"%s"}' "$2" | HOME="$T/home" TMUX_PANE="$pane_id" DREAMTEAM_LEAD_SESSION="$3" bash "$WR" ); }
mkdir -p "$T/home/sub"
hook "$T/home" "$SID2" lwtest; rc=$?
[ "$rc" = 0 ] && grep -qx "session=$SID2" "$T/state/lead.session" && grep -qx "pane=lwtest:0.0" "$T/state/lead.session" && grep -qx "cwd=$(cd "$T/home" && pwd -P)" "$T/state/lead.session" && grep -qx "launch=bash $(cd "$here/scripts" && pwd -P)/lead-launch.sh" "$T/state/lead.session" \
  && [ "$(stat -c %a "$T/state/lead.session")" = 600 ] && ok "the lead's SessionStart writes lead.session (0600: session, pane, cwd, launch)" || bad "writer: rc=$rc $(cat "$T/state/lead.session" 2>&1)"
rm -f "$T/state/lead.session"; hook "$T/home/sub" "$SID2" lwtest
{ grep -qx "session=$SID2" "$T/state/lead.session" && grep -qx "pane=lwtest:0.0" "$T/state/lead.session" && grep -qx "cwd=$(cd "$T/home/sub" && pwd -P)" "$T/state/lead.session"; } \
  && ok "the lead resumed from another directory still writes, with the directory it runs in (row 0adf5ec4)" || bad "writer from a non-HOME cwd: $(cat "$T/state/lead.session" 2>&1)"
# a worker in ANOTHER pane of the lead's tmux session, its directory at HOME, is not the lead (row 0adf5ec4: spire:1.1
# overwrote the record for three days)
rm -f "$T/state/lead.session"; tmux -L $LW split-window -d -t lwtest:0 "sleep 30"; sleep 0.3
pane2=$(tmux -L $LW list-panes -t lwtest:0 -F '#{pane_index} #{pane_id}' | awk '$1 == 1 { print $2 }')
tmux -L $LW new-window -d -t lwtest "sleep 30"; sleep 0.3
pane3=$(tmux -L $LW list-panes -t lwtest:1 -F '#{pane_id}' | head -1)
hook2() { ( cd "$1" && printf '{"session_id":"%s"}' "$2" | HOME="$T/home" TMUX_PANE="$3" DREAMTEAM_LEAD_SESSION=lwtest bash "$WR" ); }
{ [ -n "$pane2" ] && [ -n "$pane3" ] && hook2 "$T/home" "$SID2" "$pane2" && hook2 "$T/home" "$SID2" "$pane3" && [ ! -e "$T/state/lead.session" ]; } \
  && ok "a session in another pane of the lead's tmux session (same window, or another window), directory HOME, writes nothing" || bad "writer wrote for a worker pane ($pane2 $pane3): $(cat "$T/state/lead.session" 2>&1)"
hook2 "$T/home" "$SID2" "$pane_id"; [ -e "$T/state/lead.session" ] && ok "…while the lead's own pane (0.0) still writes" || bad "the lead's pane no longer writes"
rm -f "$T/state/lead.session"
( cd "$T/home" && printf '{"session_id":"%s"}' "$SID2" | HOME="$T/home" TMUX_PANE="$pane2" DREAMTEAM_LEAD_SESSION=lwtest DREAMTEAM_LEAD_PANE=lwtest:0.1 bash "$WR" )
grep -qx "pane=lwtest:0.1" "$T/state/lead.session" && ok "DREAMTEAM_LEAD_PANE names the lead's pane" || bad "DREAMTEAM_LEAD_PANE ignored"
rm -f "$T/state/lead.session"
hook "$T/home" "$SID2" othersession; [ ! -e "$T/state/lead.session" ] && ok "a session in another tmux session writes nothing" || bad "writer wrote for a non-lead session"
hook "$T/home" "bad id" lwtest; rc=$?; [ "$rc" = 0 ] && [ ! -e "$T/state/lead.session" ] && ok "a bad session id writes nothing and still exits 0" || bad "writer with a bad id"
# a stand-in for uutils timeout (Ubuntu 26.04, #290): on expiry it signals ONLY its direct child, never the group
mkdir -p "$T/uu"; cat > "$T/uu/timeout" <<'S'
#!/usr/bin/env bash
k=0
while :; do case "$1" in -k) k=$2; shift 2 ;; --kill-after=*) k=${1#*=}; shift ;; -*) shift ;; *) break ;; esac; done
s=$1; shift
"$@" 0<&0 & c=$!   # stdin kept: a non-interactive `cmd &` would read /dev/null
( sleep "$s"; kill -TERM "$c" 2>/dev/null; sleep "$k"; kill -KILL "$c" 2>/dev/null ) > /dev/null 2>&1 &
w=$!; wait "$c"; rc=$?; kill "$w" 2>/dev/null; exit "$rc"
S
chmod +x "$T/uu/timeout"
# #290: the writer's pane read under that timeout, with a tmux that is a wrapper: it answers at once and leaves a child
# holding stdout for 9 s. The record is written from the answer, and the hook returns within the bound.
mkdir -p "$T/forkbin"; REALTMUX=$(command -v tmux)
printf '#!/usr/bin/env bash\nsleep 9 &\nexec "%s" "$@"\n' "$REALTMUX" > "$T/forkbin/tmux"; chmod +x "$T/forkbin/tmux"
rm -f "$T/state/lead.session"; t0=$(date +%s)
( cd "$T/home" && printf '{"session_id":"%s"}' "$SID2" | PATH="$T/uu:$T/forkbin:$PATH" HOME="$T/home" TMUX_PANE="$pane_id" DREAMTEAM_LEAD_SESSION=lwtest bash "$WR" ); rc=$?; t1=$(date +%s)
[ "$rc" = 0 ] && grep -qx "pane=lwtest:0.0" "$T/state/lead.session" 2>/dev/null && [ $((t1 - t0)) -le 5 ] \
  && ok "#290 uutils timeout: a forking tmux wrapper that answers → the lead's record is written, within the bound ($((t1 - t0)) s)" || bad "writer under a child-only timeout: rc=$rc $((t1 - t0)) s $(cat "$T/state/lead.session" 2>&1 | head -2)"
printf '#!/usr/bin/env bash\ntrap "" TERM\nsleep 9 &\nwait\n' > "$T/forkbin/tmux"
rm -f "$T/state/lead.session"; t0=$(date +%s)
( cd "$T/home" && printf '{"session_id":"%s"}' "$SID2" | PATH="$T/uu:$T/forkbin:$PATH" HOME="$T/home" TMUX_PANE="$pane_id" DREAMTEAM_LEAD_SESSION=lwtest bash "$WR" ); rc=$?; t1=$(date +%s)
[ "$rc" = 0 ] && [ ! -e "$T/state/lead.session" ] && [ $((t1 - t0)) -le 5 ] \
  && ok "#290 uutils timeout: a TERM-ignoring wrapper that never answers → nothing written, exit 0, within the bound ($((t1 - t0)) s)" || bad "writer, mute wrapper: rc=$rc $((t1 - t0)) s"
rm -f "$T/state/lead.session"
# round trip: what the writer wrote is what the watchdog relaunches from
hook "$T/home" "$SID2" lwtest; fresh ""; hook "$T/home" "$SID2" lwtest; sleep 1.0; out=$(run)
grep -q '^CHECK lead-liveness ok · relaunched '"$S8"' in lwtest:0.0 .* from lead.session' <<<"$out" && [ "$(cat "$T/claude.cwd" 2>/dev/null)" = "$(cd "$T/home" && pwd -P)" ] && ok "round trip: the hook's file is enough for the watchdog to relaunch, in the directory the hook recorded" || bad "round trip: $out"

# 11b. the LEAD's model on every relaunch, never the fleet default. `claude --resume` keeps the session's own last model
#      (2026-12-04: the lead came back on Opus). The first fix passed settings.json .model, but settings.json is the
#      FLEET default (claude-opus-5-5 since the 12-06 per-lane cost policy), and MODEL-POLICY keeps Sen on Mythos 5.1:
#      on 2026-12-17 JP 09:1x "you, my leader, should be Mythos, not Opus". The model now comes from LEAD_MODEL in the
#      launch-env file, else the launcher's default claude-mythos-5-1 (pinned to MODEL-POLICY's Sen row below);
#      settings.json is never read; a LEAD_MODEL the pane inherited (not set by the env file) is not used; a value not
#      in a plain form gives the default, never a broken command line.
#      The launch runs in the pane's shell, whose environment is the tmux server's (fresh() recreates it from this
#      shell's), so what the pane inherits is exported before the server is made.
export LEAD_LAUNCH_SETTINGS="$T/home/.claude/settings.json"     # the OLD seam: pointed at an Opus fleet default
mkdir -p "$T/home/.claude"; printf '{"model":"claude-opus-5-5"}\n' > "$T/home/.claude/settings.json"
relaunch_args() { hook "$T/home" "$SID2" lwtest; fresh ""; hook "$T/home" "$SID2" lwtest; sleep 1.0; out=$(run); }
relaunch_args
grep -q -- "--resume $SID2 --permission-mode bypassPermissions --model claude-mythos-5-1 relaunched by lead-watchdog at " "$T/claude.args" 2>/dev/null && ! grep -q -- "opus" "$T/claude.args" \
  && ok "settings.json says Opus (the fleet default), the env file names no model: the lead is relaunched on Mythos (claude-mythos-5-1)" || bad "lead model vs fleet default: $(cat "$T/claude.args" 2>&1)"
printf 'export LEAD_MODEL=claude-test-5-9\n' > "$T/env.sh"
relaunch_args
grep -q -- "--resume $SID2 --permission-mode bypassPermissions --model claude-test-5-9 relaunched by lead-watchdog at " "$T/claude.args" 2>/dev/null \
  && ok "LEAD_MODEL in the launch-env file names the lead's model" || bad "LEAD_MODEL from the env file: $(cat "$T/claude.args" 2>&1)"
printf 'export LEAD_MODEL="claude; rm -rf /"\n' > "$T/env.sh"
relaunch_args
grep -q -- "--resume $SID2 --permission-mode bypassPermissions --model claude-mythos-5-1 relaunched by lead-watchdog at " "$T/claude.args" 2>/dev/null && [ "$(cat "$T/claude.argc" 2>/dev/null)" = 7 ] \
  && ok "a LEAD_MODEL not in a plain form gives the default, the command line still whole (argc 7)" || bad "odd LEAD_MODEL: argc=$(cat "$T/claude.argc" 2>&1) $(cat "$T/claude.args" 2>&1)"
printf 'LEAD_MODEL_DEFAULT=claude-opus-5-5\n' > "$T/env.sh"           # xreview #480 r1: the file must not move the fallback
relaunch_args
grep -q -- "--model claude-mythos-5-1 relaunched by lead-watchdog at " "$T/claude.args" 2>/dev/null && ! grep -q -- "opus" "$T/claude.args" \
  && ok "an env file that sets LEAD_MODEL_DEFAULT (not LEAD_MODEL) cannot move the fallback: the default" || bad "env file moved the default: $(cat "$T/claude.args" 2>&1)"
# the plain form's edges: 64 characters pass; 65, an upper-case letter, a leading dot and an empty value give the default
m64=claude-$(printf 'a%.0s' $(seq 1 57))
for case in "$m64:$m64" "${m64}b:claude-mythos-5-1" "claude-Opus-5-5:claude-mythos-5-1" ".claude-x:claude-mythos-5-1" ":claude-mythos-5-1"; do
    val=${case%%:*}; want=${case#*:}
    printf 'export LEAD_MODEL=%s\n' "$val" > "$T/env.sh"
    relaunch_args
    grep -q -- "--permission-mode bypassPermissions --model $want relaunched by lead-watchdog at " "$T/claude.args" 2>/dev/null && [ "$(cat "$T/claude.argc" 2>/dev/null)" = 7 ] \
      && ok "LEAD_MODEL '${val:0:20}…' (${#val} chars) gives --model ${want:0:24}" || bad "plain-form edge '$val': $(cat "$T/claude.args" 2>&1)"
done
: > "$T/env.sh"
export LEAD_MODEL=claude-opus-5-5                                # inherited by the pane, not set by the env file
relaunch_args
unset LEAD_MODEL
grep -q -- "--model claude-mythos-5-1 relaunched by lead-watchdog at " "$T/claude.args" 2>/dev/null && ! grep -q -- "opus" "$T/claude.args" \
  && ok "a LEAD_MODEL the pane inherited (not from the env file) is not used: the default" || bad "inherited LEAD_MODEL: $(cat "$T/claude.args" 2>&1)"
rm -f "$T/home/.claude/settings.json"; unset LEAD_LAUNCH_SETTINGS
relaunch_args
grep -q -- "--resume $SID2 --permission-mode bypassPermissions --model claude-mythos-5-1 relaunched by lead-watchdog at " "$T/claude.args" 2>/dev/null \
  && ok "no settings file, no LEAD_MODEL: the default, the command line still whole" || bad "no settings: $(cat "$T/claude.args" 2>&1)"
# the default is MODEL-POLICY's Sen row: the row's model name, looked up in the price table's id column
pol_id=$(python3 -I - "$here/docs/MODEL-POLICY.md" <<'PYEOF'
import re, sys
t = open(sys.argv[1]).read()
row = [l for l in t.splitlines() if l.startswith("| Sen (lead")]
name = row[0].split("|")[4].strip() if len(row) == 1 else ""
found = []
for l in t.splitlines():
    cells = [c.strip() for c in l.split("|")]
    if len(cells) > 3 and name and name in [n.strip() for n in cells[1].split("/")]:
        names = [n.strip() for n in cells[1].split("/")]
        idl = re.findall(r"`([^`]+)`", cells[2])
        found.append(idl[names.index(name)] if len(idl) == len(names) else "")
print(found[0] if len(found) == 1 else "")   # exactly one mapping row (xreview #480 r1): two rows naming it is no answer
PYEOF
)
def_id=$(sed -n 's/^readonly LEAD_MODEL_DEFAULT=\([a-z0-9.-]*\)$/\1/p' "$here/scripts/lead-launch.sh")
# the literal is deliberate: JP's word is Mythos for the lead, so a policy edit that moves Sen off it must also edit this test
[ -n "$pol_id" ] && [ "$pol_id" = "$def_id" ] && [ "$pol_id" = claude-mythos-5-1 ] \
  && ok "the launcher's default ($def_id) is MODEL-POLICY's Sen row ($pol_id)" || bad "default vs MODEL-POLICY: launcher '$def_id', policy '$pol_id'"
# settings.json is never read: no line of the launcher outside a comment names it (a read whose result is dropped too)
! grep -v '^[[:space:]]*#' "$here/scripts/lead-launch.sh" | grep -qiE 'settings|LEAD_LAUNCH_SETTINGS' \
  && ok "the launcher reads no settings file (no code line names one)" || bad "the launcher names a settings file: $(grep -v '^[[:space:]]*#' "$here/scripts/lead-launch.sh" | grep -niE 'settings' | head -3)"
# 10d. the resume brief (row 0f36e0d9): ONE argv, last, built by the launcher from the clock only
[ "$(cat "$T/claude.argc" 2>/dev/null)" = 7 ] && case "$(cat "$T/claude.last" 2>/dev/null)" in "relaunched by lead-watchdog at "[0-9][0-9][0-9][0-9]-*"re-arm your watches"*"scratch/lead/watch-once.sh"*"then read the tail of your session and the mail since") true ;; *) false ;; esac \
  && ok "the relaunch ends in ONE brief argument (argc 7: --resume id, --permission-mode, --model id, brief): the date, the watches to re-arm, the tail to read" || bad "brief: argc=$(cat "$T/claude.argc" 2>&1) last=$(cat "$T/claude.last" 2>&1)"

# 11c. RECONCILE (Flow row 0adf5ec4, 2026-12-08): the record said spire:1.1 for three days while the lead ran in spire:0.0.
#      Each tick the lead's own pane is looked at; when a Claude runs in it and that process's own sessions file names the
#      session id and the directory, and the record says anything else, the record is rewritten and Sen is told once.
#      What is believed (xreview round 1): the process is named claude, its file names ITS pid and carries a procStart equal
#      to its start time in /proc, the file is a plain one of ours, and the Claude nearest the pane's shell decides alone.
LIVE=aaaaaaaa-bbbb-cccc-dddd-eeeeeeeeeeee; INNER=bbbbbbbb-bbbb-cccc-dddd-eeeeeeeeeeee
export LEAD_CLAUDE_SESSIONS="$T/sessions" DREAMTEAM_LEAD_PANE=lwtest:0.0
printf '#!/bin/bash\necho "$*" >> "%s/mail.log"\nexit 0\n' "$T" > "$T/bin/log-mail"; chmod +x "$T/bin/log-mail"
# a Claude that runs a second Claude (both comm `claude`): the outer one is the lead, the inner a headless run it started
mkdir -p "$T/bin-outer"; printf '#!/bin/bash\n"%s/bin/claude" </dev/null >/dev/null 2>&1 &\nsleep 41\n' "$T" > "$T/bin-outer/claude"; chmod +x "$T/bin-outer/claude"
pstart() { local s rest; s=$(cat "/proc/$1/stat"); rest=${s##*) }; set -- $rest; echo "${20}"; }
sfile() {  # sfile <pid> <kind> <sid> <cwd> [procStart]: a sessions file as Claude Code writes it
    mkdir -p "$T/sessions"
    printf '{"pid":%s,"sessionId":"%s","cwd":"%s","kind":"%s","entrypoint":"cli","procStart":"%s"}\n' "$1" "$3" "$4" "$2" "${5:-$(pstart "$1")}" > "$T/sessions/$1.json"
}
pane_kids() { local pp; pp=$(tmux -L $LW display -p -t lwtest:0.0 '#{pane_pid}'); pgrep -P "$pp" | head -${1:-1} | tr '\n' ' '; }
live() {  # live <command>: run it in the lead's pane and wait until it is a child of the pane's shell
    tmux -L $LW send-keys -t lwtest:0.0 -l "$1"; tmux -L $LW send-keys -t lwtest:0.0 Enter
    for _i in 1 2 3 4 5 6 7 8 9 10; do [ -n "$(pane_kids)" ] && break; sleep 0.3; done; sleep 0.3
}
stale() { sess_file lwtest:0.0 "$CWDR"; sed -i "s/^session=.*/session=$OTHER/" "$T/state/lead.session"; STALE=$(cat "$T/state/lead.session"); : > "$T/mail.log"; }
keep() {  # keep <label>: the record is still the stale one and nobody was told
    if [ "$(cat "$T/state/lead.session")" = "$STALE" ] && [ ! -s "$T/mail.log" ]; then ok "reconcile leaves the record alone: $1"; else bad "reconcile touched it ($1): $(cat "$T/state/lead.session") mail=$(cat "$T/mail.log")"; fi
}
wd() { LEAD_WATCHDOG_MAIL="$T/bin/log-mail" run; }
rm -rf "$T/sessions"; : > "$T/mail.log"
fresh ""; live "claude"; K=$(pane_kids); K=${K% }; sfile "$K" interactive "$LIVE" "$CWDR"
sess_file lwtest:1.1 "$CWDR"; sed -i "s/^session=.*/session=$OTHER/" "$T/state/lead.session"
out=$(wd)
{ grep -qx "session=$LIVE" "$T/state/lead.session" && grep -qx "pane=lwtest:0.0" "$T/state/lead.session" && grep -qx "cwd=$CWDR" "$T/state/lead.session" && [ "$(stat -c %a "$T/state/lead.session")" = 600 ]; } \
  && ok "reconcile: a record naming another pane and session is rewritten from the live lead (0600)" || bad "reconcile rewrite: $(cat "$T/state/lead.session")"
grep -q "lead.session corrected: .*the live lead is aaaaaaaa in lwtest:0.0" "$T/mail.log" && [ "$(wc -l < "$T/mail.log")" = 1 ] && ok "…and Sen is told, once" || bad "reconcile mail: $(cat "$T/mail.log")"
grep -q '^CHECK lead-liveness ok · pane lwtest:0.0 has a running child' <<<"$out" && ok "…and the same tick judges liveness by the corrected pane" || bad "reconcile line: $out"
: > "$T/mail.log"; ino=$(stat -c %i "$T/state/lead.session"); out=$(wd)
{ [ "$(stat -c %i "$T/state/lead.session")" = "$ino" ] && [ ! -s "$T/mail.log" ]; } && ok "a record that already matches is not rewritten and nobody is told" || bad "matching record touched: ino $ino -> $(stat -c %i "$T/state/lead.session"), mail $(cat "$T/mail.log")"
mkdir -p "$T/resumed"; RCWD=$(cd "$T/resumed" && pwd -P); sfile "$K" interactive "$LIVE" "$RCWD"; out=$(wd)
grep -qx "cwd=$RCWD" "$T/state/lead.session" && ok "a changed working directory alone is enough to rewrite" || bad "cwd drift: $(cat "$T/state/lead.session")"
sess_file lwtest:1.1 "$RCWD"; sed -i "s/^session=.*/session=$LIVE/" "$T/state/lead.session"; out=$(wd)
grep -qx "pane=lwtest:0.0" "$T/state/lead.session" && ok "a record that is right except for the PANE is rewritten (the original fault: spire:1.1 for spire:0.0)" || bad "pane-only drift: $(cat "$T/state/lead.session")"
printf 'garbage\n' > "$T/state/lead.session"; out=$(wd)
grep -qx "session=$LIVE" "$T/state/lead.session" && ok "an unreadable record is repaired from the live lead" || bad "invalid record: $(cat "$T/state/lead.session")"
# the instrument must be able to say NO: each of these leaves the record exactly as it was
stale; rm -f "$T/sessions/$K.json"; out=$(wd); keep "no sessions file for the pane's process"
stale; sfile "$K" sdk "$LIVE" "$CWDR"; out=$(wd); keep "a session that is not interactive"
stale; sfile "$K" interactive "$LIVE" "$CWDR"; sed -i "s/\"pid\":$K/\"pid\":1/" "$T/sessions/$K.json"; out=$(wd); keep "a sessions file whose pid is not the file's own name"
stale; sfile "$K" interactive "not-a-uuid" "$CWDR"; out=$(wd); keep "a session id that is not a uuid"
stale; sfile "$K" interactive "$LIVE" "$T/no/such/dir"; out=$(wd); keep "a directory that does not exist"
stale; sfile "$K" interactive "$LIVE" "$CWDR" 1; out=$(wd); keep "a procStart that is not the process's own start time (a file left by another process)"
stale; sfile "$K" interactive "$LIVE" "$CWDR"; sed -i 's/,"procStart":"[0-9]*"//' "$T/sessions/$K.json"; out=$(wd); keep "a sessions file with no procStart"
stale; sfile "$K" interactive "$LIVE" "$CWDR"; { printf '{"pad":"'; head -c 70000 /dev/zero | tr '\0' x; printf '",'; tail -c +2 "$T/sessions/$K.json"; } > "$T/sessions/big"; mv "$T/sessions/big" "$T/sessions/$K.json"; out=$(wd); keep "a sessions file over 64 KB"
stale; sfile "$K" interactive "$LIVE" "$CWDR"; printf '{"kind":"interactive\\t%s\\t%s\\t%s\\n","pid":0,"sessionId":null,"cwd":null}\n' "$K" "$LIVE" "$CWDR" > "$T/sessions/$K.json"; out=$(wd); keep "tabs and a line break inside a JSON string (the fields are not split by tabs)"
stale; sfile "$K" interactive "$LIVE" "$CWDR"; mkdir -p "$T/sessions-real"; mv "$T/sessions/$K.json" "$T/sessions-real/$K.json"; ln -s "$T/sessions-real/$K.json" "$T/sessions/$K.json"; out=$(wd); keep "a sessions file that is a symlink (to a file that is otherwise perfect)"
rm -rf "$T/sessions-real"; rm -f "$T/sessions/$K.json"
stale; sfile "$K" interactive "$LIVE" "$CWDR"; printf 'garbage\n' >> "$T/sessions/$K.json"; out=$(wd); keep "a good object followed by garbage (the whole file must parse, xreview round 2)"
stale; sfile "$K" interactive "$LIVE" "$CWDR"; head -c 70000 /dev/zero | tr '\0' ' ' >> "$T/sessions/$K.json"; out=$(wd); keep "a good object followed by padding past 64 KB (a prefix is never taken for the file)"
stale; sfile "$K" interactive "$LIVE" "$CWDR"; head -c 100 /dev/zero >> "$T/sessions/$K.json"; out=$(wd); keep "a good object followed by NUL bytes (a shell variable would drop them: xreview round 3)"
stale; sfile "$K" interactive "$LIVE" "$CWDR"; head -c 65600 /dev/zero >> "$T/sessions/$K.json"; out=$(wd); keep "a good object followed by NUL bytes past 64 KB"
stale; sfile "$K" interactive "$LIVE" "$CWDR"; printf '{"kind":"interactive","pid":%s\0,"sessionId":"%s","cwd":"%s","procStart":"%s"}\n' "$K" "$LIVE" "$CWDR" "$(pstart "$K")" > "$T/sessions/$K.json"; out=$(wd); keep "a raw NUL byte right after the pid number (jq reads it as the end of the number: xreview round 4)"
stale; sfile "$K" interactive "$LIVE" "$CWDR"; printf '{"kind":"interactive","pid":%s,"sessionId":"%s","cwd":"%s","procStart":"%s","extra":"\377"}\n' "$K" "$LIVE" "$CWDR" "$(pstart "$K")" > "$T/sessions/$K.json"; out=$(wd); keep "an invalid UTF-8 byte inside a string (jq would turn it into U+FFFD: xreview round 5)"
stale; sfile "$K" interactive "$LIVE" "$CWDR"; printf '{"kind":"interactive","pid":%s,"sessionId":"%s","cwd":"%s","procStart":"%s","extra":"\364\220\200\200"}\n' "$K" "$LIVE" "$CWDR" "$(pstart "$K")" > "$T/sessions/$K.json"; out=$(wd); keep "UTF-8 beyond U+10FFFF (glibc iconv lets it through: xreview round 6)"
stale; sfile "$K" interactive "$LIVE" "$CWDR"; printf '{"kind":"interactive","pid":%s,"sessionId":"%s","cwd":"%s","procStart":"%s","note":"\303\251"}\n' "$K" "$LIVE" "$CWDR" "$(pstart "$K")" > "$T/sessions/$K.json"; out=$(wd)
grep -qx "session=$LIVE" "$T/state/lead.session" && ok "…while valid non-ASCII text elsewhere in the file (an accented name) is fine" || bad "valid UTF-8 refused: $(cat "$T/state/lead.session")"
sfile "$K" interactive "$LIVE" "$CWDR"; stale; rm -f "$T/state/lead.session"; mkfifo "$T/state/lead.session"; t0=$(date +%s); out=$(timeout 30 env LEAD_WATCHDOG_MAIL="$T/bin/log-mail" bash "$WD" 2>&1); t1=$(date +%s)
{ [ "$((t1 - t0))" -le 15 ] && [ -f "$T/state/lead.session" ] && grep -qx "session=$LIVE" "$T/state/lead.session"; } && ok "a FIFO where the record should be does not hang the tick: bounded read, then the record is made again from the live lead" || bad "FIFO record: $((t1 - t0)) s, $(ls -l "$T/state/lead.session" | cut -c1-10), $out"
stale; sfile "$K" interactive "$LIVE" "$CWDR"; out=$(DREAMTEAM_LEAD_PANE=lwtest:5.5 wd); keep "the lead's pane is not there (another pane is never looked at)"
# a process that is not a Claude, with a perfect file of its own, is not the lead (xreview round 1, finding 1)
fresh ""; live "sleep 44"; K=$(pane_kids); K=${K% }; sfile "$K" interactive "$LIVE" "$CWDR"; stale; out=$(wd); keep "a sleep with a sessions file of its own is not a Claude"
# two Claudes at the same depth are ambiguous
fresh ""; live "claude & claude & wait"
KS=($(pane_kids 2)); rm -rf "$T/sessions"; sfile "${KS[0]%% }" interactive "$LIVE" "$CWDR"; sfile "${KS[1]}" interactive "$INNER" "$CWDR"
stale; out=$(wd); keep "two Claudes at the same depth in the pane"
# the nearest Claude decides alone: with ITS file missing a deeper Claude's perfect file is never used (finding 2)
fresh ""; live "$T/bin-outer/claude"
OUTER=$(pane_kids); OUTER=${OUTER% }; for _i in 1 2 3 4 5 6 7 8 9 10; do INNERPID=$(pgrep -P "$OUTER" -x claude | head -1); [ -n "$INNERPID" ] && break; sleep 0.3; done
rm -rf "$T/sessions"; sfile "$INNERPID" interactive "$INNER" "$CWDR"
stale; out=$(wd); keep "the nearest Claude has no sessions file: the deeper Claude's file is not used"
sfile "$OUTER" interactive "$LIVE" "$CWDR"; stale; out=$(wd)
grep -qx "session=$LIVE" "$T/state/lead.session" && ok "the Claude nearest the pane wins over a deeper Claude that also says interactive" || bad "nearest wins: $(cat "$T/state/lead.session")"
# the pane's own process is the Claude (a pane started with the command itself, no shell between)
tmux -L $LW kill-server 2>/dev/null; reset; sleep 0.5
for _try in 1 2 3 4 5 6 7 8 9 10; do tmux -L $LW new-session -d -s lwtest -x 160 -y 30 "claude" 2>/dev/null; sleep 0.4; tmux -L $LW has-session -t =lwtest 2>/dev/null && break; done
PP=$(tmux -L $LW display -p -t lwtest:0.0 '#{pane_pid}'); rm -rf "$T/sessions"; sfile "$PP" interactive "$LIVE" "$CWDR"; stale; out=$(wd)
grep -qx "session=$LIVE" "$T/state/lead.session" && ok "a Claude that IS the pane's process (no shell between) is found" || bad "pane process: $(cat "$T/state/lead.session")"
# 11d. A Claude that IS the pane's process and has NO child. A session started as a lane (bash -lc execs claude) and
#      swapped into the lead's pane during a rotation (docs/LEAD-ROTATION.md) looks like this: its id is not on its command
#      line and the lead's scope is not active, so only the pane's own process says the lead is there. It is alive: the
#      tick says ok, nothing is respawned or typed, and the record is kept.
tmux -L $LW kill-server 2>/dev/null; reset; sleep 0.5
mkdir -p "$T/bin-nochild"; rm -f "$T/nochild.fifo"; mkfifo "$T/nochild.fifo"
# only builtins after the exec: the process named claude has no child of its own at any moment
printf '#!/bin/bash\nexec 3<>"%s/nochild.fifo"\nwhile :; do read -r -t 60 -u 3 _; done\n' "$T" > "$T/bin-nochild/claude"; chmod +x "$T/bin-nochild/claude"
for _try in 1 2 3 4 5 6 7 8 9 10; do tmux -L $LW new-session -d -s lwtest -x 160 -y 30 "$T/bin-nochild/claude" 2>/dev/null; sleep 0.4; tmux -L $LW has-session -t =lwtest 2>/dev/null && break; done
PP=$(tmux -L $LW display -p -t lwtest:0.0 '#{pane_pid}')
{ [ "$(cat "/proc/$PP/comm" 2>/dev/null)" = claude ] && [ -z "$(pgrep -P "$PP")" ]; } && ok "control: the pane's own process is a Claude with no child" || bad "control: comm $(cat "/proc/$PP/comm" 2>&1), children '$(pgrep -P "$PP" | tr '\n' ' ')'"
rm -rf "$T/sessions"; sfile "$PP" interactive "$LIVE" "$CWDR"; SID=$LIVE sess_file lwtest:0.0 "$CWDR"; REC=$(cat "$T/state/lead.session"); : > "$T/mail.log"
out=$(wd)
PP2=$(tmux -L $LW display -p -t lwtest:0.0 '#{pane_pid}' 2>/dev/null)
{ [ "$PP2" = "$PP" ] && kill -0 "$PP" 2>/dev/null; } && ok "a childless Claude that is the pane's process is not respawned (rotation)" || bad "childless pane Claude respawned or gone: pid $PP -> ${PP2:-none}; $out"
# the ok must be THIS ok: a relaunch's line also starts "CHECK lead-liveness ok" (on main this check passed for that)
grep -q '^CHECK lead-liveness ok · pane lwtest:0.0 runs a Claude as its own process' <<<"$out" && ok "…and the tick says ok, because the pane runs a Claude" || bad "childless pane Claude line: $out"
[ ! -e "$T/claude.starts" ] && ok "…and no launcher ran" || bad "childless pane Claude: a launch started ($(wc -l < "$T/claude.starts") starts)"
# turn age on this branch too (#743 mutants, 12-29): a childless Claude pane whose transcript is stale is a warn, not ok
TRD11="$HOME/.claude/projects/$(printf '%s' "$CWDR" | tr -c 'A-Za-z0-9' '-')"; mkdir -p "$TRD11"; printf '{}\n' > "$TRD11/$LIVE.jsonl"; touch -d '50 minutes ago' "$TRD11/$LIVE.jsonl"; rm -f "$T/state/lead-stall.told"
out=$(LEAD_WATCHDOG_MAIL="$T/bin/log-mail" LEAD_STALL_WINDOW=00-24 wd)
grep -q '^CHECK lead-liveness warn · pane lwtest:0.0 runs a Claude as its own process.*, but the lead.s transcript has had no new line for 5[0-9] min' <<<"$out" \
  && ok "turn age: a childless Claude pane whose transcript is stale warns too" || bad "turn age, childless pane: $out"
rm -f "$TRD11/$LIVE.jsonl" "$T/state/lead-stall.told"
[ "$(cat "$T/state/lead.session")" = "$REC" ] && ok "…and the record is kept" || bad "childless pane Claude: record changed to $(cat "$T/state/lead.session")"
kill "$PP" 2>/dev/null; tmux -L $LW kill-server 2>/dev/null; rm -rf "$T/bin-nochild" "$T/nochild.fifo"
#      Positive control, today's rule kept: a pane whose own process is a plain SHELL with no child is no lead. The
#      launcher is typed into it.
fresh ""; reset; SID=$LIVE sess_file lwtest:0.0 "$CWDR"; rm -rf "$T/sessions"
PP=$(tmux -L $LW display -p -t lwtest:0.0 '#{pane_pid}')
{ [ "$(cat "/proc/$PP/comm" 2>/dev/null)" = bash ] && [ -z "$(pgrep -P "$PP")" ]; } && ok "control: the pane's own process is a shell with no child" || bad "control: comm $(cat "/proc/$PP/comm" 2>&1), children '$(pgrep -P "$PP" | tr '\n' ' ')'"
out=$(wd)
{ [ -e "$T/claude.starts" ] && grep -q '^CHECK lead-liveness ok · relaunched ' <<<"$out"; } && ok "a shell with no child in the lead's pane is still no lead: the launcher is typed and the lead relaunched" || bad "shell pane not relaunched: $out"
#      A childless Claude that is the pane's process but names ANOTHER session than the record: the reconcile path as it
#      is today (the record is rewritten to the live session and Sen is told once), and the tick then sees that Claude.
tmux -L $LW kill-server 2>/dev/null; reset; sleep 0.5
mkdir -p "$T/bin-nochild"; rm -f "$T/nochild.fifo"; mkfifo "$T/nochild.fifo"
printf '#!/bin/bash\nexec 3<>"%s/nochild.fifo"\nwhile :; do read -r -t 60 -u 3 _; done\n' "$T" > "$T/bin-nochild/claude"; chmod +x "$T/bin-nochild/claude"
for _try in 1 2 3 4 5 6 7 8 9 10; do tmux -L $LW new-session -d -s lwtest -x 160 -y 30 "$T/bin-nochild/claude" 2>/dev/null; sleep 0.4; tmux -L $LW has-session -t =lwtest 2>/dev/null && break; done
PP=$(tmux -L $LW display -p -t lwtest:0.0 '#{pane_pid}')
rm -rf "$T/sessions"; sfile "$PP" interactive "$LIVE" "$CWDR"; SID=$OTHER sess_file lwtest:0.0 "$CWDR"; : > "$T/mail.log"
out=$(wd)
grep -qx "session=$LIVE" "$T/state/lead.session" && ok "another session in the record: reconcile rewrites it to the pane's Claude, as today" || bad "reconcile, childless pane Claude: $(cat "$T/state/lead.session")"
grep -q "lead.session corrected: .*the live lead is aaaaaaaa in lwtest:0.0" "$T/mail.log" && [ "$(wc -l < "$T/mail.log")" = 1 ] && ok "…and Sen is told, once" || bad "reconcile mail, childless pane Claude: $(cat "$T/mail.log")"
PP2=$(tmux -L $LW display -p -t lwtest:0.0 '#{pane_pid}' 2>/dev/null)
{ [ "$PP2" = "$PP" ] && kill -0 "$PP" 2>/dev/null && [ ! -e "$T/claude.starts" ]; } && ok "…and that Claude is not respawned or relaunched" || bad "reconciled childless pane Claude respawned: pid $PP -> ${PP2:-none}; $out"
kill "$PP" 2>/dev/null; tmux -L $LW kill-server 2>/dev/null; rm -rf "$T/bin-nochild" "$T/nochild.fifo"
#      THE GATE sees it too. Step 1 looks at a shell with no child (no lead), then, at the first gate, a childless Claude
#      becomes the pane's own process (respawn-pane by a test hook, the way a session can appear between two looks). The
#      gate must call that a lead: nothing respawned, nothing typed.
fresh ""; reset; SID=$LIVE sess_file lwtest:0.0 "$CWDR"; rm -rf "$T/sessions"
mkdir -p "$T/bin-nochild"; rm -f "$T/nochild.fifo"; mkfifo "$T/nochild.fifo"
printf '#!/bin/bash\nexec 3<>"%s/nochild.fifo"\nwhile :; do read -r -t 60 -u 3 _; done\n' "$T" > "$T/bin-nochild/claude"; chmod +x "$T/bin-nochild/claude"
printf '#!/bin/bash\n[ "$1" = gate ] || exit 0\n[ -e "%s/gatehook.done" ] && exit 0\n: > "%s/gatehook.done"\ntmux -L %s respawn-pane -k -t lwtest:0.0 "%s/bin-nochild/claude"\nsleep 0.6\n' "$T" "$T" "$LW" "$T" > "$T/bin/gatehook"; chmod +x "$T/bin/gatehook"
rm -f "$T/gatehook.done"; sleep 1.0
out=$(LEAD_WATCHDOG_TEST_HOOK="$T/bin/gatehook" wd)
PP=$(tmux -L $LW display -p -t lwtest:0.0 '#{pane_pid}' 2>/dev/null)
{ [ -e "$T/gatehook.done" ] && [ "$(cat "/proc/$PP/comm" 2>/dev/null)" = claude ] && [ ! -e "$T/claude.starts" ] && grep -q "runs a Claude as its own process" <<<"$out"; } \
  && ok "the gate counts a Claude that became the pane's own process: nothing respawned, nothing typed" || bad "gate, pane Claude: hook $( [ -e "$T/gatehook.done" ] && echo ran || echo 'did not run'), pane comm $(cat "/proc/$PP/comm" 2>&1), starts $( [ -e "$T/claude.starts" ] && wc -l < "$T/claude.starts" || echo 0); $out"
kill "$PP" 2>/dev/null; tmux -L $LW kill-server 2>/dev/null; rm -rf "$T/bin-nochild" "$T/nochild.fifo" "$T/gatehook.done" "$T/bin/gatehook"
# 11e. The pane's own process must be a LIVE Claude in a LIVE pane (xreview r1 on PR 527). With remain-on-exit a dead
#      pane keeps its pane_pid, and the kernel can hand that pid to another process. A tmux wrapper on PATH stands in
#      for the reuse: it rewrites one pid to another in `display` answers, and (FLIP) answers the SECOND pane_dead
#      look as dead, the way a pane can die between two looks. The real tmux answers everything else.
mkdir -p "$T/reusebin"; rm -f "$T/reuse.map" "$T/reuse.flip" "$T/reuse.count"
cat > "$T/reusebin/tmux" <<EOF
#!/usr/bin/env bash
out=\$("$REALTMUX" "\$@"); rc=\$?
case " \$* " in
  *' display '*)
    if [ -s "$T/reuse.map" ]; then read -r old new < "$T/reuse.map"; out=\$(printf '%s\n' "\$out" | sed -E "s/(^| )\$old( |\\\$)/\\1\$new\\2/g"); fi
    if [[ "\$*" == *pane_dead* ]] && [ -e "$T/reuse.flip" ]; then
      n=\$(( \$(cat "$T/reuse.count" 2>/dev/null || echo 0) + 1 )); echo "\$n" > "$T/reuse.count"
      [ "\$n" = 2 ] && out=\$(printf '%s\n' "\$out" | sed -E 's/^(%[0-9]+) 0 /\\1 1 /')
    fi ;;
esac
[ -n "\$out" ] && printf '%s\n' "\$out"
exit \$rc
EOF
chmod +x "$T/reusebin/tmux"
mkdir -p "$T/bin-nochild"; rm -f "$T/nochild.fifo"; mkfifo "$T/nochild.fifo"
printf '#!/bin/bash\nexec 3<>"%s/nochild.fifo"\nwhile :; do read -r -t 60 -u 3 _; done\n' "$T" > "$T/bin-nochild/claude"; chmod +x "$T/bin-nochild/claude"
#      (1) a DEAD pane whose pid now names a childless claude-like process: no lead (the dead pane is not one)
fresh ""; reset; tmux -L $LW set-option -g remain-on-exit on; tmux -L $LW respawn-pane -k -t lwtest:0.0 "true"; sleep 0.6
DEADPID=$(tmux -L $LW display -p -t lwtest:0.0 '#{pane_pid}'); DEADF=$(tmux -L $LW display -p -t lwtest:0.0 '#{pane_dead}')
"$T/bin-nochild/claude" & NEWPID=$!; sleep 0.3; echo "$DEADPID $NEWPID" > "$T/reuse.map"
{ [ "$DEADF" = 1 ] && [[ "$DEADPID" =~ ^[0-9]+$ ]] && [ "$(cat "/proc/$NEWPID/comm" 2>/dev/null)" = claude ] && [ -z "$(pgrep -P "$NEWPID")" ]; } \
  && ok "control: a dead pane keeps a pane_pid, and the stand-in for its reuse is a childless claude" || bad "control dead pane: dead=$DEADF pid=$DEADPID comm=$(cat "/proc/$NEWPID/comm" 2>&1)"
rm -rf "$T/sessions"; SID=$LIVE sess_file lwtest:0.0 "$CWDR"; : > "$T/mail.log"
out=$(PATH="$T/reusebin:$PATH" wd)
! grep -q 'runs a Claude as its own process' <<<"$out" && ok "a dead pane whose pid is reused by a childless Claude is no lead (never 'runs a Claude')" || bad "dead pane, reused pid: $out"
kill "$NEWPID" 2>/dev/null; wait "$NEWPID" 2>/dev/null; rm -f "$T/reuse.map"; tmux -L $LW set-option -g remain-on-exit off 2>/dev/null
#      (2) a live pane whose pid now names a ZOMBIE claude (exited, not reaped): no lead
fresh ""; reset; SHPID=$(tmux -L $LW display -p -t lwtest:0.0 '#{pane_pid}')
mkdir -p "$T/bin-z"; printf '#!/bin/bash\nexit 0\n' > "$T/bin-z/claude"; chmod +x "$T/bin-z/claude"
sh -c '"$1" & exec sleep 60' _ "$T/bin-z/claude" & ZPARENT=$!; sleep 0.6; ZPID=$(pgrep -P "$ZPARENT" | head -1)
zst=$(sed 's/.*) //' "/proc/$ZPID/stat" 2>/dev/null | cut -d' ' -f1)
{ [ "$zst" = Z ] && [ "$(cat "/proc/$ZPID/comm" 2>/dev/null)" = claude ]; } && ok "control: the stand-in is a zombie named claude" || bad "control zombie: state '$zst' comm $(cat "/proc/$ZPID/comm" 2>&1)"
echo "$SHPID $ZPID" > "$T/reuse.map"; rm -rf "$T/sessions"; SID=$LIVE sess_file lwtest:0.0 "$CWDR"; : > "$T/mail.log"
out=$(PATH="$T/reusebin:$PATH" wd)
! grep -q 'runs a Claude as its own process' <<<"$out" && ok "a pane pid that names a zombie Claude is no lead" || bad "zombie pane pid: $out"
kill "$ZPARENT" 2>/dev/null; wait "$ZPARENT" 2>/dev/null; rm -f "$T/reuse.map"; rm -rf "$T/bin-z"
#      (3) the pane is looked at again after /proc is read: a pane that is dead at the second look is no lead THERE
#      (step 1 does not say ok); the gate then looks afresh, finds the Claude, and nothing is made
tmux -L $LW kill-server 2>/dev/null; reset; sleep 0.5
for _try in 1 2 3 4 5 6 7 8 9 10; do tmux -L $LW new-session -d -s lwtest -x 160 -y 30 "$T/bin-nochild/claude" 2>/dev/null; sleep 0.4; tmux -L $LW has-session -t =lwtest 2>/dev/null && break; done
PP=$(tmux -L $LW display -p -t lwtest:0.0 '#{pane_pid}'); rm -rf "$T/sessions"; SID=$LIVE sess_file lwtest:0.0 "$CWDR"; : > "$T/mail.log"
: > "$T/reuse.flip"; rm -f "$T/reuse.count"
out=$(PATH="$T/reusebin:$PATH" wd)
PP2=$(tmux -L $LW display -p -t lwtest:0.0 '#{pane_pid}' 2>/dev/null)
{ ! grep -q '^CHECK lead-liveness ok ' <<<"$out" && grep -q 'runs a Claude as its own process.*nothing made' <<<"$out" && [ "$PP2" = "$PP" ] && [ ! -e "$T/claude.starts" ]; } \
  && ok "the pane is looked at again after /proc: dead at the second look, step 1 says no; the gate's fresh look stops (nothing made)" || bad "pane recheck: count $(cat "$T/reuse.count" 2>/dev/null || echo 0), pid $PP -> ${PP2:-none}; $out"
rm -f "$T/reuse.flip" "$T/reuse.count"
#      (4) dry run, as if down: step 1 takes the pane as gone, so a Claude in it never ends the run as ok; the gate shows
#      it among what it set aside
dprep_asif() { rm -f "$T/checks/lead-liveness.line" "$T/state/lead.lock"; : > "$T/mail.log"; }
dprep_asif; out=$(LEAD_WATCHDOG_MAIL="$T/bin/log-mail" bash "$WD" --dry-run --as-if-down 2>&1)
{ grep -q '^DRY step 1: as if down' <<<"$out" && ! grep -q 'would report: CHECK lead-liveness ok' <<<"$out" && grep -q 'set aside as if down: .*runs a Claude as its own process' <<<"$out"; } \
  && ok "dry run, as if down: a Claude that is the pane's process is set aside like a child, never reported ok" || bad "asif pane Claude: $out"
kill "$PP" 2>/dev/null; tmux -L $LW kill-server 2>/dev/null; rm -rf "$T/bin-nochild" "$T/nochild.fifo" "$T/reusebin"
unset LEAD_CLAUDE_SESSIONS DREAMTEAM_LEAD_PANE; rm -rf "$T/sessions" "$T/mail.log" "$T/bin-outer"; rm -f "$T/state/lead.session"

# 12. the unit can never again be stopped by a lost exec bit: ExecStart goes through bash, and git records 100755
grep -q '^ExecStart=/usr/bin/bash %h/Projects/dreamteam/scripts/lead-watchdog.sh$' "$here/systemd/dreamteam-lead-watchdog.service" && ok "the unit starts the script through bash" || bad "unit ExecStart: $(grep ExecStart "$here/systemd/dreamteam-lead-watchdog.service")"
if git -C "$here" rev-parse --git-dir >/dev/null 2>&1; then
  # git can say what mode was committed only where its index entry IS the file here: a Syncthing'd tree carries files
  # newer than its host's .git, which never syncs (katana's audit 2026-11-29 ran with .git at 36da533 of 11-18, which
  # held lead-watchdog.sh as 100644 and neither of the other two). The comparison is of content, never mode, so a
  # script committed 100644 with these bytes is still measured, and red.
  lag=""; for f in scripts/lead-launch.sh scripts/lead-session-write.sh scripts/lead-watchdog.sh; do
    [ "$(git -C "$here" ls-files -s -- "$f" | cut -d' ' -f2)" = "$(git -C "$here" hash-object -- "$f" 2>/dev/null)" ] || lag="$lag $f"
  done
  if [ -n "$lag" ]; then
    ok "git modes: skipped (this tree's .git does not hold the content of:$lag; a .git that lags a synced tree)"
  else
    m=$(git -C "$here" ls-files -s -- scripts/lead-watchdog.sh scripts/lead-session-write.sh scripts/lead-launch.sh | awk '{print $1, $4}' | tr '\n' '|')
    [ "$m" = "100755 scripts/lead-launch.sh|100755 scripts/lead-session-write.sh|100755 scripts/lead-watchdog.sh|" ] && ok "exactly these three scripts, each committed executable (100755)" || bad "git modes: $m"
  fi
else
  ok "git modes: skipped (not a git checkout)"
fi
# the hook is bounded: through the REGISTERED command line, with stdin held open and with a tmux that never answers
CMD=$(python3 -I -c "import json,sys; h=json.load(open(sys.argv[1])); e=[x for g in h['hooks']['SessionStart'] for x in g['hooks'] if 'lead-session-write.sh' in x['command']]; assert len(e)==1 and 0 < e[0]['timeout'] <= 10; print(e[0]['command'])" "$here/hooks/hooks.json") \
  && ok "the writer is registered once on SessionStart with a timeout in seconds" || bad "hooks.json registration"
case "$CMD" in "bash \"\${CLAUDE_PLUGIN_ROOT}/scripts/lead-session-write.sh\"") ok "the registered command is the plain bash form (the script time-boxes itself)" ;; *) bad "registered command: $CMD" ;; esac
grep -q 'LEAD_SESSION_WRITE_INNER=1 timeout --kill-after=1 5 bash' "$WR" && ok "the script runs itself under timeout with a kill-after, and an outer exit 0" || bad "no self time-box in the writer"
( cd "$T/home" && printf 'not json' | HOME="$T/home" TMUX_PANE="%999" DREAMTEAM_LEAD_SESSION=lwtest bash "$WR" ); [ $? = 0 ] && ok "bad input: exit 0" || bad "writer exit on bad input"
# a real crash of the inner hook (its tmux call kills it) is still exit 0 through the registered command
mkdir -p "$T/killtmux"; printf '#!/bin/sh\nkill -9 $PPID\nsleep 5\n' > "$T/killtmux/tmux"; chmod +x "$T/killtmux/tmux"
( cd "$T/home" && printf '{"session_id":"%s"}' "$SID2" | PATH="$T/killtmux:$PATH" HOME="$T/home" TMUX_PANE="%1" DREAMTEAM_LEAD_SESSION=lwtest CLAUDE_PLUGIN_ROOT="$here" timeout --kill-after=2 15 bash -c "$CMD" ); rc=$?
[ "$rc" = 0 ] && ok "the inner hook killed mid-run: the registered command still returns 0" || bad "inner crash: rc=$rc"
# a tmux that IGNORES SIGTERM cannot hold the hook past its bound (kill-after)
mkdir -p "$T/stubborn"; printf '#!/bin/bash\ntrap "" TERM\nsleep 40 & wait\nsleep 40\n' > "$T/stubborn/tmux"; chmod +x "$T/stubborn/tmux"
t0=$(date +%s); ( cd "$T/home" && printf '{"session_id":"%s"}' "$SID2" | PATH="$T/stubborn:$PATH" HOME="$T/home" TMUX_PANE="%1" DREAMTEAM_LEAD_SESSION=lwtest CLAUDE_PLUGIN_ROOT="$here" timeout --kill-after=2 15 bash -c "$CMD" ); rc=$?; t1=$(date +%s)
[ "$rc" = 0 ] && [ $((t1 - t0)) -le 7 ] && ok "a tmux that ignores SIGTERM: killed, exit 0 inside the harness's 8 s ($((t1 - t0)) s)" || bad "stubborn tmux: rc=$rc after $((t1 - t0)) s"
fresh ""; pane_id=$(tmux -L $LW display -p -t lwtest:0.0 '#{pane_id}'); rm -f "$T/state/lead.session"
# stdin is a FIFO that a background writer keeps open and never writes to: only the HOOK is timed, not a pipeline
mkfifo "$T/held"; sleep 30 > "$T/held" & holder=$!
t0=$(date +%s); ( cd "$T/home" && HOME="$T/home" TMUX_PANE="$pane_id" DREAMTEAM_LEAD_SESSION=lwtest CLAUDE_PLUGIN_ROOT="$here" timeout --kill-after=2 15 bash -c "$CMD" < "$T/held" ); rc=$?; t1=$(date +%s)
[ "$rc" = 0 ] && [ $((t1 - t0)) -le 8 ] && ok "stdin held open: the registered hook returns 0 within its bound ($((t1 - t0)) s)" || bad "held-open stdin: rc=$rc after $((t1 - t0)) s"
mkdir -p "$T/slowtmux"; printf '#!/bin/sh\nsleep 30\n' > "$T/slowtmux/tmux"; chmod +x "$T/slowtmux/tmux"
t0=$(date +%s); ( cd "$T/home" && printf '{"session_id":"%s"}' "$SID2" | PATH="$T/slowtmux:$PATH" HOME="$T/home" TMUX_PANE="$pane_id" DREAMTEAM_LEAD_SESSION=lwtest CLAUDE_PLUGIN_ROOT="$here" timeout --kill-after=2 15 bash -c "$CMD" ); rc=$?; t1=$(date +%s)
[ "$rc" = 0 ] && [ $((t1 - t0)) -le 8 ] && [ ! -e "$T/state/lead.session" ] && ok "a tmux that never answers: returns 0 within its bound, writes nothing ($((t1 - t0)) s)" || bad "stalled tmux: rc=$rc after $((t1 - t0)) s"
t0=$(date +%s); ( cd "$T/home" && env -u TMUX_PANE HOME="$T/home" bash "$WR" < "$T/held" ); rc=$?; t1=$(date +%s)
[ "$rc" = 0 ] && [ $((t1 - t0)) -le 1 ] && ok "outside tmux the hook returns at once without reading stdin" || bad "non-tmux: rc=$rc after $((t1 - t0)) s"
kill "$holder" 2>/dev/null; wait "$holder" 2>/dev/null

# ── TURN AGE (TOOLING-FRICTION 2026-12-18 13:21): a lead whose process lives but takes no turns ────────────────
# The lead took no turn for 18 h while its process stayed alive: crons queued, followers ended, the watchdog said ok. With
# the pane alive, the watchdog also reads the age of the lead's transcript (the project dir Claude Code derives from the
# recorded cwd, the recorded session id); no new line for LEAD_STALL_MIN minutes (45) inside LEAD_STALL_WINDOW (06-22,
# local hours) is a warn and ONE mail per stall. Nothing is typed. No transcript, or outside the window: ok, as before.
TRD="$HOME/.claude/projects/$(printf '%s' "$CWDR" | tr -c 'A-Za-z0-9' '-')"; TRF="$TRD/$SID.jsonl"
alive_pane() { fresh ""; sess_file; tmux -L $LW send-keys -t lwtest:0.0 -l "sleep 20"; tmux -L $LW send-keys -t lwtest:0.0 Enter; sleep 0.5; }
sw() { LEAD_WATCHDOG_MAIL="$T/bin/log-mail" LEAD_STALL_WINDOW="${SWIN:-00-24}" run; }
mkdir -p "$TRD"; rm -f "$T/state/lead-stall.told"
alive_pane; : > "$T/mail.log"; printf '{}\n' > "$TRF"; touch -d '50 minutes ago' "$TRF"; out=$(sw)
{ grep -q '^CHECK lead-liveness warn · pane lwtest:0.0 has a running child (pid [0-9]*), but the lead.s transcript has had no new line for 5[0-9] min' <<<"$out" && typed_nothing; } \
  && ok "turn age: alive but no transcript line for 50 min → warn, nothing typed" || bad "turn age warn: $out"
{ [ "$(grep -c 'no turn for 5[0-9] min' "$T/mail.log")" = 1 ]; } && ok "…and one mail is sent" || bad "turn age mail: $(cat "$T/mail.log")"
out=$(sw); { grep -q '^CHECK lead-liveness warn · .*no new line for' <<<"$out" && [ "$(wc -l < "$T/mail.log")" = 1 ]; } \
  && ok "…the next tick of the SAME stall warns again and mails nobody" || bad "turn age repeat: $(wc -l < "$T/mail.log") mails: $out"
touch "$TRF"; out=$(sw); { grep -q '^CHECK lead-liveness ok · pane lwtest:0.0 has a running child' <<<"$out" && [ ! -e "$T/state/lead-stall.told" ]; } \
  && ok "turn age: a fresh line → ok again, the stall forgotten" || bad "turn age fresh: $out"
touch -d '60 minutes ago' "$TRF"; out=$(sw); [ "$(grep -c 'no turn for' "$T/mail.log")" = 2 ] && ok "…a NEW stall mails again" || bad "turn age second stall: $(cat "$T/mail.log")"
rm -f "$T/state/lead-stall.told"; : > "$T/mail.log"; H=$((10#$(date +%H))); SWIN=$(printf '%02d-%02d' $(( (H + 1) % 24 )) $(( (H + 1) % 24 ))); out=$(sw); unset SWIN
{ grep -q '^CHECK lead-liveness ok · pane lwtest:0.0 has a running child' <<<"$out" && [ ! -s "$T/mail.log" ]; } && ok "turn age: outside the window → ok, nobody told" || bad "turn age window: $out"
out=$(LEAD_STALL_MIN=90 LEAD_WATCHDOG_MAIL="$T/bin/log-mail" LEAD_STALL_WINDOW=00-24 run)
grep -q '^CHECK lead-liveness ok · ' <<<"$out" && ok "turn age: LEAD_STALL_MIN=90 → a 60-min-old line is ok" || bad "turn age min: $out"
out=$(LEAD_STALL_MIN=x LEAD_WATCHDOG_MAIL="$T/bin/log-mail" LEAD_STALL_WINDOW=00-24 run)
grep -q '^CHECK lead-liveness warn · .*no new line for 6[0-9] min' <<<"$out" && ok "turn age: a bad LEAD_STALL_MIN falls back to 45" || bad "turn age bad min: $out"
# a window past midnight (lo > hi, e.g. 22-06) wraps (#743 read row, 12-29): one holding this hour warns, one leaving it out
# is ok. Hours are read here and in the script a moment apart: a run on the stroke of an hour can read two hours.
H=$((10#$(date +%H))); if [ "$H" -gt 0 ]; then SWIN=$(printf '%02d-00' "$H"); else SWIN=23-01; fi
rm -f "$T/state/lead-stall.told"; out=$(sw)
grep -q '^CHECK lead-liveness warn · .*no new line for 6[0-9] min' <<<"$out" && ok "turn age: a window past midnight ($SWIN) holding this hour warns" || bad "turn age wrap $SWIN: $out"
SWIN=$(printf '%02d-%02d' $(( (H + 1) % 24 )) "$H"); out=$(sw); unset SWIN
grep -q '^CHECK lead-liveness ok · pane lwtest:0.0 has a running child' <<<"$out" && ok "turn age: a window past midnight leaving this hour out is ok" || bad "turn age wrap excluded: $out"
# the upper bound is exclusive (a window ending at this hour leaves it out), and with no window set the default is 06-22
if [ "$H" -gt 0 ]; then SWIN=$(printf '%02d-%02d' $((H - 1)) "$H"); out=$(sw); unset SWIN
  grep -q '^CHECK lead-liveness ok · pane lwtest:0.0 has a running child' <<<"$out" && ok "turn age: a window ending at this hour leaves it out" || bad "turn age upper bound: $out"; fi
rm -f "$T/state/lead-stall.told"; out=$(LEAD_WATCHDOG_MAIL="$T/bin/log-mail" env -u LEAD_STALL_WINDOW bash "$WD" 2>&1)
if [ "$H" -ge 6 ] && [ "$H" -lt 22 ]; then want='warn · .*no new line for 6[0-9] min'; else want='ok · pane lwtest:0.0 has a running child'; fi
grep -q "^CHECK lead-liveness $want" <<<"$out" && ok "turn age: no window set is 06-22 (hour $H)" || bad "turn age default window (hour $H): $out"
# ONE MAIL PER STALL holds when the mail or the marker fails (teamclaude-oracle-fg r1 on #743, 8193438687, blocks 1 and 2):
# a failed mail is tried again on the next tick and the stall is not marked told; once the mailer works, one mail goes.
printf '#!/bin/bash\necho "$*" >> "%s/mail.try"\nexit 1\n' "$T" > "$T/bin/fail-mail"; chmod +x "$T/bin/fail-mail"
rm -f "$T/state/lead-stall.told" "$T/mail.try"; : > "$T/mail.log"
for _ in 1 2; do out=$(LEAD_WATCHDOG_MAIL="$T/bin/fail-mail" LEAD_STALL_WINDOW=00-24 run); done
{ [ "$(wc -l < "$T/mail.try")" = 2 ] && [ ! -e "$T/state/lead-stall.told" ] && grep -q 'the mail failed' <<<"$out"; } \
  && ok "turn age: a failing mailer is tried on every tick, the stall not marked told, and the line says so" || bad "turn age failing mail: $(wc -l < "$T/mail.try" 2>/dev/null) tries, told=$([ -e "$T/state/lead-stall.told" ] && echo yes || echo no): $out"
out=$(sw); out=$(sw); [ "$(grep -c 'no turn for' "$T/mail.log")" = 1 ] && ok "…and once the mailer works, one mail goes (and only one)" || bad "turn age mail after failure: $(cat "$T/mail.log")"
# a marker that cannot be written: no mail at all (never one per tick), and the warn line says why
rm -f "$T/state/lead-stall.told"; : > "$T/mail.log"; mkdir "$T/state/lead-stall.told"
for _ in 1 2 3; do out=$(sw); done; rmdir "$T/state/lead-stall.told"
{ [ ! -s "$T/mail.log" ] && grep -q 'cannot be written' <<<"$out"; } && ok "turn age: an unwritable stall marker sends no mail in 3 ticks, and the line says so" \
  || bad "turn age unwritable marker: $(wc -l < "$T/mail.log") mails: $out"
touch -d '60 minutes ago' "$TRF"
# LEAD_STALL_MIN=0 would warn on every tick: under 1 falls back to 45, so a line a moment old is ok
touch "$TRF"; out=$(LEAD_STALL_MIN=0 LEAD_WATCHDOG_MAIL="$T/bin/log-mail" LEAD_STALL_WINDOW=00-24 run); touch -d '60 minutes ago' "$TRF"
grep -q '^CHECK lead-liveness ok · pane lwtest:0.0 has a running child' <<<"$out" && ok "turn age: LEAD_STALL_MIN=0 falls back to 45 (a fresh line is ok)" || bad "turn age min 0: $out"
rm -f "$T/state/lead-stall.told"; : > "$T/mail.log"; out=$(LEAD_WATCHDOG_MAIL="$T/bin/log-mail" LEAD_STALL_WINDOW=00-24 bash "$WD" --dry-run 2>&1)
{ grep -q '^DRY would report: CHECK lead-liveness warn · .*no new line for' <<<"$out" && [ ! -e "$T/state/lead-stall.told" ] && [ ! -s "$T/mail.log" ]; } \
  && ok "turn age: a dry run says the warn and writes and mails nothing" || bad "turn age dry: $out"
rm -f "$TRF"; out=$(sw); grep -q '^CHECK lead-liveness ok · pane lwtest:0.0 has a running child' <<<"$out" && ok "turn age: no transcript → ok (fails open)" || bad "turn age no transcript: $out"
alive_pane; mkdir -p "$TRD"; printf '{}\n' > "$T/tr-target"; touch -d '60 minutes ago' "$T/tr-target"; ln -s "$T/tr-target" "$TRF"; touch -h -d '60 minutes ago' "$TRF"; out=$(sw)
grep -q '^CHECK lead-liveness ok · pane lwtest:0.0 has a running child' <<<"$out" && ok "turn age: a transcript that is a symlink is not read → ok (fails open)" || bad "turn age symlink: $out"
rm -f "$TRF" "$T/tr-target"
rm -rf "$TRD"; rm -f "$T/state/lead-stall.told"; reap_stubs

# ── #266: the keys could not be sent. The relaunch is ONE tmux call (Ctrl-E Ctrl-U, the launcher's line, Enter); when
# that call fails, the watchdog says so (fail, "nothing typed"), records no relaunch and starts no claude. A `tmux` in
# front of the real one fails every send-keys and passes every other command through, so the dead pane, the record
# and the gates are all real; only the typing fails.
REALTMUX=$(command -v tmux); mkdir -p "$T/sendfail"
printf '#!/bin/bash\nfor a in "$@"; do [ "$a" = send-keys ] && { echo send-keys >> "%s/sendfail.log"; exit 1; }; done\nexec "%s" "$@"\n' "$T" "$REALTMUX" > "$T/sendfail/tmux"
chmod +x "$T/sendfail/tmux"; rm -f "$T/sendfail.log"
fresh ""; sess_file; sleep 1.2
out=$(PATH="$T/sendfail:$PATH" run)
grep -q '^CHECK lead-liveness fail · the keys could not be sent to lwtest:0.0: nothing typed' <<<"$out" && [ -s "$T/sendfail.log" ] && typed_nothing \
  && ok "#266: the relaunch's one tmux call fails → fail, \"nothing typed\", no relaunch recorded, no claude started" || bad "send-keys failure: $out (sends: $(wc -l < "$T/sendfail.log" 2>/dev/null))"
! tmux -L $LW capture-pane -p -t lwtest:0.0 | grep -q 'lead-launch' && ok "#266: …and the pane holds none of the launcher's line" || bad "send-keys failure: the pane shows the launcher: $(tmux -L $LW capture-pane -p -t lwtest:0.0 | tail -3)"

# ── DRY RUN (Flow row f5640d41, 2026-12-22): --dry-run [--as-if-down] makes every look and changes NOTHING: no directory,
# no lock opened or taken, no check line, no mail, the relaunch history as it was, no record rewritten, nothing made,
# respawned or typed. --as-if-down sets aside what it finds alive and says what it would make and type.
STATEREAL=$(cd "$T/state" && pwd -P)
drun() { LEAD_WATCHDOG_MAIL="$T/bin/log-mail" bash "$WD" "$@" 2>&1; }
dprep() { rm -f "$T/checks/lead-liveness.line" "$T/state/lead.lock"; : > "$T/mail.log"; DPANES=$(panes); }
untouched() {  # untouched <label>: nothing typed, made, written or mailed
    local why=""
    [ -e "$T/claude.args" ] && why="$why claude started;"
    [ -e "$T/state/lead-watchdog.relaunches" ] && why="$why history written;"
    [ -s "$T/mail.log" ] && why="$why mail sent ($(head -c 120 "$T/mail.log"));"
    [ -e "$T/checks/lead-liveness.line" ] && why="$why check line written;"
    [ -e "$T/state/lead.lock" ] && why="$why lock file made;"
    [ "$(panes)" = "$DPANES" ] || why="$why panes changed ($DPANES -> $(panes));"
    tmux -L $LW capture-pane -p -t lwtest:0.0 2>/dev/null | grep -q 'lead-launch' && why="$why the launcher's line is in the pane;"
    [ -z "$why" ] && ok "dry run: $1: nothing typed, made, written or mailed" || bad "dry run: $1:$why"
}
out=$(drun --as-if-down); rc=$?
[ "$rc" = 2 ] && grep -q 'only for --dry-run' <<<"$out" && ok "dry run: --as-if-down without --dry-run is refused (exit 2)" || bad "as-if-down alone: rc=$rc $out"
out=$(drun --dry-run --bogus); rc=$?
[ "$rc" = 2 ] && grep -q 'usage:' <<<"$out" && ok "dry run: an unknown argument is refused (exit 2)" || bad "unknown arg: rc=$rc $out"
: > "$T/mail.log"; out=$(LEAD_WATCHDOG_STATE="$T/nostate" CHECKS_DIR="$T/nochecks" drun --dry-run)
{ [ ! -e "$T/nostate" ] && [ ! -e "$T/nochecks" ] && [ ! -s "$T/mail.log" ] && grep -q '^DRY would report: CHECK lead-liveness fail · no valid lead.session (there is no lead.session)' <<<"$out" \
  && grep -q '^DRY would mail sen: no valid lead.session' <<<"$out" && ! grep -qv '^DRY ' <<<"$out"; } \
  && ok "dry run: no state dir: none is made, the fail and the mail are only said, every line starts with DRY" || bad "dry no state: $(ls -d "$T/nostate" "$T/nochecks" 2>&1) $out"

fresh ""; sess_file; live "sleep 25"; KID=$(pane_kids); dprep
out=$(drun --dry-run)
grep -q '^DRY would report: CHECK lead-liveness ok · pane lwtest:0.0 has a running child' <<<"$out" && ! grep -q 'verdict' <<<"$out" \
  && ok "dry run: a live lead → what the tick would report (ok), no plan" || bad "dry alive: $out"
untouched "lead alive"
dprep; printf 'keep\n' > "$T/state/lead.lock"
out=$(drun --dry-run --as-if-down)
grep -q "^DRY gate before anything is made: alive now, set aside as if down: pane lwtest:0.0 has a running child (pid ${KID% })" <<<"$out" \
  && ok "dry run, as if down: the gate makes its looks and SHOWS what it set aside" || bad "dry asif gate: $out"
grep -q '^DRY step 4: would make session lwtest: tmux new-session -d -s lwtest -x 200 -y 50 -c '"$CWDR" <<<"$out" \
  && grep -q "^DRY step 6: would send ONE tmux call to the pane: C-e C-u, then the line: bash .*/scripts/lead-launch.sh $STATEREAL, then Enter" <<<"$out" \
  && grep -q "^DRY verdict: would relaunch ${S8} into lwtest:0.0 (made: session); nothing was done" <<<"$out" \
  && ok "dry run, as if down: the session it would make in the recorded directory, the one line it would type, the verdict" || bad "dry asif plan: $out"
grep -q "^DRY record: session ${S8} pane lwtest:0.0 cwd $CWDR scope lead-lwtest$$.scope; no launch= line" <<<"$out" && ok "dry run: the record is shown as read" || bad "dry record line: $out"
[ "$(cat "$T/state/lead.lock")" = keep ] && rm -f "$T/state/lead.lock" && ok "dry run: an existing lead.lock is not opened for writing (its content is as it was)" || bad "lock truncated: '$(cat "$T/state/lead.lock" 2>&1)'"
[ "$(pane_kids)" = "$KID" ] && ok "dry run, as if down: the live lead's process is still the same one" || bad "dry asif: pane child $KID -> $(pane_kids)"
untouched "as if down, lead alive"

fresh ""; sess_file; sleep 1.2; dprep
out=$(drun --dry-run)
grep -q '^DRY steps 4-5: pane lwtest:0.0 is there, childless, at a prompt: nothing to make' <<<"$out" \
  && grep -q "^DRY verdict: would relaunch ${S8} into lwtest:0.0; nothing was done" <<<"$out" \
  && grep -q '^DRY relaunches in the last hour: 0 of 3' <<<"$out" && ok "dry run: the lead dead at a prompt → would relaunch, nothing to make" || bad "dry dead: $out"
sleep 2; untouched "lead dead at a prompt"

fresh ""; tmux -L $LW new-session -d -s lwother "bash --norc --noprofile"; tmux -L $LW kill-session -t =lwtest; sess_file; dprep
out=$(drun --dry-run)
grep -q '^DRY step 4: would make session lwtest: .*(the tmux server is up)' <<<"$out" && ! tmux -L $LW has-session -t =lwtest 2>/dev/null \
  && ok "dry run: the session is gone → says it would make it, and does not" || bad "dry no session: $out $(panes)"
untouched "session gone"

fresh ""; sess_file; sleep 1.2; dprep; n=$(date +%s)
printf '%s\n' "$((n - 7200))" "$((n - 60))" "$((n - 50))" "$((n - 40))" > "$T/state/lead-watchdog.relaunches"; H=$(sha256sum < "$T/state/lead-watchdog.relaunches")
out=$(drun --dry-run)
grep -q '^DRY relaunches in the last hour: 3 of 3' <<<"$out" && grep -q '^DRY would report: CHECK lead-liveness fail · .*3 relaunches already in the last hour' <<<"$out" \
  && [ "$(sha256sum < "$T/state/lead-watchdog.relaunches")" = "$H" ] && ok "dry run: the hour's budget is counted, and the history is not rewritten (its old line stays)" || bad "dry budget: $out"
rm -f "$T/state/lead-watchdog.relaunches"

fresh ""; sess_file; sleep 1.2; dprep; ( flock -x 8; sleep 6 ) 8>"$T/state/lead.lock" & lholder=$!; sleep 0.5
out=$(drun --dry-run)
! grep -q 'lock is held' <<<"$out" && grep -q '^DRY lock: .* not opened and not taken' <<<"$out" && grep -q '^DRY verdict: would relaunch' <<<"$out" \
  && ok "dry run: a held lead lock is not waited on or taken (the dry run looks on)" || bad "dry held lock: $out"
kill "$lholder" 2>/dev/null; wait "$lholder" 2>/dev/null; rm -f "$T/state/lead.lock"

fresh ""; sess_file; : > "$T/state/lead-watchdog.off"; dprep
out=$(drun --dry-run)
grep -q '^DRY would report: CHECK lead-liveness warn · watchdog off' <<<"$out" && [ -e "$T/state/lead-watchdog.off" ] && ok "dry run: the kill switch is reported, and left in place" || bad "dry off: $out"
rm -f "$T/state/lead-watchdog.off"

rm -rf "$T/sessions"; fresh ""; live "claude"; K=$(pane_kids); K=${K% }; sfile "$K" interactive "$LIVE" "$CWDR"; stale; dprep; rm -f "$T/claude.args"
out=$(LEAD_CLAUDE_SESSIONS="$T/sessions" DREAMTEAM_LEAD_PANE=lwtest:0.0 drun --dry-run)   # the reconcile group unset both
grep -q "^DRY would rewrite lead.session: it said session ${OTHER:0:8} in lwtest:0.0, directory $CWDR; the live lead is aaaaaaaa in lwtest:0.0, directory $CWDR (not written)" <<<"$out" \
  && [ "$(cat "$T/state/lead.session")" = "$STALE" ] && ok "dry run: a stale record is shown with what it would become, and not rewritten" || bad "dry reconcile: $out $(cat "$T/state/lead.session")"
untouched "stale record"
# xreview r1 on PR 588: the rest of the dry run decides from the record as it would have been rewritten (held in memory)
grep -q "^DRY record: session aaaaaaaa pane lwtest:0.0 cwd $CWDR .*launch=bash .* (as the rewrite would write it)" <<<"$out" && ! grep -q 'relaunch by hand' <<<"$out" \
  && ok "dry run: after a would-rewrite, the rest of the run reads the rewritten record, not the stale file" || bad "dry reconcile carry: $out"
rm -rf "$T/sessions"; fresh ""; live "claude"; K=$(pane_kids); K=${K% }; sfile "$K" interactive "$LIVE" "$CWDR"; printf 'garbage\n' > "$T/state/lead.session"; dprep; rm -f "$T/claude.args"
out=$(LEAD_CLAUDE_SESSIONS="$T/sessions" DREAMTEAM_LEAD_PANE=lwtest:0.0 drun --dry-run)
grep -q "^DRY would rewrite lead.session: " <<<"$out" && grep -q "^DRY record: session aaaaaaaa" <<<"$out" && ! grep -q 'no valid lead.session' <<<"$out" && [ "$(cat "$T/state/lead.session")" = garbage ] \
  && ok "dry run: a corrupt record with a live lead is shown repaired and the run goes on from it (the file stays as it was)" || bad "dry corrupt: $out"
untouched "corrupt record"
# xreview r2 on PR 588 #4: a FIFO where the record should be does not hang a dry run either (the rewrite is held in memory)
rm -rf "$T/sessions"; fresh ""; live "claude"; K=$(pane_kids); K=${K% }; sfile "$K" interactive "$LIVE" "$CWDR"; rm -f "$T/state/lead.session"; mkfifo "$T/state/lead.session"; dprep; rm -f "$T/claude.args"
t0=$(date +%s); out=$(LEAD_CLAUDE_SESSIONS="$T/sessions" DREAMTEAM_LEAD_PANE=lwtest:0.0 timeout 30 env LEAD_WATCHDOG_MAIL="$T/bin/log-mail" bash "$WD" --dry-run 2>&1); t1=$(date +%s)
{ [ "$((t1 - t0))" -le 15 ] && [ -p "$T/state/lead.session" ] && grep -q "^DRY record: session aaaaaaaa" <<<"$out"; } \
  && ok "dry run: a FIFO where the record should be does not hang it; the record is shown as rebuilt and the FIFO is left" || bad "dry FIFO: $((t1 - t0)) s, $out"
untouched "FIFO record"
rm -f "$T/state/lead.session"
# xreview r1 on PR 588: a dry run never runs the test seam (it can write and start)
fresh ""; sess_file; dprep; rm -f "$T/hook.count"; echo 1 > "$T/hook.at"
out=$(LEAD_WATCHDOG_TEST_HOOK="$T/bin/hook" drun --dry-run --as-if-down)
[ ! -e "$T/hook.count" ] && grep -q '^DRY verdict: would relaunch' <<<"$out" && ok "dry run: the test hook is never run (nothing it would count or start)" || bad "dry hook: count=$(cat "$T/hook.count" 2>&1) $out"
untouched "dry hook"; rm -f "$T/hook.at"
# 13. lead-launch.sh --fresh (Flow row d3158a29): a NEW session id (`claude --session-id <uuid>`, never --resume), the same
#     scope, model and flags, a brief that says to read the HANDOFF first. lead.session is NOT written by the launcher: the
#     new session's own SessionStart hook (lead-session-write.sh) records the new id, and the watchdog then resumes THAT id.
laf() { ( cd "$T" && timeout 10 bash "$LA" --fresh "$@" ) 2>&1; }
UUIDRE='[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}'
newid() { grep -oE -- "--session-id $UUIDRE" "$T/claude.args" 2>/dev/null | awk '{print $2}'; }
fresh ""; sess_file; sleep 0.5; out=$(laf); rc=$?
NEWID=$(newid)
{ [ -n "$NEWID" ] && [ "$NEWID" != "$SID" ] && ! grep -q -- '--resume' "$T/claude.args" && ! grep -q "$SID" "$T/claude.args"; } \
  && ok "--fresh: the lead starts on a NEW session id (--session-id <uuid>), no --resume, the old id is not reused" || bad "fresh start: rc=$rc $out / $(cat "$T/claude.args" 2>&1)"
grep -q -- "--session-id $NEWID --permission-mode bypassPermissions --model claude-mythos-5-1 " "$T/claude.args" \
  && grep -q -- "^--unit=lead-lwtest$$ -p ManagedOOMPreference=avoid claude --session-id $NEWID " "$T/scope-run.log" \
  && ok "--fresh: the same scope unit, oomd preference, permission mode and model logic as the resume form" || bad "fresh flags: $(cat "$T/claude.args" "$T/scope-run.log" 2>&1)"
[ "$(cat "$T/claude.argc" 2>/dev/null)" = 7 ] && case "$(cat "$T/claude.last" 2>/dev/null)" in "started fresh by lead-launch at "[0-9][0-9][0-9][0-9]-*"HANDOFF"*) true ;; *) false ;; esac \
  && ok "--fresh: ONE brief argument, built from the clock, telling the lead to read its HANDOFF at start" || bad "fresh brief: argc=$(cat "$T/claude.argc" 2>&1) last=$(cat "$T/claude.last" 2>&1)"
[ "$(cat "$T/claude.cwd" 2>/dev/null)" = "$CWDR" ] && [ "$(cat "$T/claude.mailfrom" 2>/dev/null)" = sen ] \
  && ok "--fresh: still in the recorded directory with AGENT_MAIL_FROM=sen" || bad "fresh cwd/mail: $(cat "$T/claude.cwd" "$T/claude.mailfrom" 2>&1)"
grep -qx "session=$SID" "$T/state/lead.session" \
  && ok "--fresh: the launcher itself leaves lead.session alone (the hook is the writer)" || bad "launcher wrote lead.session: $(cat "$T/state/lead.session")"
# the new session's SessionStart hook records the NEW id; the old one is gone from the record
fresh ""; sess_file; pane_id=$(tmux -L $LW display -p -t lwtest:0.0 '#{pane_id}'); mkdir -p "$T/home"
hook "$T/home" "$NEWID" lwtest
{ grep -qx "session=$NEWID" "$T/state/lead.session" && ! grep -q "$SID" "$T/state/lead.session"; } \
  && ok "--fresh: after the new session's start hook, lead.session names the NEW id and not the old one" || bad "record after fresh: $(cat "$T/state/lead.session" 2>&1)"
# and the watchdog, the lead being dead again, resumes the NEW id
sleep 1.2; out=$(run)
{ grep -q -- "--resume $NEWID --permission-mode bypassPermissions" "$T/claude.args" && ! grep -q "$SID" "$T/claude.args"; } \
  && ok "the watchdog after a fresh start resumes the NEW id, never the old one" || bad "watchdog after fresh: $out / $(cat "$T/claude.args" 2>&1)"
# two fresh starts never share an id
reset; sess_file; laf >/dev/null; ID1=$(newid); reap_stubs; rm -f "$T/claude.args"; laf >/dev/null; ID2=$(newid)
{ [ -n "$ID1" ] && [ -n "$ID2" ] && [ "$ID1" != "$ID2" ]; } && ok "--fresh: each start draws its own id" || bad "ids: '$ID1' '$ID2'"
# a live old lead still refuses a fresh start (the same last check, under the same lock)
reap_stubs; reset; sess_file; elsewhere; out=$(laf); rc=$?
{ [ "$rc" = 4 ] && [ ! -e "$T/claude.args" ]; } && ok "--fresh with the old lead alive → exit 4, nothing started" || bad "fresh over a live lead: rc=$rc $out"
reap_stubs; reset; sess_file; out=$(( cd "$T" && timeout 10 bash "$LA" --bogus ) 2>&1); rc=$?
{ [ "$rc" = 3 ] && [ ! -e "$T/claude.args" ]; } && ok "an unknown option → exit 3, nothing started" || bad "unknown option: rc=$rc $out"
# NEGATIVE CONTROL: the plain form is still the resume of the recorded id
reap_stubs; reset; sess_file; out=$(la)
{ resumed && ! grep -q -- '--session-id' "$T/claude.args" && grep -q "relaunched by lead-watchdog at" "$T/claude.last"; } \
  && ok "control: without --fresh the launcher still resumes the recorded id with the relaunch brief" || bad "plain form changed: $(cat "$T/claude.args" 2>&1)"
reap_stubs
echo "lead-watchdog: $pass ok, $fail failed"; [ "$fail" = 0 ]
