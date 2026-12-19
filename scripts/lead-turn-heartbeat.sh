#!/bin/bash
# lead-turn-heartbeat.sh — Stop hook: one line of turn evidence for CHECK lead-output (scripts/lead-liveness-check.sh).
#
# The check needs proof the fleet lead TAKES TURNS. A file a timer rewrites proves only that the timer runs (the
# sen-watch heartbeat is rewritten every minute while its watch lives, stuck lead or not: xreview PR 497 r1 #1, ruled
# by the lead). So this hook writes "<epoch> turn <n>", n counting up by one, and ONLY at the end of a turn of the
# lead's own session: the session id on the hook's stdin must be the one lead.session records (lib/lead-record.sh).
# Any other session, unreadable input, or no usable lead.session writes nothing. Always exits 0: a hook that cannot
# write never blocks the turn.
#
# Wired in hooks/hooks.json on Stop (once per turn). Not on PostToolUse: a hook on every tool call of every session
# that loads this plugin would start a process each time, for the one session it is about.
#   LEAD_OUTPUT_HEARTBEAT  the file (default ~/.local/state/dreamteam/lead-turn.heartbeat; the check's default too)
#   LEAD_OUTPUT_RECORD     lead.session (default ${LEAD_WATCHDOG_STATE:-~/.local/state/dreamteam}/lead.session)
set -u
here=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd -P) || exit 0
HB="${LEAD_OUTPUT_HEARTBEAT:-$HOME/.local/state/dreamteam/lead-turn.heartbeat}"
RECORD="${LEAD_OUTPUT_RECORD:-${LEAD_WATCHDOG_STATE:-$HOME/.local/state/dreamteam}/lead.session}"
sid=$(head -c 65536 | jq -r '.session_id? // empty | strings' 2>/dev/null) || exit 0
[[ "$sid" =~ ^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$ ]] || exit 0
# shellcheck source=lib/lead-record.sh
. "$here/lib/lead-record.sh" 2>/dev/null || exit 0
lead_record_read "$RECORD" 2>/dev/null || exit 0
[ "$sid" = "$LR_SID" ] || exit 0
mkdir -p "$(dirname "$HB")" 2>/dev/null
exec 9>>"$HB.lock" 2>/dev/null || exit 0
flock -w 2 9 || exit 0
n=0
if [ -f "$HB" ] && [ ! -L "$HB" ]; then
    read -r _ word count < "$HB" 2>/dev/null
    [ "${word:-}" = turn ] && [[ "${count:-}" =~ ^[0-9]{1,12}$ ]] && n=$count
fi
printf '%s turn %s\n' "$(date +%s)" "$(( n + 1 ))" > "$HB.tmp.$$" 2>/dev/null && mv -f -- "$HB.tmp.$$" "$HB" 2>/dev/null
rm -f -- "$HB.tmp.$$" 2>/dev/null
exit 0
