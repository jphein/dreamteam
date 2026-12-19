#!/usr/bin/env bash
# dreamteam — CHECK mail-from: did any mail of the last 24 h reach a mailbox on this host from the bare sender `agent`?
# (docs/CHECKS.md; Flow row e57241c9)
#
#   mail-from-check.sh
#
# agent-mail names the sender from AGENT_MAIL_FROM and falls back to `agent`. Two ways to leave a bare-agent line that
# nobody can tell from any other lane's: the variable is unset (a session started by hand, a resume), or the lane sends
# THROUGH ssh from another host: agent-mail resolves the sender with `raven where <name> --host <the host agent-mail
# RUNS on>`, so over `ssh familiar agent-mail send` a lane that lives on serialhub is not found and the mail goes out as
# the host's default agent (found 2026-12-09 13:0x: the variable set INSIDE the ssh command changed nothing). On
# 2026-12-09 2273 of sen.md's mails read from=agent, and ubox0 lost money's reply for 25 minutes in agent-familiar.md.
# lane-launch.sh and lane-relaunch.sh now export AGENT_MAIL_FROM=<lane>; a lane sends from its own host
# (`AGENT_MAIL_FROM=<lane> agent-mail send sen@familiar …`); this check shows what still slips past both.
#
# Line:  CHECK mail-from[-<host>] ok   · no mail from=agent in the last 24 h (N mailboxes read) · daily, owner Sen
#        CHECK …                  warn · N mails in 24 h came from=agent (landed in sen 12, newest 12-18 13:28 raven <id>;
#                                        plan-chat 1, newest …): <what to do> · …   (the mailbox is the RECIPIENT)
#        CHECK …                  fail · <mailbox dir | mailbox> unreadable · …                (unknown is never ok)
#
# Dir: $AGENT_MAIL_DIR, else ~/.local/state/agent-mail (each host reads its own mailboxes: a mail is appended on the
#      recipient's host). Window: $DREAMTEAM_MAIL_FROM_HOURS (whole hours, default 24).
# Exit: 0 line published (any status) · 1 line not published · 22 bad argument.
set -uo pipefail
ROOT="${CLAUDE_PLUGIN_ROOT:-$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)}"
# shellcheck disable=SC1091
. "$ROOT/scripts/lib/check-line.sh"
[ "$#" -eq 0 ] || { echo "usage: mail-from-check.sh" >&2; exit 22; }

NAME=$(check_name mail-from)
OWNER="daily, owner Sen"
HOURS="${DREAMTEAM_MAIL_FROM_HOURS-24}"
if ! { [[ "$HOURS" =~ ^[0-9]{1,4}$ ]] && [ "$((10#$HOURS))" -gt 0 ]; }; then
  check_line "$NAME" fail "the window setting is not a whole number of hours above zero" "$OWNER"; exit $?
fi
HOURS=$((10#$HOURS))
DIR="${AGENT_MAIL_DIR:-$HOME/.local/state/agent-mail}"
READER="${DREAMTEAM_MAIL_FROM_READER:-$ROOT/scripts/lib/mail_from.py}"
NOW_ARGS=(); [ -n "${DREAMTEAM_MAIL_NOW:-}" ] && NOW_ARGS=(--now "$DREAMTEAM_MAIL_NOW")   # a test seam: the clock

err=$(mktemp "${TMPDIR:-/tmp}/mail-from.XXXXXX") || { check_line "$NAME" fail "no room for a temp file" "$OWNER"; exit $?; }
trap 'rm -f "$err"' EXIT
out=$(python3 -I "$READER" "$DIR" --hours "$HOURS" "${NOW_ARGS[@]}" 2> "$err"); rc=$?
case "$rc" in
  0) ;;
  3|4) check_line "$NAME" fail "$(head -c 200 "$err" | tr '\n' ' ')" "$OWNER"; exit $? ;;
  *) check_line "$NAME" fail "the mail reader failed (exit $rc)" "$OWNER"; exit $? ;;
esac
total=$(printf '%s\n' "$out" | awk -F'\t' '$1=="TOTAL"{print $2}')
files=$(printf '%s\n' "$out" | awk -F'\t' '$1=="TOTAL"{print $4}')
if ! [[ "$total" =~ ^[0-9]+$ && "$files" =~ ^[0-9]+$ ]]; then
  check_line "$NAME" fail "the mail reader answered nothing readable" "$OWNER"; exit $?
fi
if [ "$files" -eq 0 ]; then
  check_line "$NAME" fail "no mailbox found in $DIR (an instrument that sees nothing has measured nothing)" "$OWNER"; exit $?
fi
if [ "$total" -eq 0 ]; then
  check_line "$NAME" ok "no mail from=agent in the last ${HOURS} h ($files mailboxes read)" "$OWNER"; exit $?
fi
# Each entry names the mailbox the mails LANDED in (the recipient: the sender is exactly what a bare-agent line cannot
# tell; Sen 12-19 08:2x read "sen 4" as four of the lead's own sends, and they were status-relay.service's alerts), then
# its newest such mail by time and raven id, so the line leads to the mail with one grep.
top=$(printf '%s\n' "$out" | awk -F'\t' '$1!="TOTAL"{print $2"\t"$1"\t"$3"\t"$4}' | sort -t "$(printf '\t')" -k1,1rn -k2,2 | head -5 |
  awk -F'\t' '{s=$2" "$1", newest "$3; if ($4 != "-") s=s" raven "$4; printf "%s%s", (NR>1?"; ":""), s}')
check_line "$NAME" warn "$total mails in the last ${HOURS} h came from=agent (landed in $top): a sender with AGENT_MAIL_FROM unset, or one that sent through ssh from another host; start the lane with lane-launch.sh (it exports the lane's name) and send from the lane's OWN host (AGENT_MAIL_FROM=<lane> agent-mail send <to>@<host>), and a service unit sets AGENT_MAIL_FROM to its registered raven name, because the sender must be a raven agent registered where agent-mail runs" "$OWNER"
exit $?
