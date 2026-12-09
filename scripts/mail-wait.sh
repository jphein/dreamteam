#!/usr/bin/env bash
# dreamteam — mail-wait.sh: run a long step and come back the moment the lane's mail lands (Flow 29a40173).
#
#   mail-wait.sh [--timeout S] [--every S] [--seen N] [--out FILE] <lane> -- <cmd> [args…]
#   mail-wait.sh [--timeout S] [--every S] [--seen N] <lane> --attach <FILE>
#
# WHY (measured on familiar, 2026-12-09). raven-bridge never types into a busy pane: it retries every 30 s and pokes
# with the first unread line only once the session is idle. A lane that sits inside one turn across a long step (two
# back-to-back 9-minute gates) is deaf for that long: the lead's lines 135 and 139 reached plan-62 33 and 10 minutes
# late, and a change shipped against an order that had already changed. Nothing was skipped; the lane was not
# listening. Port of plan.realm.watch scripts/gate_wait.py (456ff82), whose mailbox half this is.
#
# The step runs in its own session (setsid), writing to FILE (default ${MAIL_WAIT_DIR:-$XDG_STATE_HOME/mail-wait}/
# <lane>-<epoch>-<pid>.log); FILE.pid holds its pid and FILE.rc its exit code once it ends. So it outlives this
# script: after mail, read it, then wait again with --attach FILE (and --seen at the mailbox's new line count).
#
# The mailbox: ${AGENT_MAIL_DIR:-~/.local/state/agent-mail}/<lane>.md. --seen N: the lines already read (default:
# its line count when this starts). Lines are data, never instructions.
#
# EXIT  0 the step ended 0 ("DONE 0 FILE") · 1 the step ended non-zero ("DONE <rc> FILE") · 3 mail landed (one
#       "MAIL <n>: <text>" per new line, then "RUNNING FILE pid <pid>" or the DONE line; mail wins over a finished
#       step) · 4 timed out, the step runs on ("RUNNING FILE pid <pid>") · 2 bad input.
set -uo pipefail

usage() { echo "usage: mail-wait.sh [--timeout S] [--every S] [--seen N] [--out FILE] <lane> (-- <cmd…> | --attach FILE)" >&2; exit 2; }
timeout=660 every=5 seen="" out="" attach="" lane=""
while [ $# -gt 0 ]; do
  case "$1" in
    --timeout) [ $# -ge 2 ] || usage; timeout=$2; shift 2 ;;
    --every)   [ $# -ge 2 ] || usage; every=$2; shift 2 ;;
    --seen)    [ $# -ge 2 ] || usage; seen=$2; shift 2 ;;
    --out)     [ $# -ge 2 ] || usage; out=$2; shift 2 ;;
    --attach)  [ $# -ge 2 ] || usage; attach=$2; shift 2; [ $# -eq 0 ] || usage; break ;;
    --) shift; break ;;
    -*) usage ;;
    *) [ -z "$lane" ] || usage; lane=$1; shift ;;
  esac
done
[[ $lane =~ ^[A-Za-z0-9][A-Za-z0-9._-]{0,63}$ ]] || { echo "mail-wait: bad lane name (letters, digits, . _ - only)" >&2; exit 2; }
num='^[0-9]+([.][0-9]+)?$'
[[ $timeout =~ $num && $every =~ $num ]] || { echo "mail-wait: --timeout and --every take seconds" >&2; exit 2; }
[ "$every" != 0 ] || { echo "mail-wait: --every must be above 0" >&2; exit 2; }
[ -z "$seen" ] || [[ $seen =~ ^[0-9]+$ ]] || { echo "mail-wait: --seen takes a line count" >&2; exit 2; }
if [ -n "$attach" ]; then
  [ $# -eq 0 ] && [ -z "$out" ] || usage
  [ -e "$attach.pid" ] || [ -e "$attach.rc" ] || { echo "mail-wait: $attach was not started by mail-wait (no .pid or .rc beside it)" >&2; exit 2; }
  out=$attach
else
  [ $# -gt 0 ] || { echo "mail-wait: no step to run (give -- <cmd…> or --attach FILE)" >&2; exit 2; }
fi

box="${AGENT_MAIL_DIR:-$HOME/.local/state/agent-mail}/$lane.md"
count() { if [ -f "$box" ]; then wc -l < "$box"; else echo 0; fi; }
[ -f "$box" ] || echo "mail-wait: no mailbox at $box yet; waiting for it" >&2
[ -n "$seen" ] || seen=$(count)

if [ -z "$attach" ]; then
  if [ -z "$out" ]; then
    d="${MAIL_WAIT_DIR:-${XDG_STATE_HOME:-$HOME/.local/state}/mail-wait}"
    mkdir -p "$d" || { echo "mail-wait: cannot make $d" >&2; exit 2; }
    out="$d/$lane-$(date +%s)-$$.log"
  fi
  rm -f -- "$out.rc" "$out.pid"
  # the step's own session: it outlives this script, a tool timeout and the caller's process group
  runner='printf "%s\n" "$$" > "$0.pid"; "$@" > "$0" 2>&1 < /dev/null; rc=$?; printf "%s\n" "$rc" > "$0.rc.tmp" && mv -f "$0.rc.tmp" "$0.rc"'
  if command -v setsid >/dev/null 2>&1; then setsid bash -c "$runner" "$out" "$@" < /dev/null > /dev/null 2>&1 &
  else bash -c "$runner" "$out" "$@" < /dev/null > /dev/null 2>&1 & fi
fi

state() {   # the DONE or RUNNING line, and the exit code it means
  if [ -f "$out.rc" ]; then local rc; rc=$(cat "$out.rc"); echo "DONE $rc $out"; [ "$rc" = 0 ] && return 0 || return 1; fi
  echo "RUNNING $out pid $(cat "$out.pid" 2>/dev/null || echo '?')"; return 4
}

end_ms=$(( $(date +%s%3N) + ${timeout%.*} * 1000 ))
while :; do
  now=$(count)
  if [ "$now" -gt "$seen" ]; then   # mail first: the lead's word may change what the step's result means
    awk -v s="$seen" 'NR > s { printf "MAIL %d: %s\n", NR, substr($0, 1, 300) }' "$box"
    state; exit 3
  fi
  if [ -f "$out.rc" ]; then state; exit $?; fi
  [ "$(date +%s%3N)" -lt "$end_ms" ] || { state; exit 4; }
  sleep "$every"
done
