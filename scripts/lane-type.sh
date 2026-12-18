#!/usr/bin/env bash
# lane-type.sh — type ONE line into the Claude Code pane of a tmux session and make sure it was SUBMITTED, not left in
# the input box. Sen 2026-12-17 15:1x; TOOLING-FRICTION rows 888589a (the lead's resume briefs) and 2026-12-17 09:19
# (the sweep's /compact): a long `send-keys -l` with Enter right after it is taken as a paste, the Enter is swallowed,
# and the line sits typed-not-sent while the sender logs it as sent.
#
#   lane-type.sh <session> <text…>      type the text, submit it, verify
#   lane-type.sh --compact <session>     type /compact, submit it, verify that compaction started
#
# Why beside poke.sh: poke resolves a TEAMMATE's pane (roster, pane-peek, raven presence, ssh) and is the path for
# messages to agents; lane-type takes a tmux SESSION name (a lane's session, the lead's own) on this host, which is
# what the sweep and the lead's resume briefs have in hand. The typing itself is poke's one path (dreamteam #350,
# poke.sh:190-205): C-u, the text alone with `send-keys -l`, a pause, Enter as its OWN command, the box read back.
#
# The steps:
#   1. the session's active pane is resolved ONCE to its pane id (%N); every key and read goes to that pane, so a pane
#      made active meanwhile cannot redirect the keys;
#   2. C-u (clear the box), then the text with send-keys -l, then LANE_TYPE_PAUSE (1 s), then Enter;
#   3. the pane is read every LANE_TYPE_STEP (0.5 s) for LANE_TYPE_WAIT (8 s; Sen 15:3x, poke measured a 400-char line
#      still drawn ~3 s after a good Enter, dreamteam 350, so a shorter wait could send a needless second Enter):
#        tmux capture-pane -p -e -t <pane> | scripts/lib/pane_plain.py --typed / --state / (plain);
#   4. if the box still holds the text after the whole wait, Enter ONCE more and read again for LANE_TYPE_WAIT;
#      never a third Enter;
#   5. exit 0 only when the box is empty (state empty, ghost or queued: our text left it) AND the submission is
#      visible: "esc to interrupt" (a turn is running) or a NEW prompt line with the text in the transcript (more such
#      lines than before the text was typed, the box's own line never counted). --compact needs a "Compacting" line,
#      read for up to LANE_TYPE_COMPACT_WAIT (25 s) once the box is empty, with no further Enter for it
#      that was not on screen before instead.
#   Otherwise exit 3 with "NOT submitted" and the box's text on stderr. Every tmux failure is 3, naming the step.
# The text is one line: a control character (newline, tab, ESC, CR) is refused (22) before any key is sent.
#
# Env: LANE_TYPE_PAUSE (1), LANE_TYPE_WAIT (8), LANE_TYPE_STEP (0.5), LANE_TYPE_COMPACT_WAIT (25): seconds; DREAMTEAM_TMUX_SOCKET (tmux -L);
#   CLAUDE_PLUGIN_ROOT (where scripts/lib/pane_plain.py is).
# Exit: 0 submitted and seen · 3 not submitted, unconfirmed, or a tmux step failed · 22 usage.
set -uo pipefail
ROOT="${CLAUDE_PLUGIN_ROOT:-$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)}"
PANE_PLAIN="$ROOT/scripts/lib/pane_plain.py"
PAUSE="${LANE_TYPE_PAUSE:-1}"; WAIT="${LANE_TYPE_WAIT:-8}"; STEP="${LANE_TYPE_STEP:-0.5}"; CWAIT="${LANE_TYPE_COMPACT_WAIT:-25}"
num='^[0-9]+([.][0-9]+)?$'
for v in "$PAUSE" "$WAIT" "$STEP" "$CWAIT"; do [[ "$v" =~ $num ]] || { echo "lane-type: LANE_TYPE_PAUSE/WAIT/STEP/COMPACT_WAIT must be seconds (got '$v')" >&2; exit 22; }; done

usage() { echo "usage: lane-type.sh <session> <text…> | lane-type.sh --compact <session>" >&2; exit 22; }
compact=0
if [ "${1:-}" = --compact ]; then compact=1; shift; [ "$#" -eq 1 ] || usage; sess=$1; text=/compact
else [ "$#" -ge 2 ] || usage; sess=$1; shift; text="$*"; fi
[[ "$sess" =~ ^[A-Za-z0-9][A-Za-z0-9._-]{0,63}$ ]] || { echo "lane-type: '$sess' is not a plain tmux session name" >&2; exit 22; }
[ -n "$text" ] || usage
case "$text" in *[[:cntrl:]]*) echo "lane-type: the text holds a control character (a newline, tab, ESC or CR): one line only, nothing typed" >&2; exit 22;; esac
[ -f "$PANE_PLAIN" ] || { echo "lane-type: no box reader at $PANE_PLAIN: nothing typed" >&2; exit 3; }

tm() { tmux ${DREAMTEAM_TMUX_SOCKET:+-L "$DREAMTEAM_TMUX_SOCKET"} "$@"; }
fail() { echo "lane-type: $sess: $1" >&2; exit 3; }

pane=$(tm display-message -p -t "=$sess:" '#{pane_id}' 2>/dev/null) || fail "tmux could not resolve the session's pane (step: resolve): no such session? nothing typed"
[[ "$pane" =~ ^%[0-9]+$ ]] || fail "tmux named no pane id for the session (step: resolve, got '$pane'): nothing typed"

probe="${text:0:24}"                                   # a fixed-string prefix: a long line wraps in the transcript
CAP=""
capture() { CAP=$(tm capture-pane -p -e -t "$pane" 2>/dev/null) || fail "tmux capture-pane failed (step: $1)"; }
state() { printf '%s\n' "$CAP" | python3 -I "$PANE_PLAIN" --state 2>/dev/null || echo none; }
typed() { printf '%s\n' "$CAP" | python3 -I "$PANE_PLAIN" --typed 2>/dev/null; }
plain() { printf '%s\n' "$CAP" | python3 -I "$PANE_PLAIN" 2>/dev/null; }
# echoes: prompt lines in the pane that carry the text, the input box's own line NOT counted (a line left typed by an
# earlier, swallowed send is in the box, not the transcript); compacting: lines that say "Compacting"
echoes() {
  local n; n=$(plain | grep -F -- "$probe" | grep -c '❯')
  if [ "$(state)" = typed ] && typed | grep -Fq -- "$probe"; then n=$((n - 1)); fi
  echo "$n"
}
compacting() { printf '%s\n' "$CAP" | grep -c 'Compacting'; }

# 1-2. clear, count the text's prompt lines already on screen (the baseline for "a new turn"), type, pause, Enter
tm send-keys -t "$pane" C-u || fail "tmux could not clear the box (step: C-u): nothing typed"
capture baseline; base=$(echoes); cbase=$(compacting)
tm send-keys -t "$pane" -l -- "$text" || fail "tmux could not type the text (step: type): part of it may be in the box"
sleep "$PAUSE"                                         # text and Enter in one burst are a paste, Enter a newline
tm send-keys -t "$pane" Enter || fail "typed, NOT submitted: tmux could not send Enter (step: Enter 1)"

# 3. read the box until it is decided or the wait is over. Sets RESULT: ok | stuck (our text still typed) | open
#    (box empty but nothing seen yet, or no box, or someone else's text)
look() {   # look SECONDS
  local polls i st
  polls=$(python3 -I -c 'import sys, math; print(max(1, math.ceil(float(sys.argv[1]) / float(sys.argv[2]))) if float(sys.argv[2]) > 0 else 1)' "$1" "$STEP")
  RESULT=open
  for i in $(seq 1 "$polls"); do
    sleep "$STEP"
    capture "read-back"
    st=$(state); BOX=$(typed)
    if [ "$st" = typed ]; then
      if printf '%s' "$BOX" | grep -Fq -- "$probe"; then RESULT=stuck; else RESULT=open; fi
      continue
    fi
    case "$st" in
      empty|ghost|queued)
        if [ "$compact" = 1 ]; then
          [ "$(compacting)" -gt "$cbase" ] && { RESULT=ok; return; }
        else
          printf '%s\n' "$CAP" | grep -qi 'esc to interrupt' && { RESULT=ok; return; }
          [ "$(echoes)" -gt "$base" ] && { RESULT=ok; return; }
        fi
        RESULT=open ;;
      *) RESULT=open ;;                                # no box on screen right now: look again
    esac
    : "$i"
  done
}
BOX=""
look "$WAIT"
if [ "$RESULT" = stuck ]; then                         # 4. still in the box after the whole wait: ONE more Enter
  tm send-keys -t "$pane" Enter || fail "typed, NOT submitted: tmux could not send Enter (step: Enter 2)"
  look "$WAIT"
fi
# 5. --compact: the box left the text but 'Compacting' is not drawn yet. Claude Code can take several seconds more before
#    it draws it (Sen 16:3x, serialhub: 'NOT submitted' at 8 s, 'Compacting' a few seconds later, the compact had taken).
#    Keep READING up to LANE_TYPE_COMPACT_WAIT (25 s) in all; never another Enter for it: a box that is empty has nothing
#    to submit, and a second /compact would queue a second compaction.
if [ "$compact" = 1 ] && [ "$RESULT" = open ]; then
  more=$(python3 -I -c 'import sys; print(max(0.0, float(sys.argv[1]) - float(sys.argv[2])))' "$CWAIT" "$WAIT")
  [ "$more" != 0.0 ] && look "$more"
fi
if [ "$RESULT" = ok ]; then
  echo "lane-type: $sess ($pane): submitted: $text"
  exit 0
fi
if [ "$RESULT" = stuck ]; then
  echo "lane-type: $sess ($pane): NOT submitted: the text is still in the input box after two Enters; box: $(printf '%s' "$BOX" | head -c 300)" >&2
elif [ "$compact" = 1 ]; then
  echo "lane-type: $sess ($pane): NOT submitted (unconfirmed): no 'Compacting' on screen within ${CWAIT} s; box: $(printf '%s' "$BOX" | head -c 300)" >&2
else
  echo "lane-type: $sess ($pane): NOT submitted (unconfirmed): neither 'esc to interrupt' nor the new prompt line is on screen, or the box holds other text; box: $(printf '%s' "$BOX" | head -c 300)" >&2
fi
exit 3
