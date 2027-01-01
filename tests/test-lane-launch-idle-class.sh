#!/usr/bin/env bash
# lane_prio (scripts/lib/lane-launch-lib.sh, friction 2026-12-31 07:06): on familiar a lane's Claude starts under
# `ionice -c3 nice -n 15`. It ran at I/O class none there, and one lane's reads (1 GB a minute) stalled the host's NVMe;
# the lead set the class by hand on each pid. Cases: familiar gets the prefix (short or full name), another host's
# command stays word for word what it was, a host with no ionice still starts the lane and says so, and lane-launch.sh
# and lane-relaunch.sh both reach it. The command that launch() builds is also RUN here, with a stand-in claude that
# reads its own class and nice value and a child's. Hermetic: tmux is a stub, HOME and the registry are temp dirs.
set -uo pipefail
export LANE_LEXICON_ROOTS=   # launch() looks at no lexicon clone of the real HOME (test-lane-lexicon-hook.sh 9)
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
T=$(mktemp -d "${TMPDIR:-/var/tmp}/test-llic.XXXXXX") || exit 2
trap 'rm -rf -- "${T:?}"' EXIT
umask 077
pass=0; fail=0
ok()  { pass=$((pass+1)); echo "PASS: $1"; }
bad() { fail=$((fail+1)); echo "FAIL: $1"; }
chk() { if [ "$2" = "$3" ]; then ok "$1"; else bad "$1 (got '$2', want '$3')"; fi; }

SID=3a1e0000-2222-4333-8444-5e5e5e5e5e5e
mkdir -p "$T/bin" "$T/home" "$T/work" "$T/lanes" "$T/checks" "$T/projects/$(printf '%s' "$T/work" | LC_ALL=C sed 's/[^A-Za-z0-9]/-/g')"
printf '{"type":"user","cwd":"%s","message":"hi"}\n' "$T/work" > "$(echo "$T"/projects/*)/$SID.jsonl"
# tmux: no session exists, new-session keeps the command it was given (its last argument) and names a pane
cat > "$T/bin/tmux" <<EOF
#!/usr/bin/env bash
case "\$1" in new-session) printf '%s\n' "\${@: -1}" > "$T/cmd"; echo "%41" ;; *) exit 1 ;; esac
EOF
# claude: writes the class, the nice value and its pid, and what a child of it gets
cat > "$T/bin/claude" <<EOF
#!/usr/bin/env bash
{ echo "class=\$(ionice -p \$\$) nice=\$(nice)"; bash -c 'echo "child class=\$(ionice -p \$\$) nice=\$(nice)"'; } > "$T/seen"
echo \$\$ > "$T/seen.pid"; printf '%s\n' "\$*" > "$T/seen.args"
EOF
chmod +x "$T/bin/tmux" "$T/bin/claude"
printf 'PATH=%s:$PATH\n' "$T/bin" > "$T/env.sh"
export DREAMTEAM_DIFF_STORE="$T/home/diff.json" LANE_RELAUNCH_SCOPE=off LANE_RAVEN="$T/bin/no-raven" HOME="$T/home"
export LANE_PLACEHOLDER_LIST="$T/none"

. "$ROOT/scripts/lib/lane-launch-lib.sh" || { echo "FAIL: no lib"; exit 1; }
DIR="$T/lanes"; ENVF="$T/env.sh"; MODEL=$LANE_DEFAULT_MODEL
go() {  # go <host> [sid]: launch one lane as from that host; its command is in $T/cmd
  rm -f "$T/cmd"; HOST=$1; PATH="$T/bin:$PATH" launch money "$T/work" "${2:-}" "" > "$T/out" 2> "$T/err"; }
pre="bash -lc '. $T/env.sh; export AGENT_MAIL_FROM=money; "; tail=" --permission-mode bypassPermissions --model \"$MODEL\"'"
want="${pre}ionice -c3 nice -n 15 claude"; plain="${pre}claude"

# 1. the launch line
go familiar; rc=$?
chk "familiar: rc 0" "$rc" 0
chk "familiar: a fresh lane starts in the idle class at nice 15" "$(cat "$T/cmd")" "$want$tail"
chk "familiar: nothing is said about it" "$(cat "$T/err")" ""
go familiar "$SID"; chk "familiar: a resumed lane too" "$(cat "$T/cmd")" "$want --resume $SID$tail"
go familiar.lan;    chk "familiar by its full name too" "$(cat "$T/cmd")" "$want$tail"
for h in serialhub gpu0 exchange familiar2 notfamiliar ""; do
  go "$h"; chk "host '$h': the command is what it was" "$(cat "$T/cmd")" "$plain$tail"
done
unset HOST; rm -f "$T/cmd"; PATH="$T/bin:$PATH" launch money "$T/work" > /dev/null 2> "$T/err"
chk "a caller that sets no HOST (under set -u): the command is what it was" "$(cat "$T/cmd" 2>/dev/null)" "$plain$tail"
chk "a caller that sets no HOST: nothing is said" "$(cat "$T/err")" ""

# 2. a lane raven does not know gets no mail name, and the class all the same
cat > "$T/bin/raven-22" <<'EOF'
#!/usr/bin/env bash
echo '{"code":22,"error":"money is not a raven agent","ok":false}'; exit 22
EOF
chmod +x "$T/bin/raven-22"
LANE_RAVEN="$T/bin/raven-22" go familiar
chk "no raven agent: no mail name, still idle" "$(cat "$T/cmd")" "bash -lc '. $T/env.sh; ionice -c3 nice -n 15 claude$tail"

# 3. no ionice on the host: the lane starts as before, and one line says why
mkdir -p "$T/few"; for c in bash env timeout python3 date id stat cat git sed readlink mkdir head printf; do p=$(type -P "$c") && ln -sf "$p" "$T/few/$c"; done; ln -sf "$T/bin/tmux" "$T/few/tmux"
rm -f "$T/cmd"; HOST=familiar; ( PATH="$T/few"; launch money "$T/work" ) > /dev/null 2> "$T/err"; rc=$?
chk "no ionice: rc 0" "$rc" 0
chk "no ionice: the lane starts on the plain command" "$(cat "$T/cmd" 2>/dev/null)" "$plain$tail"
chk "no ionice: one line says so" "$(grep -c 'lane money: no ionice or nice on PATH: .* without the idle I/O class' "$T/err")" 1

# 4. the command, run: what Claude and a child of it really get, and the pid the pane started is Claude's own
go familiar "$SID"; n0=$(nice); rm -f "$T"/seen*
bash -c "exec $(cat "$T/cmd")" & p=$!; wait "$p"
w=$((n0 + 15)); [ "$w" -le 19 ] || w=19
chk "run: Claude is in the idle class at nice +15, and so is its child" "$(cat "$T/seen" 2>/dev/null)" "class=idle nice=$w
child class=idle nice=$w"
chk "run: Claude keeps the pane's own pid" "$(cat "$T/seen.pid" 2>/dev/null)" "$p"
chk "run: Claude gets its arguments" "$(cat "$T/seen.args" 2>/dev/null)" "--resume $SID --permission-mode bypassPermissions --model $MODEL"

# 5. both callers reach it
E=(env -u TMUX -u TMUX_PANE -u DREAMTEAM_TMUX_SOCKET -u DREAMTEAM_LEAD_SESSION -u CLAUDE_PLUGIN_ROOT "PATH=$T/bin:$PATH" "DREAMTEAM_LANE_REGISTRY=$T/lanes" "DREAMTEAM_PARKED_LANES=$T/parked"
   "DREAMTEAM_CLAUDE_PROJECTS=$T/projects" "DREAMTEAM_CHECKS_DIR=$T/checks" "DREAMTEAM_CONFIG=$T/cfg.json" "LEAD_LAUNCH_ENV=$T/env.sh" "LANE_RELAUNCH_READY_S=0" "LANE_RELAUNCH_STEP_S=0.05"
   "LANE_RELAUNCH_LOG=$T/relaunch.log" "DREAMTEAM_LANE_REGISTRY_LOG=$T/hook.log" "DREAMTEAM_CLAUDE_SESSIONS=$T/sess")
for h in familiar hosta; do
  [ "$h" = familiar ] && w=$want || w=$plain
  rm -f "$T/cmd" "$T"/lanes/*.lane
  "${E[@]}" "DREAMTEAM_CHECK_HOST=$h" bash "$ROOT/scripts/lane-launch.sh" money --cwd "$T/work" --sid "$SID" > "$T/out" 2> "$T/err"; rc=$?
  chk "lane-launch.sh on $h: started, rc 0 [$(head -c 200 "$T/err")]" "$rc" 0
  chk "lane-launch.sh on $h: the launch line" "$(cat "$T/cmd" 2>/dev/null)" "$w --resume $SID$tail"
  rm -f "$T/cmd"
  "${E[@]}" "DREAMTEAM_CHECK_HOST=$h" bash "$ROOT/scripts/lane-relaunch.sh" > "$T/out" 2> "$T/err"   # rc 1: the stub shows no prompt
  chk "lane-relaunch.sh on $h: the launch line" "$(cat "$T/cmd" 2>/dev/null)" "$w --resume $SID$tail"
done

echo "passed $pass, failed $fail"
[ "$fail" = 0 ]
