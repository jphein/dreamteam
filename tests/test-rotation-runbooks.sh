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
printf '#!/bin/sh\nexec %s -S %s/s -f /dev/null "$@"\n' "$REAL_TMUX" "$S" > "$T/bin/tmux"; chmod +x "$T/bin/tmux"
export PATH="$T/bin:$PATH" HOME="$T/home" DREAMTEAM_CLAUDE_SESSIONS="$T/sessions" DREAMTEAM_LANE_REGISTRY="$T/reg"
export DREAMTEAM_CHECK_HOST=host-a LEAD_WATCHDOG_STATE="$T/state" DREAMTEAM_LEAD_SESSION=leadx

OLD=11111111-2222-4333-8444-555555555555; NEW=99999999-8888-4777-8666-555555555555
pane_of() { tmux display -p -t "$1" '#{pane_pid}'; }
start() {   # start <tmux session> <session id>: a sleeper as that pane's own process, and its sessions file
  tmux new-session -d -s "$1" 'exec sleep 600' || return 1
  local p; p=$(pane_of "=$1:0.0")
  printf '{"kind":"interactive","pid":%s,"sessionId":"%s","cwd":"%s","procStart":"1"}' "$p" "$2" "$T/work" > "$T/sessions/$p.json"
}
fresh() { tmux kill-server 2>/dev/null; rm -f "$T"/sessions/*.json "$T"/reg/*.lane "$T/state/"*; sleep 0.2; }
sid_at() { bash -c ". '$LIB' && pane_sid '$1'" 2>/dev/null; }
sessions() { tmux list-sessions -F '#{session_name}' 2>/dev/null | LC_ALL=C sort | tr '\n' ' '; }
block() {   # block <doc> <section heading>: the first bash block of that section
  awk -v h="$2" '$0 == h {s=1; next} s && /^## / {exit} s && /^```bash$/ {b=1; next} b && /^```$/ {exit} b' "$1"
}

# 1 every block of either runbook that calls a helper sources it: a new session, or a new shell call, inherits nothing
for d in LANE-ROTATION LEAD-ROTATION; do
  n=$(awk '/^```bash$/ {b=1; u=0; s=0; next} b && /^```$/ {b=0; if (u && !s) m++; if (u) c++; next}
           b && /pane_sid|pane_claude|unit_of|pane_position|rotation_back/ {u=1}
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
bash -c ". '$LIB'; rotation_tmux() { case \$1 in kill-*) tmux new-window -d -t lane-x-next: 'exec sleep 600' ;; esac; tmux \"\$@\"; }; rotation_retire lane-x-next $NEW" >"$T/out" 2>&1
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

echo "rotation-runbooks: $pass passed, $fail failed"
[ "$fail" -eq 0 ]
