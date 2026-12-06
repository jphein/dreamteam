#!/usr/bin/env bash
# poke.sh — immediate message delivery to a dreamteam agent by typing into its
# tmux pane, bypassing SendMessage's "delivered at next tool round" lag.
#
# WHY: SendMessage (built-in) queues until the TARGET agent's next tool round, so a
# busy or idle agent receives it late; and background forks are not name-addressable
# via SendMessage at all (only by agentId). `poke` resolves the agent's pane and
# types the message straight in (as if a human typed it), so it lands immediately
# AND works by NAME for any agent — forks included.
#
# SCOPE: use `poke` for SHORT, single-line nudges/unblocks ("run X now", "you're
# unblocked", "report status"). Use SendMessage for full multi-line briefs (poke
# submits on Enter, so newlines would split a long message).
#
# PANE RESOLUTION (#35): resolve FRESH per call via pane-peek.sh (pid-ancestry:
# roster NAME→pid→owning pane across every tmux socket — the #32 technique), which
# also carries an @handle-footer fallback so forks (not in the roster) still resolve.
# We then print the pane pane-peek ACTUALLY resolved — never a stale/guessed index.
# If pane-peek is unavailable we fall back to a self-contained @handle scan so poke
# still works standalone.
#
# SUBMIT VERIFICATION (#28): a fixed `sleep` before Enter is a timing GUESS — when the
# target is mid-turn the Enter can arrive while the TUI is still ingesting the paste,
# so the text lands on the `❯` input line but never submits ("queued-without-submit";
# observed live). Instead of a longer guess, we VERIFY: after each Enter we re-capture
# the pane and check whether our message is still sitting on the bottom-most `❯` input
# line. If so we retry Enter; if a queued-acceptance indicator appears we stop (the
# message was taken, will deliver at turn end — retrying would double-submit); and if
# it never submits after N attempts we exit NON-ZERO with a real failure — never a
# silent "poked".
#
# THE ONE TYPING PATH (issue 339). Six lines typed by hand into a lane on 2026-12-04 stayed unsent: the text and
# Enter went in ONE tmux command, and Claude Code takes keys that arrive in one burst as a paste, in which Enter is
# a newline. Measured 2026-12-05 on a real pane (Claude Code 2.1.337, private tmux server, the session transcript
# as the witness): text and Enter in one command, typed just after another prompt was submitted: 3 of 3 left typed
# in the box and never sent; on an idle pane 1 of 6 never reached the transcript. Text, a pause, then Enter as its
# OWN command: every line taken (0, 0.05, 0.3 and 2 s on an idle pane, 6 of 6 each; 0.3 and 2 s after a submit, 3 of
# 3 each). On two real lanes the same day a line of about 400 characters was still shown in the box 3 s after Enter
# and gone about 4 s later. So this script:
#   1. reads the box first (scripts/lib/pane_plain.py --state); no input box on screen = nothing typed, exit 5;
#      text already typed there is cleared with C-u and PRINTED, so it is never lost silently;
#   2. types the text alone, waits POKE_PAUSE (2 s), and sends Enter as its own command;
#   3. reads the box back by polling for POKE_READBACK_POLLS x POKE_STEP (16 x 0.5 s = 8 s, above the 5 s measured
#      need): empty, a faint suggestion or the queued hint = taken; our text still typed after the whole poll =
#      one more Enter and one more poll (POKE_SUBMIT_RETRIES); then "typed, NOT submitted" (exit 4). A box that
#      went away during the poll is "no box, submission unknown" (exit 5): unknown is never reported as taken.
# A LANE THAT IS NO TEAMMATE, ON THIS HOST: the one pane of the tmux session of its exact name (all windows).
# A LANE ON ANOTHER HOST: when no local pane is found, the mail bridge's presence answer (`raven presence`) names
# the lane's host; the same protocol then runs tmux THERE over ssh, against the one pane of the tmux session that
# carries the lane's exact name. The box is read here, from the capture ssh brings back.
#
# Usage: poke.sh [--dry-run] <agent-name> <message...>
#   --dry-run : resolve + show the target pane, do NOT type (safe to test live).
# Env: POKE_PAUSE, POKE_STEP, POKE_READBACK_POLLS, POKE_SUBMIT_RETRIES (default 4), DREAMTEAM_PANE_PEEK (resolver
#   path), POKE_RAVEN, POKE_SSH, POKE_HOST (seams for the tests).
# Exit: 0 taken · 3 no pane · 4 typed, NOT submitted · 5 no input box (before: nothing typed; after: unknown) · 22 usage.
set -euo pipefail
ROOT="${CLAUDE_PLUGIN_ROOT:-$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)}"
PANE_PEEK="${DREAMTEAM_PANE_PEEK:-$ROOT/scripts/pane-peek.sh}"
RETRIES="${POKE_SUBMIT_RETRIES:-4}"
PAUSE="${POKE_PAUSE:-2}"                              # between the typed text and Enter (measured, see the header)
STEP="${POKE_STEP:-0.5}"                              # between two looks at the box after Enter
POLLS="${POKE_READBACK_POLLS:-16}"                    # looks per Enter: 16 x 0.5 s = 8 s
PANE_PLAIN="$ROOT/scripts/lib/pane_plain.py"
HOST="${POKE_HOST:-$(hostname -s 2>/dev/null || hostname)}"

dry=0
[ "${1:-}" = "--dry-run" ] && { dry=1; shift; }
agent="${1:?usage: poke.sh [--dry-run] <agent-name> <message...>}"; shift
agent="${agent#@}"                                   # tolerate `@name`
msg="$*"
[ -n "$msg" ] || { echo "poke: empty message" >&2; exit 22; }
# one line of text: a control character (a newline, a tab, ESC) is a key to the pane, not text, and has no safe
# spelling for a remote shell either
case "$msg" in *[[:cntrl:]]*) echo "poke: the message holds a control character (a line break, a tab, an escape): one plain line only, nothing typed" >&2; exit 22 ;; esac

# ── resolve the pane FRESH (#35) ─────────────────────────────────────────────
socket=""; pane=""
if [ -f "$PANE_PEEK" ]; then
  # pane-peek --json → {found, socket (full path), pane (addr)}; pid-ancestry + @handle.
  read -r pk_found socket pane < <(
    bash "$PANE_PEEK" --json "$agent" 2>/dev/null | python3 -c '
import json,sys
try: d=json.load(sys.stdin)
except Exception: print("0 - -"); sys.exit(0)
print(("1" if d.get("found") else "0"), d.get("socket") or "-", d.get("pane") or "-")
' 2>/dev/null || echo "0 - -")
  [ "${pk_found:-0}" = "1" ] || { socket=""; pane=""; }
  [ "$pane" = "-" ] && pane=""
  [ "$socket" = "-" ] && socket=""
fi
if [ -z "$pane" ] && [ ! -f "$PANE_PEEK" ]; then
  # fallback ONLY when pane-peek is absent (else its own @handle fallback already ran):
  # the canonical resolver's STRUCTURAL footer scan across ALL sockets (issue #53/#61) —
  # replaces the old lax default-socket-only two-grep that false-matched a pane merely
  # DISPLAYING "@name" (the #61 self-poke → wrong-pane delivery).
  # shellcheck source=lib/pane-resolve.sh
  . "$ROOT/scripts/lib/pane-resolve.sh"
  pr_sweep_panes
  if hit="$(pr_resolve_footer "$agent")"; then
    socket="${hit%%$'\t'*}"; pane="${hit##*$'\t'}"
  fi
fi
# ── a lane on THIS host that is no teammate: the tmux session of its exact name ─────────────────────────────
# A lane the lead started (scripts/lane-launch.sh) is a tmux session named after the lane; it is in no team roster
# and may have no presence row (found 2026-12-05: a lane signing its mail through the host's own mailbox had none,
# and poke answered "no live pane" from the host it runs on). The rule is the remote one: the ONE pane of the
# session of that exact name, counted over all its windows, on the default tmux server. Several panes are a
# refusal; no such session goes on to the presence answer.
if [ -z "$pane" ] && [[ "$agent" =~ ^[A-Za-z0-9][A-Za-z0-9_.-]*$ ]]; then
  mapfile -t lp < <(tmux list-panes -s -t "=$agent:" -F '#{pane_id}' 2>/dev/null)
  if [ "${#lp[@]}" = 1 ] && [[ "${lp[0]}" =~ ^%[0-9]+$ ]]; then socket=""; pane="${lp[0]}"
  elif [ "${#lp[@]}" -gt 1 ]; then
    echo "poke: the tmux session '${agent}' on this host has ${#lp[@]} panes in all its windows (exactly one is needed): not typed" >&2; exit 3
  fi
fi
# ── a lane on ANOTHER host: the bridge's presence answer names the host; tmux runs there over ssh ──────────
remote=""
# one word for the REMOTE shell, whatever shell that is: POSIX single quotes, a quote inside spelled '\'' (bash's
# printf %q may answer in $'…' form, which sh and dash do not read: a quoting difference is an injection)
shq() { local w=${1//\'/\'\\\'\'}; printf "'%s' " "$w"; }
rssh() { if [ -n "${POKE_SSH:-}" ]; then $POKE_SSH "$@"; else ssh -o BatchMode=yes -o ConnectTimeout=8 "$@"; fi; }
if [ -z "$pane" ] && [[ "$agent" =~ ^[A-Za-z0-9][A-Za-z0-9_.-]*$ ]]; then
  raven="${POKE_RAVEN:-}"
  if [ -z "$raven" ]; then if command -v raven >/dev/null 2>&1; then raven=raven; else raven="$HOME/.local/bin/raven"; fi; fi
  # awk reads the table TO ITS END (no early exit): leaving at the first match closes the pipe on a presence that
  # is still printing, and under pipefail that failure emptied the answer for every lane not near the table's end
  # (found live 2026-12-05: one lane resolved, the lane listed above it did not). The first matching row counts.
  rh="$($raven presence 2>/dev/null | awk -v n="$agent" '$1 == n && !seen { print $2; seen = 1 }')" || rh=""
  if [[ "$rh" =~ ^[a-z0-9][a-z0-9.-]*$ ]] && [ "$rh" != "$HOST" ]; then
    # the lane's pane: the ONE pane of the tmux session of its exact name (two panes = not guessed). -s counts the
    # WHOLE session: without it only the current window is listed, and a session with a second window would still
    # answer one pane. The colon stays: measured on tmux 3.4, `-t =name` with no colon also matches a session whose
    # name only STARTS with name, with or without -s; `-t =name:` is the exact session.
    mapfile -t rp < <(rssh "$rh" "tmux list-panes -s -t $(shq "=$agent:")-F '#{pane_id}'" 2>/dev/null)
    if [ "${#rp[@]}" = 1 ] && [[ "${rp[0]}" =~ ^%[0-9]+$ ]]; then remote="$rh"; pane="${rp[0]}"
    else echo "poke: @${agent} is on ${rh} by the bridge's presence, but its tmux session there has ${#rp[@]} panes in all its windows (exactly one is needed): not typed" >&2; exit 3; fi
  fi
fi
[ -n "$pane" ] || { echo "poke: no live pane found for @${agent}" >&2; exit 3; }

# tmux addressed at the resolved socket (empty ⇒ default server), or on the lane's host over ssh.
tmux_s() {
  if [ -n "$remote" ]; then local a line="tmux "; for a in "$@"; do line+=$(shq "$a")" "; done; rssh "$remote" "$line"
  elif [ -n "$socket" ]; then tmux -S "$socket" "$@"; else tmux "$@"; fi
}
disp="${remote:+${remote}:}${socket:+$(basename "$socket")@}${pane}"

if [ "$dry" = 1 ]; then
  echo "poke[dry-run]: would type into @${agent} at ${disp}:"
  echo "  ${msg}"
  exit 0
fi

# ── submit verification (#28) ────────────────────────────────────────────────
probe="${msg//$'\n'/ }"; probe="${probe:0:24}"       # fixed-string prefix, single-lined

# our message still sitting on the LIVE (bottom-most) ❯ input line ⇒ not submitted.
# Only TYPED text counts: Claude Code shows its predicted next prompt in the input box as a faint placeholder
# (SGR 2), and a plain capture cannot tell that from typed text. So the pane is captured WITH escape codes (-e) and
# read through scripts/lib/pane_plain.py, which drops faint text on the input line. Without python3 the old plain
# reading is used (it can only err towards "still there", i.e. one more Enter, never towards "submitted").
typed_on_input() {
  local t
  if t="$(tmux_s capture-pane -p -e -t "$pane" 2>/dev/null | python3 -I "$ROOT/scripts/lib/pane_plain.py" --typed 2>/dev/null)"; then
    printf '%s' "$t"
  else
    tmux_s capture-pane -p -t "$pane" 2>/dev/null | grep -F '❯' | tail -n1
  fi
}
still_on_input() {
  typed_on_input | grep -Fq "$probe"
}
# mid-turn queued-acceptance indicator near the input box ⇒ taken (don't re-Enter)
accepted_as_queued() {
  tmux_s capture-pane -p -t "$pane" 2>/dev/null | tail -n 6 \
    | grep -qiE 'queued|press up to edit'
}

# the box as it is: typed | queued | ghost | empty | none (no input box on screen, or the reader failed)
box_state() {
  local st
  st="$(tmux_s capture-pane -p -e -t "$pane" 2>/dev/null | python3 -I "$PANE_PLAIN" --state 2>/dev/null)" || st=none
  case "$st" in typed|queued|ghost|empty) printf '%s' "$st";; *) printf none;; esac
}

st="$(box_state)"
if [ "$st" = none ]; then
  echo "poke: NO INPUT BOX on screen for @${agent} at ${disp}: nothing typed (a dialog, a shell, or a screen the reader does not know; pane-peek ${agent})." >&2
  exit 5
fi
if [ "$st" = typed ]; then
  echo "poke: the box of @${agent} at ${disp} held typed text, cleared first: $(typed_on_input | head -c 300)" >&2
  tmux_s send-keys -t "$pane" C-u || { echo "poke: tmux could not clear the box of @${agent} at ${disp}: nothing typed" >&2; exit 3; }
fi
tmux_s send-keys -t "$pane" -l -- "$msg" || { echo "poke: tmux could not type into @${agent} at ${disp}: nothing sent (part of the text may be in the box; pane-peek ${agent})" >&2; exit 3; }
sleep "$PAUSE"                                        # the pause: text and Enter in one burst are a paste, Enter a newline
ok=0; last=typed
for _ in $(seq 1 "$RETRIES"); do
  # Enter as its OWN command, never in the text's
  tmux_s send-keys -t "$pane" Enter || { echo "poke: typed, NOT submitted: tmux could not send Enter to @${agent} at ${disp} (pane-peek ${agent})" >&2; exit 4; }
  for _ in $(seq 1 "$POLLS"); do
    sleep "$STEP"
    last="$(box_state)"
    case "$last" in
      empty|ghost|queued) ok=1; break ;;
      typed) if accepted_as_queued || ! still_on_input; then ok=1; break; fi ;;   # ours is gone: whatever is typed now is someone else's
      *) : ;;                                          # no box right now: look again
    esac
  done
  [ "$ok" = 1 ] && break
  [ "$last" = typed ] || break                         # no box after a whole poll: another Enter would be blind
done

if [ "$ok" != 1 ] && [ "$last" != typed ]; then
  echo "poke: typed into @${agent} at ${disp}, Enter sent, then NO INPUT BOX to read: submission UNKNOWN (pane-peek ${agent})." >&2
  exit 5
fi
if [ "$ok" != 1 ]; then
  echo "poke: typed, NOT submitted: @${agent} at ${disp} — message still on the ❯ input line after ${RETRIES} Enter attempts. Pane may be mid-turn/stuck; check it (pane-peek ${agent})." >&2
  exit 4
fi
echo "poked @${agent} -> ${disp}: ${msg}"
