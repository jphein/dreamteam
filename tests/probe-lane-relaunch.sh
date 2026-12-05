#!/usr/bin/env bash
# by hand: the relaunch against a REAL tmux server (a private socket) and a stand-in `claude` that shows a prompt
# and records each line it is given. Proves the launch command, the wait for the prompt, the typed brief and
# `alive` on real processes. Nothing of the host's own tmux or registry is touched.
set -u
R=${1:-$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)}; SOCK="probe336-$$"
T=$(mktemp -d "${XDG_RUNTIME_DIR:-$HOME/.cache}/lane-live.XXXXXX"); trap 'tmux -L "$SOCK" kill-server 2>/dev/null; rm -rf "$T"' EXIT
SID=12345678-aaaa-bbbb-cccc-1234567890ab
mkdir -p "$T/bin" "$T/work" "$T/projects/-w" "$T/home"; : > "$T/projects/-w/$SID.jsonl"
cat > "$T/bin/claude" <<EOS
#!/bin/bash
printf '%s\n' "\$*" > "$T/claude.argv"; pwd > "$T/claude.cwd"
sleep 1.5                                  # a real one takes a moment before its prompt is there
while :; do printf '❯ '; IFS= read -r line || exit 0; printf '%s\n' "\$line" >> "$T/claude.lines"; echo "● ok"; done
EOS
chmod +x "$T/bin/claude"
printf 'export PATH="%s:$PATH"\n' "$T/bin" > "$T/env.sh"
E=(env -u TMUX -u TMUX_PANE "DREAMTEAM_TMUX_SOCKET=$SOCK" "DREAMTEAM_LANE_REGISTRY=$T/lanes" "DREAMTEAM_PARKED_LANES=$T/parked" "DREAMTEAM_CLAUDE_PROJECTS=$T/projects"
   "DREAMTEAM_CHECKS_DIR=$T/checks" "LEAD_LAUNCH_ENV=$T/env.sh" "LANE_RELAUNCH_SCOPE=${SCOPE:-off}" "LANE_RELAUNCH_READY_S=20" "LANE_RELAUNCH_BRIEF=probe brief: read your handoff")
"${E[@]}" bash "$R/scripts/lane-registry.sh" record probe-lane --cwd "$T/work" --sid "$SID" --model probe-model
"${E[@]}" bash "$R/scripts/lane-registry.sh" alive probe-lane; echo "alive before: $? (want 1)"
"${E[@]}" bash "$R/scripts/lane-relaunch.sh"; echo "relaunch rc: $?"
sleep 1
echo "argv:  $(cat "$T/claude.argv" 2>&1)"
echo "cwd:   $(cat "$T/claude.cwd" 2>&1)  (want $T/work)"
echo "lines: $(cat "$T/claude.lines" 2>&1)"
"${E[@]}" bash "$R/scripts/lane-registry.sh" alive probe-lane; echo "alive after: $? (want 0)"
cat "$T/checks"/lane-liveness*.line
"${E[@]}" bash "$R/scripts/lane-relaunch.sh"; echo "second run rc: $?"
echo "lines after the second run: $(wc -l < "$T/claude.lines")  (want 1)"
tmux -L "$SOCK" list-sessions 2>&1 | cut -c1-80
