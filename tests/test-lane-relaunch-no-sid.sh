#!/usr/bin/env bash
# lane-relaunch.sh and a record with NO session id (friction row 2026-12-30 16:46): after a cold boot two registered,
# unparked lanes were skipped with "no session id recorded" and stayed down for two hours. Such a lane is now started
# as a FRESH session, the lane-launch.sh form (no --resume), its line says so, and its brief tells the new session that
# nothing was resumed. Every other check still comes first: parked, model, directory, settings, the --only cron dump.
# A record that HAS a session id which cannot be resumed is still skipped, never started fresh: there a conversation
# exists somewhere, and a person decides. Nor is a lane started fresh beside a Claude that already runs in its directory
# (review of PR 894): with no id in the record nothing else tells that this may be the lane itself.
# Hermetic: registry, projects dir, logs and HOME in a temp dir; tmux and ps are stubs on PATH, /proc is a fake tree.
# The last line is "lane-relaunch-no-sid: N passed, M failed"; exit 1 on any FAIL.
set -uo pipefail
export LANE_LEXICON_ROOTS=   # launch() looks at no lexicon clone of the real HOME (test-lane-lexicon-hook.sh 9)
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
REG="$ROOT/scripts/lane-registry.sh"; REL="$ROOT/scripts/lane-relaunch.sh"
T=$(mktemp -d "${XDG_RUNTIME_DIR:-$HOME/.cache}/lrns.XXXXXX") || exit 2
trap 'rm -rf -- "${T:?}"' EXIT
umask 077
P=0; F=0
ok()  { P=$((P + 1)); echo "PASS: $1"; }
bad() { F=$((F + 1)); echo "FAIL: $1"; }
SID=3a1e0000-aaaa-bbbb-cccc-1234567890ab; GONE=99999999-aaaa-bbbb-cccc-1234567890ab
mkdir -p "$T/bin" "$T/home"
cat > "$T/bin/tmux" <<'EOS'
#!/usr/bin/env bash
# stub tmux: a session is $ST/sess/<name> (its pane pid); its one pane has the id %<pid> and the input box $ST/box/<name>
ST="$TMUX_STUB"; echo "$*" >> "$ST/log"
s=""; for a in "$@"; do case "$a" in =*) s=${a#=}; s=${s%%:*}; break;; %[0-9]*) s=$(cat "$ST/pane/$a" 2>/dev/null); break;; esac; done
case "$1" in
  has-session) [ -e "$ST/sess/$s" ] ;;
  list-panes)  case " $* " in *" -a "*) cat "$ST"/sess/* 2>/dev/null; exit 0;; esac; [ -e "$ST/sess/$s" ] && cat "$ST/sess/$s" ;;
  new-session) while [ "$#" -gt 0 ]; do case "$1" in -s) n=$2;; -c) d=$2;; esac; shift; done
               [ ! -e "$ST/sess/$n" ] || exit 1
               pid=$((7000 + $(ls "$ST/sess" | wc -l))); c=$((pid + 500)); echo "$pid" > "$ST/sess/$n"; printf '%s' "$n" > "$ST/pane/%$pid"; : > "$ST/box/$n"
               printf '%s %s 2.1.345\n' "$c" "$pid" >> "$ST/ps"; mkdir -p "$ST/../proc/$c"
               ln -sfn /home/u/.local/share/claude/versions/2.1.345 "$ST/../proc/$c/exe"; printf '2.1.345\0' > "$ST/../proc/$c/cmdline"; ln -sfn "$d" "$ST/../proc/$c/cwd"
               echo "%$pid" ;;
  capture-pane) printf 'some output\n──── @%s ──\n❯ %s\n────\n' "$s" "$(cat "$ST/box/$s")" ;;
  send-keys)   case " $* " in *" C-u "*) : > "$ST/box/$s" ;; *" -l "*) printf '%s' "${@: -1}" >> "$ST/box/$s" ;;
                 *" Enter "*) cat "$ST/box/$s" >> "$ST/sent.$s"; echo >> "$ST/sent.$s"; : > "$ST/box/$s" ;; esac ;;
  *) exit 1 ;;
esac
EOS
printf '#!/usr/bin/env bash\n[ ! -e "$TMUX_STUB/nops" ] || exit 1\ncat "$TMUX_STUB/ps"\n' > "$T/bin/ps"
printf '#!/usr/bin/env bash\nexit 0\n' > "$T/bin/raven"
chmod +x "$T/bin/"*
E=(env -u TMUX -u TMUX_PANE -u DREAMTEAM_TMUX_SOCKET -u DREAMTEAM_LEAD_SESSION -u LANE_RAVEN "PATH=$T/bin:$PATH" "TMUX_STUB=$T/st"
   "DREAMTEAM_LANE_REGISTRY=$T/lanes" "DREAMTEAM_PARKED_LANES=$T/parked" "DREAMTEAM_CLAUDE_PROJECTS=$T/projects" "DREAMTEAM_CLAUDE_SESSIONS=$T/sess"
   "DREAMTEAM_CHECK_HOST=hosta" "DREAMTEAM_CHECKS_DIR=$T/checks" "DREAMTEAM_CONFIG=$T/cfg.json" "DREAMTEAM_LANE_PROC_ROOT=$T/proc"
   "LEAD_LAUNCH_ENV=/etc/lane-env.sh" "LANE_RELAUNCH_SCOPE=off" "LANE_RELAUNCH_PAUSE_S=0" "LANE_RELAUNCH_STEP_S=0" "LANE_RELAUNCH_READY_S=3"
   "LANE_RELAUNCH_BRIEF=read your handoff" "HOME=$T/home" "DREAMTEAM_LANE_REGISTRY_LOG=$T/hook.log" "LANE_RELAUNCH_LOG=$T/relaunch.log")
reg() { "${E[@]}" bash "$REG" "$@" > "$T/out" 2> "$T/err" || bad "setup: lane-registry $* ($(cat "$T/err"))"; }
rel() { "${E[@]}" timeout --kill-after=5 60 bash "$REL" "$@" > "$T/out" 2> "$T/err"; }
fresh() { rm -rf "$T/st" "$T/lanes" "$T/projects" "$T/checks" "$T/proc" "$T/work"; mkdir -p "$T/st/sess" "$T/st/pane" "$T/st/box" "$T/checks" "$T/work/a" "$T/work/b"
  : > "$T/st/log"; : > "$T/st/ps"; : > "$T/parked"
  local d; d="$T/projects/$(printf '%s' "$T/work/a" | LC_ALL=C sed 's/[^A-Za-z0-9]/-/g')"; mkdir -p "$d"; printf '{"type":"user","cwd":"%s"}\n' "$T/work/a" > "$d/$SID.jsonl"; }
new() { grep '^new-session' "$T/st/log"; }
none() { [ "$(grep -c '^new-session\|^send-keys' "$T/st/log")" = 0 ]; }
NOTE="No session id was recorded for this lane, so this is a NEW session and nothing was resumed."

fresh; reg record nosid --cwd "$T/work/b" --model claude-opus-5-5
rel; rc=$?
[ "$rc" = 0 ] && [ "$(cat "$T/out")" = "lane nosid: started fresh (no session id recorded), brief submitted" ] && ok "a lane with no session id is started, and its line says it is fresh" || bad "fresh start: rc=$rc [$(cat "$T/out")] $(cat "$T/err")"
new | grep -qF "claude --permission-mode bypassPermissions --model \"claude-opus-5-5\"" && ! new | grep -q -- '--resume' && new | grep -qF -- "-c $T/work/b " && ok "…in its directory, on its model, with no --resume" || bad "command: [$(new)]"
[ "$(cat "$T/st/sent.nosid" 2>/dev/null)" = "read your handoff $NOTE" ] && ok "…and its brief says nothing was resumed" || bad "brief: [$(cat "$T/st/sent.nosid" 2>/dev/null)]"
grep -q 'ok · 1 of 1 registered lanes running' "$T/checks/lane-liveness-hosta.line" && ok "…and CHECK lane-liveness counts it as running" || bad "check: [$(cat "$T/checks/"* 2>&1)]"
rel; rc=$?
[ "$rc" = 0 ] && [ "$(cat "$T/out")" = "lane nosid: already running" ] && [ "$(new | wc -l)" = 1 ] && ok "a second run starts it no second time" || bad "second run: rc=$rc [$(cat "$T/out")]"

fresh; reg record a1 --cwd "$T/work/b"; reg record b1 --cwd "$T/work/a" --sid "$SID"
rel; rc=$?
[ "$rc" = 0 ] && [ "$(cat "$T/st/sent.b1" 2>/dev/null)" = "read your handoff" ] && new | grep -qF -- "--resume $SID" && ok "a resumed lane after a fresh one gets the plain brief and its own --resume" || bad "mixed: rc=$rc [$(cat "$T/out")] b1=[$(cat "$T/st/sent.b1" 2>/dev/null)]"

fresh; reg record nosid --cwd "$T/work/b"
rel --dry-run; rc=$?
[ "$rc" = 0 ] && [ "$(cat "$T/out")" = "lane nosid: would start fresh (no session id recorded, in $T/work/b)" ] && none && ok "--dry-run says it would start fresh and starts nothing" || bad "dry: rc=$rc [$(cat "$T/out")]"
rel --dry-run --as-if-down
[ "$(cat "$T/out")" = "lane nosid: would start fresh (no session id recorded, in $T/work/b) [now: down]" ] && ok "--as-if-down adds what is there now" || bad "as-if-down: [$(cat "$T/out")]"

rel --only nosid; rc=$?
[ "$rc" = 1 ] && grep -q '^lane nosid: not started: no fresh cron dump at ' "$T/out" && none && ok "--only still wants the cron dump first" || bad "only, no dump: rc=$rc [$(cat "$T/out")]"
mkdir -p "$T/work/b/scratch"; D="$T/work/b/scratch/rearm-crons-$(date +%F).md"; echo none > "$D"
rel --only nosid; rc=$?
[ "$rc" = 0 ] && [ "$(cat "$T/st/sent.nosid" 2>/dev/null)" = "read your handoff $NOTE Re-arm your session crons from $D now, then CronList to confirm." ] && ok "--only with a dump: fresh, and the brief carries both" || bad "only: rc=$rc [$(cat "$T/out")] [$(cat "$T/st/sent.nosid" 2>/dev/null)]"

fresh; reg record gone --cwd "$T/work/a" --sid "$GONE"; reg record nodir --cwd "$T/work/missing"; reg record parked --cwd "$T/work/b" --parked yes
rel; rc=$?
[ "$rc" = 1 ] && none && [ "$(cat "$T/out")" = "lane gone: skipped: session 99999999 has no transcript on this host (a stale record)
lane nodir: skipped: its directory $T/work/missing is not there
lane parked: parked" ] && ok "never fresh: a session id that cannot be resumed, a missing directory, a parked lane" || bad "guards: rc=$rc [$(cat "$T/out")]"

fresh; reg record nosid --cwd "$T/work/b"; echo 4242 > "$T/st/sess/nosid"; echo '4300 4242 bash' > "$T/st/ps"
rel; rc=$?
[ "$rc" = 1 ] && [ "$(cat "$T/out")" = "lane nosid: session exists, no Claude in it: left alone" ] && none && ok "a session of its name without Claude is left alone" || bad "bare session: rc=$rc [$(cat "$T/out")]"

# a Claude that no tmux session of the lane's shows: running <pid> <directory> [exe] [argv...], in the process table and /proc
CC=/home/u/.local/share/claude/versions/2.1.345
running() { local p=$1 d=$2 x=${3:-$CC}; shift 2; [ "$#" = 0 ] || shift; mkdir -p "$T/proc/$p"; ln -sfn "$x" "$T/proc/$p/exe"; ln -sfn "$d" "$T/proc/$p/cwd"
  printf '%s\0' "${x##*/}" "$@" > "$T/proc/$p/cmdline"; printf '%s 1 %s\n' "$p" "${x##*/}" >> "$T/st/ps"; }
names() {   # names <pid> <sid>: Claude Code's own sessions file for that pid, and its start time in /proc
  mkdir -p "$T/sess"; printf '%s (2.1.345) S 1 1 1 0 -1 0 0 0 0 0 0 0 0 0 20 0 1 0 424242 0 0\n' "$1" > "$T/proc/$1/stat"
  printf '{"pid":%s,"sessionId":"%s","cwd":"/x","kind":"interactive","entrypoint":"cli","procStart":"424242"}\n' "$1" "$2" > "$T/sess/$1.json"; }
held="lane nosid: not started: Claude (pid 8100) already runs in its directory $T/work/b and the record names no session: if that is the lane, record its id (lane-registry.sh record nosid --sid ...)"
fresh; reg record nosid --cwd "$T/work/b"; running 8100 "$T/work/b"
rel; rc=$?
[ "$rc" = 1 ] && [ "$(cat "$T/out")" = "$held" ] && none && ok "a Claude already runs in its directory, in no session of the lane's: no second one is started, and the line says why" || bad "held: rc=$rc [$(cat "$T/out")] new=[$(new)]"
rel --dry-run; rc=$?
[ "$rc" = 1 ] && [ "$(cat "$T/out")" = "$held" ] && ok "…--dry-run says the same" || bad "held, dry: rc=$rc [$(cat "$T/out")]"
rel --dry-run --as-if-down
[ "$(cat "$T/out")" = "lane nosid: would start fresh (no session id recorded, in $T/work/b) [now: down]" ] && ok "…--as-if-down does not look at what runs" || bad "held, as if down: [$(cat "$T/out")]"
fresh; ln -s "$T/work/b" "$T/work/l"; reg record nosid --cwd "$T/work/l"; running 8100 "$T/work/b"
rel; rc=$?
[ "$rc" = 1 ] && none && grep -q 'not started: Claude (pid 8100) already runs in its directory' "$T/out" && ok "…a record that names the directory through a symlink is held too" || bad "held, symlink: rc=$rc [$(cat "$T/out")]"

fresh; reg record nosid --cwd "$T/work/b"; running 8100 "$T/work/a"; running 8101 "$T/work/b" /usr/bin/bash; running 8102 "$T/work/b" "$CC" -p hello; running 8103 "$T/work"
rel; rc=$?
[ "$rc" = 0 ] && grep -q '^lane nosid: started fresh' "$T/out" && [ "$(new | wc -l)" = 1 ] && ok "a Claude elsewhere, a shell there and a headless run there hold nothing back" || bad "not held: rc=$rc [$(cat "$T/out")]"

fresh; rm -rf "$T/sess"; reg record nosid --cwd "$T/work/b"; reg record other --cwd "$T/work/b" --sid "$SID" --parked yes; running 8100 "$T/work/b"; names 8100 "$SID"
rel; rc=$?
[ "$rc" = 0 ] && grep -q '^lane nosid: started fresh' "$T/out" && ok "a Claude that runs the session of ANOTHER record is that lane: two lanes may share a directory" || bad "other lane: rc=$rc [$(cat "$T/out")]"
names 8100 "$GONE"; rm -rf "$T/st/sess" "$T/st/log"; mkdir -p "$T/st/sess"; : > "$T/st/log"; printf '8100 1 2.1.345\n' > "$T/st/ps"
rel; rc=$?
[ "$rc" = 1 ] && none && grep -q '^lane nosid: not started: Claude (pid 8100)' "$T/out" && ok "…one whose session no record names still holds it" || bad "unnamed session: rc=$rc [$(cat "$T/out")]"
rm -rf "$T/sess"

fresh; reg record nosid --cwd "$T/work/b"; : > "$T/st/nops"
rel; rc=$?
[ "$rc" = 1 ] && none && [ "$(cat "$T/out")" = "lane nosid: not started: cannot tell whether Claude already runs in its directory $T/work/b (lane-registry.sh indir: exit 2), and the record names no session" ] && ok "the process table cannot be read: not taken for an empty directory" || bad "no ps: rc=$rc [$(cat "$T/out")]"
"${E[@]}" bash "$REG" indir nosid > "$T/out" 2>&1; rc=$?
[ "$rc" = 2 ] && ok "…indir says so with exit 2" || bad "indir, no ps: rc=$rc"
"${E[@]}" bash "$REG" indir nobody > "$T/out" 2>&1; rc=$?
[ "$rc" = 2 ] && ok "…and with exit 2 for a record it cannot read" || bad "indir, no record: rc=$rc"
rm "$T/st/nops"; "${E[@]}" bash "$REG" indir nosid > "$T/out" 2>&1; rc=$?
[ "$rc" = 1 ] && [ ! -s "$T/out" ] && ok "…exit 1 still means that no Claude is there" || bad "indir, none: rc=$rc [$(cat "$T/out")]"

shared="; recorded in this directory too, so it may be one of these:"
fresh; rm -rf "$T/sess"; ln -s "$T/work/b" "$T/work/l"; reg record nosid --cwd "$T/work/b"; reg record zelse --cwd "$T/work/a" --parked yes; reg record twin --cwd "$T/work/l" --parked yes; running 8100 "$T/work/b"
rel; rc=$?
[ "$rc" = 1 ] && none && grep -qxF "$held$shared lane twin" "$T/out" && ok "a directory that another record names too: the line says it is shared, and with whom" || bad "shared: rc=$rc [$(cat "$T/out")]"
reg record amber --cwd "$T/work/b" --sid "$SID" --parked yes
rel; rc=$?
[ "$rc" = 1 ] && none && grep -qxF "$held$shared lane amber, lane twin" "$T/out" && ok "…every such record is named, not the last one only; a session that cannot be read rules none out" || bad "shared, two: rc=$rc [$(cat "$T/out")]"
names 8100 "$GONE"
rel; rc=$?
[ "$rc" = 1 ] && none && grep -qxF "$held$shared lane amber (its record names another session), lane twin" "$T/out" && ok "…and where the running Claude's session is known, a record that names another one is said to" || bad "shared, other session: rc=$rc [$(cat "$T/out")]"
"${E[@]}" bash "$REG" indir nosid > "$T/out" 2>&1; rc=$?
[ "$rc" = 0 ] && [ "$(cat "$T/out")" = "8100 amber:other twin" ] && ok "…indir prints the pid, then each name, :other after such a one" || bad "indir, shared: rc=$rc [$(cat "$T/out")]"
rm -rf "$T/sess"

fresh; reg record has --cwd "$T/work/a" --sid "$SID"; running 8100 "$T/work/a"
rel; rc=$?
[ "$rc" = 0 ] && grep -q '^lane has: relaunched (resume ' "$T/out" && ok "a record WITH a session id is not held by this: its id decides, as before" || bad "with sid: rc=$rc [$(cat "$T/out")]"

fresh; reg record nosid --cwd "$T/work/b" --model claude-sonnet-5-5
rel; rc=$?
[ "$rc" = 1 ] && none && grep -q '^lane nosid: not started: its record says claude-sonnet-5-5' "$T/err" && ok "no session id and another model than Opus: refused" || bad "model: rc=$rc [$(cat "$T/out" "$T/err")]"
fresh; reg record nosid --cwd "$T/work/b"; sed -i 's/^host=hosta$/host=ubox0/' "$T/lanes/nosid.lane"
"${E[@]}" DREAMTEAM_CHECK_HOST=ubox0 timeout --kill-after=5 60 bash "$REL" > "$T/out" 2> "$T/err"; rc=$?
[ "$rc" = 1 ] && none && grep -q '^lane nosid: not started: ubox0 carries no lane' "$T/err" && ok "no session id on the host that carries no lane: refused" || bad "host: rc=$rc [$(cat "$T/out" "$T/err")]"

echo "lane-relaunch-no-sid: $P passed, $F failed"; [ "$F" = 0 ]
