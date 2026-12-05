#!/usr/bin/env bash
# dreamteam tests — scripts/lane-registry.sh and scripts/lane-relaunch.sh (issue 336: a reboot ended every lane on
# the fleet host and nothing brought them back). Hermetic: the registry, the parked file, the projects dir and the
# checks dir are in a temp dir; tmux and ps are stubs on PATH. The tmux stub keeps a tiny model of sessions and of
# an input box (what is typed, whether Enter takes it), logs every call with its time, and never starts anything.
set -uo pipefail
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
REG="$ROOT/scripts/lane-registry.sh"; REL="$ROOT/scripts/lane-relaunch.sh"
T=$(mktemp -d "${XDG_RUNTIME_DIR:-/tmp}/test-lane-registry.XXXXXX") || exit 2
trap 'for p in $(cat "$T/bgpids" 2>/dev/null); do kill "$p" 2>/dev/null; done; rm -rf "$T"' EXIT
PASS=0; FAIL=0
ok()  { PASS=$((PASS+1)); echo "PASS: $1"; }
bad() { FAIL=$((FAIL+1)); echo "FAIL: $1"; }
SID1=3a1e0000-2222-4333-8444-5e5e5e5e5e5e; SID2=aaaaaaaa-bbbb-cccc-dddd-eeeeeeeeeeee; SID3=99999999-8888-7777-6666-555555555555

mkdir -p "$T/bin" "$T/st"
cat > "$T/bin/tmux" <<'EOS'
#!/usr/bin/env bash
# stub tmux: sessions are files in $ST/sess (content: the pane's pid); the input box of a session is $ST/typed/<name>
ST="$TMUX_STUB"; mkdir -p "$ST/sess" "$ST/typed" "$ST/ready"
printf '%s\t%s\n' "$(date +%s.%N)" "$*" >> "$ST/log"
tgt() { local a; for a in "$@"; do case "$a" in =*) a=${a#=}; printf '%s' "${a%%:*}"; return;; esac; done; }
case "$1" in
  has-session) [ -e "$ST/sess/$(tgt "$@")" ] ;;
  list-panes)  n=$(tgt "$@"); [ -e "$ST/sess/$n" ] && cat "$ST/sess/$n" ;;
  new-session) [ ! -e "$ST/new.fail" ] || exit 1
               while [ "$#" -gt 0 ]; do [ "$1" = -s ] && { n=$2; break; }; shift; done
               [ ! -e "$ST/sess/$n" ] || exit 1
               pid=$((7000 + $(ls "$ST/sess" | wc -l))); echo "$pid" > "$ST/sess/$n"
               [ -e "$ST/no-claude" ] || printf '%s %s claude\n' "$((pid + 500))" "$pid" >> "$ST/ps"
               [ -e "$ST/never-ready" ] || : > "$ST/ready/$n"; : > "$ST/typed/$n"
               # like a real tmux server, something started here lives on with whatever descriptors it was given
               ( sleep 60 > /dev/null 2>&1 & echo $! >> "$ST/../bgpids" ) ;;
  capture-pane) n=$(tgt "$@"); [ -e "$ST/sess/$n" ] || exit 1
               if [ -e "$ST/ready/$n" ]; then printf 'some output\n❯ %s\n' "$(cat "$ST/typed/$n" 2>/dev/null)"; else echo "starting…"; fi ;;
  send-keys)   n=$(tgt "$@"); [ -e "$ST/sess/$n" ] || exit 1
               case " $* " in
                 *" C-u "*) : > "$ST/typed/$n" ;;
                 *" -l "*)  printf '%s' "${@: -1}" >> "$ST/typed/$n" ;;
                 *" Enter "*) if [ -s "$ST/eat-enter" ] && [ "$(cat "$ST/eat-enter")" -gt 0 ]; then echo $(( $(cat "$ST/eat-enter") - 1 )) > "$ST/eat-enter"
                              else printf '%s\n' "$(cat "$ST/typed/$n")" >> "$ST/submitted.$n"; : > "$ST/typed/$n"; fi ;;
               esac ;;
  display)     [ -s "$ST/display" ] && cat "$ST/display" ;;
  *) exit 1 ;;
esac
EOS
printf '#!/usr/bin/env bash\ncat "$TMUX_STUB/ps" 2>/dev/null\n' > "$T/bin/ps"
chmod +x "$T/bin/tmux" "$T/bin/ps"

fresh() {   # a clean world
  rm -rf "$T/st" "$T/lanes" "$T/projects" "$T/checks" "$T/parked" "$T/cfg.json"; mkdir -p "$T/st/sess" "$T/projects/-p" "$T/checks" "$T/work/a" "$T/work/b"
  : > "$T/st/log"; : > "$T/st/ps"; : > "$T/parked"
  : > "$T/projects/-p/$SID1.jsonl"; : > "$T/projects/-p/$SID2.jsonl"
}
E=(env -u TMUX -u TMUX_PANE -u DREAMTEAM_TMUX_SOCKET -u DREAMTEAM_LEAD_SESSION -u LANE_REGISTRY_INNER "PATH=$T/bin:$PATH" "TMUX_STUB=$T/st" "DREAMTEAM_LANE_REGISTRY=$T/lanes" "DREAMTEAM_PARKED_LANES=$T/parked" "DREAMTEAM_CLAUDE_PROJECTS=$T/projects"
   "DREAMTEAM_CHECK_HOST=hosta" "DREAMTEAM_CHECKS_DIR=$T/checks" "DREAMTEAM_CONFIG=$T/cfg.json" "LEAD_LAUNCH_ENV=/etc/lane-env.sh" "LANE_RELAUNCH_SCOPE=off"
   "LANE_RELAUNCH_PAUSE_S=0.4" "LANE_RELAUNCH_STEP_S=0.05" "LANE_RELAUNCH_READY_S=3" "LANE_RELAUNCH_BRIEF=read your handoff" "HOME=$T/home")
reg() { "${E[@]}" bash "$REG" "$@" > "$T/out" 2> "$T/err"; }
rel() { "${E[@]}" bash "$REL" "$@" > "$T/out" 2> "$T/err"; }
calls() { cut -f2- "$T/st/log" | grep -c -- "$1" || true; }
running() { mkdir -p "$T/st/ready"; echo 4242 > "$T/st/sess/$1"; printf '4300 4242 bash\n4301 4300 claude\n' >> "$T/st/ps"; : > "$T/st/ready/$1"; }

bash -n "$REG" && bash -n "$REL" && ok "bash -n both scripts" || bad "bash -n"

# 1. the registry round trip
fresh
reg record money --cwd "$T/work/a" --sid "$SID1" --pane money:0.0 --model 'claude-fable-5-2[1m]'; rc=$?
[ "$rc" = 0 ] && [ "$(stat -c %a "$T/lanes/money.lane")" = 600 ] && [ "$(ls -A "$T/lanes")" = money.lane ] && ok "record writes one 0600 file and leaves no temp file" || bad "record: rc=$rc $(ls -A "$T/lanes" 2>&1) $(cat "$T/err")"
reg get money; [ "$(sed -n 1,7p "$T/out")" = "name=money
host=hosta
pane=money:0.0
cwd=$T/work/a
sid=$SID1
model=claude-fable-5-2[1m]
parked=no" ] && grep -qE '^updated=[0-9T:+-]+$' "$T/out" && ok "get gives back every field as recorded, with the host and the time" || bad "get: $(cat "$T/out")"
reg record money --parked yes; reg get money; grep -qx "parked=yes" "$T/out" && grep -qx "sid=$SID1" "$T/out" && grep -qx "cwd=$T/work/a" "$T/out" && ok "a later record changes what it names and keeps the rest" || bad "partial record: $(cat "$T/out")"
reg record money --parked no; reg record ha --cwd "$T/work/b"; reg list
[ "$(cat "$T/out")" = "ha	hosta	no	-	$T/work/b	-
money	hosta	no	$SID1	$T/work/a	claude-fable-5-2[1m]" ] && ok "list: one tab-separated line per lane of this host, in name order" || bad "list: $(cat -A "$T/out")"
reg forget ha; r1=$?; reg get ha; r2=$?; reg forget ha; r3=$?; [ "$r1$r2$r3" = 011 ] && [ "$(ls -A "$T/lanes")" = money.lane ] && ok "forget removes the record; get and a second forget then say there is none" || bad "forget: $r1$r2$r3"

# 2. what record refuses (22, nothing written)
fresh; n=0
for a in "record" "record bad/name --cwd /x" "record -x --cwd /x" "record new" "record new --cwd rel/path" "record new --cwd /a/../b" "record new --cwd /x --sid nope" \
         "record new --cwd /x --pane nopane" "record new --cwd /x --model ;rm" "record new --cwd /x --parked maybe" "record new --cwd /x --what y" "record new --cwd" \
         "record spire --cwd /x" "nonsense" "list extra" "get" "alive" "forget a b" "check x"; do
  reg $a; [ "$?" = 22 ] && n=$((n + 1)) || bad "not 22: '$a' ($?)"
done
[ "$n" = 19 ] && [ -z "$(ls -A "$T/lanes" 2>/dev/null)" ] && ok "bad names, paths, ids, panes, models, options, the lead's name and bad verbs: 22, nothing written" || bad "refusals: $n of 19, left: $(ls -A "$T/lanes" 2>&1)"
DREAMTEAM_LEAD_SESSION=tower "${E[@]}" DREAMTEAM_LEAD_SESSION=tower bash "$REG" record tower --cwd /x >/dev/null 2>&1; [ "$?" = 22 ] && ok "the configured lead session is not a lane either" || bad "lead by variable recorded"

# 3. a record that is not in the exact form is refused by every reader and never acted on
badrec() { fresh; reg record good --cwd "$T/work/a" --sid "$SID1"; printf '%b' "$2" > "$T/lanes/$1.lane"; }
n=0
for body in 'name=x\nhost=hosta\ncwd=/w\nparked=no\nextra=1\n' 'name=x\nhost=hosta\ncwd=/w\ncwd=/v\nparked=no\n' 'name=other\nhost=hosta\ncwd=/w\nparked=no\n' \
            'name=x\nhost=hosta\ncwd=/w\nsid=not-a-uuid\nparked=no\n' 'name=x\ncwd=/w\nparked=no\n' 'name=x\nhost=hosta\ncwd=/w; rm -rf /\nparked=no\n' \
            'name=x\nhost=hosta\ncwd=/w\nparked=perhaps\n' 'just words\n' 'name=x\nhost=hosta\ncwd=/a/../b\nparked=no\n' 'name=x\nhost=HOSTA!\ncwd=/w\nparked=no\n' \
            'name=x\nhost=hosta\ncwd=/w\nparked=no\nmodel=$(id)\n' ''; do
  badrec x "$body"; : > "$T/projects/-p/$SID3.jsonl"
  reg get x; g=$?; reg list; l=$?; lo=$(cat "$T/out"); rel; r=$?
  [ "$g" = 1 ] && [ "$l" = 1 ] && [ "$lo" = "good	hosta	no	$SID1	$T/work/a	-" ] && [ "$r" = 1 ] && grep -q "lane x: record refused, skipped" "$T/out" && grep -q "lane good: relaunched" "$T/out" && [ "$(calls 'new-session -d -s x ')" = 0 ] && n=$((n + 1)) \
    || bad "bad record accepted or mishandled: $(printf '%q' "$body") get=$g list=$l rel=$r out=$(cat "$T/out")"
done
[ "$n" = 12 ] && ok "twelve malformed records (unknown, doubled or missing keys, a name that is not the file's, values outside their pattern, empty): refused by get, list and the relaunch, which still serves the good one" || bad "malformed: $n of 12"
badrec x ''; rm -f "$T/lanes/x.lane"; ln -s "$T/lanes/good.lane" "$T/lanes/x.lane"; reg get x; [ "$?" = 1 ] && grep -q "not a plain readable file" "$T/err" && ok "a symlinked record is refused" || bad "symlinked record read"

# 4. the SessionStart hook refreshes a REGISTERED lane and writes nothing for anyone else
hook() {  # hook <display answer> <stdin> [cwd]   (in tmux pane %7)
  printf '%s' "$1" > "$T/st/display"; ( cd "${3:-$T/work/a}" && printf '%s' "$2" | "${E[@]}" TMUX=x TMUX_PANE=%7 bash "$REG" record --hook > "$T/out" 2> "$T/err" ); echo $? > "$T/rc"
}
J="{\"session_id\":\"$SID2\",\"model\":\"opus-x\",\"cwd\":\"/elsewhere\"}"
fresh; reg record money --cwd "$T/work/b" --sid "$SID1"
hook money:1.2 "$J"; reg get money
[ "$(cat "$T/rc")" = 0 ] && grep -qx "sid=$SID2" "$T/out" && grep -qx "pane=money:1.2" "$T/out" && grep -qx "cwd=$T/work/a" "$T/out" && grep -qx "model=opus-x" "$T/out" && grep -qx "parked=no" "$T/out" \
  && ok "hook: a registered lane's record gets the new session id, pane, directory and model" || bad "hook refresh: $(cat "$T/out")"
[ ! -s "$T/err" ] && ok "hook: silent" || bad "hook printed: $(cat "$T/err")"
hook stranger:0.0 "$J"; [ "$(ls -A "$T/lanes")" = money.lane ] && ok "hook: a session nobody registered is never written down" || bad "hook wrote: $(ls -A "$T/lanes")"
echo '{"laneRegistry":{"lanes":["listed-lane"]}}' > "$T/cfg.json"; hook listed-lane:0.0 "$J"; reg get listed-lane
grep -qx "sid=$SID2" "$T/out" && grep -qx "host=hosta" "$T/out" && ok "hook: a session named in the host's .laneRegistry.lanes gets its first record" || bad "hook listed: $(cat "$T/out") $(ls -A "$T/lanes")"
rm -f "$T/lanes/listed-lane.lane" "$T/cfg.json"; before=$(cat "$T/lanes/money.lane")
echo '{"laneRegistry":{"lanes":["spire"]}}' > "$T/cfg.json"
hook spire:0.0 "$J"; [ "$(ls -A "$T/lanes")" = money.lane ] && ok "hook: the lead is never a lane, also when a config lists it" || bad "hook recorded the lead"
rm -f "$T/cfg.json"; printf 'money:1.2' > "$T/st/display"; J1="{\"session_id\":\"$SID1\"}"
( cd "$T/work/a" && printf '%s' "$J1" | "${E[@]}" bash "$REG" record --hook >/dev/null 2>&1 ); r1=$?
( cd "$T/work/a" && printf '%s' "$J1" | "${E[@]}" TMUX_PANE= bash "$REG" record --hook >/dev/null 2>&1 ); r2=$?
[ "$r1$r2" = 00 ] && [ "$(cat "$T/lanes/money.lane")" = "$before" ] && ok "hook: outside tmux (no pane variable, or an empty one) nothing is read or written" || bad "hook outside tmux"
n=0; for in_ in 'not json' '{}' '{"session_id":"x"}' '{"session_id":["a"]}' ''; do hook money:1.2 "$in_"; [ "$(cat "$T/rc")" = 0 ] && [ "$(cat "$T/lanes/money.lane")" = "$before" ] && n=$((n + 1)); done
[ "$n" = 5 ] && ok "hook: input that is not JSON or holds no session id: exit 0, the record untouched" || bad "hook bad input: $n of 5"
hook 'money;x:0.0' "$J"; hook '' "$J"; [ "$(cat "$T/lanes/money.lane")" = "$before" ] && ok "hook: a pane answer that is not session:window.pane writes nothing" || bad "hook bad pane"
sed -i 's/^host=hosta$/host=hostb/' "$T/lanes/money.lane"; before=$(cat "$T/lanes/money.lane"); hook money:1.2 "$J"
[ "$(cat "$T/lanes/money.lane")" = "$before" ] && ok "hook: a record that belongs to another host is not touched" || bad "hook rewrote another host's record"
printf 'garbage\n' > "$T/lanes/money.lane"; hook money:1.2 "$J"; [ "$(cat "$T/lanes/money.lane")" = garbage ] && [ "$(cat "$T/rc")" = 0 ] && ok "hook: a record it cannot read is left for a person, never overwritten" || bad "hook overwrote a bad record"

# 5. alive: a session AND a Claude process under one of its panes; nothing less
fresh; reg alive nobody; [ "$?" = 1 ] && ok "alive: no tmux session: 1" || bad "alive without a session"
echo 4242 > "$T/st/sess/money"; printf '4300 4242 bash\n' > "$T/st/ps"; reg alive money; [ "$?" = 1 ] && ok "alive: a session with only a shell in it: 1" || bad "alive on a bare shell"
printf '4300 4242 bash\n4301 4300 claude\n' > "$T/st/ps"; reg alive money; [ "$?" = 0 ] && ok "alive: Claude as a grandchild of the pane's process: 0" || bad "alive missed claude"
printf '4242 1 claude\n' > "$T/st/ps"; reg alive money; [ "$?" = 0 ] && ok "alive: Claude as the pane's own process: 0" || bad "alive missed an exec'd claude"
printf '4300 4242 bash\n9001 1 claude\n9002 9001 claude\n' > "$T/st/ps"; reg alive money; [ "$?" = 1 ] && ok "alive: a Claude that runs somewhere else on the host does not count" || bad "alive counted a stranger"
printf '4300 4242 claude-helper\n' > "$T/st/ps"; reg alive money; [ "$?" = 1 ] && ok "alive: a process whose name only starts with claude does not count" || bad "alive counted a look-alike"

# 6. the relaunch
fresh; reg record money --cwd "$T/work/a" --sid "$SID1" --model 'opus[1m]'
rel; rc=$?
want="new-session -d -s money -x 200 -y 50 -c $T/work/a bash -lc '. /etc/lane-env.sh; claude --resume $SID1 --permission-mode bypassPermissions --model \"opus[1m]\"'"
[ "$rc" = 0 ] && [ "$(cut -f2- "$T/st/log" | grep '^new-session')" = "$want" ] && ok "a registered lane that is not running is started with the documented command, word for word" || bad "launch: rc=$rc [$(cut -f2- "$T/st/log" | grep '^new-session')] $(cat "$T/out")"
[ "$(cat "$T/out")" = "lane money: relaunched (resume 3a1e0000), brief submitted" ] && [ "$(cat "$T/st/submitted.money")" = "read your handoff" ] && ok "the brief is typed and taken; one line says so" || bad "brief: $(cat "$T/out") / $(cat "$T/st/submitted.money" 2>&1)"
keys=$(cut -f2- "$T/st/log" | grep '^send-keys' | tr '\n' '|')
[ "$keys" = "send-keys -t =money: C-u|send-keys -t =money: -l read your handoff|send-keys -t =money: Enter|" ] && ok "the keys: C-u, the text typed literally, Enter; nothing else" || bad "keys: $keys"
t1=$(grep -P '\tsend-keys -t =money: -l ' "$T/st/log" | cut -f1); t2=$(grep -P '\tsend-keys -t =money: Enter' "$T/st/log" | head -n 1 | cut -f1)
awk -v a="$t1" -v b="$t2" 'BEGIN { exit (b - a >= 0.38) ? 0 : 1 }' && ok "the pause between the typed line and Enter is there (0.4 s set, $(awk -v a="$t1" -v b="$t2" 'BEGIN { printf "%.2f", b - a }') s measured)" || bad "no pause before Enter: $(awk -v a="$t1" -v b="$t2" 'BEGIN { print b - a }')"
grep -q '^CHECK lane-liveness-hosta ok · 1 of 1 registered lanes running · ' "$T/checks/lane-liveness-hosta.line" && ok "the run leaves the CHECK line: 1 of 1 running" || bad "check line: $(cat "$T/checks/lane-liveness-hosta.line" 2>&1)"
rel; [ "$?" = 0 ] && [ "$(cat "$T/out")" = "lane money: already running" ] && [ "$(calls '^new-session')" = 1 ] && [ "$(wc -l < "$T/st/submitted.money")" = 1 ] && ok "a second run is not locked out by what the first one started, starts nothing and types nothing: a running lane is never launched twice" || bad "second run: $(cat "$T/out") new=$(calls '^new-session')"
#    parked, by the record and by the parked-lanes file
fresh; reg record p1 --cwd "$T/work/a" --sid "$SID1" --parked yes; reg record p2 --cwd "$T/work/a" --sid "$SID2"; printf '# parked by the owner\n  p2  # note\n' > "$T/parked"
rel; [ "$?" = 0 ] && [ "$(cat "$T/out")" = "lane p1: parked
lane p2: parked" ] && [ "$(calls '^new-session')" = 0 ] && [ "$(calls '^send-keys')" = 0 ] && ok "a parked lane (by its record, or named in the parked-lanes file) is never started" || bad "parked: $(cat "$T/out") new=$(calls '^new-session')"
grep -q 'ok · 0 of 0 registered lanes running, 2 parked · ' "$T/checks/lane-liveness-hosta.line" && ok "parked lanes are counted apart in the CHECK line and never make it fail" || bad "parked check: $(cat "$T/checks/lane-liveness-hosta.line")"
#    another host's record
fresh; reg record far --cwd "$T/work/a" --sid "$SID1"; sed -i 's/^host=hosta$/host=hostb/' "$T/lanes/far.lane"
rel; [ "$(cat "$T/out")" = "lane-relaunch: no lane is registered for hosta" ] && [ "$(calls '^new-session')" = 0 ] && reg list && [ ! -s "$T/out" ] && reg list --all && grep -q "^far	hostb	" "$T/out" && ok "a record from another host is ignored here (list shows it only with --all)" || bad "other host: $(cat "$T/out")"
reg record far --parked yes; [ "$?" = 1 ] && grep -q "recorded for host hostb" "$T/err" && ok "record refuses to change another host's lane" || bad "record changed another host's lane"
#    stale and incomplete records
fresh; reg record gone --cwd "$T/work/a" --sid "$SID3"; reg record nosid --cwd "$T/work/a"; reg record nodir --cwd "$T/work/missing" --sid "$SID1"
rel; rc=$?; [ "$rc" = 1 ] && [ "$(cat "$T/out")" = "lane gone: skipped: session 99999999 has no transcript on this host (a stale record)
lane nodir: skipped: its directory $T/work/missing is not there
lane nosid: skipped: no session id recorded" ] && [ "$(calls '^new-session')" = 0 ] && ok "a stale session id, a missing directory and a record without a session id are each skipped with one line; exit 1" || bad "stale: rc=$rc $(cat "$T/out")"
grep -q 'fail · 0 of 3 registered lanes running, not running: gone, nodir, nosid · run scripts/lane-relaunch.sh' "$T/checks/lane-liveness-hosta.line" && ok "the CHECK line then fails and names the lanes that are not running" || bad "fail line: $(cat "$T/checks/lane-liveness-hosta.line")"
#    a session of that name without Claude in it is left alone
fresh; reg record money --cwd "$T/work/a" --sid "$SID1"; echo 4242 > "$T/st/sess/money"; printf '4300 4242 bash\n' > "$T/st/ps"
rel; rc=$?; [ "$rc" = 1 ] && [ "$(cat "$T/out")" = "lane money: session exists, no Claude in it: left alone" ] && [ "$(calls '^new-session')" = 0 ] && [ "$(calls '^send-keys')" = 0 ] && ok "a tmux session of the lane's name without Claude: nothing started, nothing typed, said" || bad "bare session: rc=$rc $(cat "$T/out") keys=$(calls '^send-keys')"
#    the typed-not-sent quirk: Enter not taken once, then taken; never taken
fresh; reg record money --cwd "$T/work/a" --sid "$SID1"; echo 1 > "$T/st/eat-enter"
rel; [ "$?" = 0 ] && grep -q "brief submitted" "$T/out" && [ "$(calls 'send-keys -t =money: Enter')" = 2 ] && [ "$(cat "$T/st/submitted.money")" = "read your handoff" ] && ok "Enter not taken the first time: the box is read back, Enter pressed once more, then submitted" || bad "eaten once: $(cat "$T/out") enters=$(calls 'send-keys -t =money: Enter')"
fresh; reg record money --cwd "$T/work/a" --sid "$SID1"; echo 5 > "$T/st/eat-enter"
rel; rc=$?; [ "$rc" = 1 ] && [ "$(cat "$T/out")" = "lane money: relaunched (resume 3a1e0000), brief NOT submitted: the line is still in the input box" ] && [ "$(calls 'send-keys -t =money: Enter')" = 2 ] && [ ! -e "$T/st/submitted.money" ] && ok "Enter never taken: two tries, then the line says the brief is still in the box; exit 1" || bad "never taken: rc=$rc $(cat "$T/out")"
fresh; reg record money --cwd "$T/work/a" --sid "$SID1"; : > "$T/st/never-ready"
rel; rc=$?; [ "$rc" = 1 ] && [ "$(cat "$T/out")" = "lane money: relaunched (resume 3a1e0000), brief NOT typed: no prompt after 3 s" ] && [ "$(calls '^send-keys')" = 0 ] && ok "Claude never shows its prompt: nothing is typed into the pane, and the line says so" || bad "never ready: rc=$rc $(cat "$T/out") keys=$(calls '^send-keys')"
fresh; reg record money --cwd "$T/work/a" --sid "$SID1"; : > "$T/st/new.fail"
rel; rc=$?; [ "$rc" = 1 ] && [ "$(cat "$T/out")" = "lane money: tmux could not start its session" ] && [ "$(calls '^send-keys')" = 0 ] && ok "tmux cannot start the session: said, nothing typed" || bad "new-session failure: rc=$rc $(cat "$T/out")"
#    --dry-run, --only, the lock, arguments
fresh; reg record a1 --cwd "$T/work/a" --sid "$SID1"; reg record b1 --cwd "$T/work/b" --sid "$SID2"
rel --dry-run; [ "$?" = 0 ] && [ "$(cat "$T/out")" = "lane a1: would relaunch (resume 3a1e0000 in $T/work/a)
lane b1: would relaunch (resume aaaaaaaa in $T/work/b)" ] && [ "$(calls '^new-session')" = 0 ] && [ ! -e "$T/checks/lane-liveness-hosta.line" ] && ok "--dry-run names what it would start and starts nothing, writes no CHECK line" || bad "dry run: $(cat "$T/out")"
rel --only b1; [ "$(cat "$T/out")" = "lane b1: relaunched (resume aaaaaaaa), brief submitted" ] && [ "$(calls '^new-session')" = 1 ] && ok "--only starts that one lane" || bad "--only: $(cat "$T/out")"
( exec 8>> "$T/lanes/.relaunch.lock"; flock 8; rel; echo $? > "$T/rc" ); [ "$(cat "$T/rc")" = 75 ] && [ "$(calls '^new-session')" = 1 ] && ok "a second run while one holds the lock: 75, nothing started" || bad "lock: $(cat "$T/rc")"
n=0; for a in "--what" "--only" "--only bad/name" "extra"; do rel $a; [ "$?" = 22 ] && n=$((n + 1)); done
LANE_RELAUNCH_BRIEF=$'two\nlines' "${E[@]}" LANE_RELAUNCH_BRIEF=$'two\nlines' bash "$REL" >/dev/null 2>&1; [ "$?" = 22 ] && n=$((n + 1))
"${E[@]}" LANE_RELAUNCH_PAUSE_S=soon bash "$REL" >/dev/null 2>&1; [ "$?" = 22 ] && n=$((n + 1))
"${E[@]}" "LEAD_LAUNCH_ENV=/etc/x; rm" bash "$REL" >/dev/null 2>&1; [ "$?" = 22 ] && n=$((n + 1))
[ "$n" = 7 ] && ok "bad arguments, a brief of two lines, a wait that is not a number, an env path that is not plain: 22" || bad "relaunch arguments: $n of 7"

# 7. the CHECK line by itself
fresh; reg record up --cwd "$T/work/a" --sid "$SID1"; reg record down --cwd "$T/work/a" --sid "$SID2"; running up
reg check; L=$(cat "$T/checks/lane-liveness-hosta.line")
[ "$L" = "CHECK lane-liveness-hosta fail · 1 of 2 registered lanes running, not running: down · run scripts/lane-relaunch.sh, owner Sen" ] && [ "$(cat "$T/out")" = "$L" ] && ok "check: one of two running is fail, the missing lane named, three segments" || bad "check fail: $L"
reg forget down; printf 'junk\n' > "$T/lanes/odd.lane"; reg check; L=$(cat "$T/checks/lane-liveness-hosta.line")
[ "$L" = "CHECK lane-liveness-hosta warn · 1 of 1 registered lanes running, 1 records refused · look at the records in the lane registry, owner Sen" ] && ok "check: every lane running but a record refused is warn" || bad "check warn: $L"
rm -f "$T/lanes/odd.lane"; reg check; L=$(cat "$T/checks/lane-liveness-hosta.line"); [ "$L" = "CHECK lane-liveness-hosta ok · 1 of 1 registered lanes running · every 10 min, owner Sen" ] && ok "check: all running is ok" || bad "check ok: $L"

# 8. wiring: the hook entry, the units, the docs
python3 -I -c 'import json, sys
h = json.load(open(sys.argv[1]))["hooks"]["SessionStart"]
e = [x for g in h for x in g["hooks"] if "lane-registry.sh" in x["command"]]
g = [g["matcher"] for g in h for x in g["hooks"] if "lane-registry.sh" in x["command"]]
assert len(e) == 1 and e[0]["command"].endswith("lane-registry.sh\" record --hook") and 1 <= e[0]["timeout"] <= 30 and g == ["startup|resume"]' "$ROOT/hooks/hooks.json" \
  && ok "hooks.json runs the hook once, at startup and resume, with a timeout in seconds" || bad "hooks.json entry"
U="$ROOT/systemd"
grep -qx 'RequiresMountsFor=%h/Projects' "$U/dreamteam-lane-relaunch.service" && grep -qx 'WantedBy=default.target' "$U/dreamteam-lane-relaunch.service" && grep -qx 'Type=oneshot' "$U/dreamteam-lane-relaunch.service" \
  && grep -q 'scripts/lane-relaunch.sh$' "$U/dreamteam-lane-relaunch.service" && ok "the boot unit: a oneshot wanted at login-less boot, after ~/Projects is mounted, running the script from the repo" || bad "relaunch unit"
grep -q 'scripts/lane-registry.sh check$' "$U/dreamteam-lane-liveness.service" && grep -qx 'OnUnitActiveSec=10min' "$U/dreamteam-lane-liveness.timer" && grep -qx 'WantedBy=timers.target' "$U/dreamteam-lane-liveness.timer" && ok "the liveness pair: the check every 10 min" || bad "liveness units"
if command -v systemd-analyze >/dev/null 2>&1; then
  V="$T/verify"; mkdir -p "$V"; for u in dreamteam-lane-relaunch.service dreamteam-lane-liveness.service dreamteam-lane-liveness.timer; do sed 's|^ExecStart=.*|ExecStart=/bin/true|; /^ConditionPathExists=/d; /^RequiresMountsFor=/d' "$U/$u" > "$V/$u"; done
  out=$(systemd-analyze --user verify "$V"/dreamteam-lane-relaunch.service "$V"/dreamteam-lane-liveness.timer 2>&1); [ "$?" = 0 ] && ok "the units pass systemd-analyze verify" || bad "verify: $out"
  printf '[Unit]\nDescription=x\n[Timer]\nOnCalendar=not a time\n' > "$V/dreamteam-lane-liveness.timer"; systemd-analyze --user verify "$V/dreamteam-lane-liveness.timer" >/dev/null 2>&1 && bad "the verifier accepts a broken unit: the check above proves nothing" || ok "control: a broken unit is refused by the verifier"
else ok "systemd-analyze not on this host: unit verification skipped (the key checks above still ran)"; ok "(no verifier control)"; fi
grep -q '| lane-liveness |' "$ROOT/docs/CHECKS.md" && grep -q 'lane-relaunch.sh' "$ROOT/docs/CHECKS.md" && grep -q 'lane-registry.sh' "$ROOT/docs/CHECKS.md" && ok "docs/CHECKS.md has the lane-liveness row and names both scripts" || bad "docs/CHECKS.md row"

echo "lane-registry: $PASS passed, $FAIL failed"; [ "$FAIL" -eq 0 ]
