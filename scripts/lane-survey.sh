#!/usr/bin/env bash
# lane-survey.sh: one line per lane pane: ctx, busy, walled, dialog, idle, and what its input box holds.
#   scripts/lane-survey.sh SESSION... [--host HOST SESSION...]...
# Sessions before any --host are read on this host; sessions after `--host H` are read on H over ssh.
# walled = a wall phrase in the last 3 non-empty lines; idle = prompt shown and not busy (2026-12-21: a stale
# "Continuing automatically" higher up read as a live wall).
set -u
survey() {  # $1 = session name, stdin = pane capture
  local p; p=$(grep -v '^\s*$'); local last3; last3=$(echo "$p" | tail -3)
  local ctx busy walled dialog idle box typed
  ctx=$(echo "$p" | grep -oE 'ctx [0-9]+%' | tail -1)
  busy=$(echo "$p" | grep -c 'esc to interrupt')
  walled=$(echo "$last3" | grep -ciE 'usage limit|limit reached|Continuing automatically|429|temporarily limiting|Resend your message')
  dialog=$(echo "$p" | grep -c '❯ 1\.')
  idle=0; [ "$busy" = 0 ] && echo "$p" | tail -6 | grep -q '^❯' && idle=1
  typed=$(echo "$p" | grep '^❯' | tail -1 | sed 's/^❯ *//')
  box=empty; [ -n "$typed" ] && box=typed
  printf '%-20s %-8s busy=%s walled=%s dialog=%s idle=%s box=%s typed="%s"\n' "$1" "${ctx:-?}" "$busy" "$walled" \
    "$dialog" "$idle" "$box" "$(printf '%s' "$typed" | cut -c1-60)"
}
host=""
while [ $# -gt 0 ]; do
  case "$1" in
    --host) host="${2:?--host needs a host}"; shift 2; continue ;;
    -h|--help) sed -n '2,6p' "$0"; exit 0 ;;
  esac
  if [ -z "$host" ]; then
    tmux capture-pane -p -t "$1" 2>/dev/null | survey "$1"
  else
    timeout -k 5 30 ssh "$host" "tmux capture-pane -p -t $(printf '%q' "$1")" 2>/dev/null | survey "$1"
  fi
  shift
done
