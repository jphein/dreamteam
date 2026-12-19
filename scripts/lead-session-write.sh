#!/bin/bash
# lead-session-write.sh — SessionStart hook: when THIS session is the fleet lead's, record where it runs and how to
# bring it back, for scripts/lead-watchdog.sh.
#
# Why (2026-11-19 14:07): the lead died and the watchdog could not help: it watched one fixed pane (spire:0.0) and
# could only relaunch from a "Resume this session with: claude --resume <id>" hint still visible in that pane.
# With this file it knows the pane the lead really runs in and the session id, whatever the pane shows.
#
# Writes ~/.local/state/dreamteam/lead.session (0600, atomic), four KEY=VALUE lines, never sourced by anyone:
#   session=<uuid>      the session id Claude Code handed this hook on stdin
#   pane=<s>:<w>.<p>    the tmux pane this session runs in
#   cwd=<absolute path>  the directory this session runs in (the watchdog restores the lead there)
#   launch=bash <this repo>/scripts/lead-launch.sh    (for a person: the one way to start the lead again; the
#                        launcher reads this file itself, checks that no lead is alive, and starts it in its scope)
# "The lead" = the session in pane 0.0 of the tmux session $DREAMTEAM_LEAD_SESSION (default `spire`), in whatever directory
# it runs (FOR-AGENTS: the fleet lead is tmux `spire`, pane 0.0). Any other session: nothing.
# A hook must never block a session start: every path exits 0 and prints nothing, every wait is bounded (2 s each
# for stdin, the id parse and tmux), and the script runs itself under `timeout 5` with an outer exit 0.
set -u
# The whole hook runs once more under `timeout --kill-after=1 5` (SIGKILL one second after an ignored SIGTERM),
# and this outer call ALWAYS exits 0: a stall or a crash inside can
# neither hold nor fail a session start. (hooks.json keeps the plain `bash <script>` form every other hook uses.)
if [ -z "${LEAD_SESSION_WRITE_INNER:-}" ]; then
    LEAD_SESSION_WRITE_INNER=1 timeout --kill-after=1 5 bash "${BASH_SOURCE[0]}" "$@" >/dev/null 2>&1
    exit 0
fi
STATE="${LEAD_WATCHDOG_STATE:-$HOME/.local/state/dreamteam}"
LEAD_SESSION="${DREAMTEAM_LEAD_SESSION:-spire}"
ENVF="${LEAD_LAUNCH_ENV:-$HOME/.config/claude-code/env.sh}"
[ -n "${TMUX_PANE:-}" ] || exit 0                     # not in tmux: not the lead; stdin is not even read
# bounded: a stdin that never closes, or a tmux that does not answer, must not hold a session start
input=$(timeout --kill-after=1 2 cat 2>/dev/null || true)
sid=$(printf '%s' "$input" | timeout --kill-after=1 2 python3 -I -c 'import json,sys
try: print(json.load(sys.stdin).get("session_id",""))
except Exception: pass' 2>/dev/null)
[[ "$sid" =~ ^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$ ]] || exit 0
# bounded_line <seconds> <cmd…>: the first line <cmd> prints, read with `read -t` from a process substitution (#290).
# NOT $(timeout … cmd): on Ubuntu 26.04 timeout is uutils, which signals only its direct child, so a cmd that is a
# wrapper and forks keeps the $( ) pipe open for its child's whole life (familiar 2026-11-24: 7 s under a 2 s bound).
# read gives up at the bound whoever still holds the pipe. A line that did not arrive whole is no answer (exit 1).
# Then the call's own process, if it is still the one started here (same start time), gets TERM.
bounded_line() {
  local secs=$1 fd pid st line=""; shift
  exec {fd}< <(exec "$@" 2>/dev/null) || return 1
  pid=$!; st=$(sed -E 's/^.*\) //' "/proc/$pid/stat" 2>/dev/null | cut -d' ' -f20)
  IFS= read -r -t "$secs" -u "$fd" line || line=""
  exec {fd}<&-
  [ -n "$st" ] && [ "$(sed -E 's/^.*\) //' "/proc/$pid/stat" 2>/dev/null | cut -d' ' -f20)" = "$st" ] && kill -TERM "$pid" 2>/dev/null
  [ -n "$line" ] || return 1
  printf '%s\n' "$line"
}
pane=$(bounded_line 2 tmux ${LEAD_TMUX_SOCKET:+-L "$LEAD_TMUX_SOCKET"} display -p -t "$TMUX_PANE" '#{session_name}:#{window_index}.#{pane_index}') || exit 0
[[ "$pane" =~ ^[A-Za-z0-9_.-]+:[0-9]+\.[0-9]+$ ]] || exit 0
# The lead is the session in ONE pane: the lead session's window 0, pane 0 ($DREAMTEAM_LEAD_PANE replaces it). Not "any pane of
# that tmux session whose directory is $HOME" (Flow row 0adf5ec4, 2026-12-08: a worker started in a pane of `spire` with
# its directory at $HOME overwrote the record with its own pane for three days, while the real lead, resumed from another
# directory, wrote nothing at all). The directory is whatever the lead runs in: the watchdog restores it there.
LEAD_PANE="${DREAMTEAM_LEAD_PANE:-$LEAD_SESSION:0.0}"
[[ "$LEAD_PANE" =~ ^[A-Za-z0-9_.-]+:[0-9]+\.[0-9]+$ ]] || exit 0
[ "$pane" = "$LEAD_PANE" ] || exit 0
[[ "$ENVF" =~ ^[A-Za-z0-9_./-]+$ ]] || exit 0
umask 077
mkdir -p "$STATE" 2>/dev/null || exit 0
f="$STATE/lead.session"
tmp=$(mktemp "$STATE/.lead.session.XXXXXX" 2>/dev/null) || exit 0
cwd=$(pwd -P); [[ "$cwd" =~ ^/[A-Za-z0-9_./-]+$ ]] || exit 0
launcher="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd -P)/lead-launch.sh"; [[ "$launcher" =~ ^/[A-Za-z0-9_./-]+$ ]] || exit 0
printf 'session=%s\npane=%s\ncwd=%s\nlaunch=bash %s\n' "$sid" "$pane" "$cwd" "$launcher" > "$tmp" \
  && mv -T -f "$tmp" "$f" 2>/dev/null || rm -f "$tmp"
exit 0
