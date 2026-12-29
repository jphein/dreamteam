#!/usr/bin/env bash
# The rotation runbooks (docs/LANE-ROTATION.md, docs/LEAD-ROTATION.md) and their helpers (scripts/lib/rotation.sh):
# the runbooks' own rollback blocks are run as written, on a private tmux server, with sleepers standing in for the two
# Claude sessions and a sessions file for each. A record holds a tmux POSITION; a pane id moves with its process.
set -uo pipefail
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
LIB="$HERE/scripts/lib/rotation.sh"
T=$(mktemp -d "${TMPDIR:-/var/tmp}/test-rot.XXXXXX") || exit 1
S=$(mktemp -d /var/tmp/rot-sock.XXXXXX) || exit 1   # a short path: a unix socket's name is bounded
REAL_TMUX=$(command -v tmux) || { echo "FAIL: tmux is needed"; exit 1; }
trap '"$REAL_TMUX" -S "$S/s" kill-server 2>/dev/null; rm -rf "${T:?}" "${S:?}"' EXIT
pass=0; fail=0
ok()  { pass=$((pass+1)); echo "PASS: $1"; }
bad() { fail=$((fail+1)); echo "FAIL: $1"; }
chk() { if [ "$2" = "$3" ]; then ok "$1"; else bad "$1 (got '$2', want '$3')"; fi; }

unset CLAUDE_PLUGIN_ROOT DREAMTEAM_TMUX_SOCKET LEAD_TMUX_SOCKET TMUX TMUX_PANE DREAMTEAM_LEAD_PANE LEAD_LAUNCH_ENV
mkdir -p "$T/bin" "$T/home" "$T/sessions" "$T/state" "$T/work"; mkdir -m 700 "$T/reg"
cat > "$T/bin/tmux" <<EOS
#!/bin/sh
# LATE=<session>: a new window appears there just before a kill. RESPAWN=<pane>: it is respawned just before a kill.
# LINK=<session>: its first window is linked into lane-x just before a kill, after every read.
case "\$1" in if-shell | kill-pane | kill-session)
  [ -z "\${LATE:-}" ] || $REAL_TMUX -S $S/s new-window -d -t "\$LATE:" 'exec sleep 600'
  [ -z "\${RESPAWN:-}" ] || $REAL_TMUX -S $S/s respawn-pane -k -t "\$RESPAWN" 'exec sleep 600'
  [ -z "\${LINK:-}" ] || $REAL_TMUX -S $S/s link-window -d -s "\$LINK:0" -t lane-x:5 2>/dev/null ;;
esac
exec $REAL_TMUX -S $S/s -f /dev/null "\$@"
EOS
printf '#!/bin/sh\necho "$*" >> "%s/systemctl.log"\necho active\n' "$T" > "$T/bin/systemctl"; chmod +x "$T/bin/tmux" "$T/bin/systemctl"
export PATH="$T/bin:$PATH" HOME="$T/home" DREAMTEAM_CLAUDE_SESSIONS="$T/sessions" DREAMTEAM_LANE_REGISTRY="$T/reg"
export DREAMTEAM_CHECK_HOST=host-a LEAD_WATCHDOG_STATE="$T/state" DREAMTEAM_LEAD_SESSION=leadx

OLD=11111111-2222-4333-8444-555555555555; NEW=99999999-8888-4777-8666-555555555555
pane_of() { tmux display -p -t "$1" '#{pane_pid}'; }
start() {   # start <tmux session> <session id>: a sleeper as that pane's own process, and its sessions file
  tmux new-session -d -s "$1" 'exec sleep 600' || return 1
  local p; p=$(pane_of "=$1:0.0")
  printf '{"kind":"interactive","pid":%s,"sessionId":"%s","cwd":"%s","procStart":"1"}' "$p" "$2" "$T/work" > "$T/sessions/$p.json"
}
fresh() { tmux kill-server 2>/dev/null; rm -f "$T"/sessions/*.json "$T"/reg/*.lane; rm -rf "${T:?}/state/"*; sleep 0.2; }
sid_at() { bash -c ". '$LIB' && pane_sid '$1'" 2>/dev/null; }
sessions() { tmux list-sessions -F '#{session_name}' 2>/dev/null | LC_ALL=C sort | tr '\n' ' '; }
block() {   # block <doc> <section heading>: the first bash block of that section
  awk -v h="$2" '$0 == h {s=1; next} s && /^## / {exit} s && /^```bash$/ {b=1; next} b && /^```$/ {exit} b' "$1"
}

# 1 every block of either runbook that calls a helper sources it: a new session, or a new shell call, inherits nothing
for d in LANE-ROTATION LEAD-ROTATION; do
  n=$(awk '/^```bash$/ {b=1; u=0; s=0; next} b && /^```$/ {b=0; if (u && !s) m++; if (u) c++; next}
           b && /pane_sid|pane_claude|unit_of|pane_position|rotation_back|rotation_lead/ {u=1}
           b && /\. scripts\/lib\/rotation\.sh/ {s=1} END {printf "%d %d", c, m}' "$HERE/docs/$d.md")
  [ "${n% *}" -gt 0 ] && ok "$d: control: blocks that call a helper were found" || bad "$d: control: blocks that call a helper were found"
  chk "$d: every one of them sources scripts/lib/rotation.sh" "${n#* }" 0
  chk "$d: one rollback: no second way to swap back" "$(grep -c 'swap back with the same command' "$HERE/docs/$d.md")" 0
  chk "$d: the rollback section reverses through rotation_back, once" "$(block "$HERE/docs/$d.md" '## Rolling back' | grep -c rotation_back)" 1
done

# 2 the helpers: a position keeps its place, a pane id moves with its process
fresh; start lane-x "$OLD"; start lane-x-next "$NEW"
chk "pane_sid reads a pane's own process" "$(sid_at "=lane-x:0.0")" "$OLD"
oid=$(tmux display -p -t lane-x:0.0 '#{pane_id}'); tmux swap-pane -d -s lane-x-next:0.0 -t lane-x:0.0
chk "after a swap the position holds the new session" "$(sid_at lane-x:0.0)" "$NEW"
chk "after a swap the old pane id still holds the old session" "$(sid_at "$oid")" "$OLD"
back() { bash -c ". '$LIB' && rotation_back \"\$@\"" _ "$@" 2>&1; }
back lane-x:0.0 lane-x-next:0.0 "$OLD" "$NEW" >/dev/null; chk "rotation_back: rc 0 after a swap" "$?" 0
chk "rotation_back: the place holds the old session again" "$(sid_at lane-x:0.0)" "$OLD"
back lane-x:0.0 lane-x-next:0.0 "$OLD" "$NEW" >/dev/null; chk "rotation_back a second time: rc 0" "$?" 0
chk "rotation_back a second time does not swap again" "$(sid_at lane-x:0.0)" "$OLD"
back "$oid" lane-x-next:0.0 "$OLD" "$NEW" >/dev/null; chk "rotation_back refuses a pane id for the lane's place" "$?" 1
back lane-x:0.0 lane-x-next:0.0 "" "$NEW" >/dev/null; chk "rotation_back refuses an empty old id" "$?" 1
back lane-x:0.0 lane-x-next:0.0 "$NEW" "$NEW" >/dev/null; chk "rotation_back refuses one id for both" "$?" 1
back lane-x:0.0 lane-x-next:0.0 "$OLD" 22222222-2222-4222-8222-222222222222 >/dev/null
chk "rotation_back refuses a stranger in the temporary pane" "$?" 1
tmux kill-session -t =lane-x-next
back lane-x:0.0 lane-x-next:0.0 "$OLD" "$NEW" >/dev/null; chk "rotation_back: a new session already gone is fine" "$?" 0

# a swap that reports success but leaves the lane's place as it was (here the temporary pane dies) is read back
fresh; start lane-x "$NEW"; start lane-x-next "$OLD"
bash -c ". '$LIB'; rotation_tmux() { if [ \"\$1\" = swap-pane ]; then tmux kill-session -t =lane-x-next; else tmux \"\$@\"; fi; }; rotation_back lane-x:0.0 lane-x-next:0.0 $OLD $NEW" >/dev/null 2>&1
chk "rotation_back reads the panes back after its swap" "$?" 1

# 2b "no Claude there" and "cannot tell" are different answers, and only the first lets anything be retired
rc_of() { bash -c ". '$LIB' && pane_sid '$1'" >/dev/null 2>&1; echo $?; }
fresh; start lane-x "$OLD"; start lane-x-next "$NEW"
chk "pane_sid: a pane that is not there is absent" "$(rc_of lane-none:0.0)" 1
f="$T/sessions/$(pane_of "=lane-x-next:0.0").json"; cp "$f" "$T/keep.json"
rm -f "$f"; chk "pane_sid: a live pane with no sessions file is unjudged" "$(rc_of lane-x-next:0.0)" 2
back lane-x:0.0 lane-x-next:0.0 "$OLD" "$NEW" >/dev/null; chk "rotation_back refuses an unjudged temporary pane (no file)" "$?" 1
reg() { bash "$HERE/scripts/lane-registry.sh" "$@"; }
reg record lane-x --cwd "$T/work" --sid "$OLD" --pane lane-x:0.0 >/dev/null 2>&1
(cd "$HERE" && LANE=lane-x OLD=$OLD NEW=$NEW LPANE=lane-x:0.0 ACK="$T/work/rotation.ack" bash -c "$(block docs/LANE-ROTATION.md '## Rolling back')") >"$T/out" 2>&1
chk "rollback with an unidentified live session: nothing is retired" "$(sessions)" "lane-x lane-x-next "
printf 'junk' > "$f"; back lane-x:0.0 lane-x-next:0.0 "$OLD" "$NEW" >/dev/null; chk "rotation_back refuses an unjudged temporary pane (bad file)" "$?" 1
cp "$T/keep.json" "$f"
tmux respawn-pane -k -t lane-x-next:0.0 'sleep 600 & exec sleep 600'; sleep 0.3
for p in $(pane_of "=lane-x-next:0.0") $(pgrep -P "$(pane_of "=lane-x-next:0.0")"); do
  printf '{"kind":"interactive","pid":%s,"sessionId":"%s","cwd":"%s","procStart":"1"}' "$p" "$NEW" "$T/work" > "$T/sessions/$p.json"
done
chk "pane_sid: two candidates are unjudged" "$(rc_of lane-x-next:0.0)" 2
tmux kill-server 2>/dev/null; chk "pane_sid: no tmux to ask is unjudged" "$(rc_of lane-x-next:0.0)" 2
# 2c interrupted after its swap and before its read-back, then run again: no second swap
fresh; start lane-x "$NEW"; start lane-x-next "$OLD"
bash -c ". '$LIB'; rotation_tmux() { tmux \"\$@\"; local r=\$?; [ \"\$1\" != swap-pane ] || exit 9; return \$r; }; rotation_back lane-x:0.0 lane-x-next:0.0 $OLD $NEW" >/dev/null 2>&1
chk "control: interrupted after the swap" "$?" 9
back lane-x:0.0 lane-x-next:0.0 "$OLD" "$NEW" >/dev/null; chk "retried: rc 0" "$?" 0
chk "retried: the old session stays in the lane's place" "$(sid_at lane-x:0.0)" "$OLD"

# 2d retiring the temporary session kills the panes that were judged, never the session on one pane's word
second() { tmux new-window -d -t "$1:" 'exec sleep 600'; }
panes() { tmux list-panes -s -t "=$1" -F '#{window_index}.#{pane_index}' 2>/dev/null | tr '\n' ' '; }
retire() { bash -c ". '$LIB' && rotation_retire \"\$@\"" _ "$@" >"$T/out" 2>&1; }
fresh; start lane-x "$OLD"; start lane-x-next "$NEW"
retire lane-x-next "$OLD"; chk "rotation_retire refuses another session than the one expected" "$?" 1
retire lane-x-next ""; chk "rotation_retire refuses a live Claude when none is expected" "$?" 1
retire lane-x-next "$NEW"; chk "rotation_retire: the expected session alone is retired" "$?/$(sessions)" "0/lane-x "
retire lane-x-next "$NEW"; chk "rotation_retire: a session already gone is fine" "$?" 0
# a pane opened between the judgement and the kill keeps the session
fresh; start lane-x "$OLD"; start lane-x-next "$NEW"
bash -c ". '$LIB'; rotation_tmux() { case \$1 in if-shell | kill-*) tmux new-window -d -t lane-x-next: 'exec sleep 600' ;; esac; tmux \"\$@\"; }; rotation_retire lane-x-next $NEW" >"$T/out" 2>&1
chk "a pane opened during retirement survives it" "$(panes lane-x-next)" "1.0 "
for how in missing dead; do
  fresh; start lane-x "$OLD"; start lane-x-next "$NEW"; second lane-x-next
  if [ "$how" = dead ]; then tmux set-option -w -t lane-x-next:0 remain-on-exit on; kill "$(pane_of "=lane-x-next:0.0")"; sleep 0.3
  else tmux kill-pane -t lane-x-next:0.0; fi
  reg record lane-x --cwd "$T/work" --sid "$NEW" --pane lane-x:0.0 >/dev/null 2>&1
  reg record lane-x-next --cwd "$T/work" --sid "$NEW" --pane lane-x-next:0.0 >/dev/null 2>&1
  (cd "$HERE" && LANE=lane-x OLD=$OLD NEW=$NEW LPANE=lane-x:0.0 ACK="$T/work/rotation.ack" bash -c "$(block docs/LANE-ROTATION.md '## Rolling back')") >"$T/out" 2>&1
  case "$(panes lane-x-next)" in *1.0*) ok "rollback, :0.0 $how and a live second window: the window is left" ;; *) bad "rollback, :0.0 $how and a live second window: the window is left" ;; esac
  [ -e "$T/reg/lane-x-next.lane" ] && ok "rollback, :0.0 $how: the temporary record is kept" || bad "rollback, :0.0 $how: the temporary record is kept"
done
# step 7 as written: a second window stops the retirement; without it the old session goes
step() { awk -v h="**$2" 'index($0, h) == 1 {s=1} s && /^```bash$/ {b=1; next} b && /^```$/ {exit} b' "$1"; }
for extra in yes no; do
  fresh; start lane-x "$NEW"; start lane-x-next "$OLD"; [ "$extra" = no ] || second lane-x-next
  reg record lane-x --cwd "$T/work" --sid "$NEW" --pane lane-x:0.0 >/dev/null 2>&1
  reg record lane-x-next --cwd "$T/work" --sid "$NEW" --pane lane-x-next:0.0 >/dev/null 2>&1
  (cd "$HERE" && LANE=lane-x bash -c "$(step docs/LANE-ROTATION.md 7.)") >"$T/out" 2>&1
  if [ "$extra" = yes ]; then
    chk "step 7 with a second window: nothing is killed" "$(panes lane-x-next)" "0.0 1.0 "
  else
    chk "step 7: the old session is retired" "$(sessions)" "lane-x "
    [ ! -e "$T/reg/lane-x-next.lane" ] && ok "step 7: the temporary record is forgotten" || bad "step 7: the temporary record is forgotten"
  fi
done
for d in LANE-ROTATION LEAD-ROTATION; do
  chk "$d: no command block kills a whole session on one pane's word" "$(awk '/^```bash$/ {b=1; next} b && /^```$/ {b=0} b && /kill-session/ && !/Before|temporary lane/' "$HERE/docs/$d.md" | wc -l)" 0
done
# the first probe needs an id: two failed lookups are not a match
fresh; start lane-x "$OLD"; : > "$T/mbox"
(cd "$HERE" && LANE=lane-x OLD=$OLD NONCE="" ACK=/dev/null MBOX="$T/mbox" HANDOFF="$T/handoff" bash -c "$(step docs/LANE-ROTATION.md 4.)") >"$T/out" 2>&1
chk "lane probe with no new session: no success line" "$(grep -c 'runs the new id' "$T/out")" 0
(cd "$HERE" && NONCE="" bash -c "$(step docs/LEAD-ROTATION.md 4.)") >"$T/out" 2>&1
chk "lead probe with no new session: no success line" "$(grep -c 'runs the new id' "$T/out")" 0
start lane-x-next "$NEW"; reg record lane-x-next --cwd "$T/work" --sid "$NEW" --pane lane-x-next:0.0 >/dev/null 2>&1
(cd "$HERE" && LANE=lane-x OLD=$OLD NONCE="" ACK=/dev/null MBOX="$T/mbox" HANDOFF="$T/handoff" bash -c "$(step docs/LANE-ROTATION.md 4.)") >"$T/out" 2>&1
chk "control: lane probe with the new session says so" "$(grep -c 'runs the new id' "$T/out")" 1

# 2e what was judged is what is killed: each change between the judgement and the kill refuses
# hooked <session> <expected> <command>: rotation_retire, running <command> once, right after the judged Claude is read
hooked() {
  rm -f "$T/once"
  bash -c ". '$LIB'; eval \"real_\$(declare -f pane_claude)\"
    pane_claude() { local r rc; r=\$(real_pane_claude \"\$@\"); rc=\$?; if [ ! -e '$T/once' ]; then : > '$T/once'; $3; fi; [ -z \"\$r\" ] || echo \"\$r\"; return \$rc; }
    rotation_retire $1 $2" >"$T/out" 2>&1
}
sessfile() { printf '{"kind":"interactive","pid":%s,"sessionId":"%s","cwd":"%s","procStart":"1"}' "$1" "$2" "$T/work" > "$T/sessions/$1.json"; }
deadpane() { second "$1"; tmux set-option -w -t "$1:1" remain-on-exit on; kill "$(pane_of "=$1:1.0")"; sleep 0.3; }
fresh; start lane-x "$OLD"; start lane-x-next "$NEW"; deadpane lane-x-next
chk "control: the second window's pane is dead" "$(tmux display -p -t lane-x-next:1.0 '#{pane_dead}')" 1
hooked lane-x-next "$NEW" "tmux respawn-pane -t lane-x-next:1.0 'exec sleep 600'"
chk "a judged dead pane that came back: refused, nothing killed" "$?/$(panes lane-x-next)" "1/0.0 1.0 "
fresh; start lane-x "$OLD"; start lane-x-next "$NEW"
hooked lane-x-next "$NEW" "tmux respawn-pane -k -t lane-x-next:0.0 'exec sleep 600'; sleep 0.2; p=\$(tmux display -p -t lane-x-next:0.0 '#{pane_pid}'); printf '{\"kind\":\"interactive\",\"pid\":%s,\"sessionId\":\"$NEW\",\"cwd\":\"/w\",\"procStart\":\"1\"}' \$p > '$T/sessions/'\$p.json"
chk "the judged Claude replaced, same session id: refused" "$?/$(panes lane-x-next)" "1/0.0 "
fresh; start lane-x "$OLD"; start lane-x-next "$NEW"; f="$T/sessions/$(pane_of "=lane-x-next:0.0").json"
hooked lane-x-next "$NEW" "sed -i 's/$NEW/$OLD/' '$f'"
chk "the judged process runs another session by the kill: refused" "$?/$(panes lane-x-next)" "1/0.0 "
# the judged Claude is a child of the pane and its pid is taken by another process (same sessions file): only the
# start time tells. Simulated: the start time of that one pid answers differently after the judged read.
childclaude() {   # childclaude <tmux session> <session id>: the sleeper that "is" Claude is a child of the pane
  tmux new-session -d -s "$1" 'sleep 600 & exec sleep 601' || return 1
  sleep 0.3; kid=$(pgrep -P "$(pane_of "=$1:0.0")")
  printf '{"kind":"interactive","pid":%s,"sessionId":"%s","cwd":"%s","procStart":"1"}' "$kid" "$2" "$T/work" > "$T/sessions/$kid.json"
}
reused() {   # reused <pid whose start time changes after its first read; empty for none>
  : > "$T/reads"
  bash -c ". '$LIB'; eval \"real\$(declare -f _rotation_start)\"
    _rotation_start() { if [ \"\$1\" = '$1' ]; then echo >> '$T/reads'; [ \"\$(wc -l < '$T/reads')\" -le 1 ] || { echo 999999999; return; }; fi; real_rotation_start \"\$1\"; }
    rotation_retire lane-x-next $NEW" >"$T/out" 2>&1
}
fresh; start lane-x "$OLD"; childclaude lane-x-next "$NEW"
chk "control: a Claude that is a child of the pane is judged" "$(sid_at "=lane-x-next:0.0")" "$NEW"
reused "$kid"; chk "the judged Claude's pid taken by another process: refused" "$?/$(panes lane-x-next)" "1/0.0 "
reused ""; chk "control: nothing reused: retired" "$?/$(panes lane-x-next)" "0/"
# after the last recheck: the server's own guard on the kill
fresh; start lane-x "$OLD"; start lane-x-next "$NEW"; before=$(pane_of "=lane-x-next:0.0")
RESPAWN=lane-x-next:0.0 retire lane-x-next "$NEW"; rc=$?
chk "respawned just before the kill: refused, the new process lives" "$rc/$(panes lane-x-next)" "1/0.0 "
[ "$(pane_of "=lane-x-next:0.0")" != "$before" ] && ok "control: the pane was respawned" || bad "control: the pane was respawned"
# a pane shared with another session is not this session's to kill
fresh; start lane-x "$OLD"; start lane-x-next "$NEW"; tmux link-window -s lane-x-next:0 -t lane-x:5
retire lane-x-next "$NEW"; chk "a window linked into another session: refused" "$?/$(panes lane-x-next)" "1/0.0 "
# linked AFTER the judgement, just before the kill: only the server's own condition can see it
fresh; start lane-x "$OLD"; start lane-x-next "$NEW"
LINK=lane-x-next retire lane-x-next "$NEW"; rc=$?
chk "a window linked just before the kill: refused, the shared pane lives" "$rc/$(panes lane-x-next)/$(panes lane-x)" "1/0.0 /0.0 5.0 "
# the start time is field 22 of /proc/PID/stat, after a command name that may hold spaces and parentheses
odd="$T/a) (b )( c"; printf '#!/bin/sh\nsleep 30\n:\n' > "$odd"; chmod +x "$odd"; "$odd" & op=$!; sleep 0.3
chk "control: the command name holds spaces and nested parentheses" "$(cat "/proc/$op/comm")" "a) (b )( c"
chk "the start time is read past such a name" "$(bash -c ". '$LIB' && _rotation_start $op")" \
  "$(python3 -I -c 'import sys; print(open("/proc/%s/stat" % sys.argv[1]).read().rpartition(")")[2].split()[19])' "$op")"
kids=$(pgrep -P "$op"); kill "$op" $kids 2>/dev/null; wait "$op" 2>/dev/null
# the only session on the server: it goes, and the server with it
fresh; start lane-x-next "$NEW"; retire lane-x-next "$NEW"; chk "the last session of the server: retired" "$?/$(sessions)" "0/"

# 2f a retirement that could not finish is not "retired", for any caller
fresh; start lane-x "$OLD"; start lane-x-next "$NEW"
LATE=lane-x-next retire lane-x-next "$NEW"; chk "a pane appearing mid-retirement: rc 1" "$?" 1
case "$(cat "$T/out")" in *"incomplete retirement"*) ok "and it says incomplete retirement" ;; *) bad "and it says incomplete retirement" ;; esac
stepb() { awk -v h="**$2" 'index($0, h) == 1 {s=1} s && /^```bash$/ {b=1; next} b && /^```$/ {exit} b' "$1"; }
tmprec() { reg get "$1" >/dev/null 2>&1 && echo kept || echo forgotten; }
lanes_up() {   # lanes_up <session id in the lane's place> <in the temporary one>
  fresh; start lane-x "$1"; start lane-x-next "$2"; : > "$T/work/rotation.ack"
  reg record lane-x --cwd "$T/work" --sid "$NEW" --pane lane-x:0.0 >/dev/null 2>&1
  reg record lane-x-next --cwd "$T/work" --sid "$NEW" --pane lane-x-next:0.0 >/dev/null 2>&1
}
lanes_up "$NEW" "$OLD"; (cd "$HERE" && LANE=lane-x LATE=lane-x-next bash -c "$(stepb docs/LANE-ROTATION.md 7.)") >"$T/out" 2>&1
chk "step 7, incomplete: does not say retired, keeps the temporary record" "$(grep -c '^old session retired' "$T/out")/$(tmprec lane-x-next)" "0/kept"
lanes_up "$OLD" "$NEW"; (cd "$HERE" && LANE=lane-x OLD=$OLD NEW=$NEW LPANE=lane-x:0.0 ACK="$T/work/rotation.ack" LATE=lane-x-next bash -c "$(block docs/LANE-ROTATION.md '## Rolling back')") >"$T/out" 2>&1
chk "lane rollback, incomplete: keeps the temporary record and the ack" "$(tmprec lane-x-next)/$([ -e "$T/work/rotation.ack" ] && echo ack)" "kept/ack"
leads_up() {   # leads_up <in the lead's place> <in lead-next>
  fresh; start leadx "$1"; start lead-next "$2"; : > "$T/state/lead-watchdog.off"; : > "$T/state/lead-rotation.ack"
  printf 'session=%s\npane=leadx:0.0\ncwd=%s\nlaunch=bash /x/lead-launch.sh\n' "$NEW" "$T/work" > "$T/state/lead.session"; chmod 600 "$T/state/lead.session"
  rm -rf "$T/state/lead-next"; mkdir "$T/state/lead-next"
}
nextdir() { [ -d "$T/state/lead-next" ] && echo kept || echo gone; }
offack() { [ -e "$T/state/lead-watchdog.off" ] && printf 'off '; [ -e "$T/state/lead-rotation.ack" ] && printf ack; }
leads_up "$OLD" "$NEW"; (cd "$HERE" && OLD=$OLD NEW=$NEW LPANE=leadx:0.0 LCWD="$T/work" LATE=lead-next bash -c "$(block docs/LEAD-ROTATION.md '## Rolling back')") >"$T/out" 2>&1
chk "lead rollback, incomplete: the switch stays on, the temporary state is kept" "$(offack)/$(nextdir)" "off ack/kept"
# step 9 as written; unit_of is replaced, because both sleepers live in this suite's one unit
nine=$(stepb "$HERE/docs/LEAD-ROTATION.md" 9. | sed 's|^\. scripts/lib/rotation\.sh$|&; unit_of() { echo "lead-next-$1.scope"; }|')
for late in lead-next ""; do
  leads_up "$NEW" "$OLD"; (cd "$HERE" && LATE=$late bash -c "$nine") >"$T/out" 2>&1
  if [ -n "$late" ]; then
    chk "step 9, incomplete: does not say retired, the switch stays on" "$(grep -c '^old session retired' "$T/out")/$(offack)/$(nextdir)" "0/off ack/kept"
  else
    chk "control: step 9 retires, cleans up and turns the watchdog on" "$(grep -c '^old session retired' "$T/out")/$(offack)/$(nextdir)" "1//gone"
  fi
done

# 3 the lane runbook's rollback block, as written: after the swap, and before it
rec_sid() { reg get lane-x 2>/dev/null | sed -n 's/^sid=//p'; }
for when in swapped not-swapped; do
  fresh; start lane-x "$OLD"; start lane-x-next "$NEW"
  reg record lane-x --cwd "$T/work" --sid "$NEW" --pane lane-x:0.0 >/dev/null 2>&1
  reg record lane-x-next --cwd "$T/work" --sid "$NEW" --pane lane-x-next:0.0 >/dev/null 2>&1
  [ "$when" = not-swapped ] || tmux swap-pane -d -s lane-x-next:0.0 -t lane-x:0.0
  : > "$T/work/rotation.ack"
  (cd "$HERE" && LANE=lane-x OLD=$OLD NEW=$NEW LPANE=lane-x:0.0 ACK="$T/work/rotation.ack" bash -c "$(block docs/LANE-ROTATION.md '## Rolling back')") >"$T/out" 2>&1
  chk "lane rollback ($when): the old session holds the lane's place" "$(sid_at lane-x:0.0)" "$OLD"
  chk "lane rollback ($when): only the lane's session is left" "$(sessions)" "lane-x "
  chk "lane rollback ($when): the record names the old id" "$(rec_sid)" "$OLD"
  [ ! -e "$T/reg/lane-x-next.lane" ] && [ ! -e "$T/work/rotation.ack" ] && ok "lane rollback ($when): the temporary record and ack are gone" || bad "lane rollback ($when): the temporary record and ack are gone"
done
# a refusal retires nothing
fresh; start lane-x 33333333-2222-4222-8222-222222222222; start lane-x-next "$NEW"
reg record lane-x --cwd "$T/work" --sid "$NEW" --pane lane-x:0.0 >/dev/null 2>&1
(cd "$HERE" && LANE=lane-x OLD=$OLD NEW=$NEW LPANE=lane-x:0.0 ACK="$T/work/rotation.ack" bash -c "$(block docs/LANE-ROTATION.md '## Rolling back')") >"$T/out" 2>&1
chk "lane rollback refused: both sessions are left" "$(sessions)" "lane-x lane-x-next "
chk "lane rollback refused: the record is not rewritten" "$(rec_sid)" "$NEW"

# 4 the lead runbook's rollback block, as written, after the swap
fresh; start leadx "$OLD"; start lead-next "$NEW"
tmux swap-pane -d -s lead-next:0.0 -t leadx:0.0
printf 'session=%s\npane=leadx:0.0\ncwd=%s\nlaunch=bash /x/lead-launch.sh\n' "$NEW" "$T/work" > "$T/state/lead.session"; chmod 600 "$T/state/lead.session"
: > "$T/state/lead-watchdog.off"; : > "$T/state/lead-rotation.ack"
(cd "$HERE" && OLD=$OLD NEW=$NEW LPANE=leadx:0.0 LCWD="$T/work" bash -c "$(block docs/LEAD-ROTATION.md '## Rolling back')") >"$T/out" 2>&1
chk "lead rollback: the old session holds the lead's place" "$(sid_at leadx:0.0)" "$OLD"
chk "lead rollback: only the lead's session is left" "$(sessions)" "leadx "
chk "lead rollback: the record names the old id" "$(sed -n 's/^session=//p' "$T/state/lead.session")" "$OLD"
[ ! -e "$T/state/lead-watchdog.off" ] && ok "lead rollback: the watchdog's off switch is gone" || bad "lead rollback: the watchdog's off switch is gone"

# 5 the lead's rotation from its first step, as written: the new session is started by the runbook's own step 3, on the
# lead's own model, beside the old lead. `claude` is a stand-in that does what its handoff asks (writes the nonce) and
# the scope runner runs its command in place. Nothing below names how step 3 starts the session.
LM=$(sed -n 's/^readonly LEAD_MODEL_DEFAULT=\([a-z0-9.-]*\)$/\1/p' "$HERE/scripts/lead-launch.sh")
[ -n "$LM" ] && ok "control: the lead's default model was read" || bad "control: the lead's default model was read"
cat > "$T/bin/claude" <<'EOS'
#!/bin/bash
{ echo "args=$*"; echo "cwd=$PWD"; echo "from=${AGENT_MAIL_FROM-unset}"; echo "state=${LEAD_WATCHDOG_STATE-unset}"
  echo "envf=${LEAD_LAUNCH_ENV-unset}"; echo "real=${ROT_REAL-unset}"; } > "$ROT_OUT/claude.log"
sid=""; prev=""; for a in "$@"; do [ "$prev" != --session-id ] || sid=$a; prev=$a; done
printf '{"kind":"interactive","pid":%s,"sessionId":"%s","cwd":"%s","procStart":"1"}' "$$" "$sid" "$PWD" > "$DREAMTEAM_CLAUDE_SESSIONS/$$.json"
read -r _ _ nonce _ ack < <(grep -ohE 'Write exactly [0-9a-f]+ into [A-Za-z0-9_./-]+' scratch/lead/HANDOFF.md)
[ -z "$ack" ] || printf '%s\n' "$nonce" > "$ack"
sleep 600 & wait
EOS
cat > "$T/bin/scope-run" <<EOS
#!/bin/bash
echo "\$*" >> "$T/scope.log"
while [ "\$#" -gt 0 ]; do case "\$1" in -p) shift 2 ;; -*) shift ;; *) break ;; esac; done
exec "\$@"
EOS
chmod +x "$T/bin/claude" "$T/bin/scope-run"
export ROT_OUT="$T" LEAD_SCOPE_RUN="$T/bin/scope-run" LEAD_LAUNCH_ENV="$T/env.sh" AGENT_MAIL_FROM=sen
printf 'export ROT_REAL=yes PATH="%s:$PATH"\n' "$T/bin" > "$T/env.sh"
LR="$HERE/docs/LEAD-ROTATION.md"
lead_up() {   # the old lead in its pane, its record, and a handoff of its own from before
  fresh; rm -rf "$T/claude.log" "$T/scope.log" "$T/work/scratch"; mkdir -p "$T/work/scratch/lead"
  printf 'the old handoff\n' > "$T/work/scratch/lead/HANDOFF.md"; start leadx "$OLD"
  printf 'session=%s\npane=leadx:0.0\ncwd=%s\nlaunch=bash /x/lead-launch.sh\n' "$OLD" "$T/work" > "$T/state/lead.session"; chmod 600 "$T/state/lead.session"
}
# lead_steps <step>…: the setup block and those steps in ONE shell in the lead's pane, as the old lead runs them, then
# the rollback when the last word is "back". Step 4's wait of 5 s a look is 0.5 s here.
lead_steps() {
  local s text; text=$(block "$LR" '## The procedure')
  for s in "$@"; do
    if [ "$s" = back ]; then text+=$'\n'$(block "$LR" '## Rolling back'); else text+=$'\n'$(step "$LR" "$s."); fi
  done
  (cd "$HERE" && TMUX_PANE=$(tmux display -p -t leadx:0.0 '#{pane_id}') LEAD_MODEL=$LM bash -c "sleep() { command sleep 0.5; }
$text") >"$T/out" 2>&1
}
said() { grep -c -- "$1" "$T/out"; }
got() { sed -n "s/^$1=//p" "$T/claude.log" 2>/dev/null; }
rec_lead() { sed -n 's/^session=//p' "$T/state/lead.session"; }

lead_up; lead_steps 2 3 4
chk "lead step 3: the new session is started, beside the old lead" "$(sessions)" "lead-next leadx "
case " $(got args) " in *" --model $LM "*) ok "lead step 3: it runs on the lead's own model" ;; *) bad "lead step 3: it runs on the lead's own model (args '$(got args)'; $(tail -1 "$T/out"))" ;; esac
chk "lead step 4: it answered, and runs the id the probe read" "$(said '^lead-next runs the new id$')/$(said '^new pane %')" "1/1"
nid=$(sid_at lead-next:0.0); [ -n "$nid" ] && [ "$nid" != "$OLD" ] && ok "lead step 3: its id is a new one" || bad "lead step 3: its id is a new one (got '$nid')"
chk "lead step 3: the old lead is untouched, and still the lead" "$(sid_at leadx:0.0)/$(rec_lead)" "$OLD/$OLD"
chk "lead step 3: its mail carries the lead's name" "$(got from)" sen
chk "lead step 3: it has the lead's directory, state directory and environment" "$(got cwd)|$(got state)|$(got envf)|$(got real)" "$T/work|$T/state|$T/env.sh|yes"
[ "$(sed -n 's/^--unit=\([^ ]*\) .*/\1/p' "$T/scope.log" 2>/dev/null)" = "lead-next-$(cut -c1-8 "$T/state/lead-rotation.ack" 2>/dev/null)" ] && ok "lead step 3: a scope of its own, named by the nonce" || bad "lead step 3: a scope of its own, named by the nonce ($(cat "$T/scope.log" 2>&1))"
HF="$T/work/scratch/lead/HANDOFF.md"
chk "lead step 3: the note is on top and the old handoff under it" "$(head -n 1 "$HF")|$(tail -n 1 "$HF")" "<!-- lead rotation: start -->|the old handoff"

# 5b a rollback from each point leaves the old lead alone, and nothing of the start behind
left() { printf '%s|%s|%s|%s|%s' "$(sessions)" "$(sid_at leadx:0.0)" "$(rec_lead)" "$(nextdir)$(offack)" "$(cat "$HF" 2>&1)"; }
clean="leadx |$OLD|$OLD|gone|the old handoff"
lead_up; lead_steps 2 3 4 back; chk "lead rollback after step 4: only the old lead, its record and its handoff are left" "$(left)" "$clean"
lead_up; lead_steps 2 3 4 6 7; moved="$(sid_at leadx:0.0)"
chk "lead step 7: the new session is in the lead's pane, the old one in lead-next" "$(said '^lead pane is the new pane$')/$(said '^lead pane runs the new id$')/$(said '^lead-next runs the old id$')" "1/1/1"
chk "lead step 6: the record names the new session" "$(rec_lead)" "$moved"
# step 9 on the same pair: refused while both live in one unit (they do here), then with a unit each
(cd "$HERE" && bash -c "$(step "$LR" 9.)") >"$T/out" 2>&1
chk "lead step 9, both in one unit: refused, nothing retired, the switch stays on" "$(said '^REFUSED: the new lead is in')/$(sessions)/$(offack)" "1/lead-next leadx /off ack"
other=$(sed 's|^\. scripts/lib/rotation\.sh$|&; unit_of() { echo "dreamteam-$1.scope"; }|' <<<"$(step "$LR" 9.)")
(cd "$HERE" && bash -c "$other") >"$T/out" 2>&1
chk "lead step 9, the new lead in a project scope: refused" "$(said '^REFUSED: the new lead is in')/$(sessions)" "1/lead-next leadx "
one=$(sed 's|^\. scripts/lib/rotation\.sh$|&; unit_of() { echo lead-next-1.scope; }|' <<<"$(step "$LR" 9.)")
(cd "$HERE" && bash -c "$one") >"$T/out" 2>&1
chk "lead step 9, both in one lead-next scope: refused" "$(said '^REFUSED: the new lead is in')/$(sessions)" "1/lead-next leadx "
(cd "$HERE" && bash -c "$nine") >"$T/out" 2>&1
chk "lead step 9: the old session is retired and nothing of the start is left" "$(sessions)|$(sid_at leadx:0.0)|$(rec_lead)|$(nextdir)$(offack)|$(cat "$HF")" "leadx |$moved|$moved|gone|the old handoff"
lead_up; lead_steps 2 3 4 6
(cd "$HERE" && bash -c "$nine") >"$T/out" 2>&1
chk "lead step 9 before the swap: refused for the ids alone, nothing retired" "$(said '^REFUSED: lead-next holds')/$(said '^REFUSED: the new lead is in')/$(sessions)" "1/0/lead-next leadx "
lead_up; lead_steps 2 3 4 6 7 back; chk "lead rollback after step 7: the old lead is back in its pane and in the record" "$(left)" "$clean"

# 5c a start that cannot be made says why, starts nothing, and rolls back
lead_up; rm -f "$T/claude.log"; mv "$T/env.sh" "$T/env.off"; lead_steps 2 3; mv "$T/env.off" "$T/env.sh"
chk "lead step 3, no launch-env file: refused, nothing started or written" "$(said 'REFUSED: the launch-env file')/$(sessions)/$(nextdir)/$(cat "$HF")" "1/leadx /gone/the old handoff"
lead_up; LEAD_SCOPE_RUN="" ; tmux set-environment -g LEAD_SCOPE_RUN ""; lead_steps 2 3; rc=$?; why=$(said 'lead-next did not start: .*no systemd-run here')
chk "lead step 3, the launcher refuses: rc 1, its reason is shown and no session is left" "$rc/$why/$(sessions)" "1/1/leadx "
LEAD_SCOPE_RUN="$T/bin/scope-run"; lead_steps back; chk "lead rollback after a start that was refused: as before" "$(left)" "$clean"
lead_up; lead_steps 2 3 4; before=$(sid_at lead-next:0.0); lead_steps 3
chk "lead step 3 a second time: refused, the first one lives on" "$(said 'REFUSED: a session lead-next')/$(sid_at lead-next:0.0)" "1/$before"
# the first new session is gone, its directory is not: a second start does not write over the kept handoff
tmux kill-session -t =lead-next; lead_steps 3
chk "lead step 3 over the rest of another rotation: refused" "$(said 'REFUSED: .* is left from another rotation')/$(sessions)" "1/leadx "
lead_up; rm -f "$HF"; lead_steps 2 3 4 back; chk "lead rollback, no handoff before: an empty one is left" "$(sessions)/$(wc -c < "$HF")" "leadx /0"
# the note goes only when it is whole, and only it goes
note() { bash -c ". '$LIB' && rotation_lead_clean '$T/state' '$T/work'"; cat "$HF"; }
printf '<!-- lead rotation: start -->\nmine\n' > "$HF"; chk "the note's end is missing: the handoff is left as it is" "$(note)" "$(printf '<!-- lead rotation: start -->\nmine')"
printf 'mine\n<!-- lead rotation: start -->\nn\n<!-- lead rotation: end -->\nmore\n' > "$HF"; chk "the note is not on top: the handoff is left as it is" "$(note | wc -l)" 5
printf '<!-- lead rotation: start -->\nn\n<!-- lead rotation: end -->\n\na\n\n' > "$HF"; note >/dev/null; chk "only the note goes, empty lines and all stay" "$(od -An -c "$HF" | tr -d ' ')" '\na\n\n'

echo "rotation-runbooks: $pass passed, $fail failed"
[ "$fail" -eq 0 ]
