#!/usr/bin/env bash
# dreamteam tests — scripts/lane-type.sh --exit (Sen 2026-12-22 06:4x; TOOLING-FRICTION 2026-12-22 06:36: an /exit
# answered 2 at the "Background work is running" dialog re-homed the conversation into a resumed background session).
# A PRIVATE tmux server (-L per run) and a stub `claude` (comm claude) that writes its own sessions file, and on /exit
# shows the dialog captured from Claude Code 2.1.355 (tests/fixtures/exit-dialog-pane.txt) and reads one key. The red
# case is the 06:35 duplicate: answer 2 leaves a process that carries the session id. The session id is unique per run.
set -uo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
LT="${LANE_TYPE_UNDER_TEST:-$ROOT/scripts/lane-type.sh}"
T=$(mktemp -d "${TMPDIR:-/var/tmp}/lt-exit.XXXXXX")
export HOME="$T/home" XDG_CONFIG_HOME="$T/home/.config"; mkdir -p "$XDG_CONFIG_HOME" "$T/bin" "$T/sessions" "$T/out" "$T/proj"
SK="ltexit-$$"
S8=$(printf "%08x" $(( ($$ * 65537 + RANDOM * 32768 + RANDOM) & 0xffffffff ))); SID=${S8}-aaaa-bbbb-cccc-dddddddddddd
reap() {  # end this run's stubs and holders: by recorded pid, and any process whose command line carries this run's id
  local p; for p in $(cat "$T"/out/*.pid 2>/dev/null); do kill -9 "$p" 2>/dev/null; done
  python3 -I - "$SID" "$T" <<'PY' 2>/dev/null || true
import os, signal, sys
for n in os.listdir("/proc"):
    if not n.isdigit() or int(n) == os.getpid(): continue
    try: fd = os.pidfd_open(int(n))
    except OSError: continue
    try:
        c = open(f"/proc/{n}/cmdline", "rb").read()
        if sys.argv[1].encode() in c or (sys.argv[2] + "/bin/claude").encode() in c:
            signal.pidfd_send_signal(fd, signal.SIGKILL)
    except OSError: pass
    finally: os.close(fd)
PY
}
trap 'tmux -L $SK kill-server 2>/dev/null; reap; rm -rf "$T"' EXIT
export LANE_TYPE_LOG="$T/lane-type.log"   # never the real use log (row a842ef11)
cp "$ROOT/tests/fixtures/exit-dialog-pane.txt" "$T/dialog.txt"; printf "%s" "$SID" > "$T/sid"; mkfifo "$T/fifo"
sed 's/1\. Exit and stop tasks/1. Move to background and exit/' "$T/dialog.txt" > "$T/dialog-unknown.txt"
cat > "$T/bin/claude" <<'EOF'
#!/bin/bash
# stand-in for Claude Code's /exit. STUB: plain (exit at once) | bg (dialog, key) | unknown (other option 1) | ignore | nosess | fdhold
STUB_SID=$(cat "$STUB_SIDFILE"); st=$(cat /proc/$$/stat); st=${st##*) }; set -- $st; pst=${20}
[ "$STUB" = stale ] && pst=$((pst + 1))                 # a file left by another process: its procStart is not ours
[ "$STUB" = nosess ] || printf '{"pid":%s,"sessionId":"%s","cwd":"%s","kind":"interactive","entrypoint":"cli","procStart":"%s"}\n' $$ "$STUB_SID" "$PWD" "$pst" > "$STUB_SESS/$$.json"
echo $$ > "$STUB_OUT/claude.pid"
if [ "$STUB" = dialogup ]; then cat "$STUB_DIALOG_UNKNOWN"     # a dialog already up, no input box
else printf '%s\n' '────────────────────' '❯ ' '────────────────────'; fi   # an empty input box, as pane_plain.py reads one
while IFS= read -r line; do
  echo "$line" >> "$STUB_OUT/lines"
  [ "$line" = /exit ] || continue
  case "$STUB" in
    ignore) continue ;;
    plain|nosess|stale) exit 0 ;;
    fdhold) TP="$STUB_PROJ/$STUB_SID.jsonl" setsid bash -c 'echo $$ > "$STUB_OUT/holder.pid"; exec 3>>"$TP"; exec sleep 30' </dev/null >/dev/null 2>&1 & sleep 0.3; exit 0 ;;
    ndleft) setsid python3 -I -c 'import ctypes, os, sys, time; ctypes.CDLL(None).prctl(4, 0, 0, 0, 0); open(sys.argv[1], "w").write(str(os.getpid())); time.sleep(30)' "$STUB_OUT/nd.pid" </dev/null >/dev/null 2>&1 & sleep 0.5; exit 0 ;;
    fdholddel) TP="$STUB_PROJ/$STUB_SID.jsonl" setsid bash -c 'echo $$ > "$STUB_OUT/holder.pid"; exec 3>>"$TP"; rm -f "$TP"; exec sleep 30' </dev/null >/dev/null 2>&1 & sleep 0.3; exit 0 ;;
    twodlg) cat "$STUB_DIALOG"; printf '%s\n' ' Something else' '' ' ❯ 1. Yes' '   2. No' '' ' enter to confirm · esc to cancel'
            IFS= read -rsn1 k; echo "$k" > "$STUB_OUT/answer"; continue ;;
  esac
  [ "$STUB" = unknown ] && cat "$STUB_DIALOG_UNKNOWN" || cat "$STUB_DIALOG"
  IFS= read -rsn1 k; echo "$k" > "$STUB_OUT/answer"
  case "$k" in
    1) exit 0 ;;
    2) setsid bash -c 'echo $$ > "$STUB_OUT/dup.pid"; exec -a "claude --resume '"$STUB_SID"' (background)" sleep 30' </dev/null >/dev/null 2>&1 & sleep 0.3; exit 0 ;;
  esac
done
EOF
chmod +x "$T/bin/claude"
cat > "$T/bin/otherpty" <<'EOF'
import fcntl, os, sys, termios
os.setsid()                                  # a new session, then a new terminal as its controlling one
m, s = os.openpty()
fcntl.ioctl(s, termios.TIOCSCTTY, 0)
os.tcsetpgrp(s, os.getpgrp())                # foreground on THAT terminal
os.set_inheritable(m, True)
for fd in (0, 1, 2):
    os.dup2(s, fd)
os.execvp(sys.argv[1], sys.argv[1:])         # the same pid becomes the stub claude
EOF
export LANE_TYPE_SESSIONS="$T/sessions" DREAMTEAM_TMUX_SOCKET=$SK LANE_TYPE_PAUSE=0.3 LANE_TYPE_STEP=0.2 LANE_TYPE_EXIT_WAIT=5 LANE_TYPE_EXIT_SETTLE=0.5
PASS=0; FAIL=0
ok()  { PASS=$((PASS+1)); echo "PASS: $1"; }
bad() { FAIL=$((FAIL+1)); echo "FAIL: $1"; }
start() {  # start <mode> [shell]: a fresh session `lane` whose pane runs the stub claude (or a plain shell)
  tmux -L $SK kill-server 2>/dev/null; reap; rm -f "$T"/out/* "$T"/sessions/*; sleep 0.3
  local cmd="env STUB=$1 STUB_SIDFILE=$T/sid STUB_SESS=$T/sessions STUB_OUT=$T/out STUB_PROJ=$T/proj STUB_DIALOG=$T/dialog.txt STUB_DIALOG_UNKNOWN=$T/dialog-unknown.txt $T/bin/claude"
  [ "${2:-}" = shell ] && cmd="bash --norc --noprofile"
  # a Claude started as a background job (its own process group) under a shell that owns the pane's input
  [ "${2:-}" = bgjob ] && cmd="bash --norc --noprofile -c 'set -m; $cmd <>$T/fifo >/dev/null 2>&1 & exec bash --norc --noprofile'"
  # a Claude that made itself a session on a NEW terminal, foreground there, as the shell's direct child (xreview r2 #3)
  [ "${2:-}" = otherpty ] && cmd="bash --norc --noprofile -c 'python3 -I $T/bin/otherpty $cmd; exec bash --norc --noprofile'"
  tmux -L $SK new-session -d -s lane -x 160 -y 40 "$cmd"
  local i; for i in $(seq 1 25); do { [ "${2:-}" = shell ] || [ -s "$T/out/claude.pid" ]; } && break; sleep 0.2; done; sleep 0.3
}
run() { bash "$LT" --exit lane > "$T/stdout" 2> "$T/stderr"; echo $? > "$T/rc"; }
rc() { cat "$T/rc"; }
alive() { [ -s "$T/out/$1.pid" ] && kill -0 "$(cat "$T/out/$1.pid")" 2>/dev/null; }

start plain; run
[ "$(rc)" = 0 ] && grep -q "exited: session $S8 ended (pid $(cat "$T/out/claude.pid")); no process carries its id" "$T/stdout" && ! alive claude \
  && ok "no background work: /exit ends the Claude, and nothing carries its session" || bad "plain: rc=$(rc) $(cat "$T/stdout" "$T/stderr")"
[ "$(tail -n 1 "$LANE_TYPE_LOG" | cut -f4)" = exit ] && [ "$(tail -n 1 "$LANE_TYPE_LOG" | cut -f5)" = 0 ] \
  && ok "--exit logs op exit (Oracle dreamteam#745 r1 L2, D12)" || bad "--exit use log: $(tail -n 1 "$LANE_TYPE_LOG" 2>&1)"
start bg; run
[ "$(rc)" = 0 ] && [ "$(cat "$T/out/answer" 2>/dev/null)" = 1 ] && grep -q 'the exit dialog answered 1 (Exit and stop tasks); no process carries' "$T/stdout" \
  && ok "the background-work dialog (captured from 2.1.355) is answered 1, once; the end is proven" || bad "bg: rc=$(rc) answer=$(cat "$T/out/answer" 2>&1) $(cat "$T/stdout" "$T/stderr")"
[ "$(grep -c '^/exit$' "$T/out/lines")" = 1 ] && ok "…/exit is typed once" || bad "bg lines: $(cat "$T/out/lines")"
# THE RED CASE (06:35): answer 2 leaves a resumed session behind; lane-type must say NOT clean, naming it
start bg; tmux -L $SK send-keys -t lane -l "/exit"; sleep 0.3; tmux -L $SK send-keys -t lane Enter; sleep 1; tmux -L $SK send-keys -t lane 2; sleep 1
start2_dup=$(cat "$T/out/dup.pid" 2>/dev/null)
[ -n "$start2_dup" ] && kill -0 "$start2_dup" 2>/dev/null && ok "control: answer 2 leaves a process that carries the session id (the 06:35 duplicate)" || bad "control dup: none"
# now the same world, driven by lane-type, with a duplicate already carrying the id: never "exited" clean
cp "$T/out/dup.pid" "$T/dup0.pid" 2>/dev/null; start bg; echo "$(cat "$T/dup0.pid" 2>/dev/null)" > "$T/out/dup0.pid"
setsid bash -c 'echo $$ > "'"$T"'/out/dup1.pid"; exec -a "claude --resume '"$SID"' (background)" sleep 30' </dev/null >/dev/null 2>&1 & disown; sleep 0.5
run
[ "$(rc)" = 3 ] && grep -q "ended but NOT clean: session $S8: .*pid $(cat "$T/out/dup1.pid") (sleep, parent [0-9?]* [^,]*, 0 children) carries its id in its command line" "$T/stderr" \
  && ! grep -q "pid $(cat "$T/out/dup1.pid") ([^)]*) carries its id in its command line: infrastructure" "$T/stderr" \
  && ok "RED: a process still carries the session after the exit: exit 3, NOT clean, named with comm, parent and children" || bad "dup: rc=$(rc) $(cat "$T/stdout" "$T/stderr")"
start fdhold; run
[ "$(rc)" = 3 ] && grep -q "pid $(cat "$T/out/holder.pid" 2>/dev/null) (sleep, parent [^)]*) holds its transcript open" "$T/stderr" && ! grep -q 'a leftover Claude' "$T/stderr" \
  && ok "a process that only holds <sid>.jsonl open (no id in its command line) is a holder too, named by comm" || bad "fdhold: rc=$(rc) $(cat "$T/stderr")"
# Sen 2026-12-22 08:0x (friction 03fe151): an argv match named familiar's tmux SERVER (it keeps the argv of the first
# `new-session … claude --resume <sid>` it forked); killing it ended every lane. A command line is a clue, never the proof.
infra() {  # infra <comm> <extra kids>: a process renamed <comm> whose command line carries the id, with <extra kids>+1 children
  setsid bash -c 'printf "%s" "$1" > /proc/$$/comm; echo $$ > "$2/out/infra.pid"; for i in $(seq 1 "$3"); do sleep 30 & echo $! >> "$2/out/kids.pid"; done; sleep 30 & echo $! >> "$2/out/kids.pid"; wait' \
    "tmux new-session -d -s lane claude --resume $SID" "$1" "$T" "$2" </dev/null >/dev/null 2>&1 & disown; sleep 0.5; }
start plain; infra "tmux: server" 0; ip=$(cat "$T/out/infra.pid" 2>/dev/null); run
[ "$(rc)" = 3 ] && grep -q "pid $ip (tmux: server, parent [^)]*, 1 children) carries its id in its command line: infrastructure, not a leftover" "$T/stderr" && kill -0 "$ip" 2>/dev/null \
  && ok "RED (08:00): a tmux-server-shaped process carrying the id is named infrastructure, not a leftover: exit 3, and it still runs" || bad "infra tmux: rc=$(rc) $(cat "$T/stderr")"
start plain; infra "keeper" 1; ip=$(cat "$T/out/infra.pid" 2>/dev/null); run
[ "$(rc)" = 3 ] && grep -q "pid $ip (keeper, parent [^)]*, 2 children) carries its id in its command line: infrastructure, not a leftover" "$T/stderr" && kill -0 "$ip" 2>/dev/null \
  && ok "a process carrying the id with more than one child is infrastructure too: exit 3, it still runs" || bad "infra kids: rc=$(rc) $(cat "$T/stderr")"
# The stand-in is a shell that renames itself claude (as infra() does), never a copy of sleep: where sleep is a multi-call
# binary (rust-coreutils, Ubuntu 26.04) a copy named claude says "unknown program 'claude'" and exits at once, so there
# was no leftover and the case read rc=0 (Flow bd8fd5bc). Its sleep starts BEFORE the transcript is opened, so the
# stand-in is the only holder; the control below proves it runs as claude before lane-type is judged.
start plain; TP="$T/proj/$SID.jsonl" setsid bash -c 'printf claude > /proc/$$/comm; echo $$ > "$1/out/lc.pid"; sleep 30 & echo $! >> "$1/out/kids.pid"; exec 3>>"$TP"; wait' x "$T" </dev/null >/dev/null 2>&1 & disown; sleep 0.5
lc=$(cat "$T/out/lc.pid" 2>/dev/null)
[ -n "$lc" ] && [ "$(cat "/proc/$lc/comm" 2>/dev/null)" = claude ] && ok "control: the leftover stand-in is running, its comm claude" || bad "control: the leftover stand-in is not running as claude (pid ${lc:-none})"
run
[ "$(rc)" = 3 ] && grep -q "pid $(cat "$T/out/lc.pid" 2>/dev/null) (claude, parent [^)]*) holds its transcript open: a leftover Claude" "$T/stderr" \
  && ok "a process whose comm is Claude's and holds the transcript open is a leftover Claude" || bad "leftover claude: rc=$(rc) $(cat "$T/stderr")"
start unknown; run
[ "$(rc)" = 3 ] && grep -q 'an exit dialog this script does not know' "$T/stderr" && [ ! -e "$T/out/answer" ] && alive claude \
  && ok "a dialog of that title with another option 1 is never answered: exit 3, the Claude still runs" || bad "unknown: rc=$(rc) answer=$(cat "$T/out/answer" 2>&1) $(cat "$T/stderr")"
start ignore; run
[ "$(rc)" = 3 ] && grep -q 'still runs after 5 s: NOT exited' "$T/stderr" && alive claude && ok "a Claude that does not end: exit 3, NOT exited" || bad "ignore: rc=$(rc) $(cat "$T/stderr")"
start nosess; run
[ "$(rc)" = 3 ] && grep -q 'has no session id of its own' "$T/stderr" && [ ! -e "$T/out/lines" ] && alive claude \
  && ok "no sessions file: nothing typed (the end could not be proven)" || bad "nosess: rc=$(rc) lines=$(cat "$T/out/lines" 2>&1) $(cat "$T/stderr")"
start stale; run
[ "$(rc)" = 3 ] && grep -q 'has no session id of its own' "$T/stderr" && [ ! -e "$T/out/lines" ] && alive claude \
  && ok "a sessions file whose procStart is not the process's own: nothing typed" || bad "stale: rc=$(rc) lines=$(cat "$T/out/lines" 2>&1) $(cat "$T/stderr")"
start plain shell; run
sleep 0.3; [ "$(rc)" = 3 ] && grep -q 'no Claude in the pane: nothing typed' "$T/stderr" && ! tmux -L $SK capture-pane -p -t lane | grep -q '/exit' && ok "no Claude in the pane: nothing typed" || bad "shell: rc=$(rc) $(cat "$T/stderr")"
# xreview r1 on PR 588: the screen before any key, the active dialog as one block, the foreground, a deleted transcript,
# and a process whose open files cannot be read
start dialogup; run
[ "$(rc)" = 3 ] && grep -q 'no input box on the pane' "$T/stderr" && [ ! -e "$T/out/lines" ] && alive claude \
  && ok "a dialog already up before any key: nothing typed (no /exit, no Enter into it)" || bad "dialogup: rc=$(rc) lines=$(cat "$T/out/lines" 2>&1) $(cat "$T/stderr")"
start twodlg; run
[ "$(rc)" = 3 ] && grep -q 'an exit dialog this script does not know' "$T/stderr" && [ ! -e "$T/out/answer" ] && alive claude \
  && ok "a known dialog left above an unknown one does not lend it its option 1: nothing answered" || bad "twodlg: rc=$(rc) answer=$(cat "$T/out/answer" 2>&1) $(cat "$T/stderr")"
start plain bgjob; run
[ "$(rc)" = 3 ] && grep -q 'does not own the pane' "$T/stderr" && ! tmux -L $SK capture-pane -p -t lane | grep -q '/exit' && alive claude \
  && ok "a Claude that is a background job (not the pane's foreground group): nothing typed" || bad "bgjob: rc=$(rc) $(cat "$T/stderr")"
start fdholddel; run
[ "$(rc)" = 3 ] && grep -q "pid $(cat "$T/out/holder.pid" 2>/dev/null) (sleep, parent [^)]*) holds its transcript open" "$T/stderr" \
  && ok "a process holding a DELETED transcript is still a holder" || bad "fdholddel: rc=$(rc) $(cat "$T/stderr")"
# a leftover the Claude itself starts on /exit (so in its cgroup: tmux gives each pane its own scope, and a process this
# test starts directly is outside it), non-dumpable
start ndleft; run
[ "$(rc)" = 3 ] && grep -q "pid $(cat "$T/out/nd.pid" 2>/dev/null) (python3, parent [^)]*) its open files cannot be read (not proven either way)" "$T/stderr" \
  && ok "a leftover of the Claude, younger, whose open files cannot be read: NOT proven clean (exit 3)" || bad "unread: rc=$(rc) $(cat "$T/stderr")"
# Flow 5adf9561 (full runs of 12-22, PRs 562 and 598): an ssh login of the same user during the settle is an sshd session,
# non-dumpable, younger than the Claude, in its own logind scope: it made every such exit "NOT clean". A leftover of the
# Claude is its descendant, so it is in the Claude's cgroup (read before /exit); an unreadable process outside it is
# named, not counted. A test cannot move a process between real cgroups, so LANE_TYPE_CGROUP_DIR/<pid> stands in for
# /proc/<pid>/cgroup of that one process (every other pid, the Claude's too, is read from /proc).
ndsshd() {  # a non-dumpable process renamed sshd, younger than the Claude; its pid in out/nd.pid
  python3 -I -c 'import ctypes, os, sys, time; open("/proc/self/comm", "w").write("sshd"); ctypes.CDLL(None).prctl(4, 0, 0, 0, 0); open(sys.argv[1], "w").write(str(os.getpid())); time.sleep(30)' "$T/out/nd.pid" </dev/null >/dev/null 2>&1 & disown; sleep 0.5; }
mkdir -p "$T/cg"
start plain; ndsshd; nd=$(cat "$T/out/nd.pid" 2>/dev/null); rm -f "$T"/cg/*
[ -n "$nd" ] && ! ls "/proc/$nd/fd" >/dev/null 2>&1 && ok "control: the sshd stand-in runs and its open files cannot be read" || bad "control: sshd stand-in (pid ${nd:-none}) readable or absent"
printf '0::/user.slice/user-%s.slice/session-9999.scope\n' "$(id -u)" > "$T/cg/$nd"; LANE_TYPE_CGROUP_DIR="$T/cg" run
[ "$(rc)" = 0 ] && grep -q "exited: session $S8 ended .*(not read, younger but outside the cgroup of this Claude:.* $nd(sshd)[ )]" "$T/stdout" \
  && ok "RED (5adf9561): an unreadable sshd session outside the Claude's cgroup is named, not counted: exited clean" || bad "sshd outside: rc=$(rc) $(cat "$T/stdout" "$T/stderr")"
start plain; ndsshd; nd=$(cat "$T/out/nd.pid" 2>/dev/null); rm -f "$T"/cg/*
cp "/proc/$(cat "$T/out/claude.pid")/cgroup" "$T/cg/$nd"; LANE_TYPE_CGROUP_DIR="$T/cg" run
[ "$(rc)" = 3 ] && grep -q "pid $nd (sshd, parent [^)]*) its open files cannot be read (not proven either way)" "$T/stderr" \
  && ok "control: the same process IN the Claude's cgroup still counts: NOT proven clean (exit 3)" || bad "sshd inside: rc=$(rc) $(cat "$T/stdout" "$T/stderr")"
start plain; ndsshd; nd=$(cat "$T/out/nd.pid" 2>/dev/null); rm -f "$T"/cg/*
: > "$T/cg/$nd"; LANE_TYPE_CGROUP_DIR="$T/cg" run
[ "$(rc)" = 3 ] && grep -q "pid $nd (sshd, parent [^)]*) its open files cannot be read (not proven either way)" "$T/stderr" \
  && ok "control: a process whose cgroup cannot be read still counts: NOT proven clean (exit 3)" || bad "sshd cgroup unknown: rc=$(rc) $(cat "$T/stdout" "$T/stderr")"
start plain; ndsshd; nd=$(cat "$T/out/nd.pid" 2>/dev/null); rm -f "$T"/cg/*
printf '0::/user.slice/user-%s.slice/session-9999.scope\n' "$(id -u)" > "$T/cg/$nd"; : > "$T/cg/$(cat "$T/out/claude.pid")"; LANE_TYPE_CGROUP_DIR="$T/cg" run
[ "$(rc)" = 3 ] && grep -q "pid $nd (sshd, parent [^)]*) its open files cannot be read (not proven either way)" "$T/stderr" \
  && ok "control: when the Claude's own cgroup cannot be read, every younger unreadable process counts: NOT proven clean (exit 3)" || bad "claude cgroup unknown: rc=$(rc) $(cat "$T/stdout" "$T/stderr")"
rm -f "$T"/cg/*
# xreview r2 on PR 588 #5: the dialog must be exactly the known one, not only its option 1
for v in 's/Background work is running/Background work is running now/' 's/2\. Move to background and exit/2. Keep it running and exit/' 's/3\. Stay/3. Exit and keep tasks/'; do
  sed "$v" "$T/dialog.txt" > "$T/dialog-unknown.txt"; start unknown; run
  [ "$(rc)" = 3 ] && grep -q 'an exit dialog this script does not know' "$T/stderr" && [ ! -e "$T/out/answer" ] && alive claude \
    && ok "a dialog with a changed title, option 2 or option 3 is never answered ($v)" || bad "dialog variant $v: rc=$(rc) answer=$(cat "$T/out/answer" 2>&1) $(cat "$T/stderr")"
done
sed 's/1\. Exit and stop tasks/1. Move to background and exit/' "$T/dialog.txt" > "$T/dialog-unknown.txt"
# #3: a Claude that took another terminal and is foreground THERE does not own the pane's input
start plain otherpty; run
[ "$(rc)" = 3 ] && grep -q 'does not own the pane' "$T/stderr" && ! tmux -L $SK capture-pane -p -t lane | grep -q '/exit' && alive claude \
  && ok "a Claude foreground on another terminal (not the pane's): nothing typed" || bad "otherpty: rc=$(rc) $(cat "$T/stderr")"
# #6: the sessions file is read as the watchdog reads it: no symlink, at most 64 KiB on the open descriptor
start plain; f="$T/sessions/$(cat "$T/out/claude.pid").json"; mv "$f" "$f.real"; ln -s "$f.real" "$f"; run
[ "$(rc)" = 3 ] && grep -q 'has no session id of its own' "$T/stderr" && [ ! -e "$T/out/lines" ] && alive claude \
  && ok "a sessions file that is a symlink: nothing typed" || bad "sess symlink: rc=$(rc) $(cat "$T/stderr")"
start plain; f="$T/sessions/$(cat "$T/out/claude.pid").json"; head -c 70000 /dev/zero | tr '\0' ' ' >> "$f"; run
[ "$(rc)" = 3 ] && grep -q 'has no session id of its own' "$T/stderr" && [ ! -e "$T/out/lines" ] && alive claude \
  && ok "a sessions file over 64 KiB (valid JSON once cut): nothing typed" || bad "sess size: rc=$(rc) $(cat "$T/stderr")"
# #2: the scan, on a made-up /proc: a status or a descriptor that cannot be read is a gap, never clean
eval "$(awk "/^FDSCAN='/,/^'\$/" "$LT")"
mkdir -p "$T/fp/101/fd" "$T/fp/102/fd" "$T/fp/103/fd" "$T/fp/104/fd"
for n in 101 102 103 104; do printf 'Name:\tx\nUid:\t%s\t%s\t%s\t%s\n' "$(id -u)" "$(id -u)" "$(id -u)" "$(id -u)" > "$T/fp/$n/status"; done
ln -s "/x/$SID.jsonl" "$T/fp/101/fd/3"; ln -s "/x/$SID.jsonl" "$T/fp/103/fd/3"; ln -s /x/other.jsonl "$T/fp/104/fd/3"
chmod 000 "$T/fp/102/status"; chmod 400 "$T/fp/103/fd"
scan=$(python3 -I -c "$FDSCAN" "$SID" "$T/fp"); chmod 700 "$T/fp/103/fd"; chmod 600 "$T/fp/102/status"
[ "$(sed -n 's/^held //p' <<< "$scan")" = 101 ] && [ "$(sed -n 's/^unread //p' <<< "$scan" | tr ' ' '\n' | sort | tr '\n' ' ')" = "102 103 " ] \
  && ok "FDSCAN: an unreadable status and an unreadable descriptor are unread (a gap), a clean process is clean" || bad "fdscan gaps: [$scan]"
bash "$LT" --exit > /dev/null 2>&1; [ "$?" = 22 ] && bash "$LT" --exit a b > /dev/null 2>&1; [ "$?" = 22 ] && ok "--exit takes exactly one session name (22)" || bad "--exit usage"
echo "lane-type --exit: $PASS passed, $FAIL failed"; [ "$FAIL" = 0 ]
