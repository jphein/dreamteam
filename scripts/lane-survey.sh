#!/usr/bin/env bash
# lane-survey.sh: one line per lane pane: ctx, busy, walled, dialog, idle, and what its input box holds.
#   scripts/lane-survey.sh SESSION... [--host HOST SESSION...]...
# Sessions before any --host are read on this host; sessions after `--host H` are read on H over ssh.
# Line: <session> <ctx> busy=<busy|idle|unknown|none> walled=N dialog=N idle=0|1 box=<state> typed="<text>"
#   box: typed | queued | ghost | empty | none (no input box on screen) | UNREAD (the reader failed: no claim)
#
# The input box and the busy state are read ONLY by scripts/lib/pane_plain.py, on a capture taken WITH escape codes
# (capture-pane -p -e). Claude Code shows its predicted next prompt in the box as a FAINT placeholder; a capture
# without -e drops the attribute, and the suggestion reads as text someone typed and never sent (2026-12-22: the
# lead's sweep submitted such a suggestion once, read from a raw capture). There is no fallback reader: a missing or
# failing pane_plain.py reports UNREAD, never typed text. LANE_SURVEY_PANE_PLAIN overrides the reader's path.
# walled = a wall phrase in the last 3 non-empty lines of the plain text (2026-12-21: a stale "Continuing
# automatically" higher up read as a live wall).
set -u
PANE_PLAIN="${LANE_SURVEY_PANE_PLAIN:-$(cd "$(dirname "$0")" && pwd)/lib/pane_plain.py}"

reader() {  # $1 = pane_plain mode flag, stdin = raw capture; prints the result; non-zero when the reader failed
  [ -f "$PANE_PLAIN" ] || return 3
  python3 -I "$PANE_PLAIN" "$@"
}

survey() {  # $1 = session name, $2 = raw capture (with escape codes)
  local raw="$2" plain p last3 ctx walled dialog busy box typed idle
  plain=$(printf '%s\n' "$raw" | reader) || plain=$(printf '%s\n' "$raw" | sed 's/\x1b\[[0-9;:]*[A-Za-z]//g')
  p=$(printf '%s\n' "$plain" | grep -v '^\s*$'); last3=$(printf '%s\n' "$p" | tail -3)
  ctx=$(printf '%s\n' "$p" | grep -oE 'ctx [0-9]+%' | tail -1)
  walled=$(printf '%s\n' "$last3" | grep -ciE 'usage limit|limit reached|Continuing automatically|429|temporarily limiting|Resend your message')
  dialog=$(printf '%s\n' "$p" | grep -c '❯ 1\.')
  busy=$(printf '%s\n' "$raw" | reader --busy 2>/dev/null) || busy=UNREAD
  case "$busy" in busy|idle|unknown|none) ;; *) busy=UNREAD ;; esac
  box=$(printf '%s\n' "$raw" | reader --state 2>/dev/null) || box=UNREAD
  case "$box" in typed|queued|ghost|empty|none) ;; *) box=UNREAD ;; esac
  typed=""
  if [ "$box" = typed ]; then
    typed=$(printf '%s\n' "$raw" | reader --typed 2>/dev/null | head -n 1) || { box=UNREAD; typed=""; }
  fi
  idle=0; [ "$busy" = idle ] && idle=1
  printf '%-20s %-8s busy=%s walled=%s dialog=%s idle=%s box=%s typed="%s"\n' "$1" "${ctx:-?}" "$busy" "$walled" \
    "$dialog" "$idle" "$box" "$(printf '%s' "$typed" | tr -d '"' | cut -c1-60)"
}

one() {  # $1 = host ("" = here), $2 = session
  local raw
  if [ -z "$1" ]; then
    raw=$(tmux capture-pane -p -e -t "$2" 2>/dev/null) || { printf '%-20s no-pane\n' "$2"; return; }
  else
    raw=$(timeout -k 5 30 ssh "$1" "tmux capture-pane -p -e -t $(printf '%q' "$2")" 2>/dev/null) \
      || { printf '%-20s no-pane (%s)\n' "$2" "$1"; return; }
  fi
  survey "$2" "$raw"
}

host=""
while [ $# -gt 0 ]; do
  case "$1" in
    --host) host="${2:?--host needs a host}"; shift 2; continue ;;
    -h|--help) sed -n '2,6p' "$0"; exit 0 ;;
  esac
  one "$host" "$1"
  shift
done
