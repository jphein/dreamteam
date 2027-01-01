#!/usr/bin/env bash
# by hand: the relaunch against a REAL tmux server (a private socket) and a stand-in `claude` that shows a prompt
# and records each line it is given. Proves the launch command, the wait for the prompt, the typed brief and
# `alive` on real processes. Nothing of the host's own tmux or registry is touched. Every expectation is ASSERTED:
# the last line is "probe: N ok, 0 bad" and the exit code is 1 when anything is off.
# What it cannot show: Claude Code's own input box (the stand-in reads lines), so the faint-suggestion reader and
# the typed-not-sent quirk are only in the hermetic suite.
set -u
export LANE_LEXICON_ROOTS=   # launch() looks at no lexicon clone of the real HOME (test-lane-lexicon-hook.sh 9)
R=${1:-$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)}; SOCK="probe336-$$"
T=$(mktemp -d "${XDG_RUNTIME_DIR:-$HOME/.cache}/lane-live.XXXXXX") || exit 2
trap 'tmux -L "$SOCK" kill-server 2>/dev/null; rm -rf -- "${T:?}"' EXIT
SID=12345678-aaaa-bbbb-cccc-1234567890ab
P="$T/projects/$(printf '%s' "$T/work" | LC_ALL=C sed 's/[^A-Za-z0-9]/-/g')"       # where Claude Code keeps a session made in $T/work
mkdir -p "$T/bin" "$T/work" "$P" "$T/home"; printf '{"type":"user","cwd":"%s"}\n' "$T/work" > "$P/$SID.jsonl"
OK=0; BAD=0
want() { if [ "$2" = "$3" ]; then OK=$((OK + 1)); echo "ok   $1"; else BAD=$((BAD + 1)); echo "BAD  $1: got [$2], want [$3]"; fi; }
# the stand-in runs under a copy of bash NAMED claude (alive reads /proc/<pid>/exe) and draws its prompt between two rules
# (the box reader takes nothing else for an input box)
mkdir -p "$T/ver"; cp -- "$(command -v bash)" "$T/ver/claude"
printf '#!/bin/bash\nexec "%s" "%s" "$@"\n' "$T/ver/claude" "$T/standin.sh" > "$T/bin/claude"
cat > "$T/standin.sh" <<EOS
printf '%s\n' "\$*" > "$T/claude.argv"; pwd > "$T/claude.cwd"
sleep 1.5                                  # a real one takes a moment before its prompt is there
while :; do printf '\033[2J\033[H● ok\n────────\n❯ \n────────\033[1A\r\033[2C'; IFS= read -r line || exit 0; printf '%s\n' "\$line" >> "$T/claude.lines"; done
EOS
chmod +x "$T/bin/claude"
printf 'export PATH="%s:$PATH"\n' "$T/bin" > "$T/env.sh"
E=(env -u TMUX -u TMUX_PANE "DREAMTEAM_TMUX_SOCKET=$SOCK" "DREAMTEAM_LANE_REGISTRY=$T/lanes" "DREAMTEAM_PARKED_LANES=$T/parked" "DREAMTEAM_CLAUDE_PROJECTS=$T/projects"
   "DREAMTEAM_CHECKS_DIR=$T/checks" "LEAD_LAUNCH_ENV=$T/env.sh" "LANE_RELAUNCH_SCOPE=${SCOPE:-off}" "LANE_RELAUNCH_READY_S=20" "LANE_RELAUNCH_BRIEF=probe brief: read your handoff")
"${E[@]}" bash "$R/scripts/lane-registry.sh" record probe-lane --cwd "$T/work" --sid "$SID" --model claude-opus-probe > /dev/null
"${E[@]}" bash "$R/scripts/lane-registry.sh" alive probe-lane; want "alive before the relaunch" "$?" 1
out=$("${E[@]}" bash "$R/scripts/lane-relaunch.sh"); want "relaunch exit code" "$?" 0
want "relaunch line" "$out" "lane probe-lane: relaunched (resume 12345678), brief submitted"
sleep 1
want "argv" "$(cat "$T/claude.argv" 2>&1)" "--resume $SID --permission-mode bypassPermissions --model claude-opus-probe"
want "cwd" "$(cat "$T/claude.cwd" 2>&1)" "$T/work"
want "the line the stand-in was given" "$(cat "$T/claude.lines" 2>&1)" "probe brief: read your handoff"
"${E[@]}" bash "$R/scripts/lane-registry.sh" alive probe-lane; want "alive after" "$?" 0
want "CHECK line" "$(sed -E 's/^CHECK [^ ]+ //; s/, [0-9]+ of [0-9]+ lanes scoped//; s/ · every.*//' "$T/checks"/lane-liveness*.line 2>&1)" "ok · 1 of 1 registered lanes running"
# a second pane becomes the active one: a later run must still see the lane, start nothing and type nowhere
tmux -L "$SOCK" split-window -t "=probe-lane:" 'cat > /dev/null' 2>/dev/null; want "a second pane was opened" "$?" 0
out=$("${E[@]}" bash "$R/scripts/lane-relaunch.sh"); want "second run exit code (not locked out by what the first started)" "$?" 0
want "second run line" "$out" "lane probe-lane: already running"
want "lines after the second run" "$(wc -l < "$T/claude.lines")" 1
want "sessions on the private server" "$(tmux -L "$SOCK" list-sessions 2>/dev/null | wc -l)" 1
# lane-launch.sh on the same real server: a NEW session (no --sid), registered, briefed in the pane it names
mkdir -p "$T/work2"
pane=$("${E[@]}" bash "$R/scripts/lane-launch.sh" probe-two --cwd "$T/work2" --brief "second brief" 2> "$T/launch.err"); want "lane-launch exit code" "$?" 0
want "lane-launch prints a pane id" "$([[ "$pane" =~ ^%[0-9]+$ ]] && echo yes)" yes
sleep 1
want "the new lane's argv (no --resume)" "$(cat "$T/claude.argv" 2>&1)" "--permission-mode bypassPermissions --model $(sed -n 's/^LANE_DEFAULT_MODEL="\([^"]*\)".*/\1/p' "$R/scripts/lib/lane-launch-lib.sh")"
want "the new lane's cwd" "$(cat "$T/claude.cwd" 2>&1)" "$T/work2"
want "the line the second stand-in was given" "$(tail -n 1 "$T/claude.lines" 2>&1)" "second brief"
want "the record's pane is where tmux says that pane is" "$("${E[@]}" bash "$R/scripts/lane-registry.sh" get probe-two | sed -n 's/^pane=//p')" "$(tmux -L "$SOCK" display -p -t "$pane" '#{session_name}:#{window_index}.#{pane_index}')"
"${E[@]}" bash "$R/scripts/lane-registry.sh" alive probe-two; want "the launched lane is alive" "$?" 0
"${E[@]}" bash "$R/scripts/lane-launch.sh" probe-two --cwd "$T/work2" > /dev/null 2>&1; want "a second launch of that name is refused" "$?" 1
want "sessions on the private server after the launch" "$(tmux -L "$SOCK" list-sessions 2>/dev/null | wc -l)" 2
# a record with no session id (friction row 2026-12-30 16:46): a fresh session, no --resume, and the brief says so
mkdir -p "$T/work3"; "${E[@]}" bash "$R/scripts/lane-registry.sh" record probe-three --cwd "$T/work3" --model claude-opus-probe > /dev/null
out=$("${E[@]}" bash "$R/scripts/lane-relaunch.sh"); want "no session id: exit code" "$?" 0
want "no session id: its line" "$(printf '%s\n' "$out" | grep '^lane probe-three:')" "lane probe-three: started fresh (no session id recorded), brief submitted"
sleep 1
want "no session id: argv (no --resume)" "$(cat "$T/claude.argv" 2>&1)" "--permission-mode bypassPermissions --model claude-opus-probe"
want "no session id: the line the stand-in was given" "$(tail -n 1 "$T/claude.lines" 2>&1)" "probe brief: read your handoff No session id was recorded for this lane, so this is a NEW session and nothing was resumed."
echo "probe: $OK ok, $BAD bad"; [ "$BAD" = 0 ]
