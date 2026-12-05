#!/usr/bin/env bash
# dreamteam — probe: poke.sh typing into a REAL Claude Code pane on THIS host from ANOTHER host over ssh (issue
# 339). By hand, NOT under tests/run.sh: it starts a real session and needs a second host that can ssh back here.
#
#   tests/probe-poke-remote.sh <driver-host>
#
# Here (the lane's host): a throwaway tmux session with a real `claude` in a throwaway directory.
# There (the driver): a COPY of this tree's scripts in a cache dir, and a stand-in for the bridge's presence answer
# that names this host for the session. Everything else is real: ssh, tmux, the box, the reader.
# The witness of "taken" is the session's own TRANSCRIPT on this host, never the box alone.
#   1. a short line                         → exit 0, "poked … <this host>:%N", the line is in the transcript
#   2. a line of about 400 characters       → the same (the box shows it longer after Enter; the poll waits)
#   3. a line full of shell characters      → in the transcript byte for byte; nothing ran here or there
#   4. a session with no Claude (a shell)   → exit 5, nothing typed
#   5. a line typed WHILE A TURN RUNS       → exit 0, and in the transcript once the turn has ended
#   6. the session given a second window    → exit 3, nothing typed
set -uo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"; D=${1:?usage: probe-poke-remote.sh <driver-host>}
[[ "$D" =~ ^[a-z0-9][a-z0-9.-]*$ ]] || { echo "bad host" >&2; exit 22; }
command -v claude >/dev/null && command -v tmux >/dev/null || { echo "needs claude and tmux" >&2; exit 2; }
ME=$(hostname -s); N="pokeprobe-$$"; NS="pokeprobe-sh-$$"
T=$(mktemp -d "$HOME/.cache/pokeprobe.XXXXXX") || exit 2
RD=$(ssh -o BatchMode=yes "$D" 'mktemp -d "$HOME/.cache/pokeprobe.XXXXXX"') || { echo "cannot reach $D" >&2; exit 2; }
[[ "$RD" == /*/.cache/pokeprobe.* ]] || { echo "bad remote dir" >&2; exit 2; }
cleanup() { tmux kill-session -t "=$N" 2>/dev/null; tmux kill-session -t "=$NS" 2>/dev/null; ssh -o BatchMode=yes "$D" "rm -rf -- $(printf '%q' "$RD")" 2>/dev/null; rm -rf -- "${T:?}"; }
trap cleanup EXIT
mkdir -p "$T/d"; rc=0
say() { if [ "$1" = ok ]; then echo "ok    $2"; else echo "FAIL  $2"; rc=1; fi; }
ssh -o BatchMode=yes "$D" "mkdir -p $RD/scripts" && scp -q -r "$ROOT/scripts/poke.sh" "$ROOT/scripts/pane-peek.sh" "$ROOT/scripts/lib" "$D:$RD/scripts/" || { echo "copy failed" >&2; exit 2; }
ssh -o BatchMode=yes "$D" "printf '#!/bin/bash\nprintf \"%%s  %%s  present\\\\n\" $N $ME $NS $ME\n' > $RD/raven-stub && chmod +x $RD/raven-stub"
# the session is given this shell's ANTHROPIC_* variables through a 0600 file (never on a command line), so it is
# logged in and a turn really runs; the file goes with the scratch dir
( umask 077; env | grep '^ANTHROPIC_' | sed "s/'/'\\\\''/g; s/=/='/; s/\$/'/" > "$T/env" )
env -u TMUX -u TMUX_PANE tmux new-session -d -s "$N" -x 160 -y 45 -c "$T/d" "bash -c 'set -a; . $T/env; set +a; exec claude --model haiku'"
env -u TMUX -u TMUX_PANE tmux new-session -d -s "$NS" -x 160 -y 45 -c "$T/d" "bash --norc --noprofile"
state() { tmux capture-pane -p -e -t "=$N:" 2>/dev/null | python3 -I "$ROOT/scripts/lib/pane_plain.py" --state 2>/dev/null; }
for _ in $(seq 1 60); do case "$(state)" in empty|ghost) break;; esac
  tmux capture-pane -p -t "=$N:" 2>/dev/null | grep -qiE 'trust|Yes, proceed' && tmux send-keys -t "=$N:" Enter; sleep 1; done
case "$(state)" in empty|ghost) ;; *) echo "no input box came up:"; tmux capture-pane -p -t "=$N:" | tail -12; exit 3;; esac
echo "claude $(claude --version | head -1) here on $ME; the driver is $D"
KEY=$(printf '%s' "$T/d" | sed 's/[^A-Za-z0-9]/-/g'); TR() { cat "$HOME/.claude/projects/$KEY"/*.jsonl 2>/dev/null; }
poke() { ssh -o BatchMode=yes "$D" "CLAUDE_PLUGIN_ROOT=$RD POKE_RAVEN=$RD/raven-stub bash $RD/scripts/poke.sh $(printf '%q ' "$@")" 2>&1; }
idle() { for _ in $(seq 1 120); do sleep 1; case "$(state)" in empty|ghost) tmux capture-pane -p -t "=$N:" | grep -q 'esc to interrupt' || return 0;; esac; done; return 1; }
intr() { local i; for i in $(seq 1 30); do intr1 "$1" && return 0; sleep 1; done; return 1; }   # the transcript is written a moment after the box empties
intr1() { TR | python3 -I -c '
import json, sys
want = sys.argv[1]
def has(v):          # some string in the record IS the line, whole (a prompt is stored as a user turn, a queued one otherwise)
    if isinstance(v, str): return v == want
    if isinstance(v, dict): return any(has(x) for x in v.values())
    if isinstance(v, list): return any(has(x) for x in v)
    return False
found = False
for line in sys.stdin:                     # read to the end: leaving early would break the pipe under pipefail
    try: d = json.loads(line)
    except ValueError: continue
    found = found or has(d)
sys.exit(0 if found else 1)
sys.exit(1)' "$1"; }

A="probe one: reply with the single word ok and use no tool"
out=$(poke "$N" "$A"); r=$?; idle
[ "$r" = 0 ] && grep -q "^poked @$N -> $ME:%[0-9][0-9]*: " <<<"$out" && intr "$A" && say ok "1 a short line from $D: exit 0, '$(head -1 <<<"$out" | cut -c1-60)…', and it is in the transcript as one whole prompt" || { say FAIL "1 short: rc=$r out=$out"; echo "  transcript files: $(ls "$HOME/.claude/projects/$KEY" 2>/dev/null | tr '\n' ' ') lines: $(TR | wc -l)"; TR | grep -F 'probe one' | cut -c1-400 | sed 's/^/  T: /'; tmux capture-pane -p -t "=$N:" | grep -v '^$' | tail -14 | sed 's/^/  S: /'; }
B="probe two: reply with the single word ok and use no tool. $(printf 'This sentence only makes the line long. %.0s' $(seq 1 9))End."
out=$(poke "$N" "$B"); r=$?; idle
[ "$r" = 0 ] && intr "$B" && say ok "2 a line of ${#B} characters: exit 0 and in the transcript whole" || say FAIL "2 long: rc=$r out=$out"
C="probe three: reply ok, no tool; it's \"quoted\" \$(touch $T/INJ1) \`touch $T/INJ2\`; touch $T/INJ3 | & * ~ \\ end"
out=$(poke "$N" "$C"); r=$?; idle
[ "$r" = 0 ] && intr "$C" && [ -z "$(ls "$T" | grep INJ)" ] && [ -z "$(ssh -o BatchMode=yes "$D" "ls $RD | grep INJ")" ] && say ok "3 a line of shell characters: in the transcript byte for byte, nothing ran on either host" || say FAIL "3 quoting: rc=$r out=$out files=$(ls "$T" | tr '\n' ' ') last prompts in the transcript: $(TR | grep -F 'probe three' | tail -2 | cut -c1-600)"
before=$(tmux capture-pane -p -t "=$NS:" | md5sum)
out=$(poke "$NS" "probe four: must not be typed"); r=$?
[ "$r" = 5 ] && grep -q 'NO INPUT BOX' <<<"$out" && [ "$(tmux capture-pane -p -t "=$NS:" | md5sum)" = "$before" ] && say ok "4 a session with no Claude (a shell): exit 5, its screen unchanged" || say FAIL "4 no box: rc=$r out=$out"
if tmux capture-pane -p -S -200 -t "=$N:" | grep -q 'Not logged in'; then say FAIL "5 mid-turn: NOT RUN, the probe session is not logged in (no turn runs in it)"
else
  idle; tmux send-keys -t "=$N:" -l "Write the numbers from 1 to 600 in words, one per line. Use no tool."; sleep 2; tmux send-keys -t "=$N:" Enter
  busy=no; for _ in $(seq 1 20); do sleep 0.5; tmux capture-pane -p -t "=$N:" | grep -q 'esc to interrupt' && { busy=yes; break; }; done
  E="probe five: reply with the single word ok and use no tool"
  out=$(poke "$N" "$E"); r=$?
  still=no; tmux capture-pane -p -t "=$N:" | grep -q 'esc to interrupt' && still=yes
  idle
  [ "$busy" = yes ] && [ "$r" = 0 ] && intr "$E" && say ok "5 a line typed while a turn was running (seen running before: $busy, still running after the poke: $still): exit 0 and in the transcript" || say FAIL "5 mid-turn: busy=$busy still=$still rc=$r out=$out"
fi
idle; tmux new-window -d -t "=$N:" "sleep 300"
before=$(tmux capture-pane -p -t "=$N:0" | md5sum)
out=$(poke "$N" "probe six: must not be typed"); r=$?
[ "$r" = 3 ] && grep -q '2 panes in all its windows' <<<"$out" && [ "$(tmux capture-pane -p -t "=$N:0" | md5sum)" = "$before" ] && say ok "6 the lane's session given a SECOND WINDOW: exit 3, nothing typed (the whole session is counted)" || say FAIL "6 second window: rc=$r out=$out"
[ "$rc" = 0 ] && echo "probe-poke-remote: OK (6 of 6)" || echo "probe-poke-remote: FAILED"
exit "$rc"
