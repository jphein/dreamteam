#!/usr/bin/env bash
# dreamteam — sweep-remote-compact.sh: the lead's sweep, item 2 (a lane's context at 45 % or more gets /compact),
# for lanes that run on ANOTHER host. Flow row 19f0b211; friction a5db679.
#
# Why (2026-12-09): the sweep's item 2 walks `tmux list-panes -a` on the host it runs on, so a lane on serialhub sat at
# 47 % context for 7 h after two HANDOFF-then-compact orders; a session cannot compact itself, and the lead keyed it
# by hand over ssh. The lane registry names every lane's host, and poke.sh already types into a lane on another host
# over ssh with the pause + read-back protocol (issue 339); this script is the missing caller.
#
# Usage: sweep-remote-compact.sh [--dry-run]
#   For each registered, unparked lane whose host is not this one: read its pane over ssh (the ONE pane of the tmux
#   session of its exact name; two panes or none = said, not guessed), and when ctx >= threshold, the pane is idle
#   (pane_plain.py --busy says exactly `idle`: no "esc to interrupt" in the footer, no live spinner above the box, and
#   either a completion line or no line above the 8 it reads; `unknown` holds), its input box is empty or a faint
#   suggestion (pane_plain.py --state: never typed, queued or no box), no attempt was made in the last 30 min and no
#   send was confirmed in the last 6 h, all judged under the lane's lock (one pass at a time): `poke.sh <lane> /compact`.
#   Prints one line per lane acted on, held or unreadable, in the sweep's own wording:
#     pane <lane>@<host>: ctx N% → /compact sent (item 2)
#     pane <lane>@<host>: ctx N% → /compact held (busy | busy state unknown | busy state unread: <exit code + stderr,
#       or what the reader printed instead of one word> | queued | typed text in its box |
#       no input box | tried N min ago | another pass holds this lane | its lock cannot be opened in <dir>)
#     pane <lane>@<host>: UNREAD (<why>)      pane <lane>@<host>: ctx N% → /compact NOT taken (poke exit C)
#   ONE SEND PER 30 MIN (Flow 3010dc18, Sen 2026-12-18 15:3x): one lane got three /compacts in a day
#   and ubox0 two, sent mid-turn ("esc to interrupt" on screen, which the old spinner regex missed) and repeated every
#   pass because the 6 h marker was written only when poke.sh exited 0 (a /compact hides the input box, so poke's
#   read-back says "submission unknown", exit 5; the live marker dir held no marker at all). The attempt marker
#   (tried-<lane>) is written BEFORE poke runs, whatever its exit; the 6 h marker (nudged-<lane>) still follows a
#   confirmed send. A held pane is compacted on the first idle pass.
#   A lane that cannot be read is SAID, never skipped in silence. Exit 0 unless the registry cannot be read (1).
# Env (seams for the tests): SRC_REGISTRY (lane-registry.sh), SRC_SSH, SRC_POKE, SRC_PLAIN (pane_plain.py), SRC_HOST,
#   SRC_STATE (nudge markers and each lane's floor, lib/compact-floor.sh), SRC_THRESHOLD (45, the flat rule until a
#   lane's floor is measured; then floor + CF_ROOM, see lib/compact-floor.sh), SRC_HOLD (21600 s between nudges), SRC_RETRY_HOLD (1800 s between
#   attempts).
set -uo pipefail
ROOT="${CLAUDE_PLUGIN_ROOT:-$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)}"
REG="${SRC_REGISTRY:-$ROOT/scripts/lane-registry.sh}"
POKE="${SRC_POKE:-$ROOT/scripts/poke.sh}"
PLAIN="${SRC_PLAIN:-$ROOT/scripts/lib/pane_plain.py}"
# shellcheck source=lib/compact-floor.sh
. "$ROOT/scripts/lib/compact-floor.sh"
HOST="${SRC_HOST:-$(hostname -s 2>/dev/null || hostname)}"
ST="${SRC_STATE:-$HOME/.local/state/sweep-remote-compact}"
THR="${SRC_THRESHOLD:-45}"; HOLD="${SRC_HOLD:-21600}"; RETRY="${SRC_RETRY_HOLD:-1800}"
DRY=0; [ "${1:-}" = --dry-run ] && DRY=1
# the --busy read's stderr file (ef) is removed however the pass ends (xreview 618 r1 #2). Only an EXIT trap: an
# untrapped TERM or INT (sen-watch ends a slow pass with timeout's TERM) kills bash AT ONCE and still runs it, where a
# TERM trap would wait for the reader to end first. ${ef:-} keeps it safe under set -u before the first read.
ef=""
trap 'rm -f -- "${ef:-}"' EXIT
rssh() { if [ -n "${SRC_SSH:-}" ]; then $SRC_SSH "$@"; else ssh -o BatchMode=yes -o ConnectTimeout=8 "$@"; fi; }
shq() { local w=${1//\'/\'\\\'\'}; printf "'%s' " "$w"; }

# ctx_of < pane text: the lane's OWN context percent, from Claude Code's STATUS LINE only (ported from sen-sweep.sh;
# Flow 19994633). The old read took the LAST "ctx N%" anywhere in the pane, so a number quoted in the conversation
# ("ctx 80%") read as the lane's own. The status line has the full form "ctx N% (USED/TOTAL)" and is the FIRST such
# line below the input box's last frame rule (a line starting with "───", "╭─" or "╰─"); nothing above a rule counts,
# and the agents panel's free-text task lines below the status line do not either. Nothing found = empty = no compact.
ctx_of() {
  awk '/^[[:space:]]*(╭|╰)?───/ { seen = 1; c = ""; got = 0; next }
       seen && !got && match($0, /ctx [0-9]+% \([0-9.]+[kM]?\/[0-9.]+[kM]\)/) { c = substr($0, RSTART + 4, RLENGTH - 4); got = 1 }
       END { sub(/%.*/, "", c); print c }'
}

# send_one: called with the lane's lock held ($name, $tag, $ctx, $lk set by the loop): the 6 h and 30 min markers, the
# attempt marker, the send. poke runs with the lock's descriptor closed, so nothing it leaves behind holds the lane.
send_one() {
  local m="$ST/nudged-$name" a="$ST/tried-$name" now rc
  now=$(date +%s)
  if [ -f "$m" ] && [ $(( now - $(stat -c %Y "$m") )) -le "$HOLD" ]; then return; fi
  if [ -f "$a" ] && [ $(( now - $(stat -c %Y "$a") )) -lt "$RETRY" ]; then
    echo "pane $tag: ctx ${ctx}% → /compact held (tried $(( (now - $(stat -c %Y "$a")) / 60 )) min ago)"; return
  fi
  if [ "$DRY" = 1 ]; then echo "pane $tag: ctx ${ctx}% → would send /compact (dry run)"; return; fi
  # the attempt is recorded BEFORE the send, whatever poke's exit: no marker, no send
  touch "$a" 2>/dev/null || { echo "pane $tag: ctx ${ctx}% → /compact NOT sent (the attempt marker cannot be written in $ST)"; return; }
  cf_note_send "$ST" "$name" "$used"   # the next lower reading is this lane's floor (Flow fead7c7a)
  bash "$POKE" "$name" /compact >/dev/null 2>&1 {lk}>&-; rc=$?
  cf_note_sent "$ST" "$name" "$rc"   # an undelivered send reads no floor (review r1 on #877)
  if [ "$rc" = 0 ]; then touch "$m"; echo "pane $tag: ctx ${ctx}% → /compact sent (item 2)"
  else echo "pane $tag: ctx ${ctx}% → /compact NOT taken (poke exit $rc)"; fi
}

lanes=$(bash "$REG" list --all 2>/dev/null) || { echo "sweep-remote-compact: the lane registry cannot be read" >&2; exit 1; }
mkdir -p "$ST" 2>/dev/null
# a pass KILLed (timeout -k) cannot run its EXIT trap: so each pass also removes --busy stderr files older than 15 min
# that an ended pass left in $ST (a fresh one may belong to a pass still running, and is kept)
find "$ST" -maxdepth 1 -type f -name 'busy-err.*' -mmin +15 -delete 2>/dev/null
while IFS=$'\t' read -r name rhost parked _; do
  [ -n "$name" ] || continue
  [[ "$name" =~ ^[A-Za-z0-9][A-Za-z0-9_.-]*$ ]] && [[ "$rhost" =~ ^[a-z0-9][a-z0-9.-]*$ ]] || continue
  [ "$rhost" != "$HOST" ] && [ "$parked" != yes ] || continue
  tag="$name@$rhost"
  mapfile -t rp < <(rssh "$rhost" "tmux list-panes -s -t $(shq "=$name:")-F '#{pane_id}'" 2>/dev/null)
  if [ "${#rp[@]}" != 1 ] || [[ ! "${rp[0]}" =~ ^%[0-9]+$ ]]; then
    echo "pane $tag: UNREAD (its tmux session has ${#rp[@]} panes in all windows, or ssh failed)"; continue
  fi
  raw=$(rssh "$rhost" "tmux capture-pane -p -e -t ${rp[0]} -S -30" 2>/dev/null) || raw=""
  if [ -z "$raw" ]; then echo "pane $tag: UNREAD (capture failed)"; continue; fi
  out=$(printf '%s' "$raw" | python3 -I "$PLAIN" 2>/dev/null) || { echo "pane $tag: UNREAD (the pane reader failed)"; continue; }
  box=$(printf '%s' "$raw" | python3 -I "$PLAIN" --state 2>/dev/null) || { echo "pane $tag: UNREAD (the input-box reader failed)"; continue; }
  ctx=$(printf '%s\n' "$out" | ctx_of)
  used=""; total=""; read -r used total < <(printf '%s\n' "$out" | cf_used_total)
  [ -n "$used" ] && cf_note_read "$ST" "$name" "$used"
  [ -n "$ctx" ] && [ "$ctx" -ge "$THR" ] || continue
  # a lane with a measured floor re-arms only above floor + room (Flow fead7c7a): a compact cannot go under its floor
  floor=$(cf_floor "$ST" "$name")
  if [ -n "$floor" ] && [ -n "$total" ]; then
    arm=$(cf_arm_at "$ST" "$name" "$total" "$THR")
    if [ "$used" -lt "$arm" ]; then
      why=""; [ "$arm" -lt $(( floor + CF_ROOM )) ] && why=$(printf ', the %s %% cap' "$CF_CAP_PCT")
      [ "$arm" -gt $(( floor + CF_ROOM )) ] && why=$(printf ', the flat %s %%' "$THR")
      echo "pane $tag: ctx ${ctx}% → /compact held (under its floor $(cf_kilo "$floor") + room $(cf_kilo "$CF_ROOM"): re-arms at $(cf_kilo "$arm")$why)"
      continue
    fi
  fi
  # The --busy read keeps its exit code and the first of its stderr (Flow 93b17b4f, owner Sen 2026-12-23): a failed
  # reader used to be held as plain "busy". stderr goes to a mktemp file in the state dir, removed at once (and by the
  # EXIT trap above); its text is cut to printable bytes. If no file can be made, the read still runs
  # and the line says its stderr was not kept. A NUL in the answer is made visible (\001) BEFORE bash's command
  # substitution would drop it, so "i<NUL>dle" can never read as "idle" (xreview 618 r1 #1). brc and berr are set
  # afresh for every lane.
  brc=0; berr=""; ef=""
  if ef=$(mktemp -p "$ST" busy-err.XXXXXX 2>/dev/null); then
    turn=$(printf '%s' "$raw" | python3 -I "$PLAIN" --busy 2>"$ef" | tr '\000' '\001'); brc=$?
    berr=$(head -c 400 "$ef" 2>/dev/null | tr '\n\t' '  ' | tr -cd '[:print:]' | sed 's/  *$//' | cut -c1-160)
    rm -f -- "$ef"; ef=""
  else
    ef=""; turn=$(printf '%s' "$raw" | python3 -I "$PLAIN" --busy 2>/dev/null | tr '\000' '\001'); brc=$?; berr="its stderr not kept: no temp file in $ST"
  fi
  # idle means exactly the word "idle" from a reader that exited 0: anything else holds, and says what it was
  held=""
  case "$brc:$turn" in
    0:*$'\001'*) held="busy state unread: pane_plain.py --busy printed a NUL byte" ;;
    0:idle) case "$box" in empty|ghost) ;; queued) held=queued ;; typed) held="typed text in its box" ;; *) held="no input box" ;; esac ;;
    0:busy) held=busy ;;
    0:none) held="no input box" ;;
    0:unknown) held="busy state unknown" ;;
    0:) held="busy state unread: pane_plain.py --busy printed nothing" ;;
    0:*) held="busy state unread: pane_plain.py --busy printed $(printf '%s' "$turn" | wc -w) words, not one answer" ;;
    *) held="busy state unread: pane_plain.py --busy exit $brc${berr:+: $berr}" ;;
  esac
  if [ -n "$held" ]; then echo "pane $tag: ctx ${ctx}% → /compact held ($held)"; continue; fi
  # ONE pass at a time per lane (xreview 501 r1 #1): judging the markers, writing the attempt marker and the send are
  # one reservation, under the lane's lock. A lock held by another pass, or one that cannot be taken, holds the lane.
  if ! { exec {lk}>>"$ST/lock-$name"; } 2>/dev/null; then
    echo "pane $tag: ctx ${ctx}% → /compact held (its lock cannot be opened in $ST)"; continue
  fi
  if flock -n "$lk" 2>/dev/null; then send_one; else echo "pane $tag: ctx ${ctx}% → /compact held (another pass holds this lane)"; fi
  exec {lk}>&-
done <<< "$lanes"
exit 0
