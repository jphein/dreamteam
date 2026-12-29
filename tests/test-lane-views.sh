#!/usr/bin/env bash
# test-lane-views.sh: scripts/lane-views.sh opens one view window per running lane, from the registry, idempotently.
#
# Friction row 2026-12-08 08:20 (ghostty lane views): the desktop's view windows needed the terminal's terminfo on the
# lane host and ControlMaster=no (the desktop's ssh mux to the lane host hit its session cap); 38 duplicate windows
# and a lane kill came from hand-rolled launches. lane-views.sh: one launcher; the window attaches a client to the
# lane's own session (round 2: a grouped view-<lane> session renamed the lane as its own pane sees it, left the
# lane's windows linked to an orphan after the lane was killed, and resized the lane anyway); terminfo and
# ControlMaster handled; a lane already viewed (a client on it, or opened in the last 30 s) never gets a second
# window; nothing in it ends a session.
#
# ISOLATION: cases 1-9: ssh, the terminal and setsid are fake commands (LANE_VIEWS_SSH, LANE_VIEWS_TERMINAL,
# LANE_VIEWS_SETSID) that log their argv; the probe's answer comes from a fixture. Cases 10-13 run the REAL probe text
# and the REAL window command against real tmux on two private sockets under this test's temp dir (a "lane" server and
# an "outer" server that stands in for the desktop terminal); no network, no window, no default tmux server.
# Run standalone:  bash tests/test-lane-views.sh
set -uo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
LV="$ROOT/scripts/lane-views.sh"
TMP="$(mktemp -d)"; trap 'rm -rf "$TMP"' EXIT
PASS=0; FAIL=0
pass() { echo "PASS: $1"; PASS=$((PASS + 1)); }
fail() { echo "FAIL: $1"; FAIL=$((FAIL + 1)); }
finish() { echo "---"; echo "lane-views: $PASS passed, $FAIL failed"; [ "$FAIL" -eq 0 ]; exit; }
[ -f "$LV" ] || { fail "scripts/lane-views.sh does not exist"; finish; }
bash -n "$LV" && pass "lane-views.sh parses" || { fail "lane-views.sh has a syntax error"; finish; }

# fake ssh: logs its argv; prints the fixture named by FAKE_PROBE (the probe's TSV), exit FAKE_SSH_RC
cat > "$TMP/ssh" <<'SH'
#!/usr/bin/env bash
printf '%s\n' "$*" >> "$FAKE_LOG/ssh.log"
[ -n "${FAKE_PROBE:-}" ] && cat "$FAKE_PROBE"
exit "${FAKE_SSH_RC:-0}"
SH
# fake terminal and setsid: log their argv (one line per call, args joined by \x1f so spaces stay visible)
cat > "$TMP/term" <<'SH'
#!/usr/bin/env bash
( IFS=$'\x1f'; printf '%s\n' "$*" ) >> "$FAKE_LOG/term.log"
SH
cat > "$TMP/setsid" <<'SH'
#!/usr/bin/env bash
printf 'setsid\n' >> "$FAKE_LOG/setsid.log"; exec "$@"
SH
chmod +x "$TMP/ssh" "$TMP/term" "$TMP/setsid"

run() {  # run <case> <probe fixture> [args...]: fresh log + state dir per case; sets OUT RC
  local c=$1 fx=$2; shift 2
  L="$TMP/$c"; mkdir -p "$L/state"; : > "$L/ssh.log"; : > "$L/term.log"
  OUT=$(FAKE_LOG="$L" FAKE_PROBE="$fx" LANE_VIEWS_SSH="$TMP/ssh" LANE_VIEWS_TERMINAL="$TMP/term" \
        LANE_VIEWS_SETSID="$TMP/setsid" LANE_VIEWS_STATE="$L/state" bash "$LV" "$@" 2>&1); RC=$?
}
T=$'\t'
# probe rows: name  parked  alive  viewed  term
printf '%s\n' "alpha${T}no${T}yes${T}no${T}xterm-ghostty" "beta${T}no${T}yes${T}no${T}xterm-256color" \
              "gamma${T}yes${T}yes${T}no${T}xterm-ghostty" "delta${T}no${T}no${T}no${T}xterm-ghostty" \
              "eps${T}no${T}yes${T}yes${T}xterm-ghostty" > "$TMP/probe1"

# 1. one window per running, unparked, unviewed lane
run c1 "$TMP/probe1" --host lanehost
n=$(grep -c . "$L/term.log")
[ "$RC" = 0 ] && [ "$n" = 2 ] && pass "two windows: alpha and beta (gamma parked, delta not running, eps viewed)" \
  || fail "c1: rc=$RC windows=$n out=$(printf '%s' "$OUT" | tr '\n' '|')"
grep -q 'alpha' "$L/term.log" && grep -q 'beta' "$L/term.log" && ! grep -qE 'gamma|delta|eps' "$L/term.log" \
  && pass "the windows are alpha's and beta's only" || fail "c1 windows: $(tr '\037\n' ' |' < "$L/term.log")"
printf '%s\n' "$OUT" | grep -q 'gamma.*parked' && printf '%s\n' "$OUT" | grep -q 'delta.*not running' \
  && printf '%s\n' "$OUT" | grep -q 'eps.*already' && pass "each skipped lane is named with its reason" \
  || fail "c1 reasons: $(printf '%s' "$OUT" | tr '\n' '|')"

# 2. the window's command: ssh with ControlMaster=no, a client attached to the lane itself, the probed TERM
a=$(grep 'alpha' "$L/term.log" | tr '\037' '\n')
printf '%s\n' "$a" | grep -qx -- '-e' && printf '%s\n' "$a" | grep -qx 'ControlMaster=no' && printf '%s\n' "$a" | grep -qx 'lanehost' \
  && pass "alpha's window runs ssh -o ControlMaster=no to its host" || fail "c2 argv: $(printf '%s' "$a" | tr '\n' ' ')"
printf '%s\n' "$a" | grep -qx 'TERM=xterm-ghostty tmux attach-session -t =alpha' \
  && pass "alpha: TERM=xterm-ghostty tmux attach-session -t =alpha (the lane itself, no second session)" \
  || fail "c2 remote: $(printf '%s' "$a" | tail -1)"
b=$(grep 'beta' "$L/term.log" | tr '\037' '\n')
printf '%s\n' "$b" | grep -qx 'TERM=xterm-256color tmux attach-session -t =beta' \
  && pass "beta: the host has no xterm-ghostty terminfo, so TERM=xterm-256color" || fail "c2 term fallback: $(printf '%s' "$b" | tail -1)"
grep -c setsid "$L/setsid.log" 2>/dev/null | grep -qx 2 && pass "each window starts detached (setsid)" || fail "setsid count"

# 3. idempotent: a second run right after opens nothing (opened in the last 30 s)
FAKE_LOG="$L" FAKE_PROBE="$TMP/probe1" LANE_VIEWS_SSH="$TMP/ssh" LANE_VIEWS_TERMINAL="$TMP/term" \
  LANE_VIEWS_SETSID="$TMP/setsid" LANE_VIEWS_STATE="$L/state" bash "$LV" --host lanehost > "$TMP/o3" 2>&1; r3=$?
n=$(grep -c . "$L/term.log")
[ "$r3" = 0 ] && [ "$n" = 2 ] && grep -q 'alpha.*just opened' "$TMP/o3" && pass "a second run within 30 s opens no window (just opened)" \
  || fail "c3: rc=$r3 windows now=$n out=$(tr '\n' '|' < "$TMP/o3")"
# ...and once the mark is older than 30 s, an unviewed lane opens again
for f in "$L"/state/*; do touch -d '-60 seconds' "$f"; done
FAKE_LOG="$L" FAKE_PROBE="$TMP/probe1" LANE_VIEWS_SSH="$TMP/ssh" LANE_VIEWS_TERMINAL="$TMP/term" \
  LANE_VIEWS_SETSID="$TMP/setsid" LANE_VIEWS_STATE="$L/state" bash "$LV" --host lanehost > /dev/null 2>&1
[ "$(grep -c . "$L/term.log")" = 4 ] && pass "a mark older than 30 s no longer holds an unviewed lane back" \
  || fail "c3 stale mark: windows=$(grep -c . "$L/term.log")"

# 4. --dry-run opens nothing, prints what it would run
run c4 "$TMP/probe1" --host lanehost --dry-run
[ "$RC" = 0 ] && [ ! -s "$L/term.log" ] && printf '%s\n' "$OUT" | grep -q 'would open.*view-alpha' \
  && [ -z "$(ls -A "$L/state")" ] && pass "--dry-run: no window, no mark, the commands printed" \
  || fail "c4: rc=$RC term=$(wc -l < "$L/term.log") state=$(ls -A "$L/state") out=$(printf '%s' "$OUT" | head -c 200)"

# 5. named lanes only
run c5 "$TMP/probe1" --host lanehost beta
[ "$RC" = 0 ] && [ "$(grep -c . "$L/term.log")" = 1 ] && grep -q beta "$L/term.log" && pass "naming a lane opens only that lane" \
  || fail "c5: rc=$RC $(tr '\037\n' ' |' < "$L/term.log")"
run c5b "$TMP/probe1" --host lanehost nosuch
[ "$RC" = 1 ] && [ ! -s "$L/term.log" ] && printf '%s\n' "$OUT" | grep -q 'nosuch.*not registered' \
  && pass "a named lane the host does not list: no window, exit 1, named" || fail "c5b: rc=$RC out=$OUT"

# 6. the probe's names are checked; a bad one is refused, the rest still open
printf '%s\n' "alpha${T}no${T}yes${T}no${T}xterm-ghostty" "bad;name${T}no${T}yes${T}no${T}xterm-ghostty" \
              "-x${T}no${T}yes${T}no${T}xterm-ghostty" "zeta${T}no${T}yes${T}no${T}evil;term" > "$TMP/probe6"
run c6 "$TMP/probe6" --host lanehost
[ "$(grep -c . "$L/term.log")" = 1 ] && grep -q alpha "$L/term.log" && ! grep -qE 'bad;name|-x |zeta|evil' "$L/term.log" \
  && pass "names and TERM values outside their patterns open nothing" || fail "c6: $(tr '\037\n' ' |' < "$L/term.log")"
[ "$RC" = 1 ] && printf '%s\n' "$OUT" | grep -q 'refused' && pass "a refused probe row makes the exit 1 and is named" || fail "c6 rc=$RC out=$OUT"

# 7. the probe fails (host down): exit 3, no window
run c7 "$TMP/probe1" --host lanehost
L7=$L; : > "$L7/term.log"
FAKE_LOG="$L7" FAKE_PROBE='' FAKE_SSH_RC=255 LANE_VIEWS_SSH="$TMP/ssh" LANE_VIEWS_TERMINAL="$TMP/term" \
  LANE_VIEWS_SETSID="$TMP/setsid" LANE_VIEWS_STATE="$L7/state" bash "$LV" --host lanehost > "$TMP/o7" 2>&1; r7=$?
[ "$r7" = 3 ] && [ ! -s "$L7/term.log" ] && pass "an unreachable host: exit 3, no window" || fail "c7: rc=$r7 out=$(cat "$TMP/o7")"
# the probe itself also uses ControlMaster=no and BatchMode
grep -q 'ControlMaster=no' "$L7/ssh.log" && grep -q 'BatchMode=yes' "$L7/ssh.log" && pass "the probe's ssh: ControlMaster=no, BatchMode=yes" \
  || fail "c7 probe argv: $(head -1 "$L7/ssh.log" | cut -c1-200)"

# 8. usage: no --host is exit 22
run c8 "$TMP/probe1"
[ "$RC" = 22 ] && [ ! -s "$L/term.log" ] && pass "no --host: usage, exit 22" || fail "c8: rc=$RC"

# 9. nothing in the script ends a session, a pane, a server or a process
n=$(grep -cE 'kill-(session|server|pane|window)|\bkill\b|pkill|detach-client -a' "$LV")
[ "$n" = 0 ] && pass "lane-views.sh never kills (no kill-session/-server/-pane/-window, kill, pkill)" || fail "$n kill-like line(s)"

# ── real tmux (round 2: dreamteam#707 r1 review, findings 1-4) ────────────────────────────────────────────────
# A "lane" tmux server on a private socket holds session alpha (a sleep stands in for the lane's process). Fake ssh
# runs the remote text locally with bash -c (a plain non-login shell, as sshd gives a command), with a tmux on PATH
# that talks to the lane socket. Fake terminal runs the window's remote text inside an "outer" tmux server (its pane
# is the pty a real terminal would give), so a real client attaches to the lane server.
command -v tmux >/dev/null || { fail "tmux is not installed: the real-tmux cases cannot run"; finish; }
RT="$TMP/rt"; mkdir -p "$RT"
[ "${#RT}" -le 80 ] || RT="$(mktemp -d /tmp/lv.XXXXXX)"   # a unix socket path has a ~107 byte limit; only a long TMPDIR uses /tmp
trap 'tmux -S "$RT/lane" kill-server 2>/dev/null; tmux -S "$RT/outer" kill-server 2>/dev/null; rm -rf "$RT" "$TMP"' EXIT
mkdir -p "$RT/bin" "$RT/log" "$RT/state"
REALTMUX=$(command -v tmux)
printf '#!/usr/bin/env bash\nexec %q -S %q "$@"\n' "$REALTMUX" "$RT/lane" > "$RT/bin/tmux"
cat > "$RT/ssh" <<'SH'
#!/usr/bin/env bash
for last; do :; done
exec env PATH="$RT_BIN:$PATH" bash -c "$last"
SH
cat > "$RT/term" <<'SH'
#!/usr/bin/env bash
for last; do :; done
exec tmux -S "$RT_SOCK/outer" new-session -d -x 120 -y 40 "PATH=$RT_BIN:\$PATH; unset TMUX; $last"
SH
printf '#!/bin/sh\nprintf "alpha\\thost\\tno\\tsid\\t/tmp\\tm\\n"\n' > "$RT/registry"
chmod +x "$RT/bin/tmux" "$RT/ssh" "$RT/term" "$RT/registry"
rtv() {  # rtv [args...]: run lane-views against the real-tmux seams; sets OUT RC
  OUT=$(RT_BIN="$RT/bin" RT_SOCK="$RT" LANE_VIEWS_SSH="$RT/ssh" LANE_VIEWS_TERMINAL="$RT/term" LANE_VIEWS_SETSID=env \
        LANE_VIEWS_STATE="$RT/state" LANE_VIEWS_REGISTRY="${REGPATH:-$RT/registry}" bash "$LV" --host lanehost "$@" 2>&1); RC=$?
}
lt() { "$REALTMUX" -S "$RT/lane" "$@"; }
lt new-session -d -s alpha -x 200 -y 50 'sleep 600'
pane=$(lt list-panes -t =alpha -F '#{pane_id}')
attached() { [ -n "$(lt list-clients -t =alpha 2>/dev/null)" ]; }
rtv
for _ in $(seq 1 50); do attached && break; sleep 0.1; done
# 10. finding 1: a view never changes the lane's own name, while open or after
attached && pass "a real client is attached to the lane" || fail "c10: no client attached: rc=$RC out=$(printf '%s' "$OUT" | tr '\n' '|')"
[ "$(lt display -p -t "$pane" '#S')" = alpha ] && pass "with the view open, the lane's pane still sees #S = alpha" \
  || fail "c10: the lane's pane sees #S = $(lt display -p -t "$pane" '#S') with the view open"
rtv; printf '%s\n' "$OUT" | grep -q 'already open' && pass "a second run sees the lane's own client: already open (list-clients on the lane)" \
  || fail "c10 second run: $(printf '%s' "$OUT" | tr '\n' '|')"
"$REALTMUX" -S "$RT/outer" kill-server 2>/dev/null
for _ in $(seq 1 50); do attached || break; sleep 0.1; done
[ "$(lt display -p -t "$pane" '#S')" = alpha ] && pass "after the view closes, the lane's pane still sees #S = alpha" \
  || fail "c10: after close the lane's pane sees #S = $(lt display -p -t "$pane" '#S')"
# 11. finding 2: no second session is left behind, so ending the lane's session ends the lane
[ "$(lt list-sessions -F '#S' 2>/dev/null | tr '\n' ' ')" = "alpha " ] && pass "after the view: the lane server holds only alpha (no view session left)" \
  || fail "c11: sessions after the view: $(lt list-sessions -F '#S' 2>&1 | tr '\n' ' ')"
lt kill-session -t =alpha 2>/dev/null
lt has-session 2>/dev/null && fail "c11: killing alpha left a session holding its windows: $(lt list-sessions -F '#S' 2>&1 | tr '\n' ' ')" \
  || pass "killing the lane's session ends it: no session keeps its windows"
# 12. finding 3: the header says what the size does (the attached client sets it), never "its own size"
! grep -q 'own size' "$LV" && sed -n '2,30p' "$LV" | grep -qi 'size follows' \
  && pass "the header says the lane's size follows the attached client (no 'own size' claim)" || fail "c12: the header's size claim"
# 13. finding 4: a host without the registry script is exit 3 (named), never an empty "no lanes"
REGPATH="$RT/no-such-registry" rtv
[ "$RC" = 3 ] && printf '%s\n' "$OUT" | grep -q 'no registry' && pass "no registry on the host: exit 3, named" \
  || fail "c13: no registry: rc=$RC out=$(printf '%s' "$OUT" | tr '\n' '|')"
printf '#!/bin/sh\nprintf "alpha\\thost\\tno\\tsid\\t/tmp\\tm\\n"; exit 4\n' > "$RT/registry-fails"; chmod +x "$RT/registry-fails"
REGPATH="$RT/registry-fails" rtv
[ "$RC" = 3 ] && pass "a registry that fails after printing: exit 3 (the probe keeps its status through the pipe)" \
  || fail "c13: a failing registry: rc=$RC out=$(printf '%s' "$OUT" | tr '\n' '|')"
finish
