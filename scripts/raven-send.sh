#!/usr/bin/env bash
# raven-send.sh — `raven send`, plus --wake: type ONE fixed line into an IDLE lane's pane so the mail gets read.
# Sen 2026-12-24 07:58: a raven line does not start a turn in an IDLE lane (empty prompt, no "esc to interrupt"); three nudges
# sat unread for 20 min until he typed into each pane by hand.
#
#   raven-send.sh --wake [raven send flags] <lane> <text…>     send, then wake the lane if it is idle
#   raven-send.sh [raven send flags] <lane> <text…>            exactly `raven send …` (no wake)
#
# The send is `timeout -k 5 60 raven send <the same words>`; its exit status is this script's, and a send that failed, or
# --dry-run, wakes nothing. The wake NEVER changes the exit status: it prints one line on stderr, "raven-send: wake <lane>: …".
#
# The wake, in order; the first that applies ends it (nothing typed):
#   1. the lane name is a plain name, and is not the lead (RAVEN_WAKE_NEVER, default "sen jp-eb lead team-lead", and the
#      session named by lead.session): "refused: the lead's pane is never typed into";
#   2. the lane has a record on THIS host (lane-registry.sh get, host= this host) and is alive (lane-registry.sh alive):
#      otherwise "not on this host" / "not alive" (a lane on another host is woken by that host's copy of this script);
#   3. not woken within RAVEN_WAKE_GAP seconds (default 300): "skipped: woken N s ago" (marker $STATE/raven-wake/<lane>,
#      written BEFORE the typing is tried, so a failed attempt does not repeat inside the window either);
#   4. the lane's pane (the active pane of its tmux session, resolved once to %N) reads as IDLE: pane_plain.py --state is
#      empty or ghost (nothing typed in the box) AND --busy is idle (no running turn). Anything else, "unknown" and
#      "none" included: "skipped: busy (<state>/<busy>)". Never into a busy pane;
#   5. scripts/lane-type.sh <lane> 'you have raven mail from <sender> — read your mailbox', LANE_TYPE_PAUSE=2: C-u, the
#      text, 2 s, Enter, the box read back. The line is fixed: a message body is never typed (a message is data).
#      Its status is reported ("typed and submitted" / "typed, NOT confirmed (lane-type exit N)").
# <sender> is the --as value (default: $RAVEN_AS or "an agent"), cut to [A-Za-z0-9._-].
#
# Env: RAVEN_BIN (raven), DREAMTEAM_STATE (~/.local/state/dreamteam), RAVEN_WAKE_GAP (300), RAVEN_WAKE_NEVER,
#   RAVEN_WAKE_LANE_TYPE, RAVEN_WAKE_REGISTRY (tests), DREAMTEAM_HOST (host name), DREAMTEAM_TMUX_SOCKET (tmux -L).
# Tests: tests/test-raven-send-wake.sh (stub raven, tmux, lane-type, registry); mutants: tests/perturb-raven-send-wake.sh.
set -uo pipefail
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
PANE_PLAIN="$ROOT/scripts/lib/pane_plain.py"
RAVEN="${RAVEN_BIN:-raven}"
STATE="${DREAMTEAM_STATE:-$HOME/.local/state/dreamteam}"
LANE_TYPE="${RAVEN_WAKE_LANE_TYPE:-$ROOT/scripts/lane-type.sh}"
REGISTRY="${RAVEN_WAKE_REGISTRY:-$ROOT/scripts/lane-registry.sh}"
GAP="${RAVEN_WAKE_GAP:-300}"; [[ "$GAP" =~ ^[0-9]+$ ]] || GAP=300
NEVER="${RAVEN_WAKE_NEVER:-sen jp-eb lead team-lead}"

wake=0; args=()
for a in "$@"; do
  if [ "$a" = --wake ]; then wake=1; else args+=("$a"); fi
done
[ "${#args[@]}" -ge 1 ] || { echo "usage: raven-send.sh [--wake] [raven send flags] <agent> <text…>" >&2; exit 22; }

# the sender and the lane: the value of --as/-as, and the first word that is no flag (flags that take a value are skipped with it)
sender="${RAVEN_AS:-an agent}"; lane=""; dry=0; k=0
while [ "$k" -lt "${#args[@]}" ]; do
  w="${args[$k]}"
  case "$w" in
    -as|--as) sender="${args[$((k + 1))]:-$sender}"; k=$((k + 2)); continue ;;
    -as=*|--as=*) sender="${w#*=}" ;;
    -dry-run|--dry-run) dry=1 ;;
    -kind|--kind|-reply-to|--reply-to|-ttl|--ttl|-service-key|--service-key|-socket|--socket) k=$((k + 2)); continue ;;
    -*) ;;
    *) lane="$w"; break ;;
  esac
  k=$((k + 1))
done

timeout -k 5 60 "$RAVEN" send "${args[@]}"
rc=$?
[ "$wake" = 1 ] || exit "$rc"
[ "$rc" = 0 ] && [ "$dry" = 0 ] || exit "$rc"

say() { echo "raven-send: wake $lane: $1" >&2; exit "$rc"; }
[[ "$lane" =~ ^[A-Za-z0-9][A-Za-z0-9._-]{0,63}$ ]] || { lane="${lane:-?}"; say "skipped: not a plain lane name"; }

# 1. never the lead
for n in $NEVER; do [ "$lane" = "$n" ] && say "refused: the lead's pane is never typed into"; done
if [ -f "$ROOT/scripts/lib/lead-record.sh" ]; then
  # shellcheck disable=SC1091
  . "$ROOT/scripts/lib/lead-record.sh"
  if lead_record_read "$STATE/lead.session" 2>/dev/null && [ "${LR_PANE%%:*}" = "$lane" ]; then say "refused: the lead's pane is never typed into"; fi
fi

# 2. a lane of this host, and alive
host="${DREAMTEAM_HOST:-$(hostname -s 2>/dev/null)}"
rec=$(bash "$REGISTRY" get "$lane" 2>/dev/null) || say "skipped: not on this host (no lane record)"
case $'\n'"$rec"$'\n' in *$'\n'"host=$host"$'\n'*) ;; *) say "skipped: not on this host" ;; esac
bash "$REGISTRY" alive "$lane" >/dev/null 2>&1 || say "skipped: lane not alive"

# 3. not twice inside the gap
mkdir -p "$STATE/raven-wake" 2>/dev/null
mark="$STATE/raven-wake/$lane"; now=$(date +%s); last=0
[ -f "$mark" ] && [ ! -L "$mark" ] && read -r last < "$mark" 2>/dev/null
[[ "$last" =~ ^[0-9]+$ ]] || last=0
if [ "$last" -gt 0 ] && [ $((now - last)) -ge 0 ] && [ $((now - last)) -lt "$GAP" ]; then say "skipped: woken $((now - last)) s ago (gap $GAP s)"; fi

# 4. idle: the pane of the lane's session, read as a person would
tm() { tmux ${DREAMTEAM_TMUX_SOCKET:+-L "$DREAMTEAM_TMUX_SOCKET"} "$@"; }
pane=$(tm display-message -p -t "=$lane:" '#{pane_id}' 2>/dev/null)
[[ "$pane" =~ ^%[0-9]+$ ]] || say "skipped: no pane for the session"
[ -f "$PANE_PLAIN" ] || say "skipped: no pane reader"
cap=$(tm capture-pane -p -e -t "$pane" 2>/dev/null) || say "skipped: pane unreadable"
st=$(printf '%s\n' "$cap" | python3 -I "$PANE_PLAIN" --state 2>/dev/null)
bz=$(printf '%s\n' "$cap" | python3 -I "$PANE_PLAIN" --busy 2>/dev/null)
case "$st/$bz" in
  empty/idle|ghost/idle) ;;
  *) say "skipped: busy ($st/$bz)" ;;
esac

# 5. type the one fixed line
who=$(printf '%s' "$sender" | tr -c 'A-Za-z0-9._-' '_' | cut -c1-40); [ -n "$who" ] || who="an agent"
printf '%s\n' "$now" > "$mark.tmp.$$" 2>/dev/null && mv -f "$mark.tmp.$$" "$mark" 2>/dev/null || rm -f "$mark.tmp.$$" 2>/dev/null
if LANE_TYPE_PAUSE=2 bash "$LANE_TYPE" "$lane" "you have raven mail from $who — read your mailbox" >/dev/null 2>&1; then
  say "typed and submitted"
else
  lrc=$?; say "typed, NOT confirmed (lane-type exit $lrc)"
fi
