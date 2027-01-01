#!/usr/bin/env bash
# dreamteam tests — scripts/lane-registry.sh and scripts/lane-relaunch.sh (issue 336: a reboot ended every lane on
# the fleet host and nothing brought them back). Hermetic: the registry, the parked file, the projects dir and the
# checks dir are in a temp dir; tmux and ps are stubs on PATH. The tmux stub keeps a tiny model of sessions and of
# an input box (what is typed, whether Enter takes it), logs every call with its time, and never starts anything.
set -uo pipefail
export LANE_LEXICON_ROOTS=   # launch() looks at no lexicon clone of the real HOME (test-lane-lexicon-hook.sh 9)
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
REG="$ROOT/scripts/lane-registry.sh"; REL="$ROOT/scripts/lane-relaunch.sh"; LAU="$ROOT/scripts/lane-launch.sh"
T=$(mktemp -d "${XDG_RUNTIME_DIR:-/tmp}/test-lane-registry.XXXXXX") || exit 2
trap 'for p in $(cat "$T/bgpids" 2>/dev/null); do kill "$p" 2>/dev/null; done; rm -rf "$T"' EXIT
umask 077     # records made by hand below are this user's alone, like the tool's own (a record others can write
              # is refused before its content is read, which would hide every content rule; that rule has its own test)
PASS=0; FAIL=0
ok()  { PASS=$((PASS+1)); echo "PASS: $1"; }
bad() { FAIL=$((FAIL+1)); echo "FAIL: $1"; }
SID1=3a1e0000-2222-4333-8444-5e5e5e5e5e5e; SID2=aaaaaaaa-bbbb-cccc-dddd-eeeeeeeeeeee; SID3=99999999-8888-7777-6666-555555555555; SID4=4f4f4f4f-0000-4111-8222-333333333333
SID5=55555555-aaaa-4bbb-8ccc-0a0a0a0a0a0a; SID6=66666666-aaaa-4bbb-8ccc-0b0b0b0b0b0b; SID7=77777777-aaaa-4bbb-8ccc-0c0c0c0c0c0c; SID8=88888888-aaaa-4bbb-8ccc-0d0d0d0d0d0d

mkdir -p "$T/bin" "$T/st"
cat > "$T/bin/tmux" <<'EOS'
#!/usr/bin/env bash
# stub tmux: sessions are files in $ST/sess (content: the pane's pid). A session's first pane has an id (%N, in
# $ST/pane/%N: the session's name) and an input box $ST/typed/<box>. A target `=name:` means the session's ACTIVE
# pane, which is the first pane until $ST/active/<name> names another box; a target %N is always that pane.
ST="$TMUX_STUB"; mkdir -p "$ST/sess" "$ST/typed" "$ST/ready" "$ST/pane" "$ST/active"
printf '%s\t%s\n' "$(date +%s.%N)" "$*" >> "$ST/log"
tgt() { local a; for a in "$@"; do case "$a" in =*) a=${a#=}; printf '%s' "${a%%:*}"; return;; %[0-9]*) cat "$ST/pane/$a" 2>/dev/null; return;; esac; done; }
box() { local a s; for a in "$@"; do case "$a" in
          =*) a=${a#=}; s=${a%%:*}; if [ -s "$ST/active/$s" ]; then cat "$ST/active/$s"; else printf '%s' "$s"; fi; return;;
          %[0-9]*) cat "$ST/pane/$a" 2>/dev/null; return;; esac; done; }
case "$1" in
  has-session) [ -e "$ST/sess/$(tgt "$@")" ] ;;
  list-panes)  case " $* " in *" -a "*) cat "$ST"/sess/* "$ST"/panepid/* 2>/dev/null; exit 0 ;; esac    # -a: every pane of the server
               n=$(tgt "$@"); [ -e "$ST/sess/$n" ] && cat "$ST/sess/$n" ;;
  new-session) [ ! -e "$ST/new.fail" ] || exit 1
               all=" $* "
               while [ "$#" -gt 0 ]; do [ "$1" = -s ] && { n=$2; break; }; shift; done
               [ ! -e "$ST/sess/$n" ] || exit 1
               pid=$((7000 + $(ls "$ST/sess" | wc -l))); id="%$((40 + $(ls "$ST/sess" | wc -l)))"; echo "$pid" > "$ST/sess/$n"
               printf '%s' "$n" > "$ST/pane/$id"; case "$all" in *" -P "*) [ -e "$ST/no-pane-id" ] || echo "$id";; esac
               [ -e "$ST/no-claude" ] || { c=$((pid + 500)); printf '%s %s 2.1.345\n' "$c" "$pid" >> "$ST/ps"     # as 2.1.345 runs: comm = version
                 mkdir -p "$ST/../proc/$c"; ln -sfn /home/u/.local/share/claude/versions/2.1.345 "$ST/../proc/$c/exe"; printf '2.1.345\0--resume\0x\0' > "$ST/../proc/$c/cmdline"; }
               [ -e "$ST/never-ready" ] || : > "$ST/ready/$n"; : > "$ST/typed/$n"
               [ ! -s "$ST/on-new" ] || bash "$ST/on-new" >/dev/null 2>&1
               # like a real tmux server, something started here lives on with whatever descriptors it was given
               ( sleep 60 > /dev/null 2>&1 & echo $! >> "$ST/../bgpids" ) ;;
  capture-pane) n=$(box "$@"); [ -n "$n" ] || exit 1
               if [ -e "$ST/gone-after-enter" ] && [ -e "$ST/submitted.$n" ]; then echo "a screen this tool has never seen"
               elif [ -e "$ST/unframed-after-enter" ] && [ -e "$ST/submitted.$n" ]; then printf 'some output\n❯ %s\n  working\n' "$(cat "$ST/submitted.$n")"
               elif [ -e "$ST/ready/$n" ]; then printf 'some output\n──── @%s ──\n❯ %s\n────\n' "$n" "$(cat "$ST/typed/$n" 2>/dev/null)"; else echo "starting…"; fi ;;
  send-keys)   n=$(box "$@"); [ -n "$n" ] || exit 1
               case " $* " in
                 *" C-u "*) : > "$ST/typed/$n"
                            # a person (or a hook) opens another pane in that session right now: it becomes the active one
                            if [ -e "$ST/move-active" ]; then s=$(tgt "$@"); printf 'decoy' > "$ST/active/$s"; : > "$ST/ready/decoy"; : > "$ST/typed/decoy"; fi ;;
                 *" -l "*)  printf '%s' "${@: -1}" >> "$ST/typed/$n" ;;
                 *" Enter "*) if [ -s "$ST/eat-enter" ] && [ "$(cat "$ST/eat-enter")" -gt 0 ]; then echo $(( $(cat "$ST/eat-enter") - 1 )) > "$ST/eat-enter"
                              else printf '%s\n' "$(cat "$ST/typed/$n")" >> "$ST/submitted.$n"; : > "$ST/typed/$n"; fi ;;
               esac ;;
  display)     case " $* " in
                 *pane_pid*) # ONE named pane (=session:w.p, a file in $ST/panepid holding its pid), its format filled in. As tmux 3.6
                             # does (measured 2026-12-26 on a private server): a missing window or pane index is answered, rc 0, with
                             # ANOTHER pane of that session (here its first listed one); a missing session with empty fields, rc 0
                             t=""; for a in "$@"; do case "$a" in =*) t=${a#=};; esac; done; [ -n "$t" ] || exit 1
                             s=${t%%:*}; f="$ST/panepid/$t"
                             [ -e "$f" ] || f=$(ls -d "$ST/panepid/$s":* 2>/dev/null | LC_ALL=C sort | head -n 1)
                             if [ -n "$f" ] && [ -e "$f" ]; then ad=${f##*/}; pp=$(cat "$f"); elif [ -e "$ST/sess/$s" ]; then ad="$s:0.0"; pp=$(head -n 1 "$ST/sess/$s"); else ad=":."; pp=""; fi
                             w=${ad#*:}; o=${*: -1}; o=${o//'#{session_name}'/${ad%%:*}}; o=${o//'#{window_index}'/${w%%.*}}; o=${o//'#{pane_index}'/${ad##*.}}; o=${o//'#{pane_pid}'/$pp}
                             printf '%s\n' "$o" ;;
                 *) [ -s "$ST/display" ] && cat "$ST/display" ;;
               esac ;;
  *) exit 1 ;;
esac
EOS
cat > "$T/bin/ps" <<'EOP'
#!/usr/bin/env bash
cat "$TMUX_STUB/ps" 2>/dev/null
# ps-self: the stub's first four ancestors (the subshells of $(...) and the script whose $$ the walk starts from) become children of the interactive fixture
if [ -e "$TMUX_STUB/ps-self" ]; then a=$PPID; for i in 1 2 3 4; do [ "$a" -gt 1 ] 2>/dev/null || break; printf '%s 900050 bash\n' "$a"; a=$(awk '{print $4}' "/proc/$a/stat" 2>/dev/null); done; fi
exit 0
EOP
chmod +x "$T/bin/tmux" "$T/bin/ps"
cat > "$T/bin/raven" <<'EOR'
#!/usr/bin/env bash
# stub raven: `raven where [--json] <agent>` exits 0 for a name listed in $TMUX_STUB/../raven.known and 22 otherwise, with
# raven's --json envelope ({"code":22,"error":"<agent> is not a raven agent","ok":false}). $TMUX_STUB/../raven.rc forces
# another exit, printing raven.out on stdout (none: empty, as when raven's config or registry fails to load before its
# CLI answers) and raven.err on stderr. Every call is logged.
echo "$*" >> "$TMUX_STUB/../raven.log"
[ "${1:-}" = where ] || exit 2
shift; j=""; [ "${1:-}" = --json ] && { j=1; shift; }
if [ -s "$TMUX_STUB/../raven.rc" ]; then
  [ -f "$TMUX_STUB/../raven.out" ] && cat "$TMUX_STUB/../raven.out"
  [ -f "$TMUX_STUB/../raven.err" ] && cat "$TMUX_STUB/../raven.err" >&2
  exit "$(cat "$TMUX_STUB/../raven.rc")"
fi
if grep -qx -- "${1:-}" "$TMUX_STUB/../raven.known" 2>/dev/null; then
  if [ -n "$j" ]; then printf '{"agent":"%s","host":"hosta","mailbox":"%s","ok":true}\n' "$1" "$1"; else echo "$1 hosta mailbox"; fi
  exit 0
fi
if [ -n "$j" ]; then printf '{"code":22,"error":"%s is not a raven agent","ok":false}\n' "${1:-}"; else echo "raven: ${1:-} is not a raven agent" >&2; fi
exit 22
EOR
chmod +x "$T/bin/raven"; printf 'money\nfresh1\n' > "$T/raven.known"

proj() { printf '%s' "$1" | LC_ALL=C sed 's/[^A-Za-z0-9]/-/g'; }   # Claude Code's project dir name for a directory
fresh() {   # a clean world: both sessions were made in work/a AND in work/b; SID4 was made somewhere else
  rm -rf "$T/st" "$T/lanes" "$T/projects" "$T/checks" "$T/parked" "$T/cfg.json" "$T/sess"; mkdir -p "$T/st/sess" "$T/projects/-elsewhere" "$T/checks" "$T/work/a" "$T/work/b"
  : > "$T/st/log"; : > "$T/st/ps"; : > "$T/parked"
  for d in a b; do mkdir -p "$T/projects/$(proj "$T/work/$d")"; trx "$T/work/$d" > "$T/projects/$(proj "$T/work/$d")/$SID1.jsonl"; trx "$T/work/$d" > "$T/projects/$(proj "$T/work/$d")/$SID2.jsonl"; done
  trx /elsewhere > "$T/projects/-elsewhere/$SID4.jsonl"
  trx "$T/work/a" > "$T/projects/$(proj "$T/work/a")/$SID5.jsonl"; trx "$T/work/b" > "$T/projects/$(proj "$T/work/b")/$SID6.jsonl"   # ONE transcript each, as a real session has
}
trx() { printf '{"type":"mode","mode":"normal"}\nnot json at all\n{"type":"user","cwd":"%s","message":"hi"}\n{"type":"user","cwd":"/later/dir"}\n' "$1"; }   # a transcript of a session started in $1
E=(env -u TMUX -u TMUX_PANE -u DREAMTEAM_TMUX_SOCKET -u DREAMTEAM_LEAD_SESSION -u LANE_REGISTRY_INNER -u CLAUDE_CODE_ENTRYPOINT -u DREAMTEAM_LANE_HOOK_SELF -u DREAMTEAM_LANE_PROC_ROOT "PATH=$T/bin:$PATH" "TMUX_STUB=$T/st" "DREAMTEAM_LANE_REGISTRY=$T/lanes" "DREAMTEAM_PARKED_LANES=$T/parked" "DREAMTEAM_CLAUDE_PROJECTS=$T/projects"
   "DREAMTEAM_CHECK_HOST=hosta" "DREAMTEAM_CHECKS_DIR=$T/checks" "DREAMTEAM_CONFIG=$T/cfg.json" "DREAMTEAM_LANE_PROC_ROOT=$T/proc" "LEAD_LAUNCH_ENV=/etc/lane-env.sh" "LANE_RELAUNCH_SCOPE=off"
   "LANE_RELAUNCH_PAUSE_S=0.4" "LANE_RELAUNCH_STEP_S=0.05" "LANE_RELAUNCH_READY_S=3" "LANE_RELAUNCH_BRIEF=read your handoff" "HOME=$T/home" "DREAMTEAM_CLAUDE_SESSIONS=$T/sess" "DREAMTEAM_LANE_REGISTRY_LOG=$T/hook.log" "LANE_RELAUNCH_LOG=$T/rlog/relaunch.log")
mkdir -p "$T/rlog"
reg() { "${E[@]}" bash "$REG" "$@" > "$T/out" 2> "$T/err"; }
rel() { "${E[@]}" bash "$REL" "$@" > "$T/out" 2> "$T/err"; }
lau() { "${E[@]}" bash "$LAU" "$@" > "$T/out" 2> "$T/err"; }
lsl() { ls -A "$1" 2>/dev/null | grep -vx '.record.lock'; }   # what is in a registry dir, its writers' lock file aside
calls() { cut -f2- "$T/st/log" | grep -c -- "$1" || true; }
exe() {   # exe <pid> <what /proc/<pid>/exe points at> [argv...]: the fake /proc entry the Claude identity is read from
  local p=$1 t=$2; shift 2; mkdir -p "$T/proc/$p"; ln -sfn -- "$t" "$T/proc/$p/exe"; [ "$#" = 0 ] || printf '%s\0' "$@" > "$T/proc/$p/cmdline"; }
CC=/home/u/.local/share/claude/versions/2.1.345                   # how Claude Code 2.1.334+ runs: comm is the version
sess() {  # sess <pid> <sid> [procStart in the file] [start time in /proc]: Claude Code's own sessions file for that pid (as
          # 2.1.x writes ~/.claude/sessions/<pid>.json) and the process's start time, field 22 of the fake /proc/<pid>/stat
  mkdir -p "$T/sess" "$T/proc/$1"
  printf '%s (2.1.345) S 1 1 1 0 -1 0 0 0 0 0 0 0 0 0 20 0 1 0 %s 0 0\n' "$1" "${4:-424242}" > "$T/proc/$1/stat"
  printf '{"pid":%s,"sessionId":"%s","cwd":"%s","kind":"interactive","entrypoint":"cli","procStart":"%s"}\n' "$1" "$2" "$T/work/a" "${3:-424242}" > "$T/sess/$1.json"; }
running() { mkdir -p "$T/st/ready"; echo 4242 > "$T/st/sess/$1"; printf '4300 4242 bash\n4301 4300 2.1.345\n' >> "$T/st/ps"; exe 4301 "$CC" 2.1.345 --resume x; : > "$T/st/ready/$1"; }

bash -n "$REG" && bash -n "$REL" && bash -n "$LAU" && bash -n "$ROOT/scripts/lib/lane-launch-lib.sh" && ok "bash -n the three scripts and the lib" || bad "bash -n"

# The fleet default, from the launch library that passes it as --model. Until #867 it was read from EXPECTED_DEFAULT in
# model-default-check.sh; #867 took that constant out (the CHECK now accepts any Opus id), DEFM read empty, and ten
# rows of this suite failed on main (Sen 12-30 08:32).
DEFM=$(sed -n 's/^LANE_DEFAULT_MODEL="\([a-z0-9-]*\)".*/\1/p' "$ROOT/scripts/lib/lane-launch-lib.sh")

# 1. the registry round trip
fresh
reg record money --cwd "$T/work/a" --sid "$SID1" --pane money:0.0 --model 'claude-fable-5-2[1m]'; rc=$?
[ "$rc" = 0 ] && [ "$(stat -c %a "$T/lanes/money.lane")" = 600 ] && [ "$(lsl "$T/lanes")" = money.lane ] && ok "record writes one 0600 file and leaves no temp file" || bad "record: rc=$rc $(lsl "$T/lanes" 2>&1) $(cat "$T/err")"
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
reg forget ha; r1=$?; reg get ha; r2=$?; reg forget ha; r3=$?; [ "$r1$r2$r3" = 011 ] && [ "$(lsl "$T/lanes")" = money.lane ] && ok "forget removes the record; get and a second forget then say there is none" || bad "forget: $r1$r2$r3"

# 2. what record refuses (22, nothing written)
fresh; n=0
for a in "record" "record bad/name --cwd /x" "record -x --cwd /x" "record new" "record new --cwd rel/path" "record new --cwd /a/../b" "record new --cwd /x --sid nope" \
         "record new --cwd /x --pane nopane" "record new --cwd /x --model ;rm" "record new --cwd /x --parked maybe" "record new --cwd /x --what y" "record new --cwd" \
         "record spire --cwd /x" "nonsense" "list extra" "get" "alive" "forget a b" "check x"; do
  reg $a; [ "$?" = 22 ] && n=$((n + 1)) || bad "not 22: '$a' ($?)"
done
[ "$n" = 19 ] && [ -z "$(lsl "$T/lanes" 2>/dev/null)" ] && ok "bad names, paths, ids, panes, models, options, the lead's name and bad verbs: 22, nothing written" || bad "refusals: $n of 19, left: $(lsl "$T/lanes" 2>&1)"
DREAMTEAM_LEAD_SESSION=tower "${E[@]}" DREAMTEAM_LEAD_SESSION=tower bash "$REG" record tower --cwd /x >/dev/null 2>&1; [ "$?" = 22 ] && ok "the configured lead session is not a lane either" || bad "lead by variable recorded"

# 3. a record that is not in the exact form is refused by every reader and never acted on
badrec() { fresh; reg record good --cwd "$T/work/a" --sid "$SID1"; printf '%b' "$2" > "$T/lanes/$1.lane"; }
n=0
for body in 'name=x\nhost=hosta\ncwd=/w\nparked=no\nextra=1\n' 'name=x\nhost=hosta\ncwd=/w\ncwd=/v\nparked=no\n' 'name=other\nhost=hosta\ncwd=/w\nparked=no\n' \
            'name=x\nhost=hosta\ncwd=/w\nsid=not-a-uuid\nparked=no\n' 'name=x\ncwd=/w\nparked=no\n' 'name=x\nhost=hosta\ncwd=/w; rm -rf /\nparked=no\n' \
            'name=x\nhost=hosta\ncwd=/w\nparked=perhaps\n' 'just words\n' 'name=x\nhost=hosta\ncwd=/a/../b\nparked=no\n' 'name=x\nhost=HOSTA!\ncwd=/w\nparked=no\n' \
            'name=x\nhost=hosta\ncwd=/w\nparked=no\nmodel=$(id)\n' '' \
            'name=x\nhost=hosta\ncwd=/w\tfake\nparked=no\n' 'name=x\nhost=hosta\ncwd=/w\tfake\nx\ty\nparked=no\n'; do
  # the last two: a tab, and tabs with a newline, in a cwd; `list` must never print a record a tab or newline splits
  # (srv-wt-stale reads list's six tab-separated fields per lane: xreview #602 r6)
  badrec x "$body"
  reg get x; g=$?; reg list; l=$?; lo=$(cat "$T/out"); rel; r=$?
  [ "$g" = 1 ] && [ "$l" = 1 ] && [ "$lo" = "good	hosta	no	$SID1	$T/work/a	-" ] && [ "$r" = 1 ] && grep -q "lane x: record refused, skipped" "$T/out" && grep -q "lane good: relaunched" "$T/out" && [ "$(calls 'new-session -d -s x ')" = 0 ] && n=$((n + 1)) \
    || bad "bad record accepted or mishandled: $(printf '%q' "$body") get=$g list=$l rel=$r out=$(cat "$T/out")"
done
[ "$n" = 14 ] && ok "fourteen malformed records (unknown, doubled or missing keys, a name that is not the file's, values outside their pattern, empty, a tab or a newline in a cwd): refused by get, list and the relaunch, which still serves the good one" || bad "malformed: $n of 14"
badrec x ''; rm -f "$T/lanes/x.lane"; ln -s "$T/lanes/good.lane" "$T/lanes/x.lane"; reg get x; [ "$?" = 1 ] && grep -q "not a plain readable file" "$T/err" && ok "a symlinked record is refused" || bad "symlinked record read"

# 4. the SessionStart hook refreshes a REGISTERED lane and writes nothing for anyone else
# The hook asks the process table which Claude Code process it runs under. HOOK_SELF is "this process" for it:
#   900100  a shell under an INTERACTIVE session (comm 2.1.345, exe claude/versions, started with --resume, nothing above it)
#   900200  a shell under a run that an interactive session STARTED (a Claude above a Claude)
#   900300  a shell under a HEADLESS run alone: comm claude, its command line holds -p (as 2.1.337 shows it)
#   900350  the same with --print
#   900400  a shell under a process whose comm is a version number but whose exe is not Claude Code (no Claude above)
#   900500  a process in no row of the table
#   900600  a shell under a Claude whose command line cannot be read
proctable() {
  # every Claude here runs as 2.1.334+ does: comm = its version, exe = claude/versions/<v> (12-11: a version comm was
  # read as headless, so the hook refused every lane's own session at the 23:47 relaunch, 7 of 7)
  grep -q '^900100 ' "$T/st/ps" 2>/dev/null || printf '%s\n' '900100 900050 bash' '900050 1 2.1.345' '900200 900150 bash' '900150 900060 2.1.345' '900060 1 2.1.345' \
    '900300 900250 bash' '900250 1 2.1.345' '900350 900340 bash' '900340 1 2.1.345' '900400 900390 bash' '900390 1 2.1.336' '900600 900590 bash' '900590 1 2.1.345' >> "$T/st/ps"
  mkdir -p "$T/proc/900050" "$T/proc/900150" "$T/proc/900060" "$T/proc/900250" "$T/proc/900340" "$T/proc/900390"
  local q; for q in 900050 900150 900060 900250 900340 900590; do mkdir -p "$T/proc/$q"; [ -e "$T/st/noexe.$q" ] || ln -sfn -- "$CC" "$T/proc/$q/exe"; done
  ln -sfn /usr/bin/sleep "$T/proc/900390/exe"          # a version-shaped comm on something that is not Claude Code
  if [ -e "$T/st/emptycmd" ]; then : > "$T/proc/900050/cmdline"; else printf 'claude\0--resume\0x\0--model\0print-p\0' > "$T/proc/900050/cmdline"; fi; cp "$T/proc/900050/cmdline" "$T/proc/900060/cmdline"; printf 'claude\0' > "$T/proc/900150/cmdline"
  printf 'claude\0--model\0m\0-p\0say ok\0' > "$T/proc/900250/cmdline"; printf 'claude\0--print\0say ok\0' > "$T/proc/900340/cmdline"; printf 'claude\0' > "$T/proc/900390/cmdline"
  [ ! -e "$T/st/emptycmd.900060" ] || : > "$T/proc/900060/cmdline"; [ ! -e "$T/st/nocmd.900060" ] || rm -f "$T/proc/900060/cmdline"
}
hook() {  # hook <display answer> <stdin> [cwd]   (in tmux pane %7; HOOK_SELF picks the process it runs as, default interactive; HOOK_ENTRY the entrypoint variable)
  printf '%s' "$1" > "$T/st/display"; proctable
  ( cd "${3:-$T/work/a}" && printf '%s' "$2" | "${E[@]}" TMUX=x TMUX_PANE=%7 DREAMTEAM_LANE_HOOK_SELF="${HOOK_SELF:-900100}" DREAMTEAM_LANE_PROC_ROOT="$T/proc" ${HOOK_ENTRY:+CLAUDE_CODE_ENTRYPOINT="$HOOK_ENTRY"} bash "$REG" record --hook > "$T/out" 2> "$T/err" ); echo $? > "$T/rc"
}
J="{\"session_id\":\"$SID5\",\"model\":\"claude-opus-x\",\"cwd\":\"/elsewhere\",\"source\":\"resume\"}"     # SID5 was made in work/a; the payload's cwd is NOT what is recorded
fresh; reg record money --cwd "$T/work/b" --sid "$SID1"       # seeded: SID1 in work/b. The hook runs in a THIRD place ($T/work); SID5 was made in work/a
hook money:1.2 "$J" "$T/work"; reg get money
[ "$(cat "$T/rc")" = 0 ] && grep -qx "sid=$SID5" "$T/out" && grep -qx "pane=money:1.2" "$T/out" && grep -qx "cwd=$T/work/a" "$T/out" && grep -qx "model=claude-opus-x" "$T/out" && grep -qx "parked=no" "$T/out" \
  && ok "hook: a registered lane's record (seeded with SID1 in work/b, the hook itself running in a third directory) gets the new session id, pane and model, and the directory THAT session's transcript is keyed on: not the hook's own, not the old one" || bad "hook refresh: $(cat "$T/out")"
[ ! -s "$T/err" ] && ok "hook: silent" || bad "hook printed: $(cat "$T/err")"
#    PR 341: the directory is the transcript's, never the hook's own and never the old record's
hook money:1.2 "$J" "$T/work/b"; reg get money; grep -qx "cwd=$T/work/a" "$T/out" && ok "hook fired from ANOTHER directory (a session resumed elsewhere): the record still gets the directory the session was made in" || bad "hook from elsewhere: $(cat "$T/out")"
ln -s "$T/work/a" "$T/work/link-a"; mkdir -p "$T/projects/$(proj "$T/work/link-a")"; trx "$T/work/link-a" > "$T/projects/$(proj "$T/work/link-a")/$SID7.jsonl"     # an older start: keyed on the symlink spelling
J7="{\"session_id\":\"$SID7\",\"model\":\"claude-opus-x\",\"cwd\":\"$T/work/a\",\"source\":\"resume\"}"
reg record money --cwd "$T/work/link-a" --sid "$SID1"; hook money:1.2 "$J7"; reg get money; rel --dry-run
grep -qx "cwd=$T/work/link-a" "$T/lanes/money.lane" && grep -qx "sid=$SID7" "$T/lanes/money.lane" && [ "$(cat "$T/out")" = "lane money: would relaunch (resume 77777777 in $T/work/link-a, model claude-opus-x)" ] \
  && ok "a session keyed on the SYMLINK spelling, the hook fired from the physical path: the record holds the symlink spelling with that session id, and the relaunch would resume it (not foreign)" || bad "symlink-keyed sid: $(cat "$T/out") / $(cat "$T/lanes/money.lane")"
hook money:1.2 "$J"; reg get money; rel --dry-run
grep -qx "cwd=$T/work/a" "$T/lanes/money.lane" && grep -qx "sid=$SID5" "$T/lanes/money.lane" && [ "$(cat "$T/out")" = "lane money: would relaunch (resume 55555555 in $T/work/a, model claude-opus-x)" ] \
  && ok "then a FRESH session keyed on the physical spelling: it REPLACES the symlink record (directory and session id from one namespace), and the relaunch would resume it" || bad "fresh sid over a symlink record: $(cat "$T/out") / $(cat "$T/lanes/money.lane")"
rm -f "$T/lanes/.relaunch.lock" "$T/work/link-a"
#    no transcript yet: only a NEW session, and only on Claude Code's own word of where it will be keyed
before=$(cat "$T/lanes/money.lane"); : > "$T/hook.log"
one() { [ "$(cat "$T/lanes/money.lane")" = "$before" ] && [ "$(wc -l < "$T/hook.log")" = 1 ] && grep -q "$1" "$T/hook.log"; }     # nothing written, exactly ONE log line, the reason
J8() { printf '{"session_id":"%s","cwd":"%s","transcript_path":"%s","source":"%s"}' "$SID8" "$1" "$2" "$3"; }
hook money:1.2 "$(J8 "$T/work/b" "$T/projects/$(proj "$T/work/b")/$SID8.jsonl" resume)"
one " hook money: session 88888888: no transcript of it on this host, and it is not a new session: the record is left as it was$" \
  && ok "a resumed session with no transcript on this host: nothing written, ONE log line" || bad "resume without transcript: $(cat "$T/hook.log") / $(cat "$T/lanes/money.lane")"
n=0; for tp in "$T/projects/-elsewhere/$SID8.jsonl" "$T/projects/$(proj "$T/work/b")/other.jsonl" "/x/$(proj "$T/work/b")/$SID8.jsonl" ""; do : > "$T/hook.log"; hook money:1.2 "$(J8 "$T/work/b" "$tp" startup)"; one "a new session whose payload does not say where it will be keyed: the record is left as it was$" && n=$((n + 1)); done
: > "$T/hook.log"; hook money:1.2 "$(J8 "" "$T/projects/-/$SID8.jsonl" startup)"; one "a new session whose payload does not say where it will be keyed" && n=$((n + 1)); : > "$T/hook.log"
[ "$n" = 5 ] && ok "a new session whose payload does not place its transcript under the key of its own cwd (another key, another name, another projects dir, no path, no cwd): nothing written, exactly one log line each" || bad "startup payload forms: $n of 5"
hook money:1.2 "$(J8 "$T/work/b" "$T/projects/$(proj "$T/work/b")/$SID8.jsonl" startup)"; reg get money
grep -qx "cwd=$T/work/b" "$T/out" && grep -qx "sid=$SID8" "$T/out" && [ ! -s "$T/hook.log" ] && ok "a NEW session (no transcript yet, source startup, the payload's path is the key of the payload's cwd): recorded with that directory and its session id" || bad "new session: $(cat "$T/out")"
before=$(cat "$T/lanes/money.lane"); : > "$T/hook.log"; cp "$T/projects/$(proj "$T/work/a")/$SID5.jsonl" "$T/projects/-elsewhere/$SID5.jsonl"; hook money:1.2 "$J"
one "session 55555555: 2 transcripts carry its id: the record is left as it was$" && ok "two transcripts with one session id: no guess, nothing written, said" || bad "two transcripts: $(cat "$T/hook.log")"
#    Flow row 84bc46d3 (found 2026-12-05 on two of nine lanes): only the lane's OWN interactive session refreshes its
#    record. A headless run started from the lane's pane, and a session in another pane, wrote theirs.
for d in lanes st projects work; do cp -a "$T/$d" "$T/keep.$d"; done; keepbefore=${before:-}; cp "$T/hook.log" "$T/keep.hook.log" 2>/dev/null || : > "$T/keep.hook.log"   # this block makes its own worlds
JH() { printf '{"session_id":"%s","model":"probe-m","cwd":"%s","source":"resume"}' "$SID6" "$T/work/b"; }      # SID6: ONE transcript, made in work/b
fresh; reg record money --cwd "$T/work/a" --sid "$SID5" --pane money:0.0 --model lane-model; before=$(cat "$T/lanes/money.lane"); : > "$T/hook.log"
n=0; for c in "900200:child" "900300:headless" "900350:headless" "900400:unknown" "900500:unknown" "900600:unknown"; do
  : > "$T/hook.log"; HOOK_SELF=${c%%:*} hook money:0.0 "$(JH)"
  one " hook money: session 66666666: not the lane's own interactive session (${c#*:}): the record is left as it was$" && n=$((n + 1)) || echo "  (${c}: $(cat "$T/hook.log"))"
done
[ "$n" = 6 ] && ok "the hook fired by something that is not the lane's own interactive session writes nothing and says which, one line each: a run an interactive session started (a Claude above a Claude), a headless run by -p and by --print, a version-named process that is not Claude Code, no Claude above the hook, a command line that cannot be read" || bad "who fired the hook: $n of 6"
: > "$T/hook.log"; HOOK_ENTRY=sdk-cli hook money:0.0 "$(JH)"
one "not the lane's own interactive session (headless)" && ok "the entrypoint variable says sdk-cli (what a real headless run on 2.1.337 carries): nothing written, said" || bad "entrypoint: $(cat "$T/hook.log")"
: > "$T/hook.log"; mv "$T/bin/ps" "$T/bin/ps.real"; printf '#!/usr/bin/env bash\nexit 1\n' > "$T/bin/ps"; chmod +x "$T/bin/ps"; hook money:0.0 "$(JH)"; mv "$T/bin/ps.real" "$T/bin/ps"
one "not the lane's own interactive session (unknown)" && ok "a process table that cannot be read: nothing written, said" || bad "ps fails: $(cat "$T/hook.log")"
#    the hook's own process by default ($$, no DREAMTEAM_LANE_HOOK_SELF): only the stub makes it a child of the fixture
: > "$T/hook.log"; : > "$T/st/ps-self"; printf 'money:0.0' > "$T/st/display"; proctable
( cd "$T/work/a" && JH | "${E[@]}" TMUX=x TMUX_PANE=%7 DREAMTEAM_LANE_PROC_ROOT="$T/proc" CLAUDE_CODE_ENTRYPOINT=cli bash "$REG" record --hook > "$T/out" 2> "$T/err" ); rm -f "$T/st/ps-self"; reg get money
grep -qx "sid=$SID6" "$T/out" && [ ! -s "$T/hook.log" ] && ok "with no DREAMTEAM_LANE_HOOK_SELF the hook walks up from its own process and finds the lane's interactive session" || bad "default self: $(cat "$T/out") log=[$(cat "$T/hook.log")] err=[$(cat "$T/err")]"
fresh; reg record money --cwd "$T/work/a" --sid "$SID5" --pane money:0.0 --model lane-model; before=$(cat "$T/lanes/money.lane"); : > "$T/hook.log"
#    an ancestor of ours whose exe cannot be read, and a command line that reads empty: unknown, nothing written (xreview r1 #2, #3)
: > "$T/st/noexe.900060"; rm -f "$T/proc/900060/exe"; HOOK_SELF=900200 hook money:0.0 "$(JH)"; rm -f "$T/st/noexe.900060"
one "not the lane's own interactive session (unknown)" && ok "a Claude whose outer ancestor (ours) has an exe that cannot be read: unknown, not interactive" || bad "unreadable outer exe: $(cat "$T/hook.log")"
n=0; for mk in emptycmd nocmd; do
  : > "$T/hook.log"; : > "$T/st/noexe.900060"; : > "$T/st/$mk.900060"; rm -f "$T/proc/900060/exe"; HOOK_SELF=900200 hook money:0.0 "$(JH)"; rm -f "$T/st/noexe.900060" "$T/st/$mk.900060"
  one "not the lane's own interactive session (unknown)" && n=$((n + 1)) || echo "  ($mk: $(cat "$T/hook.log"))"
done; proctable
[ "$n" = 2 ] && ok "an outer ancestor of ours with an unreadable exe AND an empty or unreadable command line: unknown (xreview r2 #1)" || bad "outer exe+cmdline unknown: $n of 2"
: > "$T/hook.log"; : > "$T/st/emptycmd"; hook money:0.0 "$(JH)"; rm -f "$T/st/emptycmd"; proctable
one "not the lane's own interactive session (unknown)" && ok "an interactive-looking Claude whose command line reads empty: unknown" || bad "empty cmdline: $(cat "$T/hook.log")"
#    the user's own systemd manager above the lane: ours, exe unreadable (non-dumpable), command line not Claude's: no Claude
printf '%s\n' '900700 900650 bash' '900650 900640 2.1.345' '900640 1 systemd' >> "$T/st/ps"; mkdir -p "$T/proc/900650" "$T/proc/900640"
ln -sfn -- "$CC" "$T/proc/900650/exe"; printf '2.1.345\0--resume\0x\0' > "$T/proc/900650/cmdline"; printf '/usr/lib/systemd/systemd\0--user\0' > "$T/proc/900640/cmdline"
: > "$T/hook.log"; HOOK_SELF=900700 hook money:0.0 "$(JH)"; reg get money
grep -qx "sid=$SID6" "$T/out" && [ ! -s "$T/hook.log" ] && ok "a lane under the user's systemd manager (ours, exe unreadable, not Claude by its command line): interactive, refreshed" || bad "systemd above: $(cat "$T/hook.log")"
fresh; reg record money --cwd "$T/work/a" --sid "$SID5" --pane money:0.0 --model lane-model; before=$(cat "$T/lanes/money.lane"); : > "$T/hook.log"
: > "$T/hook.log"; HOOK_ENTRY=cli hook money:0.0 "$(JH)"; reg get money
grep -qx "sid=$SID6" "$T/out" && grep -qx "cwd=$T/work/b" "$T/out" && [ ! -s "$T/hook.log" ] && ok "control: the SAME payload from the interactive session of that pane is written (an argument that merely contains -p, like a model name, is no -p)" || bad "interactive control: $(cat "$T/out") $(cat "$T/hook.log")"
#    another pane of the lane's tmux session
fresh; reg record money --cwd "$T/work/a" --sid "$SID5" --pane money:0.0; before=$(cat "$T/lanes/money.lane"); : > "$T/hook.log"
mkdir -p "$T/st/panepid"; echo 7100 > "$T/st/panepid/money:0.0"; printf '7600 7100 2.1.345\n' >> "$T/st/ps"; exe 7600 "$CC" 2.1.345 --resume x
hook money:1.1 "$(JH)"
one " hook money: session 66666666 runs in money:1.1, and the recorded pane money:0.0 still holds the lane's interactive session: the record is left as it was$" \
  && ok "an interactive session in ANOTHER pane of the lane's tmux session, while the recorded pane still holds the lane: nothing written, one log line naming both panes" || bad "other pane: $(cat "$T/hook.log") / $(cat "$T/lanes/money.lane")"
grep -q "display -p -t =money:0.0 .*#{pane_pid}" "$T/st/log" && ok "the recorded pane is asked of the session by its EXACT name (=money:0.0)" || bad "pane_live target: $(grep display "$T/st/log" | tail -2)"
exe 7600 "$CC" 2.1.345 --resume x -- -p; : > "$T/hook.log"; hook money:1.1 "$(JH)"
one " hook money: session 66666666 runs in money:1.1, and the recorded pane money:0.0 still holds the lane's interactive session: the record is left as it was$" \
  && ok "an interactive session whose prompt after -- is the word -p still holds its pane (options end at --)" || bad "-- then -p: $(cat "$T/hook.log")"
: > "$T/st/ps"; proctable; printf '7600 7100 bash\n7700 7600 2.1.336\n' >> "$T/st/ps"; exe 7600 /usr/bin/bash; exe 7700 "$CC" 2.1.336 -p ok; : > "$T/hook.log"; hook money:1.1 "$(JH)"; reg get money
grep -qx "pane=money:1.1" "$T/out" && grep -qx "sid=$SID6" "$T/out" && ok "the recorded pane now holds only a shell and a headless run: the lane has moved, the new pane and session are taken" || bad "moved (no interactive left): $(cat "$T/out") $(cat "$T/hook.log")"
fresh; reg record money --cwd "$T/work/a" --sid "$SID5" --pane money:0.0; : > "$T/hook.log"
hook money:1.1 "$(JH)"; reg get money
grep -qx "pane=money:1.1" "$T/out" && grep -qx "sid=$SID6" "$T/out" && ok "the recorded pane is gone: the new pane and session are taken" || bad "moved (pane gone): $(cat "$T/out") $(cat "$T/hook.log")"
#    tmux 3.6 answers a target whose window or pane index is missing with ANOTHER pane of that session, rc 0 (measured
#    2026-12-26 on a private server): the pane it names must be the recorded one, or the recorded pane is gone
fresh; reg record money --cwd "$T/work/a" --sid "$SID5" --pane money:0.0; mkdir -p "$T/st/panepid"; echo 7100 > "$T/st/panepid/money:1.0"; printf '7600 7100 2.1.345\n' >> "$T/st/ps"; exe 7600 "$CC" 2.1.345 --resume x; : > "$T/hook.log"
hook money:1.1 "$(JH)"; reg get money
grep -qx "pane=money:1.1" "$T/out" && grep -qx "sid=$SID6" "$T/out" && ok "the recorded pane is gone and tmux answers with another pane of the session holding a Claude: the new pane and session are taken" || bad "moved (tmux answered another pane): $(cat "$T/out") $(cat "$T/hook.log")"
fresh; reg record money --cwd "$T/work/a" --sid "$SID5" --pane money:0.0; mkdir -p "$T/st/panepid"; echo 7100 > "$T/st/panepid/money:0.0"; printf '7600 7100 2.1.345\n' >> "$T/st/ps"; exe 7600 "$CC" 2.1.345 --resume x; : > "$T/hook.log"
hook money:0.0 "$(JH)"; reg get money
grep -qx "sid=$SID6" "$T/out" && [ ! -s "$T/hook.log" ] && ok "the lane's own pane, its interactive session restarted or resumed there: refreshed as before" || bad "own pane: $(cat "$T/out") $(cat "$T/hook.log")"
for d in lanes st projects work; do rm -rf "${T:?}/$d"; mv "$T/keep.$d" "$T/$d"; done; before=$keepbefore; cp "$T/keep.hook.log" "$T/hook.log"     # the world as it was before this block
rm -f "$T/projects/-elsewhere/$SID5.jsonl"; printf '{"type":"mode"}\n' > "$T/projects/$(proj "$T/work/b")/$SID6.jsonl"; : > "$T/hook.log"
J6="{\"session_id\":\"$SID6\",\"source\":\"resume\"}"; K6="$T/projects/$(proj "$T/work/b")/$SID6.jsonl"; n=0
hook money:1.2 "$J6"; one "names no starting directory: the record is left as it was$" && n=$((n + 1))                                   # a transcript without a cwd
rm -f "$K6"; mkdir "$K6"; : > "$T/hook.log"; hook money:1.2 "$J6"; one "cannot be read as this user's plain file" && n=$((n + 1)); rmdir "$K6"      # a DIRECTORY at the transcript's name
trx "$T/work/b" > "$K6"; chmod 000 "$K6"; : > "$T/hook.log"; hook money:1.2 "$J6"; one "cannot be read as this user's plain file" && n=$((n + 1)); chmod 600 "$K6"   # mode 000
rm -f "$K6"; mkfifo "$K6"; : > "$T/hook.log"; t0=$(date +%s); hook money:1.2 "$J6"; one "cannot be read as this user's plain file" && [ $(( $(date +%s) - t0 )) -le 3 ] && n=$((n + 1)); rm -f "$K6"   # a FIFO: no hang
mkdir -p "$T/outside"; trx "$T/work/b" > "$T/outside/$SID6.jsonl"; mv "$T/projects/$(proj "$T/work/b")" "$T/projects/keep-b"; ln -s "$T/outside" "$T/projects/$(proj "$T/work/b")"; : > "$T/hook.log"
hook money:1.2 "$J6"; one "session 66666666: its transcript's project dir is a symlink: the record is left as it was$" && n=$((n + 1))                # the project dir itself is a symlink to somewhere else
rm -f "$T/projects/$(proj "$T/work/b")"; mv "$T/projects/keep-b" "$T/projects/$(proj "$T/work/b")"; rm -rf "$T/outside"
[ "$n" = 5 ] && ok "a transcript that names no starting directory, a directory at its name, a file of mode 000, a FIFO (no hang) and a project dir that is a symlink: nothing written, exactly ONE log line each with its reason" || bad "unreadable transcripts: $n of 5: $(cat "$T/hook.log")"
ln -s "$T/projects/$(proj "$T/work/a")/$SID5.jsonl" "$T/projects/-elsewhere/$SID7.jsonl"; rm -f "$T/projects/$(proj "$T/work/link-a")/$SID7.jsonl"; : > "$T/hook.log"
hook money:1.2 "$J7"; one "session 77777777: its transcript cannot be read as this user's plain file" && ok "a transcript that is a symlink (to a real transcript) is never followed by the reader: nothing written, one line" || bad "symlinked transcript in the hook: $(cat "$T/hook.log")"
rm -f "$T/projects/-elsewhere/$SID7.jsonl"; trx "$T/work/b" > "$T/projects/$(proj "$T/work/b")/$SID6.jsonl"; reg record money --cwd "$T/work/b" --sid "$SID1"
hook stranger:0.0 "$J"; [ "$(lsl "$T/lanes")" = money.lane ] && ok "hook: a session nobody registered is never written down" || bad "hook wrote: $(lsl "$T/lanes")"
echo '{"laneRegistry":{"lanes":["listed-lane"]}}' > "$T/cfg.json"; hook listed-lane:0.0 "$J"; reg get listed-lane
grep -qx "sid=$SID5" "$T/out" && grep -qx "host=hosta" "$T/out" && grep -qx "cwd=$T/work/a" "$T/out" && ok "hook: a session named in the host's .laneRegistry.lanes gets its first record" || bad "hook listed: $(cat "$T/out") $(lsl "$T/lanes")"
rm -f "$T/lanes/listed-lane.lane" "$T/cfg.json"; before=$(cat "$T/lanes/money.lane")
echo '{"laneRegistry":{"lanes":["spire"]}}' > "$T/cfg.json"
hook spire:0.0 "$J"; [ "$(lsl "$T/lanes")" = money.lane ] && ok "hook: the lead is never a lane, also when a config lists it" || bad "hook recorded the lead"
rm -f "$T/cfg.json"; printf 'money:1.2' > "$T/st/display"; J1="{\"session_id\":\"$SID6\",\"source\":\"resume\"}"     # a session with ONE transcript: inside tmux this WOULD be written
: > "$T/st/log"   # "nothing is READ" too: tmux is never asked (a real tmux takes an empty -t as the current pane)
( cd "$T/work/a" && printf '%s' "$J1" | "${E[@]}" bash "$REG" record --hook >/dev/null 2>&1 ); r1=$?
( cd "$T/work/a" && printf '%s' "$J1" | "${E[@]}" TMUX_PANE= bash "$REG" record --hook >/dev/null 2>&1 ); r2=$?
[ "$r1$r2" = 00 ] && [ "$(cat "$T/lanes/money.lane")" = "$before" ] && [ "$(calls display)" = 0 ] && ok "hook: outside tmux (no pane variable, or an empty one) nothing is read or written" || bad "hook outside tmux: rc $r1$r2, display calls $(calls display)"
mkdir -p "$T/projects/-elsewhere/sub"; trx "$T/work/a" > "$T/projects/-elsewhere/sub/$SID4.jsonl"      # reachable only through an id that is not a uuid
n=0; for in_ in 'not json' '{}' '{"session_id":"x"}' '{"session_id":["a"]}' '' "{\"session_id\":\"sub/$SID4\",\"source\":\"resume\"}"; do hook money:1.2 "$in_"; [ "$(cat "$T/rc")" = 0 ] && [ "$(cat "$T/lanes/money.lane")" = "$before" ] && n=$((n + 1)); done
[ "$n" = 6 ] && ok "hook: input that is not JSON, holds no session id, or an id that is not a uuid (one that would reach a transcript through a sub-path): exit 0, the record untouched" || bad "hook bad input: $n of 6"
hook 'money;x:0.0' "$J"; hook '' "$J"; [ "$(cat "$T/lanes/money.lane")" = "$before" ] && ok "hook: a pane answer that is not session:window.pane writes nothing" || bad "hook bad pane"
sed -i 's/^host=hosta$/host=hostb/' "$T/lanes/money.lane"; before=$(cat "$T/lanes/money.lane"); hook money:1.2 "$J"
[ "$(cat "$T/lanes/money.lane")" = "$before" ] && ok "hook: a record that belongs to another host is not touched" || bad "hook rewrote another host's record"
printf 'garbage\n' > "$T/lanes/money.lane"; hook money:1.2 "$J"; [ "$(cat "$T/lanes/money.lane")" = garbage ] && [ "$(cat "$T/rc")" = 0 ] && ok "hook: a record it cannot read is left for a person, never overwritten" || bad "hook overwrote a bad record"

# 5. alive: a session AND a Claude process under one of its panes; nothing less. A Claude process is known by what
#    /proc/<pid>/exe points at (a claude binary, or claude/versions/<v>), never by its comm: since 2.1.334 the comm is
#    the version (2.1.345 on 12-11), and a comm test read 0 of 7 lanes running while all 7 ran (lane-liveness 23:56).
fresh; rm -rf "$T/proc"; reg alive nobody; [ "$?" = 1 ] && ok "alive: no tmux session: 1" || bad "alive without a session"
echo 4242 > "$T/st/sess/money"; printf '4300 4242 bash\n' > "$T/st/ps"; exe 4300 /usr/bin/bash; reg alive money; [ "$?" = 1 ] && ok "alive: a session with only a shell in it: 1" || bad "alive on a bare shell"
printf '4300 4242 bash\n4301 4300 2.1.345\n' > "$T/st/ps"; exe 4301 "$CC"; reg alive money; [ "$?" = 0 ] && ok "alive: Claude Code 2.1.345 (comm 2.1.345, exe claude/versions/2.1.345) as a grandchild of the pane's process: 0" || bad "alive missed a version-named claude"
exe 4301 "$CC (deleted)"; reg alive money; [ "$?" = 0 ] && ok "alive: the same after an update removed its binary (exe ends in ' (deleted)'): 0" || bad "alive missed a claude whose binary was replaced"
printf '4242 1 claude\n' > "$T/st/ps"; exe 4242 /usr/local/bin/claude; reg alive money; [ "$?" = 0 ] && ok "alive: a claude binary as the pane's own process: 0" || bad "alive missed an exec'd claude"
printf '4242 1 claude\n' > "$T/st/ps"; exe 4242 /usr/bin/python3.12; reg alive money; [ "$?" = 1 ] && ok "alive: a process that only CALLS itself claude (comm claude, exe python) does not count" || bad "alive believed a comm"
printf '4300 4242 bash\n4301 4300 2.1.345\n' > "$T/st/ps"; exe 4301 /usr/bin/sleep; reg alive money; [ "$?" = 1 ] && ok "alive: a version-shaped comm whose exe is not Claude Code does not count" || bad "alive counted a version-named stranger"
printf '4300 4242 bash\n9001 1 2.1.345\n9002 9001 2.1.345\n' > "$T/st/ps"; exe 9001 "$CC"; exe 9002 "$CC"; reg alive money; [ "$?" = 1 ] && ok "alive: a Claude that runs somewhere else on the host does not count" || bad "alive counted a stranger"
printf '4300 4242 claude-helper\n' > "$T/st/ps"; exe 4300 /opt/x/claude-helper; reg alive money; [ "$?" = 1 ] && ok "alive: a binary whose name only starts with claude does not count" || bad "alive counted a look-alike"
printf '4300 4242 bash\n4301 4300 node\n' > "$T/st/ps"; exe 4301 /usr/bin/node node /usr/lib/node_modules/@anthropic-ai/claude-code/cli.js --resume x; reg alive money; [ "$?" = 0 ] && ok "alive: an npm install (exe node, argv .../@anthropic-ai/claude-code/cli.js): 0" || bad "alive missed an npm claude"
exe 4301 /usr/bin/node node /srv/app/server.js; reg alive money; [ "$?" = 1 ] && ok "alive: node running anything else does not count" || bad "alive counted a node app"
exe 4301 /opt/claude/versions/2.1; reg alive money; [ "$?" = 1 ] && ok "alive: a versions/ path that is not N.N.N does not count" || bad "alive took a two-part version"
printf '4300 4242 bash\n4301 4300 2.1.345\n' > "$T/st/ps"; rm -f "$T/proc/4301/exe"; reg alive money; [ "$?" = 1 ] && ok "alive: an exe that cannot be read is not a Claude (no guess from the name)" || bad "alive guessed without an exe"

# 5b. friction row 2026-12-08 09:04 (lane-registry): a lane that lives in ANOTHER lane's tmux session (a pane such as
# other:1.1) has no session of its own name. alive finds it by IDENTITY, never by a position (round 1 on PR 695): the
# session its record names (sid=) must be the one an interactive Claude Code runs in some pane of this tmux server, as
# that Claude's own sessions file says, with a procStart equal to the process's start time. Fixtures: the pane
# other:1.1 is pid 7100; the Claude under it is 7600.
g5() { fresh; reg record guest --cwd "$T/work/a" --sid "$SID5" --pane other:1.1; mkdir -p "$T/st/panepid"; echo 7100 > "$T/st/panepid/other:1.1"
       printf '7600 7100 2.1.345\n' > "$T/st/ps"; exe 7600 "$CC" 2.1.345; sess 7600 "${1:-$SID5}"; : > "$T/st/log"; }
g5; reg alive guest; [ "$?" = 0 ] && ok "alive: a lane with no tmux session of its own name is alive where an interactive Claude runs ITS session (sid=)" || bad "alive missed the lane by its session id: $(cat "$T/err")"
grep -q "list-panes -a " "$T/st/log" && ! grep -q "display" "$T/st/log" && ok "…found among every pane of the server, never by asking tmux for the recorded position" || bad "how alive asked tmux: $(cut -f2- "$T/st/log" | tr '\n' ' ')"
reg check; L=$(cat "$T/checks/lane-liveness-hosta.line" 2>&1)
case "$L" in "CHECK lane-liveness-hosta ok · 1 of 1 registered lanes running, "*) ok "check: the lane running its session in another session's pane counts as running" ;; *) bad "check with a lane in another session's pane: $L" ;; esac
#    finding 1: ANOTHER session's Claude at the recorded position is not this lane
g5 "$SID6"; reg alive guest; [ "$?" = 1 ] && ok "alive: an interactive Claude of ANOTHER session at the recorded pane is not the lane" || bad "alive took another session's Claude at the recorded pane"
reg check; L=$(cat "$T/checks/lane-liveness-hosta.line" 2>&1)
case "$L" in "CHECK lane-liveness-hosta fail · 0 of 1 registered lanes running, "*"not running: guest"*) ok "check: the dead lane whose position another session holds fails, named" ;; *) bad "check hid a dead lane behind another session's Claude: $L" ;; esac
rel; grep -q "^lane guest: relaunched" "$T/out" && ! grep -q "already running" "$T/out" && ok "relaunch: the dead lane whose position another session holds is relaunched, not skipped as running" || bad "relaunch skipped the dead lane: $(cat "$T/out")"
g5; reg record guest2 --cwd "$T/work/b" --sid "$SID6" --pane other:1.1; reg check; L=$(cat "$T/checks/lane-liveness-hosta.line" 2>&1)
case "$L" in "CHECK lane-liveness-hosta fail · 1 of 2 registered lanes running, "*"not running: guest2"*) ok "check: two records on one pane with ONE Claude count one lane running, the other named" ;; *) bad "two records, one Claude: $L" ;; esac
g5; reg record guest --sid ""; reg alive guest; [ "$?" = 1 ] && ok "alive: a record with no session id is never alive by a pane (no identity, no answer)" || bad "alive took a record without sid"
g5; sess 7600 "$SID5" 424242 434343; reg alive guest; [ "$?" = 1 ] && ok "alive: a sessions file whose procStart is not the process's own start time (left by another process) is not believed" || bad "alive believed a stale sessions file"
g5; rm -f "$T/sess/7600.json"; reg alive guest; [ "$?" = 1 ] && ok "alive: an interactive Claude with no sessions file proves no session" || bad "alive without a sessions file"
g5; printf '{"pid":7600,"sessionId":"%s","cwd":"/w","kind":"interactive","procStart":"424242"}\nx\n' "$SID5" > "$T/sess/7600.json"; reg alive guest; [ "$?" = 1 ] && ok "alive: a sessions file that is not exactly one JSON document is not believed" || bad "alive believed a damaged sessions file"
g5; sess 7700 "$SID5"; printf '7700 7100 2.1.345\n' > "$T/st/ps"; exe 7700 "$CC" 2.1.345; reg alive guest; c=$?
mv "$T/sess/7700.json" "$T/s7700.json"; ln -s "$T/s7700.json" "$T/sess/7700.json"; reg alive guest; l=$?; rm -f "$T/sess/7700.json" "$T/s7700.json"
cp "$T/sess/7600.json" "$T/sess/7700.json"; reg alive guest; o=$?
[ "$c$l$o" = 011 ] && ok "alive: a sessions file that is a symlink, or names another pid, is not believed (control: the same file in place, 0)" || bad "another pid's sessions file: control=$c symlink=$l otherpid=$o"
g5; printf '7600 7100 bash\n' > "$T/st/ps"; exe 7600 /usr/bin/bash; reg alive guest; [ "$?" = 1 ] && ok "alive: a shell in the pane, even with a sessions file naming the lane's session, is not the lane" || bad "alive took a shell"
g5; exe 7600 "$CC" 2.1.345 -p probe; reg alive guest; [ "$?" = 1 ] && ok "alive: a headless claude -p is not the lane, even with a sessions file naming the lane's session" || bad "alive took a headless run"
#    the recorded position no longer matters: tmux renumbers panes, and answers a missing one with another (measured)
g5; mv "$T/st/panepid/other:1.1" "$T/st/panepid/other:1.0"; reg alive guest; [ "$?" = 0 ] && ok "alive: the lane's Claude, its pane index shifted (other:1.0 now), is still alive" || bad "alive lost the lane after an index shift"
g5; mv "$T/st/panepid/other:1.1" "$T/st/panepid/third:0.0"; reg alive guest; [ "$?" = 0 ] && ok "alive: the lane's session running in a pane of ANOTHER tmux session is alive (relaunch must not resume it twice)" || bad "alive lost the lane in another session"
g5 "$SID6"; mv "$T/st/panepid/other:1.1" "$T/st/panepid/other:1.0"; reg alive guest; [ "$?" = 1 ] && ok "alive: the recorded pane gone and tmux answering another pane of that session with another session's Claude: not alive" || bad "alive took the pane tmux answered instead"
g5; rm -f "$T/st/panepid/other:1.1"; reg alive guest; [ "$?" = 1 ] && ok "alive: the lane's process under no pane of the server (its pane gone) is not alive" || bad "alive on a gone pane"
#    finding 2: a record of another host is never answered by this host's panes
g5; printf 'name=guest\nhost=hostb\npane=other:1.1\ncwd=%s\nsid=%s\nmodel=\nparked=no\n' "$T/work/a" "$SID5" > "$T/lanes/guest.lane"
reg alive guest; [ "$?" = 1 ] && ok "alive: a record of ANOTHER host is not answered by a Claude here" || bad "alive answered a foreign-host record"
#    finding 3: the registry dir is trusted or nothing is read, alive included
g5; chmod 0777 "$T/lanes"; reg get guest; gr=$?; reg alive guest; ar=$?; "${E[@]}" LR_TRUSTED=1 bash "$REG" alive guest >/dev/null 2>&1; er=$?; chmod 0700 "$T/lanes"
[ "$gr$ar$er" = 111 ] && ok "alive: a registry dir others can write is not read (get refuses it too; LR_TRUSTED from the environment changes nothing)" || bad "untrusted dir: get=$gr alive=$ar env=$er"
g5; mv "$T/lanes" "$T/lanes.real"; ln -s "$T/lanes.real" "$T/lanes"; reg alive guest; ar=$?; rm -f "$T/lanes"; mv "$T/lanes.real" "$T/lanes"
[ "$ar" = 1 ] && ok "alive: a registry dir that is a symlink is not read" || bad "symlinked dir: alive=$ar"
#    finding 4: a record refused AFTER its pane and sid were read never answers
g5; printf 'extra=1\n' >> "$T/lanes/guest.lane"; reg alive guest; [ "$?" = 1 ] && ok "alive: a record refused after its pane= and sid= were parsed (an unknown key at its end) never answers" || bad "alive used a refused record"
g5; sed -i '/^parked=/d' "$T/lanes/guest.lane"; reg alive guest; [ "$?" = 1 ] && ok "alive: a record refused at its last check (no parked=) never answers" || bad "alive used a record without parked"
#    a lane in its own session: the session-name path answers as before, record or not
g5 "$SID6"; running guest; reg alive guest; [ "$?" = 0 ] && ok "alive: a lane in its own tmux session is alive by the session name, as before" || bad "own session lost"

# 6a. the lane's own scope (Flow cfcc5233, Sen 2026-12-11 20:40; xreview #389 r1 item 1): with LANE_RELAUNCH_SCOPE
# on, launch() starts the pane's command as it is (no scope of its own) and then asks lane-slice.sh, the ONE creator
# of lane-<name>.scope, to name that one session; a naming that fails never changes the launch's result
mkdir -p "$T/bin2"
cat > "$T/bin2/systemd-run" <<'EOS'
#!/usr/bin/env bash
printf '%s\n' "$*" >> "$TMUX_STUB/srun.log"
while [ "$#" -gt 0 ]; do case "$1" in --) shift; break ;; --*) shift ;; *) break ;; esac; done
exec "$@"
EOS
cat > "$T/bin2/lane-slice-stub" <<'EOS'
#!/usr/bin/env bash
printf '%s|%s\n' "$*" "$(cut -f2- "$TMUX_STUB/log" | grep -c '^new-session')" >> "$TMUX_STUB/slice.log"
[ ! -e "$TMUX_STUB/../slice-fails" ]
EOS
chmod +x "$T/bin2/systemd-run" "$T/bin2/lane-slice-stub"
relS() { "${E[@]}" LANE_RELAUNCH_SCOPE=auto "DREAMTEAM_LANE_SLICE=$T/bin2/lane-slice-stub" "PATH=$T/bin2:$T/bin:$PATH" bash "$REL" "$@" > "$T/out" 2> "$T/err"; }
lc="bash -lc '. /etc/lane-env.sh; export AGENT_MAIL_FROM=money; claude --resume $SID1 --permission-mode bypassPermissions --model \"claude-opus-5-5[1m]\"'"
fresh; rm -f "$T/slice-fails" "$T/st/slice.log"; reg record money --cwd "$T/work/a" --sid "$SID1" --model 'claude-opus-5-5[1m]'
relS; rc=$?
want="new-session -d -P -F #{pane_id} -s money -x 200 -y 50 -c $T/work/a $lc"
[ "$rc" = 0 ] && [ "$(cut -f2- "$T/st/log" | grep '^new-session')" = "$want" ] && ! grep -q -- '--unit=lane-money' "$T/st/srun.log" && ok "scope on: the pane's command is started as it is, no scope of launch's own (lane-slice.sh is the one creator)" || bad "scope on: rc=$rc [$(cut -f2- "$T/st/log" | grep '^new-session')] srun=[$(cat "$T/st/srun.log" 2>/dev/null)]"
[ "$(cat "$T/st/slice.log" 2>/dev/null)" = "name money|1" ] && grep -q -- '--unit=lane-tmux-money-[0-9]* tmux new-session' "$T/st/srun.log" && ok "…then lane-slice.sh name money, once, AFTER the session exists; the tmux server keeps its own scope" || bad "slice calls: [$(cat "$T/st/slice.log" 2>/dev/null)]"
fresh; touch "$T/slice-fails"; rm -f "$T/st/slice.log"; reg record money --cwd "$T/work/a" --sid "$SID1" --model 'claude-opus-5-5[1m]'
relS; rc=$?
[ "$rc" = 0 ] && [ "$(cut -f2- "$T/st/log" | grep -c '^new-session')" = 1 ] && [ -s "$T/st/slice.log" ] && ok "a naming that fails does not fail the launch (the lane runs, unnamed until the next name)" || bad "naming failure: rc=$rc err=[$(head -c 300 "$T/err")]"
rm -f "$T/slice-fails" "$T/st/slice.log"; fresh; reg record money --cwd "$T/work/a" --sid "$SID1" --model 'claude-opus-5-5[1m]'
"${E[@]}" "DREAMTEAM_LANE_SLICE=$T/bin2/lane-slice-stub" "PATH=$T/bin2:$T/bin:$PATH" bash "$REL" > "$T/out" 2> "$T/err"; rc=$?
[ "$rc" = 0 ] && [ ! -e "$T/st/slice.log" ] && ok "scope off (LANE_RELAUNCH_SCOPE=off): lane-slice.sh is not called" || bad "scope off: rc=$rc slice=[$(cat "$T/st/slice.log" 2>/dev/null)]"
rm -f "$T/st/slice.log" "$T/st/srun.log"

# 6. the relaunch
fresh; reg record money --cwd "$T/work/a" --sid "$SID1" --model 'claude-opus-5-5[1m]'
rel; rc=$?
want="new-session -d -P -F #{pane_id} -s money -x 200 -y 50 -c $T/work/a bash -lc '. /etc/lane-env.sh; export AGENT_MAIL_FROM=money; claude --resume $SID1 --permission-mode bypassPermissions --model \"claude-opus-5-5[1m]\"'"
[ "$rc" = 0 ] && [ "$(cut -f2- "$T/st/log" | grep '^new-session')" = "$want" ] && ok "a registered lane that is not running is started with the documented command, word for word" || bad "launch: rc=$rc [$(cut -f2- "$T/st/log" | grep '^new-session')] $(cat "$T/out")"
[ "$(cat "$T/out")" = "lane money: relaunched (resume 3a1e0000), brief submitted" ] && [ "$(cat "$T/st/submitted.money")" = "read your handoff" ] && ok "the brief is typed and taken; one line says so" || bad "brief: $(cat "$T/out") / $(cat "$T/st/submitted.money" 2>&1)"
keys=$(cut -f2- "$T/st/log" | grep '^send-keys' | tr '\n' '|')
[ "$keys" = "send-keys -t %40 C-u|send-keys -t %40 -l read your handoff|send-keys -t %40 Enter|" ] && ok "the keys: C-u, the text typed literally, Enter; nothing else" || bad "keys: $keys"
t1=$(grep -P '\tsend-keys -t %40 -l ' "$T/st/log" | cut -f1); t2=$(grep -m1 -P '\tsend-keys -t %40 Enter' "$T/st/log" | cut -f1)
awk -v a="$t1" -v b="$t2" 'BEGIN { exit (b - a >= 0.38) ? 0 : 1 }' && ok "the pause between the typed line and Enter is there (0.4 s set, $(awk -v a="$t1" -v b="$t2" 'BEGIN { printf "%.2f", b - a }') s measured)" || bad "no pause before Enter: $(awk -v a="$t1" -v b="$t2" 'BEGIN { print b - a }')"
grep -q '^CHECK lane-liveness-hosta ok · 1 of 1 registered lanes running, 0 of 1 lanes scoped · ' "$T/checks/lane-liveness-hosta.line" && ok "the run leaves the CHECK line: 1 of 1 running" || bad "check line: $(cat "$T/checks/lane-liveness-hosta.line" 2>&1)"
rel; [ "$?" = 0 ] && [ "$(cat "$T/out")" = "lane money: already running" ] && [ "$(calls '^new-session')" = 1 ] && [ "$(wc -l < "$T/st/submitted.money")" = 1 ] && ok "a second run is not locked out by what the first one started, starts nothing and types nothing: a running lane is never launched twice" || bad "second run: $(cat "$T/out") new=$(calls '^new-session')"
#    parked, by the record and by the parked-lanes file
fresh; reg record p1 --cwd "$T/work/a" --sid "$SID1" --parked yes; reg record p2 --cwd "$T/work/a" --sid "$SID2"; printf '# parked by the owner\n  p2  # note\n' > "$T/parked"
rel; [ "$?" = 0 ] && [ "$(cat "$T/out")" = "lane p1: parked
lane p2: parked" ] && [ "$(calls '^new-session')" = 0 ] && [ "$(calls '^send-keys')" = 0 ] && ok "a parked lane (by its record, or named in the parked-lanes file) is never started" || bad "parked: $(cat "$T/out") new=$(calls '^new-session')"
grep -q 'ok · 0 of 0 registered lanes running, 2 parked, 0 of 0 lanes scoped · ' "$T/checks/lane-liveness-hosta.line" && ok "parked lanes are counted apart in the CHECK line and never make it fail" || bad "parked check: $(cat "$T/checks/lane-liveness-hosta.line")"
#    another host's record
fresh; reg record far --cwd "$T/work/a" --sid "$SID1"; sed -i 's/^host=hosta$/host=hostb/' "$T/lanes/far.lane"
rel; [ "$(cat "$T/out")" = "lane-relaunch: no lane is registered for hosta" ] && [ "$(calls '^new-session')" = 0 ] && reg list && [ ! -s "$T/out" ] && reg list --all && grep -q "^far	hostb	" "$T/out" && ok "a record from another host is ignored here (list shows it only with --all)" || bad "other host: $(cat "$T/out")"
reg record far --parked yes; [ "$?" = 1 ] && grep -q "recorded for host hostb" "$T/err" && ok "record refuses to change another host's lane" || bad "record changed another host's lane"
#    stale and incomplete records
fresh; reg record gone --cwd "$T/work/a" --sid "$SID3"; reg record nodir --cwd "$T/work/missing" --sid "$SID1"
rel; rc=$?; [ "$rc" = 1 ] && [ "$(cat "$T/out")" = "lane gone: skipped: session 99999999 has no transcript on this host (a stale record)
lane nodir: skipped: its directory $T/work/missing is not there" ] && [ "$(calls '^new-session')" = 0 ] && ok "a stale session id and a missing directory are each skipped with one line; exit 1 (no session id: test-lane-relaunch-no-sid.sh)" || bad "stale: rc=$rc $(cat "$T/out")"
grep -q 'fail · 0 of 2 registered lanes running, 0 of 0 lanes scoped, not running: gone, nodir · run scripts/lane-relaunch.sh' "$T/checks/lane-liveness-hosta.line" && ok "the CHECK line then fails and names the lanes that are not running" || bad "fail line: $(cat "$T/checks/lane-liveness-hosta.line")"
#    a session of that name without Claude in it is left alone
fresh; reg record money --cwd "$T/work/a" --sid "$SID1"; echo 4242 > "$T/st/sess/money"; printf '4300 4242 bash\n' > "$T/st/ps"
rel; rc=$?; [ "$rc" = 1 ] && [ "$(cat "$T/out")" = "lane money: session exists, no Claude in it: left alone" ] && [ "$(calls '^new-session')" = 0 ] && [ "$(calls '^send-keys')" = 0 ] && ok "a tmux session of the lane's name without Claude: nothing started, nothing typed, said" || bad "bare session: rc=$rc $(cat "$T/out") keys=$(calls '^send-keys')"
#    the typed-not-sent quirk: Enter not taken once, then taken; never taken
fresh; reg record money --cwd "$T/work/a" --sid "$SID1"; echo 1 > "$T/st/eat-enter"
rel; [ "$?" = 0 ] && grep -q "brief submitted" "$T/out" && [ "$(calls 'send-keys -t %40 Enter')" = 2 ] && [ "$(cat "$T/st/submitted.money")" = "read your handoff" ] && ok "Enter not taken the first time: the box is read back, Enter pressed once more, then submitted" || bad "eaten once: $(cat "$T/out") enters=$(calls 'send-keys -t %40 Enter')"
fresh; reg record money --cwd "$T/work/a" --sid "$SID1"; echo 5 > "$T/st/eat-enter"
rel; rc=$?; [ "$rc" = 1 ] && [ "$(cat "$T/out")" = "lane money: relaunched (resume 3a1e0000), brief NOT submitted: the line is still in the input box" ] && [ "$(calls 'send-keys -t %40 Enter')" = 2 ] && [ ! -e "$T/st/submitted.money" ] && ok "Enter never taken: two tries, then the line says the brief is still in the box; exit 1" || bad "never taken: rc=$rc $(cat "$T/out")"
fresh; reg record money --cwd "$T/work/a" --sid "$SID1"; : > "$T/st/never-ready"
rel; rc=$?; [ "$rc" = 1 ] && [ "$(cat "$T/out")" = "lane money: relaunched (resume 3a1e0000), brief NOT typed: no prompt after 3 s" ] && [ "$(calls '^send-keys')" = 0 ] && ok "Claude never shows its prompt: nothing is typed into the pane, and the line says so" || bad "never ready: rc=$rc $(cat "$T/out") keys=$(calls '^send-keys')"
fresh; reg record money --cwd "$T/work/a" --sid "$SID1"; : > "$T/st/new.fail"
rel; rc=$?; [ "$rc" = 1 ] && [ "$(cat "$T/out")" = "lane money: tmux could not start its session" ] && [ "$(calls '^send-keys')" = 0 ] && ok "tmux cannot start the session: said, nothing typed" || bad "new-session failure: rc=$rc $(cat "$T/out")"
#    --dry-run, --only, the lock, arguments
fresh; reg record a1 --cwd "$T/work/a" --sid "$SID1"; reg record b1 --cwd "$T/work/b" --sid "$SID2"
rel --dry-run; [ "$?" = 0 ] && [ "$(cat "$T/out")" = "lane a1: would relaunch (resume 3a1e0000 in $T/work/a)
lane b1: would relaunch (resume aaaaaaaa in $T/work/b)" ] && [ "$(calls '^new-session')" = 0 ] && [ ! -e "$T/checks/lane-liveness-hosta.line" ] && ok "--dry-run names what it would start and starts nothing, writes no CHECK line" || bad "dry run: $(cat "$T/out")"
mkdir -p "$T/work/b/scratch"; printf 'none\n' > "$T/work/b/scratch/rearm-crons-$(date +%F).md"
rel --only b1; [ "$(cat "$T/out")" = "lane b1: relaunched (resume aaaaaaaa), brief submitted" ] && [ "$(calls '^new-session')" = 1 ] && ok "--only starts that one lane" || bad "--only: $(cat "$T/out")"
#    an --only that names no lane of this host fails and says so (xreview r3 on PR 587): a typo, and another host's lane
rel --dry-run --as-if-down --only nosuch; rc=$?; [ "$rc" = 1 ] && [ "$(cat "$T/out")" = "lane nosuch: lane has no registry record
lane-relaunch: no lane named nosuch is registered for hosta: nothing done" ] && ok "--only with an unknown name: 1, the reason (Flow f6601a3e), then one line names it" || bad "--only unknown: rc=$rc [$(cat "$T/out")]"
reg record far --cwd "$T/work/a" --sid "$SID3"; sed -i 's/^host=hosta$/host=hostb/' "$T/lanes/far.lane"
rel --only far; rc=$?; [ "$rc" = 1 ] && [ "$(cat "$T/out")" = "lane-relaunch: no lane named far is registered for hosta: nothing done" ] && [ "$(calls '^new-session')" = 1 ] && ok "--only with another host's lane: 1, nothing started" || bad "--only foreign: rc=$rc [$(cat "$T/out")]"
( exec 8>> "$T/lanes/.relaunch.lock"; flock 8; rel; echo $? > "$T/rc" ); [ "$(cat "$T/rc")" = 75 ] && [ "$(calls '^new-session')" = 1 ] && ok "a second run while one holds the lock: 75, nothing started" || bad "lock: $(cat "$T/rc")"
#    --dry-run --as-if-down and the run log (Flow 86d17e27, 2026-12-22): a plain dry run stops at "already running", so
#    with every lane up it proves nothing about a boot; --as-if-down runs every other check and says what is there now
RL="$T/rlog/relaunch.log"
fresh; : > "$RL"; reg record a1 --cwd "$T/work/a" --sid "$SID1"; reg record b1 --cwd "$T/work/b" --sid "$SID2"; reg record gone --cwd "$T/work/a" --sid "$SID3"
rel; rel --dry-run
[ "$(cat "$T/out")" = "lane a1: already running
lane b1: already running
lane gone: skipped: session 99999999 has no transcript on this host (a stale record)" ] && ok "control: with the lanes up, a plain dry run stops at already running" || bad "as-if-down control: $(cat "$T/out")"
nn=$(calls '^new-session'); nk=$(calls '^send-keys')
rel --dry-run --as-if-down; rc=$?
[ "$rc" = 1 ] && [ "$(cat "$T/out")" = "lane a1: would relaunch (resume 3a1e0000 in $T/work/a) [now: running]
lane b1: would relaunch (resume aaaaaaaa in $T/work/b) [now: running]
lane gone: skipped: session 99999999 has no transcript on this host (a stale record) [now: down]" ] && [ "$(calls '^new-session')" = "$nn" ] && [ "$(calls '^send-keys')" = "$nk" ] \
  && ok "--dry-run --as-if-down: every check but alive runs; would-relaunch or skipped-why per lane, with what is there now; nothing started or typed" || bad "as-if-down: rc=$rc $(cat "$T/out")"
fresh; reg record m1 --cwd "$T/work/a" --sid "$SID1"; echo 4242 > "$T/st/sess/m1"; printf '4300 4242 bash\n' > "$T/st/ps"
rel --dry-run --as-if-down; [ "$(cat "$T/out")" = "lane m1: would relaunch (resume 3a1e0000 in $T/work/a) [now: session without Claude]" ] && ok "--as-if-down names a session of the lane's name without Claude in it" || bad "as-if-down session: $(cat "$T/out")"
rel --as-if-down; rc=$?; [ "$rc" = 22 ] && grep -q 'goes only with --dry-run' "$T/err" && [ "$(calls '^new-session')" = 0 ] && ok "--as-if-down without --dry-run: 22, nothing started" || bad "as-if-down alone: rc=$rc $(cat "$T/err")"
# the run log: every run's lines, stamped with host and mode; start and end lines; refusals too
grep -qE '^[0-9-]+ [0-9:]+[-+][0-9]{4} hosta boot run start \(pid [0-9]+\)$' "$RL" && grep -qE ' hosta boot lane a1: relaunched \(resume 3a1e0000\), brief submitted$' "$RL" \
  && grep -qE ' hosta boot run end \(exit 1, 3 lane\(s\) of this host\)$' "$RL" && ok "the run log holds a boot run: start, one line per lane, end with its exit" || bad "run log boot: $(cat "$RL")"
grep -qE ' hosta dry lane a1: already running$' "$RL" && grep -qE ' hosta dry-as-if-down lane b1: would relaunch \(resume aaaaaaaa in .*\) \[now: running\]$' "$RL" \
  && ok "the run log names the mode of each line (dry, dry-as-if-down)" || bad "run log modes: $(cat "$RL")"
grep -qE ' hosta run refused: --as-if-down goes only with --dry-run \(exit 22\)$' "$RL" \
  && ok "a refusal before the loop is in the run log with its exit" || bad "run log refusal: $(tail -n 3 "$RL")"
fresh; : > "$RL"; reg record a1 --cwd "$T/work/a" --sid "$SID1"
( exec 8>> "$T/lanes/.relaunch.lock"; flock 8; rel ); grep -qE ' hosta boot refused: another relaunch run holds the lock \(exit 75\)$' "$RL" && ! grep -q 'run start' "$RL" \
  && ok "a run locked out leaves one refused line and no start line" || bad "run log lock: $(cat "$RL")"
# a log that is a symlink is never written through; the run goes on
fresh; mv "$RL" "$T/rlog/real.log"; : > "$T/rlog/target"; ln -s "$T/rlog/target" "$RL"; reg record a1 --cwd "$T/work/a" --sid "$SID1"
rel; rc=$?; [ "$rc" = 0 ] && [ ! -s "$T/rlog/target" ] && grep -q 'brief submitted' "$T/out" && ok "a run log that is a symlink: not written through, the relaunch still runs" || bad "run log symlink: rc=$rc target=[$(cat "$T/rlog/target")]"
rm -f "$RL"; mv "$T/rlog/real.log" "$RL"
# over 1 MiB the log is renamed to .prev before the next line
fresh; head -c 1048600 /dev/zero | tr '\0' 'x' > "$RL"; reg record a1 --cwd "$T/work/a" --sid "$SID1"; rel --dry-run
[ "$(stat -c %s "$RL.prev")" = 1048600 ] && [ "$(wc -l < "$RL")" -le 3 ] && grep -q 'dry lane a1: would relaunch' "$RL" && ok "a run log over 1 MiB is kept as .prev (one generation) and a new one started" || bad "run log size: $(ls -la "$T/rlog")"
rm -f "$RL.prev"
# xreview r1 on PR 587: the run log is written by scripts/lib/runlog_append.py, its own process
relog() { "${E[@]}" LANE_RELAUNCH_LOG="$1" bash "$REL" --dry-run > "$T/out" 2> "$T/err"; }
fresh; reg record a1 --cwd "$T/work/a" --sid "$SID1"
mkdir -p "$T/rlog/sub"; ln -sfn "$T/rlog" "$T/rlink"; relog "$T/rlink/sub/x.log"
[ ! -e "$T/rlog/sub/x.log" ] && grep -q 'lane a1: would relaunch' "$T/out" && ok "a run log under a symlinked ANCESTOR directory is not written; the run goes on" || bad "run log ancestor: $(ls "$T/rlog/sub") $(cat "$T/out")"
mkdir -p "$T/rlogw"; chmod 777 "$T/rlogw"; relog "$T/rlogw/x.log"
[ ! -e "$T/rlogw/x.log" ] && grep -q 'lane a1: would relaunch' "$T/out" && ok "a run log in a directory others can write is not written; the run goes on" || bad "run log open dir: $(ls -l "$T/rlogw") $(cat "$T/out")"
rm -rf "$T/rlogw" "$T/rlink"
head -c 1048600 /dev/zero | tr '\0' 'x' > "$RL"; mkdir "$RL.prev"; rel --dry-run
[ ! -e "$RL.prev/relaunch.log" ] && [ "$(stat -c %s "$RL")" = 1048600 ] && grep -q 'lane a1: would relaunch' "$T/out" && ok "over 1 MiB with a DIRECTORY at .prev: not rotated into it, not written; the run goes on" || bad "run log .prev dir: $(ls -la "$RL.prev")"
rmdir "$RL.prev"; mkdir -p "$T/rlog/pd"; ln -s "$T/rlog/pd" "$RL.prev"; rel --dry-run
[ ! -e "$T/rlog/pd/relaunch.log" ] && [ -L "$RL.prev" ] && [ "$(stat -c %s "$RL")" = 1048600 ] && ok "over 1 MiB with a symlink to a directory at .prev: not rotated, not written" || bad "run log .prev link: $(ls -la "$T/rlog" "$T/rlog/pd")"
rm -f "$RL.prev"; rm -rf "$T/rlog/pd"
head -c 5000 /dev/zero | tr '\0' 'x' > "$RL"; : > "$T/hook.log"; ( ulimit -f 4; rel --dry-run; echo $? > "$T/rc" )
[ "$(cat "$T/rc")" -lt 128 ] && grep -q 'lane a1: would relaunch' "$T/out" && ok "a write past a small ulimit -f (SIGXFSZ) never ends the relaunch run" || bad "run log fsize: rc=$(cat "$T/rc") $(cat "$T/out")"
: > "$RL"; ( exec 8>> "$RL.lock"; flock 8; rel --dry-run; echo $? > "$T/rc" )
[ ! -s "$RL" ] && grep -q 'lane a1: would relaunch' "$T/out" && ok "rotation and append share one lock: while it is held nothing is written, and the run goes on" || bad "run log lock held: $(cat "$RL")"
rel --dry-run; grep -q 'dry lane a1: would relaunch' "$RL" && ok "…and once it is free the next run writes" || bad "run log after lock: $(cat "$RL")"
fresh; reg record p1 --cwd "$T/work/a" --sid "$SID1" --parked yes; rel --dry-run --as-if-down
[ "$(cat "$T/out")" = "lane p1: parked [now: down]" ] && ok "--as-if-down: a parked lane's line carries what is there now" || bad "as-if-down parked: $(cat "$T/out")"
fresh; reg record a1 --cwd "$T/work/a" --sid "$SID1"; rm -f "$T"/work/a/scratch/rearm-crons-*; rel --dry-run --as-if-down --only a1
grep -qE '^lane a1: not started: no fresh cron dump at .* \[now: down\]$' "$T/out" && ok "--as-if-down --only: the no-dump refusal carries what is there now" || bad "as-if-down only: $(cat "$T/out")"
#    xreview r2 on PR 587: a refused record's line carries what is there now too (down, running, a session without Claude)
fresh; reg record money --cwd "$T/work/a" --sid "$SID1"; chmod 606 "$T/lanes/money.lane"; rel --dry-run --as-if-down; o1=$(cat "$T/out")
fresh; reg record money --cwd "$T/work/a" --sid "$SID1"; rel; chmod 606 "$T/lanes/money.lane"; rel --dry-run --as-if-down; o2=$(cat "$T/out")
fresh; reg record money --cwd "$T/work/a" --sid "$SID1"; chmod 606 "$T/lanes/money.lane"; echo 4242 > "$T/st/sess/money"; printf '4300 4242 bash\n' > "$T/st/ps"; rel --dry-run --as-if-down; o3=$(cat "$T/out")
R0="lane money: record refused, skipped (lane-registry.sh get money says why)"
[ "$o1" = "$R0 [now: down]" ] && [ "$o2" = "$R0 [now: running]" ] && [ "$o3" = "$R0 [now: session without Claude]" ] && ok "--as-if-down: a refused record's line carries what is there now (down, running, a session without Claude)" || bad "as-if-down refused: $o1 | $o2 | $o3"
#    xreview r2 on PR 587: never a part of a line; one line of valid UTF-8 without a control or line-separator character
RA="$ROOT/scripts/lib/runlog_append.py"
{ head -c 3999 /dev/zero | tr '\0' 'x'; echo; } > "$RL"; ( ulimit -f 4; python3 -I "$RA" "$RL" "$(head -c 200 /dev/zero | tr '\0' 'y')" 2> "$T/err"; echo $? > "$T/rc" )
r1=$(cat "$T/rc"); s1=$(stat -c %s "$RL"); python3 -I "$RA" "$RL" z; r2=$?
[ "$r1" = 1 ] && [ "$s1" = 4000 ] && grep -q 'only 96 of 201 bytes went in' "$T/err" && [ "$r2" = 0 ] && [ "$(tail -n 1 "$RL")" = z ] && [ "$(wc -l < "$RL")" = 2 ] \
  && ok "a write that crosses the file size limit mid-line is taken back (not written, exit 1), so the next line starts on its own" || bad "run log short write: r1=$r1 s1=$s1 r2=$r2 $(cat "$T/err")"
python3 -I - "$RA" "$T/rlog/u.log" <<'PY' && ok "runlog_append.py: the 4096-byte cut never splits a character; C0, DEL, C1 (U+0085), U+2028 and U+2029 are dropped; a non-UTF-8 byte becomes U+FFFD" || bad "runlog_append line cleaning"
import os, subprocess, sys
ra, log = sys.argv[1], sys.argv[2]
def run(arg):
    if os.path.exists(log):
        os.unlink(log)
    r = subprocess.run([sys.executable, "-I", ra, log, arg], capture_output=True)
    assert r.returncode == 0, r
    with open(log, "rb") as f:
        return f.read()
b = run("a" * 4095 + "\u00e9")                  # a two-byte character straddling the cut is dropped whole
assert b == b"a" * 4095 + b"\n", b[-8:]
b = run("a" * 4094 + "\u00e9")                  # one that fits is kept
assert b == b"a" * 4094 + "\u00e9".encode() + b"\n", b[-8:]
b = run("a\x85b\u2028c\u2029d\x1be\x7ff\tg\rh")
assert b == b"abcdefgh\n", b
b = run(os.fsdecode(b"bad\xffbyte"))             # argv that is not UTF-8
assert b == "bad\ufffdbyte\n".encode(), b
PY
#    xreview r3 on PR 587: a log or lock others can write is refused (mode bits, or an extended ACL on the open file)
printf 'old\n' > "$RL"; chmod 666 "$RL"; python3 -I "$RA" "$RL" w1 2> "$T/err"; r1=$?
chmod 600 "$RL"; chmod 620 "$RL.lock"; python3 -I "$RA" "$RL" w2 2>> "$T/err"; r2=$?
chmod 600 "$RL.lock"; python3 -I "$RA" "$RL" w3; r3=$?
[ "$r1" = 1 ] && [ "$r2" = 1 ] && [ "$r3" = 0 ] && grep -q 'the log is not a regular file of ours (a symlink, or others can write it)' "$T/err" \
  && grep -q 'the lock file is not a regular file of ours (or others can write it)' "$T/err" && [ "$(cat "$RL")" = "$(printf 'old\nw3')" ] \
  && ok "a run log (0666) or its lock (0620) that others can write is not written; at 0600 it is" || bad "run log modes: r1=$r1 r2=$r2 r3=$r3 [$(cat "$T/err")] [$(cat "$RL")]"
python3 -I - "$RA" "$T" <<'PY' && ok "runlog_append.py: an open file with an extended ACL, or one whose ACL cannot be read, is refused" || bad "runlog_append fd_acl"
import errno, importlib.util, sys
sys.dont_write_bytecode = True                   # never leave a __pycache__ in scripts/lib
spec =importlib.util.spec_from_file_location("ra", sys.argv[1]); ra = importlib.util.module_from_spec(spec); spec.loader.exec_module(ra)
def raises(code):
    def g(fd, name):
        raise OSError(code, "x")
    return g
assert ra.fd_acl(3, getxattr=lambda fd, name: b"acl") is True
assert ra.fd_acl(3, getxattr=raises(errno.EACCES)) is True
assert ra.fd_acl(3, getxattr=raises(errno.ENODATA)) is False
assert ra.fd_acl(3, getxattr=raises(errno.EOPNOTSUPP)) is False
import os, tempfile
d = tempfile.mkdtemp(dir=sys.argv[2])
dfd = os.open(d, os.O_RDONLY | os.O_DIRECTORY)
try:
    fd = ra.open_ours(dfd, "f", os.geteuid()); assert fd is not None; os.close(fd)
    ra.fd_acl = lambda fd: True                 # open_ours must ask, and refuse on the answer
    assert ra.open_ours(dfd, "f", os.geteuid()) is None
finally:
    os.close(dfd); os.unlink(os.path.join(d, "f")); os.rmdir(d)
PY
n=0; for a in "--what" "--only" "--only bad/name" "extra"; do rel $a; [ "$?" = 22 ] && n=$((n + 1)); done
LANE_RELAUNCH_BRIEF=$'two\nlines' "${E[@]}" LANE_RELAUNCH_BRIEF=$'two\nlines' bash "$REL" >/dev/null 2>&1; [ "$?" = 22 ] && n=$((n + 1))
"${E[@]}" LANE_RELAUNCH_PAUSE_S=soon bash "$REL" >/dev/null 2>&1; [ "$?" = 22 ] && n=$((n + 1))
"${E[@]}" "LEAD_LAUNCH_ENV=/etc/x; rm" bash "$REL" >/dev/null 2>&1; [ "$?" = 22 ] && n=$((n + 1))
[ "$n" = 7 ] && ok "bad arguments, a brief of two lines, a wait that is not a number, an env path that is not plain: 22" || bad "relaunch arguments: $n of 7"

# 6b. round 1 of the review (PR 337): what the relaunch may believe and what it may type into
#    the registry dir: every directory above it is ours alone, or nothing in it is read
fresh; mkdir -p "$T/open"; OPEN=("${E[@]}" "DREAMTEAM_LANE_REGISTRY=$T/open/lanes")
"${OPEN[@]}" bash "$REG" record money --cwd "$T/work/a" --sid "$SID1" >/dev/null 2>&1; r0=$?; chmod 777 "$T/open"
"${OPEN[@]}" bash "$REG" get money > "$T/out" 2> "$T/err"; r1=$?; e1=$(cat "$T/err")
"${OPEN[@]}" bash "$REG" list > "$T/out2" 2>/dev/null; r2=$?
"${OPEN[@]}" bash "$REG" record other --cwd "$T/work/a" >/dev/null 2>&1; r3=$?
"${OPEN[@]}" bash "$REG" check > "$T/out3" 2>/dev/null; r4=$?
"${OPEN[@]}" bash "$REL" > "$T/out4" 2> "$T/err4"; r5=$?
[ "$r0$r1$r2$r3$r4$r5" = 011111 ] && [[ "$e1" == *"$T/open is writable by everyone: refused" ]] && [ ! -s "$T/out" ] && [ ! -s "$T/out2" ] && [ ! -s "$T/out3" ] && [ "$(lsl "$T/open/lanes")" = money.lane ] \
  && grep -q "is writable by everyone: refused" "$T/err4" && [ "$(calls '^new-session')" = 0 ] && [ ! -e "$T/open/lanes/.relaunch.lock" ] \
  && ok "a registry under a directory everyone can write: get, list, record, check and the relaunch all refuse; nothing read, written, locked or started" || bad "writable ancestor: $r0$r1$r2$r3$r4$r5 [$e1] $(cat "$T/out4" "$T/err4")"
chmod 1777 "$T/open"; "${OPEN[@]}" bash "$REG" get money >/dev/null 2>&1 && ok "control: the same directory with the sticky bit (like /tmp) is accepted" || bad "sticky ancestor refused"
chmod 755 "$T/open"; chmod 770 "$T/open/lanes"; "${OPEN[@]}" bash "$REG" get money >/dev/null 2>&1 && ok "control: group write for the user's own private group is accepted" || echo "SKIP: this user's primary group is not private here"
G2=$(id -G | tr ' ' '\n' | grep -m1 -vx "$(id -g)")
if [ -n "$G2" ] && chgrp "$G2" "$T/open/lanes" 2>/dev/null; then
  "${OPEN[@]}" bash "$REG" get money > "$T/out" 2> "$T/err"; [ "$?" = 1 ] && grep -q "is writable by group $G2, which is not this user's private group" "$T/err" && ok "a registry dir a SHARED group can write is refused" || bad "shared group: $(cat "$T/err")"
else echo "SKIP: no second group to give the directory to (the rule is driven below with a stand-in stat)"; fi
rm -rf "$T/open"
fresh; mkdir -p "$T/real"; LNK=("${E[@]}" "DREAMTEAM_LANE_REGISTRY=$T/real/lanes"); "${LNK[@]}" bash "$REG" record money --cwd "$T/work/a" --sid "$SID1" >/dev/null 2>&1
ln -s "$T/real" "$T/link"; LNK=("${E[@]}" "DREAMTEAM_LANE_REGISTRY=$T/link/lanes"); n=0
"${LNK[@]}" bash "$REG" get money > "$T/out" 2> "$T/err"; [ "$?" = 1 ] && grep -q "$T/link is a symlink: refused" "$T/err" && [ ! -s "$T/out" ] && n=$((n + 1))
"${LNK[@]}" bash "$REG" record x --cwd "$T/work/a" >/dev/null 2>&1; [ "$?" = 1 ] && [ ! -e "$T/real/lanes/x.lane" ] && n=$((n + 1))
"${LNK[@]}" bash "$REL" > "$T/out" 2> "$T/err"; [ "$?" = 1 ] && grep -q "is a symlink: refused" "$T/err" && [ "$(calls '^new-session')" = 0 ] && n=$((n + 1))
rm -f "$T/link"; ln -s "$T/real/lanes" "$T/lanes"; reg get money; [ "$?" = 1 ] && grep -q "$T/lanes is a symlink: refused" "$T/err" && n=$((n + 1))
rel; [ "$?" = 1 ] && [ "$(calls '^new-session')" = 0 ] && n=$((n + 1)); rm -f "$T/lanes"; rm -rf "$T/real"
[ "$n" = 5 ] && ok "a symlink anywhere in the registry's path (an ancestor, or the dir itself): refused by get, record and the relaunch" || bad "symlinked ancestor: $n of 5 $(cat "$T/err")"
#    the rule itself, with a stand-in stat (a directory of another user cannot be made without root)
python3 -I - "$ROOT/scripts/lib/trusted_path.py" <<'PY' && ok "the ancestor rule on a stand-in stat: another user's directory, a shared group, everyone-writable, a file in the path, a missing part and an extended ACL on any component (or one that cannot be read) are refused; root's, sticky and the private group pass" || bad "trusted_path rule"
import importlib.util, os, stat, sys
sp = importlib.util.spec_from_file_location("tp", sys.argv[1]); tp = importlib.util.module_from_spec(sp); sp.loader.exec_module(tp)
class S:
    def __init__(s, mode, uid, gid=1000): s.st_mode, s.st_uid, s.st_gid = mode, uid, gid
D = stat.S_IFDIR
def world(over):
    base = {"/": S(D | 0o755, 0), "/home": S(D | 0o755, 0), "/home/me": S(D | 0o750, 1000), "/home/me/reg": S(D | 0o700, 1000)}
    base.update(over)
    def lstat(p):
        if p not in base or base[p] is None: raise FileNotFoundError(p)
        return base[p]
    return lstat
priv = lambda gid, uid: gid == 1000
noacl = lambda p: False
r = lambda over, **k: tp.refusal("/home/me/reg", 1000, lstat=world(over), private=priv, **dict({"acl": noacl}, **k))
assert r({}) is None
assert "belongs to uid 1001" in r({"/home/me": S(D | 0o755, 1001)})
assert "belongs to uid 1001" in r({"/home/me/reg": S(D | 0o700, 1001)})
assert r({"/home": S(D | 0o755, 0)}) is None
assert "writable by everyone" in r({"/home": S(D | 0o777, 0)})
assert r({"/home": S(D | 0o1777, 0)}) is None
assert "writable by group 50" in r({"/home/me": S(D | 0o775, 1000, 50)})
assert r({"/home/me": S(D | 0o775, 1000, 1000)}) is None
assert "writable by group 1000" in r({"/home": S(D | 0o775, 0, 1000)})          # root's dir, our group: not private to root
assert "is a symlink" in r({"/home/me": S(stat.S_IFLNK | 0o777, 1000)})
assert "is not a directory" in r({"/home/me": S(stat.S_IFREG | 0o644, 1000)})
assert "is not there" in r({"/home/me/reg": None})
assert r({"/home/me/reg": None}, existing_only=True) is None
assert "belongs to uid 1001" in r({"/home/me": S(D | 0o755, 1001), "/home/me/reg": None}, existing_only=True)
assert ".." in tp.refusal("/home/me/../x", 1000) and "absolute" in tp.refusal("rel/path", 1000)
# round 3 (5): an extended ACL anywhere on the chain refuses, whatever it grants; the reader is a stand-in
import errno
for where in ("/", "/home", "/home/me", "/home/me/reg"):
    assert "%s carries an extended ACL" % where in r({}, acl=lambda p, w=where: p == w), where
assert "/home carries an extended ACL" in r({"/home": S(D | 0o1777, 0)}, acl=lambda p: p == "/home")   # sticky too
def xattr(answer):
    def f(path, name, follow_symlinks=True):
        assert name == "system.posix_acl_access" and follow_symlinks is False
        if isinstance(answer, int): raise OSError(answer, "x")
        return answer
    return f
assert tp.acl_grants_write("/d", getxattr=xattr(b"\x02\x00\x00\x00")) is True # there with no entries: malformed
assert tp.acl_grants_write("/d", getxattr=xattr(b"")) is True                          # there, even when empty
assert tp.acl_grants_write("/d", getxattr=xattr(errno.ENODATA)) is False               # no such attribute: no ACL
assert tp.acl_grants_write("/d", getxattr=xattr(errno.ENOTSUP)) is False               # a filesystem without ACLs
assert tp.acl_grants_write("/d", getxattr=xattr(errno.EACCES)) is True                 # cannot be told: refused
assert tp.acl_grants_write("/d", getxattr=xattr(errno.EIO)) is True
PY
#    an extended ACL that lets nobody but the owner write is accepted (a home a VM must traverse: user:libvirt-qemu:--x);
#    any entry but the owner's with w, a malformed or an unreadable ACL is refused. The reader is a stand-in.
python3 -I - "$ROOT/scripts/lib/trusted_path.py" <<'PY' && ok "an extended ACL is read: no-write entries (named --x/r-x, mask r-x) pass; w on any entry but the owner's, an unknown tag, a bad version or length, missing base entries, named entries without a mask, and an unreadable ACL refuse" || bad "trusted_path ACL grants"
import errno, importlib.util, struct, sys
sp = importlib.util.spec_from_file_location("tp", sys.argv[1]); tp = importlib.util.module_from_spec(sp); sp.loader.exec_module(tp)
UO, U, GO, G, M, O = 0x01, 0x02, 0x04, 0x08, 0x10, 0x20
def blob(*ents, version=2):
    return struct.pack("<I", version) + b"".join(struct.pack("<HHI", t, p, i) for t, p, i in ents)
def xattr(answer):
    def f(path, name, follow_symlinks=True):
        assert name == "system.posix_acl_access" and follow_symlinks is False
        if isinstance(answer, int): raise OSError(answer, "x")
        return answer
    return f
def w(b): return tp.acl_grants_write("/d", getxattr=xattr(b))
NOID = 0xFFFFFFFF
home = (UO, 7, NOID), (U, 1, 64055), (GO, 5, NOID), (M, 5, NOID), (O, 0, NOID)      # a VM host's home, as read
assert w(blob(*home)) is False, "the VM-traverse home"
assert w(blob((UO, 7, NOID), (U, 5, 64055), (G, 5, 120), (GO, 5, NOID), (M, 5, NOID), (O, 5, NOID))) is False   # r-x entries
assert w(blob((UO, 7, NOID), (GO, 5, NOID), (O, 0, NOID))) is False                # the base three only
assert w(blob((UO, 7, NOID), (U, 3, 64055), (GO, 5, NOID), (M, 5, NOID), (O, 0, NOID))) is True    # a named user with w
assert w(blob((UO, 7, NOID), (G, 2, 120), (GO, 5, NOID), (M, 5, NOID), (O, 0, NOID))) is True      # a named group with w
assert w(blob((UO, 7, NOID), (U, 1, 64055), (GO, 5, NOID), (M, 7, NOID), (O, 0, NOID))) is True    # a mask with w
assert w(blob((UO, 7, NOID), (GO, 7, NOID), (O, 0, NOID))) is True                 # the owning group with w
assert w(blob((UO, 7, NOID), (GO, 5, NOID), (O, 2, NOID))) is True                 # everyone with w
assert w(blob((UO, 7, NOID), (0x40, 0, 1), (GO, 5, NOID), (O, 0, NOID))) is True   # an unknown tag
assert w(blob((UO, 7, NOID), (GO, 5, NOID), (O, 8, NOID))) is True                 # a perm bit beyond rwx
assert w(blob(*home, version=1)) is True                                          # another version
assert w(blob(*home)[:-1]) is True and w(blob(*home) + b"\0") is True             # a cut or a padded entry
assert w(b"") is True and w(struct.pack("<I", 2)) is True                         # empty; a header only
assert w(blob((UO, 7, NOID), (GO, 5, NOID))) is True                              # no entry for everyone
assert w(blob((UO, 7, NOID), (U, 1, 64055), (GO, 5, NOID), (O, 0, NOID))) is True  # a named entry with no mask
assert w(blob((UO, 7, NOID), (G, 1, 120), (GO, 5, NOID), (O, 0, NOID))) is True     # a named group with no mask
assert w(blob((UO, 7, NOID), (UO, 7, NOID), (GO, 5, NOID), (O, 0, NOID))) is True  # a base entry twice
assert w(blob((UO, 7, NOID), (U, 1, 64055), (GO, 5, NOID), (M, 5, NOID), (M, 5, NOID), (O, 0, NOID))) is True  # two masks
assert w(errno.ENODATA) is False and w(errno.ENOTSUP) is False                    # no ACL
assert w(errno.EACCES) is True and w(errno.EIO) is True                           # cannot be told: refused
assert w(None) is True                                                            # an answer that cannot be parsed at all
assert tp.refusal("/home/me", 1000, lstat=lambda p: type("S", (), {"st_mode": 0o40755, "st_uid": 1000, "st_gid": 1000})(),
                  acl=lambda p: tp.acl_grants_write(p, getxattr=xattr(blob(*home)))) is None
PY
#    the same on a real directory (tmpfs under $T, never a home): u:nobody:--x is trusted, u:nobody:rwx is refused
fresh; reg record money --cwd "$T/work/a" --sid "$SID1"
if command -v setfacl > /dev/null && setfacl -m u:nobody:--x "$T" 2> /dev/null; then
  reg get money; r0=$?
  setfacl -m u:nobody:rwx "$T"; reg get money; r1=$?; grep -q "carries an extended ACL" "$T/err" || r1=x
  setfacl -b "$T"; reg get money; r2=$?
  [ "$r0$r1$r2" = 010 ] && ok "a real ACL on the registry's chain: u:nobody:--x is trusted, u:nobody:rwx is refused, none is trusted" || bad "real ACL: $r0$r1$r2 $(cat "$T/err")"
else setfacl -b "$T" 2> /dev/null; ok "setfacl not usable here: the real-ACL row skipped (the stand-in rows above still ran)"; fi
python3 -I "$ROOT/scripts/lib/trusted_path.py" dir; [ "$?" = 22 ] && ok "trusted_path.py without a path: 22" || bad "trusted_path arguments"
#    a record others can write is not a record
fresh; reg record money --cwd "$T/work/a" --sid "$SID1"; chmod 660 "$T/lanes/money.lane"; reg get money; r0=$?; chmod 606 "$T/lanes/money.lane"; reg get money; r1=$?; grep -q "others can write it: refused" "$T/err" || r1=x; rel; r2=$?
[ "$r0$r1$r2" = 111 ] && [ "$(cat "$T/out")" = "lane money: record refused, skipped (lane-registry.sh get money says why)" ] && [ "$(calls '^new-session')" = 0 ] && ok "a record file its group or everyone can write is refused by get and never relaunched" || bad "writable record: $r0$r1$r2 $(cat "$T/out")"
#    a session id is a claim: only a session made in the record's own directory is resumed
fresh; reg record thief --cwd "$T/work/a" --sid "$SID4"
rel; rc=$?; [ "$rc" = 1 ] && [ "$(cat "$T/out")" = "lane thief: skipped: session 4f4f4f4f was not made in this lane's directory $T/work/a (a stale or foreign record)" ] && [ "$(calls '^new-session')" = 0 ] \
  && ok "a valid session id whose transcript lives under ANOTHER project dir is never resumed: skipped and named" || bad "foreign sid: rc=$rc $(cat "$T/out")"
trx "$T/work/a" > "$T/projects/-elsewhere/$SID4.jsonl"      # it even claims the lane's directory as its own
ln -s "$T/projects/-elsewhere/$SID4.jsonl" "$T/projects/$(proj "$T/work/a")/$SID4.jsonl"; : > "$T/st/log"
rel; [ "$?" = 1 ] && grep -q "was not made in this lane's directory" "$T/out" && [ "$(calls '^new-session')" = 0 ] && ok "a symlink to that transcript planted in the lane's project dir does not make it the lane's session" || bad "symlinked transcript: $(cat "$T/out")"
fresh; rmdir "$T/projects/$(proj "$T/work/b")" 2>/dev/null || rm -f "$T/projects/$(proj "$T/work/b")"/*.jsonl; rmdir "$T/projects/$(proj "$T/work/b")"; ln -s "$T/projects/-elsewhere" "$T/projects/$(proj "$T/work/b")"; trx "$T/work/b" > "$T/projects/-elsewhere/$SID4.jsonl"; reg record thief --cwd "$T/work/b" --sid "$SID4"
rel; [ "$?" = 1 ] && grep -q "was not made in this lane's directory" "$T/out" && [ "$(calls '^new-session')" = 0 ] && ok "a project dir that is itself a symlink to another one is not the lane's project dir" || bad "symlinked project dir: $(cat "$T/out")"
fresh; mkdir -p "$T/work/my.lane_dir" "$T/projects/$(proj "$T/work/my.lane_dir")"; trx "$T/work/my.lane_dir" > "$T/projects/$(proj "$T/work/my.lane_dir")/$SID4.jsonl"; reg record dotted --cwd "$T/work/my.lane_dir" --sid "$SID4"
rel; [ "$?" = 0 ] && grep -q "^lane dotted: relaunched (resume 4f4f4f4f), brief submitted$" "$T/out" && [[ "$(proj /a/b.c_d/e)" = -a-b-c-d-e ]] && ok "the project dir is derived the way Claude Code names it (a dot and an underscore become dashes too)" || bad "derived project dir: $(cat "$T/out")"
#    a planted record of the lead
fresh; reg record money --cwd "$T/work/a" --sid "$SID1"; sed 's/^name=money$/name=spire/' "$T/lanes/money.lane" > "$T/lanes/spire.lane"; chmod 600 "$T/lanes/spire.lane"; rm -f "$T/lanes/money.lane"
reg get spire; r1=$?; e1=$(cat "$T/err"); rel; r2=$?
[ "$r1$r2" = 11 ] && [[ "$e1" == *"names the lead, which is never a lane: refused" ]] && [ "$(cat "$T/out")" = "lane spire: record refused, skipped (lane-registry.sh get spire says why)" ] && [ "$(calls '^new-session')" = 0 ] \
  && ok "a record of the lead written by hand into the registry is refused by every reader: the lead is never relaunched from here" || bad "planted lead: $r1$r2 [$e1] $(cat "$T/out")"
sed 's/^name=spire$/name=tower/' "$T/lanes/spire.lane" > "$T/lanes/tower.lane"; chmod 600 "$T/lanes/tower.lane"; rm -f "$T/lanes/spire.lane"
"${E[@]}" DREAMTEAM_LEAD_SESSION=tower bash "$REL" > "$T/out" 2>/dev/null; [ "$?" = 1 ] && grep -q "^lane tower: record refused" "$T/out" && [ "$(calls '^new-session')" = 0 ] && ok "the same for the lead named by the variable" || bad "planted lead by variable: $(cat "$T/out")"
#    the pane: the one this run started, whatever becomes active meanwhile
fresh; reg record money --cwd "$T/work/a" --sid "$SID1"; : > "$T/st/move-active"
rel; rc=$?; [ "$rc" = 0 ] && [ "$(cat "$T/out")" = "lane money: relaunched (resume 3a1e0000), brief submitted" ] && [ "$(cat "$T/st/submitted.money" 2>/dev/null)" = "read your handoff" ] && [ ! -e "$T/st/submitted.decoy" ] && [ ! -s "$T/st/typed/decoy" ] \
  && [ "$(cut -f2- "$T/st/log" | grep -cE '^(send-keys|capture-pane) .*-t %40( |$)')" = "$(cut -f2- "$T/st/log" | grep -cE '^(send-keys|capture-pane) ')" ] \
  && ok "another pane becomes the active one mid-brief: every key and every read still goes to the pane this run started; the other pane gets nothing" || bad "active pane moved: rc=$rc $(cat "$T/out") decoy=[$(cat "$T/st/typed/decoy" "$T/st/submitted.decoy" 2>&1)]"
fresh; reg record money --cwd "$T/work/a" --sid "$SID1"; : > "$T/st/no-pane-id"
rel; rc=$?; [ "$rc" = 1 ] && [ "$(cat "$T/out")" = "lane money: relaunched (resume 3a1e0000), brief NOT typed: tmux did not name the new pane" ] && [ "$(calls '^send-keys')" = 0 ] && ok "tmux does not name the new pane: nothing is typed anywhere, said" || bad "no pane id: rc=$rc $(cat "$T/out")"
fresh; reg record money --cwd "$T/work/a" --sid "$SID1"; : > "$T/st/gone-after-enter"
rel; rc=$?; [ "$rc" = 1 ] && [ "$(cat "$T/out")" = "lane money: relaunched (resume 3a1e0000), brief NOT confirmed: no input box on its screen after Enter" ] && ok "a screen without an input box after Enter is never read as 'taken'" || bad "unknown screen: rc=$rc $(cat "$T/out")"
fresh; reg record money --cwd "$T/work/a" --sid "$SID1"; : > "$T/st/unframed-after-enter"
rel; rc=$?; [ "$rc" = 1 ] && [ "$(cat "$T/out")" = "lane money: relaunched (resume 3a1e0000), brief NOT confirmed: no input box on its screen after Enter" ] && ok "a ❯ line with no frame after Enter (the echo of the sent line) is no input box: never read as 'taken' (#340)" || bad "unframed echo: rc=$rc $(cat "$T/out")"
# #340 round 2 (7): only a box state the parser recognises makes the pane ready
relp() { "${E[@]}" "DREAMTEAM_PANE_PLAIN=$1" bash "$REL" > "$T/out" 2> "$T/err"; }
printf '#!/usr/bin/env python3\nimport sys; sys.exit(1)\n' > "$T/bad-parser.py"
fresh; reg record money --cwd "$T/work/a" --sid "$SID1"
relp "$T/bad-parser.py"; rc=$?; [ "$rc" = 1 ] && [ "$(cat "$T/out")" = "lane money: relaunched (resume 3a1e0000), brief NOT typed: no prompt after 3 s" ] && [ "$(calls '^send-keys')" = 0 ] && ok "a parser that fails is not a ready pane: nothing is typed" || bad "failed parser: rc=$rc $(cat "$T/out") keys=$(calls '^send-keys')"
printf '#!/usr/bin/env python3\nimport sys; sys.stdin.buffer.read()\n' > "$T/mute-parser.py"
fresh; reg record money --cwd "$T/work/a" --sid "$SID1"
relp "$T/mute-parser.py"; rc=$?; [ "$rc" = 1 ] && [ "$(cat "$T/out")" = "lane money: relaunched (resume 3a1e0000), brief NOT typed: no prompt after 3 s" ] && [ "$(calls '^send-keys')" = 0 ] && ok "a parser that answers nothing is not a ready pane either" || bad "mute parser: rc=$rc $(cat "$T/out") keys=$(calls '^send-keys')"
# #340 round 3: there is no no-parser mode: pane_plain.py ships beside the lib, a missing parser is a broken install
fresh; reg record money --cwd "$T/work/a" --sid "$SID1"
relp "$T/no-such-parser.py"; rc=$?; [ "$rc" = 1 ] && [ "$(cat "$T/out")" = "lane money: relaunched (resume 3a1e0000), brief NOT confirmed: no parser" ] && [ "$(calls '^send-keys')" = 0 ] && grep -q "no parser at $T/no-such-parser.py" "$T/err" && ok "no parser: not ready, nothing typed, the line says so and the log names the missing file" || bad "no parser: rc=$rc $(cat "$T/out") keys=$(calls '^send-keys') err=$(head -c 200 "$T/err")"
out=$(PANE_PLAIN="$T/no-such-parser.py" bash -c 'source "$1"; typed %40' _ "${REL%/*}/lib/lane-launch-lib.sh" 2>"$T/err2"); rc=$?
[ "$rc" = 4 ] && [ -z "$out" ] && grep -q "no parser at $T/no-such-parser.py" "$T/err2" && ok "typed() without the parser answers unknown (exit 4, nothing on stdout, the missing file in one log line)" || bad "typed() no parser: rc=$rc out='$out' err=$(head -c 200 "$T/err2")"

#    round 2 (A): the project dir's name is a lossy key; the transcript's own first cwd decides
fresh; mkdir -p "$T/work/a_b" "$T/work/a-b"; K="$T/projects/$(proj "$T/work/a-b")"; mkdir -p "$K"; trx "$T/work/a-b" > "$K/$SID4.jsonl"
[ "$(proj "$T/work/a_b")" = "$(proj "$T/work/a-b")" ] || bad "fixture: a_b and a-b do not share a project dir"
reg record under --cwd "$T/work/a_b" --sid "$SID4"; rel; rc=$?
[ "$rc" = 1 ] && [ "$(cat "$T/out")" = "lane under: skipped: session 4f4f4f4f was not made in this lane's directory $T/work/a_b (a stale or foreign record)" ] && [ "$(calls '^new-session')" = 0 ] \
  && ok "a session made in a-b is not resumed for a lane in a_b, although both directories share one project dir: the transcript's own cwd decides" || bad "a_b/a-b: rc=$rc $(cat "$T/out")"
reg forget under; reg record dash --cwd "$T/work/a-b" --sid "$SID4"; rel; [ "$?" = 0 ] && grep -q "^lane dash: relaunched (resume 4f4f4f4f), brief submitted$" "$T/out" && ok "control: the lane whose directory IS a-b gets that session" || bad "a-b control: $(cat "$T/out")"
fresh; n=0
for body in '' '{"type":"mode"}\n' '{"cwd":17}\n' "{\"cwd\":null}\n{\"cwd\":\"$T/work/a\"}\n" "{\"cwd\":17}\n{\"cwd\":\"$T/work/a\"}\n" '{"cwd":"relative/dir"}\n' "{\"cwd\":\"$T/work/a/\"}\n" "{\"cwd\":\"$T/work/b\"}\n{\"cwd\":\"$T/work/a\"}\n" '[1,2]\n'; do
  printf "$body" > "$T/projects/$(proj "$T/work/a")/$SID1.jsonl"; rm -f "$T/lanes/money.lane"; reg record money --cwd "$T/work/a" --sid "$SID1"; : > "$T/st/log"
  rel; [ "$?" = 1 ] && grep -q "was not made in this lane's directory" "$T/out" && [ "$(calls '^new-session')" = 0 ] && n=$((n + 1))
done
[ "$n" = 9 ] && ok "a transcript that is empty, carries no cwd, a cwd that is not a plain path (17, or null, also when a good one follows), a cwd with a trailing slash, or ANOTHER first cwd (the lane's only later): never resumed" || bad "transcript cwd forms: $n of 9"
python3 -I "$ROOT/scripts/lib/transcript_cwd.py" "$T/nope.jsonl" > "$T/out" 2>&1; [ "$?" = 1 ] && [ ! -s "$T/out" ] && trx /x/y > "$T/t.jsonl" && [ "$(python3 -I "$ROOT/scripts/lib/transcript_cwd.py" "$T/t.jsonl")" = /x/y ] && ok "transcript_cwd.py: the FIRST recorded cwd, past lines that are not JSON; a missing file is 1 and silent" || bad "transcript_cwd.py"
#    round 2 (B): the private group is proven by getent at run time, or it is not private
fresh; mkdir -p "$T/open/lanes" "$T/gbin"; chmod 770 "$T/open/lanes"; ME=$(id -un); GID=$(id -g)
printf '#!/bin/bash\necho "$*" >> "%s/getent.args"; cat "%s/getent.out"; [ ! -e "%s/getent.rc" ] || exit "$(cat "%s/getent.rc")"\n' "$T" "$T" "$T" "$T" > "$T/gbin/getent"; chmod +x "$T/gbin/getent"
gq() { rm -f "$T/getent.rc"; printf "$1" > "$T/getent.out"; "${E[@]}" "PATH=$T/gbin:$T/bin:$PATH" "DREAMTEAM_LANE_REGISTRY=$T/open/lanes" bash "$REG" list > "$T/out" 2> "$T/err"; }
n=0
gq "$ME:x:$GID:\n"; [ "$?" = 0 ] && [ "$(cat "$T/getent.args" | sort -u)" = "group $GID" ] && n=$((n + 1))
gq "$ME:x:$GID:$ME\n"; [ "$?" = 0 ] && n=$((n + 1))
[ "$n" = 2 ] && ok "group write is accepted when getent, asked for that gid, shows the user's own group with no member or only the user" || bad "private group accepted: $n of 2 $(cat "$T/err")"
n=0
for ans in "$ME:x:$GID:someone\n" "$ME:x:$GID:$ME,someone\n" "staff:x:$GID:\n" "$ME:x:$((GID + 1)):\n" "$ME:x:$GID:\n$ME:x:$GID:\n" "$ME:x:$GID\n" ""; do
  gq "$ans"; [ "$?" = 1 ] && grep -q "is writable by group $GID, which is not this user's private group: refused" "$T/err" && n=$((n + 1))
done
gq "$ME:x:$GID:\n"; echo 2 > "$T/getent.rc"; "${E[@]}" "PATH=$T/gbin:$T/bin:$PATH" "DREAMTEAM_LANE_REGISTRY=$T/open/lanes" bash "$REG" list >/dev/null 2>&1; [ "$?" = 1 ] && n=$((n + 1))
[ "$n" = 8 ] && ok "another member, a group of another name, another gid, two lines, a short line, no answer, or getent failing: the group is not private, the registry is refused" || bad "private group refused: $n of 8"
rm -rf "$T/open" "$T/gbin"

# 6s. a lane's settings sidecar <name>.settings rides on the launch as --settings (Flow 66ef3aa9: Code Mode is read
#     only at startup and only from --settings or the user's settings, never from a project's own)
fresh; reg record money --cwd "$T/work/a" --sid "$SID1" --model 'claude-opus-5-5[1m]'; printf '{"env":{"CLAUDE_CODE_EXPERIMENTAL_CODE_MODE":"1"}}\n' > "$T/lanes/money.settings"
rel --dry-run; [ "$?" = 0 ] && [ "$(cat "$T/out")" = "lane money: would relaunch (resume 3a1e0000 in $T/work/a, model claude-opus-5-5[1m], settings $T/lanes/money.settings)" ] && [ "$(calls '^new-session')" = 0 ] && ok "sidecar: a dry run names the settings file it would pass and starts nothing" || bad "sidecar dry run: $(cat "$T/out")"
rel; rc=$?
want="new-session -d -P -F #{pane_id} -s money -x 200 -y 50 -c $T/work/a bash -lc '. /etc/lane-env.sh; export AGENT_MAIL_FROM=money; claude --resume $SID1 --permission-mode bypassPermissions --model \"claude-opus-5-5[1m]\" --settings \"$T/lanes/money.settings\"'"
[ "$rc" = 0 ] && [ "$(cut -f2- "$T/st/log" | grep '^new-session')" = "$want" ] && ok "sidecar: the relaunch passes it as --settings, word for word" || bad "sidecar relaunch: rc=$rc [$(cut -f2- "$T/st/log" | grep '^new-session')] $(cat "$T/out")"
fresh; printf 'money:0.0' > "$T/st/display"; mkdir -p "$T/lanes"; chmod 700 "$T/lanes"; printf '{"env":{}}\n' > "$T/lanes/money.settings"
lau money --cwd "$T/work/a" --sid "$SID1"; rc=$?
[ "$rc" = 0 ] && cut -f2- "$T/st/log" | grep -q -- "--permission-mode bypassPermissions --model \"$DEFM\" --settings \"$T/lanes/money.settings\"'$" && ok "sidecar: lane-launch passes it too (one launch for both)" || bad "sidecar lane-launch: rc=$rc $(cat "$T/err") [$(cut -f2- "$T/st/log" | grep '^new-session')]"
#    refused: a symlink, writable by others, not a JSON object. Nothing starts, one line says why
for kind in symlink open array; do
  fresh; reg record money --cwd "$T/work/a" --sid "$SID1"; f="$T/lanes/money.settings"
  case "$kind" in
    symlink) printf '{}\n' > "$T/real.json"; ln -s "$T/real.json" "$f"; why="is not a plain file" ;;
    open)    printf '{}\n' > "$f"; chmod 622 "$f"; why="is writable by others" ;;
    array)   printf '[1]\n' > "$f"; why="is not a JSON object" ;;
  esac
  rel; rc=$?
  [ "$rc" = 1 ] && [ "$(cat "$T/out")" = "lane money: not started: its settings file $f is refused" ] && grep -q "$why: refused" "$T/err" && [ "$(calls '^new-session')" = 0 ] \
    && ok "sidecar refused ($kind): nothing starts, the line and the reason say so" || bad "sidecar $kind: rc=$rc out=[$(cat "$T/out")] err=[$(cat "$T/err")] starts=$(calls '^new-session')"
  rm -f "$T/real.json"
done
fresh; mkdir -p "$T/lanes"; chmod 700 "$T/lanes"; printf '[1]\n' > "$T/lanes/fresh1.settings"
lau fresh1 --cwd "$T/work/b"; rc=$?
[ "$rc" = 1 ] && grep -q "the settings file $T/lanes/fresh1.settings is refused: nothing started" "$T/err" && [ "$(calls '^new-session')" = 0 ] && [ ! -e "$T/lanes/fresh1.lane" ] \
  && ok "sidecar refused at lane-launch: nothing starts and the registry is put back (no record left)" || bad "lane-launch refused sidecar: rc=$rc $(cat "$T/err") $(lsl "$T/lanes")"
fresh; reg record money --cwd "$T/work/a" --sid "$SID1"; printf '{}\n' > "$T/lanes/money.settings"; reg forget money
[ "$?" = 0 ] && [ -z "$(lsl "$T/lanes")" ] && ok "forget removes the sidecar with the record: a new lane of that name never inherits it" || bad "forget left: $(lsl "$T/lanes")"

# 6r. Flow 7fbc9806 (Sen 2026-12-10 20:10): a relaunch BY HAND (--only) ends a session that was running, and its
#     session crons (CronCreate, in memory only) end with it; money held five on 12-10 and Esc saved them. So --only
#     starts a lane only when the lane has dumped them first, to <its cwd>/scratch/rearm-crons-<today>.md (a regular file
#     of ours, not empty, at most LANE_RELAUNCH_REARM_MAX_S old, default 7200 s; a lane with none writes "none"), and
#     the brief tells it to re-arm from that file. The boot path (no --only) is unchanged: after a reboot no dump exists.
D="$T/work/a/scratch/rearm-crons-$(date +%F).md"
fresh; reg record money --cwd "$T/work/a" --sid "$SID1"
rel --only money; rc=$?
[ "$rc" = 1 ] && [ "$(cat "$T/out")" = "lane money: not started: no fresh cron dump at $D (the lane writes its CronList there before it is ended; none: write none)" ] && [ "$(calls '^new-session')" = 0 ] && [ "$(calls '^send-keys')" = 0 ] \
  && ok "--only without a cron dump: nothing starts, one line names the file it wants" || bad "no dump: rc=$rc [$(cat "$T/out")] starts=$(calls '^new-session')"
rel --dry-run --only money; rc=$?
[ "$rc" = 1 ] && grep -q "^lane money: not started: no fresh cron dump at $D" "$T/out" && ok "--dry-run --only says the same refusal" || bad "dry no dump: rc=$rc $(cat "$T/out")"
mkdir -p "$T/work/a/scratch"; printf '## 1. X: cron `52 * * * *`\n' > "$D"; touch -d '-3 hours' "$D"
rel --only money; rc=$?
[ "$rc" = 1 ] && grep -q "no fresh cron dump" "$T/out" && [ "$(calls '^new-session')" = 0 ] && ok "a dump older than 2 h: refused" || bad "stale dump: rc=$rc $(cat "$T/out")"
rm -f "$D"; : > "$D"
rel --only money; rc=$?
[ "$rc" = 1 ] && grep -q "no fresh cron dump" "$T/out" && [ "$(calls '^new-session')" = 0 ] && ok "an empty dump: refused" || bad "empty dump: rc=$rc $(cat "$T/out")"
rm -f "$D"; printf 'x\n' > "$T/real-dump.md"; ln -s "$T/real-dump.md" "$D"
rel --only money; rc=$?
[ "$rc" = 1 ] && grep -q "no fresh cron dump" "$T/out" && [ "$(calls '^new-session')" = 0 ] && ok "a dump that is a symlink: refused" || bad "symlink dump: rc=$rc $(cat "$T/out")"
rm -f "$D" "$T/real-dump.md"; printf '## 1. X: cron `52 * * * *`\n' > "$D"
rel --dry-run --only money; rc=$?
[ "$rc" = 0 ] && [ "$(cat "$T/out")" = "lane money: would relaunch (resume 3a1e0000 in $T/work/a, crons from $D)" ] && ok "--dry-run --only with a fresh dump names it" || bad "dry with dump: rc=$rc $(cat "$T/out")"
rel --only money; rc=$?
[ "$rc" = 0 ] && [ "$(cat "$T/out")" = "lane money: relaunched (resume 3a1e0000), brief submitted" ] \
  && [ "$(cat "$T/st/submitted.money")" = "read your handoff Re-arm your session crons from $D now, then CronList to confirm." ] \
  && ok "--only with a fresh dump: started, and the brief says to re-arm from it" || bad "with dump: rc=$rc [$(cat "$T/out")] [$(cat "$T/st/submitted.money" 2>&1)]"
fresh; reg record money --cwd "$T/work/a" --sid "$SID1"
rel; rc=$?
[ "$rc" = 0 ] && [ "$(cat "$T/out")" = "lane money: relaunched (resume 3a1e0000), brief submitted" ] && [ "$(cat "$T/st/submitted.money")" = "read your handoff" ] \
  && ok "the boot path (no --only) needs no dump and keeps its brief" || bad "boot path: rc=$rc [$(cat "$T/out")] [$(cat "$T/st/submitted.money" 2>&1)]"
"${E[@]}" LANE_RELAUNCH_REARM_MAX_S=soon bash "$REL" --only money >/dev/null 2>&1; [ "$?" = 22 ] && ok "a non-numeric LANE_RELAUNCH_REARM_MAX_S: 22" || bad "max age not checked"
#    xreview r1 on PR 380: (1) a dump stamped in the future is not fresh; (2) a dump written just before midnight still
#    counts after it (yesterday's name, inside the same age limit); (3) the boot path ignores the --only-only setting
fresh; reg record money --cwd "$T/work/a" --sid "$SID1"; mkdir -p "$T/work/a/scratch"; printf 'none\n' > "$D"; touch -d '+1 year' "$D"
rel --only money; rc=$?
[ "$rc" = 1 ] && grep -q "no fresh cron dump" "$T/out" && [ "$(calls '^new-session')" = 0 ] && ok "a dump stamped in the future: refused" || bad "future dump: rc=$rc $(cat "$T/out")"
rm -f "$D"; DY="$T/work/a/scratch/rearm-crons-$(date -d yesterday +%F).md"; printf 'none\n' > "$DY"; touch -d '-10 minutes' "$DY"
rel --only money; rc=$?
[ "$rc" = 0 ] && grep -q "brief submitted" "$T/out" && [ "$(cat "$T/st/submitted.money")" = "read your handoff Re-arm your session crons from $DY now, then CronList to confirm." ] \
  && ok "a dump written before midnight (yesterday's name, 10 min old) is used across it" || bad "midnight: rc=$rc [$(cat "$T/out")] [$(cat "$T/st/submitted.money" 2>&1)]"
fresh; reg record money --cwd "$T/work/a" --sid "$SID1"; mkdir -p "$T/work/a/scratch"; DY="$T/work/a/scratch/rearm-crons-$(date -d yesterday +%F).md"; printf 'none\n' > "$DY"; touch -d '-3 hours' "$DY"
rel --only money; rc=$?
[ "$rc" = 1 ] && grep -q "no fresh cron dump at $D" "$T/out" && [ "$(calls '^new-session')" = 0 ] && ok "yesterday's dump older than the limit: refused, the line names today's file" || bad "old yesterday: rc=$rc $(cat "$T/out")"
fresh; reg record money --cwd "$T/work/a" --sid "$SID1"
"${E[@]}" LANE_RELAUNCH_REARM_MAX_S=soon bash "$REL" > "$T/out" 2> "$T/err"; rc=$?
[ "$rc" = 0 ] && grep -q "brief submitted" "$T/out" && ok "the boot path ignores a bad LANE_RELAUNCH_REARM_MAX_S (only --only reads it)" || bad "boot with bad max: rc=$rc $(cat "$T/out") $(cat "$T/err")"
#    xreview r2 on PR 380: (1) "yesterday" is the previous CALENDAR date, also across a spring-forward night: a stub
#    `date` pins the clock at 2027-03-15 00:30 New York time (DST began 03-14), where now - 86400 s is 03-13;
#    (2) a brief that holds a control character after the dump path is appended is refused, nothing typed
fresh; reg record money --cwd "$T/work/a" --sid "$SID1"; mkdir -p "$T/work/a/scratch" "$T/datebin"
NOW=$(TZ=America/New_York date -d '2027-03-15 00:30' +%s); RD=$(command -v date)
printf '#!/usr/bin/env bash\n[ "$*" = "+%%s" ] && { echo %s; exit 0; }\nexec %s "$@"\n' "$NOW" "$RD" > "$T/datebin/date"; chmod +x "$T/datebin/date"
DY="$T/work/a/scratch/rearm-crons-2027-03-14.md"; printf 'none\n' > "$DY"; touch -d "@$((NOW - 2400))" "$DY"
"${E[@]}" TZ=America/New_York "PATH=$T/datebin:$T/bin:$PATH" bash "$REL" --only money > "$T/out" 2> "$T/err"; rc=$?
[ "$rc" = 0 ] && grep -q "brief submitted" "$T/out" && grep -qF "rearm-crons-2027-03-14.md now" "$T/st/submitted.money" \
  && ok "across a spring-forward midnight, yesterday's calendar date is the one looked at" || bad "DST yesterday: rc=$rc [$(cat "$T/out")] [$(cat "$T/err")]"
fresh; reg record money --cwd "$T/work/a" --sid "$SID1"; mkdir -p "$T/work/a/scratch"; printf 'none\n' > "$D"
"${E[@]}" LANE_RELAUNCH_BRIEF=$'hello\tworld' bash "$REL" --only money > "$T/out" 2> "$T/err"; rc=$?
[ "$rc" = 1 ] && [ "$(cat "$T/out")" = "lane money: not started: the brief with the dump path is not one plain line" ] && [ "$(calls '^new-session')" = 0 ] && [ "$(calls '^send-keys')" = 0 ] \
  && ok "a brief holding a control character (with the dump path appended): refused, nothing started or typed" || bad "cntrl brief: rc=$rc [$(cat "$T/out")] starts=$(calls '^new-session')"
# 6c. round 2 (C): lane-launch.sh starts a lane the way the relaunch does AND registers it
fresh; printf 'money:0.0' > "$T/st/display"
lau money --cwd "$T/work/a" --sid "$SID1" --model 'claude-opus-5-5[1m]' --brief "hello lane"; rc=$?
want="new-session -d -P -F #{pane_id} -s money -x 200 -y 50 -c $T/work/a bash -lc '. /etc/lane-env.sh; export AGENT_MAIL_FROM=money; claude --resume $SID1 --permission-mode bypassPermissions --model \"claude-opus-5-5[1m]\"'"
[ "$rc" = 0 ] && [ "$(cat "$T/out")" = "%40" ] && [ "$(cut -f2- "$T/st/log" | grep '^new-session')" = "$want" ] && ok "lane-launch: the same launch command as the relaunch, word for word; stdout is the pane id and nothing else" || bad "lane-launch: rc=$rc out=[$(cat "$T/out")] $(cat "$T/err") [$(cut -f2- "$T/st/log" | grep '^new-session')]"
reg get money; [ "$(sed -n 1,7p "$T/out")" = "name=money
host=hosta
pane=money:0.0
cwd=$T/work/a
sid=$SID1
model=claude-opus-5-5[1m]
parked=no" ] && ok "lane-launch leaves a record whose fields match the live session: name, host, pane, directory, session id, model, not parked" || bad "lane-launch record: $(cat "$T/out")"
[ "$(cat "$T/st/submitted.money" 2>/dev/null)" = "hello lane" ] && [ "$(cut -f2- "$T/st/log" | grep '^send-keys' | tr '\n' '|')" = "send-keys -t %40 C-u|send-keys -t %40 -l hello lane|send-keys -t %40 Enter|" ] && ok "lane-launch: the brief goes to the started pane with the same keys" || bad "lane-launch brief: $(cut -f2- "$T/st/log" | grep '^send-keys' | tr '\n' '|')"
rel; [ "$?" = 0 ] && [ "$(cat "$T/out")" = "lane money: already running" ] && [ "$(calls '^new-session')" = 1 ] && ok "the relaunch then sees that lane as registered and running, and starts nothing" || bad "relaunch after launch: $(cat "$T/out")"
lau money --cwd "$T/work/a" --sid "$SID1"; [ "$?" = 1 ] && grep -q "a tmux session named money already exists: nothing started" "$T/err" && [ "$(calls '^new-session')" = 1 ] && ok "lane-launch never starts a lane twice" || bad "second launch: $(cat "$T/err")"
#    a new session (no --sid): the record has no session id until the lane's own SessionStart hook brings it
fresh; printf 'fresh1:0.0' > "$T/st/display"; lau fresh1 --cwd "$T/work/b"; rc=$?
[ "$rc" = 0 ] && cut -f2- "$T/st/log" | grep -q "^new-session .* -c $T/work/b bash -lc '. /etc/lane-env.sh; export AGENT_MAIL_FROM=fresh1; claude --permission-mode bypassPermissions --model \"$DEFM\"'$" && [ "$(calls '^send-keys')" = 0 ] && reg get fresh1 && grep -qx "sid=" "$T/out" && grep -qx "pane=fresh1:0.0" "$T/out" \
  && ok "lane-launch without --sid starts a NEW session (no --resume), types nothing without --brief, and records the lane without a session id" || bad "new session: rc=$rc $(cut -f2- "$T/st/log" | grep '^new-session') $(cat "$T/out")"
proctable; ( cd "$T/work/b" && printf '{"session_id":"%s","model":"claude-opus-x","source":"startup","cwd":"%s","transcript_path":"%s"}' "$SID8" "$T/work/b" "$T/projects/$(proj "$T/work/b")/$SID8.jsonl" | "${E[@]}" TMUX=x TMUX_PANE=%7 DREAMTEAM_LANE_HOOK_SELF=900100 DREAMTEAM_LANE_PROC_ROOT="$T/proc" bash "$REG" record --hook ); reg get fresh1
grep -qx "sid=$SID8" "$T/out" && ok "the new lane's own SessionStart hook then writes its session id into that record: a lane started this way can be brought back" || bad "hook after launch: $(cat "$T/out")"
#    friction 207c3ea (2026-12-26): every lane got AGENT_MAIL_FROM=<its name>, and raven refuses a sender that is no raven
#    agent (worker lanes such as <lane>-w1), so those workers unset it on every send. The name is exported only when raven
#    does not answer "not a raven agent" (exit 22); a missing or broken raven keeps the name (Flow e57241c9: no from=agent)
#    #758 r1 (DO-NOT-MERGE, comment 8106969367): raven exits 22 too when its config.yaml or registry fails to load (a newer
#    config key read by an older binary), with nothing on stdout. Only exit 22 WITH raven where --json's own "<name> is not
#    a raven agent" envelope drops the name; any other 22 keeps it and says raven's first stderr line.
fresh; printf 'w4x:0.0' > "$T/st/display"; : > "$T/raven.log"; lau w4x --cwd "$T/work/b"; rc=$?
[ "$rc" = 0 ] && cut -f2- "$T/st/log" | grep -q "^new-session .* -s w4x .* bash -lc '. /etc/lane-env.sh; claude --permission-mode bypassPermissions --model \"$DEFM\"'$" \
  && ok "a lane whose name raven does not know is started WITHOUT AGENT_MAIL_FROM" || bad "unknown name: rc=$rc $(cut -f2- "$T/st/log" | grep '^new-session')"
grep -qx 'where --json w4x' "$T/raven.log" && grep -q 'w4x is no raven agent' "$T/err" && grep -q 'AGENT_MAIL_FROM' "$T/err" && ok "…raven was asked (raven where --json w4x), and one stderr line says the variable was left unset" || bad "raven not asked or not said: log=[$(cat "$T/raven.log")] err=[$(cat "$T/err")]"
fresh; reg record w4x --cwd "$T/work/a" --sid "$SID1" --model 'claude-opus-5-5[1m]'; rel; rc=$?
[ "$rc" = 0 ] && cut -f2- "$T/st/log" | grep '^new-session' | grep -q "bash -lc '. /etc/lane-env.sh; claude --resume $SID1 " \
  && ok "the relaunch of a registered lane raven does not know starts it without AGENT_MAIL_FROM too" || bad "relaunch unknown: rc=$rc $(cut -f2- "$T/st/log" | grep '^new-session')"
fresh; printf 'w4x:0.0' > "$T/st/display"; echo 3 > "$T/raven.rc"; lau w4x --cwd "$T/work/b"; rc=$?; rm -f "$T/raven.rc"
[ "$rc" = 0 ] && cut -f2- "$T/st/log" | grep -q "^new-session .* bash -lc '. /etc/lane-env.sh; export AGENT_MAIL_FROM=w4x; claude " \
  && ok "control: raven failing another way (exit 3) keeps AGENT_MAIL_FROM=<lane> (only a definite unknown drops it)" || bad "raven exit 3: rc=$rc $(cut -f2- "$T/st/log" | grep '^new-session')"
fresh; printf 'w4x:0.0' > "$T/st/display"; "${E[@]}" LANE_RAVEN="$T/no-such-raven" bash "$LAU" w4x --cwd "$T/work/b" > "$T/out" 2> "$T/err"; rc=$?
[ "$rc" = 0 ] && cut -f2- "$T/st/log" | grep -q "^new-session .* bash -lc '. /etc/lane-env.sh; export AGENT_MAIL_FROM=w4x; claude " \
  && ok "control: no raven on the host (LANE_RAVEN not found) keeps AGENT_MAIL_FROM=<lane>" || bad "no raven: rc=$rc $(cut -f2- "$T/st/log" | grep '^new-session')"
fresh; printf 'fresh1:0.0' > "$T/st/display"; : > "$T/raven.log"; lau fresh1 --cwd "$T/work/b"; rc=$?
[ "$rc" = 0 ] && cut -f2- "$T/st/log" | grep -q "export AGENT_MAIL_FROM=fresh1; claude" && grep -qx 'where --json fresh1' "$T/raven.log" && ! grep -q 'AGENT_MAIL_FROM' "$T/err" \
  && ok "control: a name raven knows is exported, raven was asked, and nothing is said" || bad "known name: rc=$rc log=[$(cat "$T/raven.log")] err=[$(cat "$T/err")]"
fresh; printf 'w4x:0.0' > "$T/st/display"; echo 22 > "$T/raven.rc"; rm -f "$T/raven.out"; echo 'raven: config: yaml: unmarshal errors: field newkey not found' > "$T/raven.err"; lau w4x --cwd "$T/work/b"; rc=$?; rm -f "$T/raven.rc" "$T/raven.err"
[ "$rc" = 0 ] && cut -f2- "$T/st/log" | grep -q "^new-session .* bash -lc '. /etc/lane-env.sh; export AGENT_MAIL_FROM=w4x; claude " \
  && ok "#758 r1: raven exit 22 with nothing on stdout (its config failed to load) KEEPS AGENT_MAIL_FROM=<lane>" || bad "22 empty stdout: rc=$rc $(cut -f2- "$T/st/log" | grep '^new-session')"
grep -q 'raven: config: yaml' "$T/err" && grep -q 'AGENT_MAIL_FROM=w4x kept' "$T/err" && ! grep -q 'no raven agent' "$T/err" \
  && ok "…and its stderr line names raven's own cause, not \"no raven agent\"" || bad "22 empty stdout said: err=[$(cat "$T/err")]"
fresh; printf 'w4x:0.0' > "$T/st/display"; echo 22 > "$T/raven.rc"; printf '{"code":22,"error":"usage: raven where <agent>","ok":false}\n' > "$T/raven.out"; lau w4x --cwd "$T/work/b"; rc=$?; rm -f "$T/raven.rc" "$T/raven.out"
[ "$rc" = 0 ] && cut -f2- "$T/st/log" | grep -q "^new-session .* bash -lc '. /etc/lane-env.sh; export AGENT_MAIL_FROM=w4x; claude " \
  && ok "#758 r1: raven exit 22 with another --json error (a usage error) keeps AGENT_MAIL_FROM=<lane>" || bad "22 other error: rc=$rc $(cut -f2- "$T/st/log" | grep '^new-session')"
fresh; printf 'w4x:0.0' > "$T/st/display"; echo 22 > "$T/raven.rc"; printf 'w4x is not a raven agent\n' > "$T/raven.out"; lau w4x --cwd "$T/work/b"; rc=$?; rm -f "$T/raven.rc" "$T/raven.out"
[ "$rc" = 0 ] && cut -f2- "$T/st/log" | grep -q "^new-session .* bash -lc '. /etc/lane-env.sh; export AGENT_MAIL_FROM=w4x; claude " \
  && ok "#758 r1: exit 22 with the words but no --json envelope (an older raven) keeps AGENT_MAIL_FROM=<lane>" || bad "22 plain text: rc=$rc $(cut -f2- "$T/st/log" | grep '^new-session')"
fresh; printf 'w4x:0.0' > "$T/st/display"; echo 22 > "$T/raven.rc"; printf '{"code":22,"error":"other-lane is not a raven agent","ok":false}\n' > "$T/raven.out"; lau w4x --cwd "$T/work/b"; rc=$?; rm -f "$T/raven.rc" "$T/raven.out"
[ "$rc" = 0 ] && cut -f2- "$T/st/log" | grep -q "^new-session .* bash -lc '. /etc/lane-env.sh; export AGENT_MAIL_FROM=w4x; claude " \
  && ok "#758 r1: an envelope naming ANOTHER agent is not this lane's answer: AGENT_MAIL_FROM=<lane> kept" || bad "22 other name: rc=$rc $(cut -f2- "$T/st/log" | grep '^new-session')"
#    raven is giving a config or registry that fails to load its own exit, 78, with a JSON error naming the config: the
#    name is kept and the cause is said, as for a bare 22
fresh; printf 'w4x:0.0' > "$T/st/display"; echo 78 > "$T/raven.rc"; printf '{"code":78,"error":"config: yaml: field newkey not found","ok":false}\n' > "$T/raven.out"; echo 'raven: config: yaml: field newkey not found' > "$T/raven.err"; lau w4x --cwd "$T/work/b"; rc=$?; rm -f "$T/raven.rc" "$T/raven.out" "$T/raven.err"
[ "$rc" = 0 ] && cut -f2- "$T/st/log" | grep -q "^new-session .* bash -lc '. /etc/lane-env.sh; export AGENT_MAIL_FROM=w4x; claude " \
  && grep -q 'raven: config: yaml' "$T/err" && grep -q 'exit 78' "$T/err" && grep -q 'AGENT_MAIL_FROM=w4x kept' "$T/err" \
  && ok "raven exit 78 (its config failed to load) keeps AGENT_MAIL_FROM=<lane> and says raven's cause" || bad "exit 78: rc=$rc err=[$(cat "$T/err")] $(cut -f2- "$T/st/log" | grep '^new-session')"
#    refused, nothing started, nothing recorded
fresh; n=0; printf 'x:0.0' > "$T/st/display"
echo 4242 > "$T/st/sess/shell"; lau shell --cwd "$T/work/a"; [ "$?" = 1 ] && [ ! -e "$T/lanes/shell.lane" ] && n=$((n + 1))
lau thief --cwd "$T/work/a" --sid "$SID4"; [ "$?" = 1 ] && grep -q "session 4f4f4f4f was not started in $T/work/a: nothing started" "$T/err" && n=$((n + 1))
lau ghost --cwd "$T/work/a" --sid "$SID3"; [ "$?" = 1 ] && grep -q "has no transcript on this host" "$T/err" && n=$((n + 1))
lau nodir --cwd "$T/work/missing"; [ "$?" = 1 ] && grep -q "is not there: nothing started" "$T/err" && n=$((n + 1))
reg record far --cwd "$T/work/a"; sed -i 's/^host=hosta$/host=hostb/' "$T/lanes/far.lane"; lau far --cwd "$T/work/a"; [ "$?" = 1 ] && grep -q "recorded for another host" "$T/err" && grep -qx "host=hostb" "$T/lanes/far.lane" && n=$((n + 1))
printf 'junk\n' > "$T/lanes/odd.lane"; lau odd --cwd "$T/work/a"; [ "$?" = 1 ] && [ "$(cat "$T/lanes/odd.lane")" = junk ] && n=$((n + 1))
: > "$T/st/new.fail"; lau nope --cwd "$T/work/a"; [ "$?" = 1 ] && grep -q "tmux could not start the session nope" "$T/err" && [ ! -e "$T/lanes/nope.lane" ] && n=$((n + 1)); rm -f "$T/st/new.fail"
: > "$T/st/no-pane-id"; lau blind --cwd "$T/work/a" --brief hi; [ "$?" = 1 ] && grep -q "was started and recorded, but tmux did not name its pane: nothing typed" "$T/err" && grep -qx "pane=" "$T/lanes/blind.lane" && [ "$(calls '^send-keys')" = 0 ] && n=$((n + 1)); rm -f "$T/st/no-pane-id"
[ "$n" = 8 ] && [ "$(calls '^new-session')" = 2 ] && [ ! -s "$T/out" ] && ok "lane-launch refuses, with nothing started and nothing recorded: an existing session of that name, a session id from another directory, one with no transcript, a missing directory, another host's record, a record the registry refuses; tmux failing leaves no record; tmux not naming the pane leaves the running lane registered and nothing typed" || bad "lane-launch refusals: $n of 8, new=$(calls '^new-session') $(cat "$T/err")"
n=0; for a in "" "spire --cwd /x" "bad/name --cwd /x" "ok1" "ok1 --cwd relative" "ok1 --cwd /x --sid nope" "ok1 --cwd /x --what y" "ok1 --cwd /x --brief"; do lau $a; [ "$?" = 22 ] && n=$((n + 1)); done
lau ok1 --cwd /x --brief $'two\nlines'; [ "$?" = 22 ] && n=$((n + 1)); "${E[@]}" DREAMTEAM_LEAD_SESSION=tower bash "$LAU" tower --cwd /x >/dev/null 2>&1; [ "$?" = 22 ] && n=$((n + 1))
[ "$n" = 10 ] && [ "$(calls '^new-session')" = 2 ] && ok "lane-launch: no name, the lead (by name and by variable), bad names, paths, ids, options and a brief of two lines: 22, nothing started" || bad "lane-launch arguments: $n of 10"
fresh; mkdir -p "$T/lanes"; ( exec 8>> "$T/lanes/.relaunch.lock"; flock 8; "${E[@]}" LANE_LAUNCH_LOCK_WAIT_S=1 bash "$LAU" money --cwd "$T/work/a" > "$T/out" 2> "$T/err"; echo $? > "$T/rc" )
[ "$(cat "$T/rc")" = 75 ] && [ "$(calls '^new-session')" = 0 ] && ok "lane-launch waits for a relaunch run's lock and gives up with 75, nothing started: the two never race for one name" || bad "lane-launch lock: $(cat "$T/rc") $(cat "$T/err")"
fresh; mkdir -p "$T/open"; chmod 777 "$T/open"; "${E[@]}" "DREAMTEAM_LANE_REGISTRY=$T/open/lanes" bash "$LAU" money --cwd "$T/work/a" > "$T/out" 2> "$T/err"; [ "$?" = 1 ] && grep -q "is writable by everyone: refused" "$T/err" && [ "$(calls '^new-session')" = 0 ] && [ ! -e "$T/open/lanes" ] && [ -z "$(ls -A "$T/open")" ] && ok "lane-launch asks the trust question about the registry FIRST: under an untrusted chain no registry dir is made, no lock file is opened, nothing is started" || bad "lane-launch trust: $(cat "$T/err") left: $(ls -A "$T/open" "$T/open/lanes" 2>&1)"
rm -rf "$T/open"
#    ONE implementation: neither script has a launch or a brief of its own
! grep -qE '^(launch|brief|typed|ready|resumable)\(\)' "$REL" "$LAU" && [ "$(grep -c '^\. "\$ROOT/scripts/lib/lane-launch-lib.sh"' "$REL" "$LAU" | tr '\n' ' ')" = "$REL:1 $LAU:1 " ] && grep -q '^scripts/lane-launch.sh <name> --cwd <dir>' "$ROOT/skills/dreamteam/SKILL.md" \
  && ok "the launch and the brief exist once, in the lib both scripts source; the skill tells the lead to start lanes with lane-launch.sh" || bad "shared lib / skill text"

#    round 3 (3): registered BEFORE it is started, so a hook that fires at once finds its record
fresh; proctable; printf 'early:0.0' > "$T/st/display"
printf 'cd "%s" && printf %s | env -u LANE_REGISTRY_INNER TMUX=x TMUX_PANE=%%7 DREAMTEAM_LANE_HOOK_SELF=900100 DREAMTEAM_LANE_PROC_ROOT=%s bash "%s" record --hook\n' "$T/work/b" "'{\"session_id\":\"$SID8\",\"model\":\"claude-opus-x\",\"source\":\"startup\",\"cwd\":\"$T/work/b\",\"transcript_path\":\"$T/projects/$(proj "$T/work/b")/$SID8.jsonl\"}'" "$T/proc" "$REG" > "$T/st/on-new"
lau early --cwd "$T/work/b" --model claude-opus-first; rc=$?; reg get early
[ "$rc" = 0 ] && grep -qx "sid=$SID8" "$T/out" && grep -qx "pane=early:0.0" "$T/out" && grep -qx "model=claude-opus-x" "$T/out" && grep -qx "cwd=$T/work/b" "$T/out" \
  && ok "the new lane's SessionStart hook fires DURING the launch (before lane-launch's next line): its session id is in the record afterwards, with the pane the launch added" || bad "hook during launch: rc=$rc $(cat "$T/out")"
#    round 3 (4): the record says what was started: nothing of an older launch survives a fresh one
fresh; printf 'money:0.0' > "$T/st/display"; reg record money --cwd "$T/work/a" --sid "$SID1" --pane money:3.1 --model old-model --parked yes
lau money --cwd "$T/work/b"; rc=$?; reg get money
[ "$rc" = 0 ] && grep -qx "sid=" "$T/out" && grep -qx "model=" "$T/out" && grep -qx "pane=money:0.0" "$T/out" && grep -qx "cwd=$T/work/b" "$T/out" && grep -qx "parked=no" "$T/out" \
  && ok "a fresh launch (no --sid, no --model) over an old record: the old session id, model and pane are gone, the directory is the new one, not parked" || bad "old fields survive: rc=$rc $(cat "$T/out")"
fresh; reg record money --cwd "$T/work/a" --sid "$SID1" --model old-model; before=$(grep -v '^updated=' "$T/lanes/money.lane"); : > "$T/st/new.fail"
lau money --cwd "$T/work/b"; [ "$?" = 1 ] && [ "$(grep -v '^updated=' "$T/lanes/money.lane")" = "$before" ] && [ "$(stat -c %a "$T/lanes/money.lane")" = 600 ] && [ "$(lsl "$T/lanes" | grep -v '^\.relaunch\.lock$')" = money.lane ] \
  && ok "tmux cannot start the session: the registry is put back as it was (an older record keeps its session id), nothing left behind" || bad "undo: $(cat "$T/lanes/money.lane") / $(ls -A "$T/lanes")"
fresh; reg record money --cwd "$T/work/a" --pane money:3.1; : > "$T/st/no-pane-id"; lau money --cwd "$T/work/a"; rc=$?
[ "$rc" = 1 ] && grep -qx "pane=" "$T/lanes/money.lane" && ok "an old pane does not survive either, also when tmux tells the launch nothing about the new one" || bad "old pane survives: rc=$rc $(cat "$T/lanes/money.lane")"
rm -f "$T/st/no-pane-id"
reg record keep --cwd "$T/work/a" --sid "$SID1" --pane keep:1.1 --model m1; reg record keep --sid "" --pane "" --model ""; reg get keep
grep -qx "sid=" "$T/out" && grep -qx "pane=" "$T/out" && grep -qx "model=" "$T/out" && grep -qx "cwd=$T/work/a" "$T/out" && ok "record: an empty --sid, --pane or --model clears that field and keeps the rest" || bad "clearing: $(cat "$T/out")"
( exec 7>> "$T/lanes/.record.lock"; flock 7; "${E[@]}" bash "$REG" record keep --parked yes > /dev/null 2> "$T/err" & p=$!; sleep 0.5; kill -0 "$p" 2>/dev/null && echo waiting > "$T/rc"; flock -u 7; wait "$p"; echo "$?" >> "$T/rc" )
[ "$(tr '\n' ' ' < "$T/rc")" = "waiting 0 " ] && grep -qx "parked=yes" "$T/lanes/keep.lane" && ok "two writers of the registry take turns: a record waits for the other writer's lock, then writes" || bad "record lock: $(cat "$T/rc")"
#    round 3 (1) (2): the transcript reader is bounded and strict
python3 -I - "$ROOT/scripts/lib/transcript_cwd.py" "$T" <<'PY' && ok "transcript_cwd.py: a line over the limit is refused before it is parsed (with and without a newline, also when it is valid JSON with the right cwd); a present cwd that is null, a number, a list or relative refuses; a line without the key is passed over; ONE open with O_NOFOLLOW, O_NONBLOCK and O_CLOEXEC: a symlink is never followed, a directory and a FIFO are refused without blocking, a file fstat shows as another user's is refused" || bad "transcript_cwd bounds"
import importlib.util, json, os, sys
sp = importlib.util.spec_from_file_location("tc", sys.argv[1]); tc = importlib.util.module_from_spec(sp); sp.loader.exec_module(tc)
T = sys.argv[2]; f = os.path.join(T, "tc.jsonl")
def w(b):
    open(f, "wb").write(b); return tc.first_cwd(f)
good = b'{"cwd":"/x/y"}\n'
assert w(good) == "/x/y" and w(b'{"type":"mode"}\n' + good) == "/x/y" and w(b'{"cwd":"/x/y"}') == "/x/y"
for v in (b'null', b'17', b'["/x/y"]', b'"rel"', b'""', b'{}', b'true'):
    assert w(b'{"cwd":' + v + b'}\n' + good) is None, v                       # present and not a path: refused, not skipped
tc.MAX_LINE = 64
big = json.dumps({"cwd": "/x/y", "pad": "p" * 100}).encode()
assert w(big + b"\n") is None and w(big) is None                                # even a line that WOULD give the right answer
assert w(b"x" * 65) is None and w(b"x" * 65 + b"\n" + good) is None           # newline-free, and oversized before a good line
assert w(b"x" * 63 + b"\n" + good) == "/x/y"                                    # exactly at the limit (64 bytes with its newline) passes
calls = []
class F:
    def __init__(s): s.lines = [b"x" * 65]
    def readline(s, n): calls.append(n); return s.lines.pop(0)[:n] if s.lines else b""
    def __iter__(s): raise AssertionError("the file is iterated: a line would be read without a bound")
    def read(s, *a): raise AssertionError("read() without a bound")
assert tc.scan(F()) is None and calls == [65], calls                                # asked for the limit plus one byte, no more
# one descriptor, opened without following a symlink and without blocking; what was OPENED is what is checked
tc.MAX_LINE = 16 << 20
import stat as st_
def raises(p):
    try: tc.first_cwd(p)
    except OSError: return True
    return False
open(f, "wb").write(good); ln = os.path.join(T, "tc-link.jsonl")
if os.path.lexists(ln): os.unlink(ln)
os.symlink(f, ln); assert raises(ln); os.unlink(ln)                                 # a symlink to a perfectly good transcript: never followed
d = os.path.join(T, "tc-dir.jsonl"); os.mkdir(d); assert tc.first_cwd(d) is None or raises(d); os.rmdir(d)
ff = os.path.join(T, "tc-fifo.jsonl"); os.mkfifo(ff); assert tc.first_cwd(ff) is None; os.unlink(ff)     # no writer: the open does not block, and a FIFO is not a transcript
flags = []
real_open, real_fstat = os.open, os.fstat
tc.os.open = lambda p, fl, *a: (flags.append(fl), real_open(p, fl, *a))[1]
try:
    assert tc.first_cwd(f) == "/x/y"
    want = os.O_RDONLY | os.O_NOFOLLOW | os.O_NONBLOCK | os.O_CLOEXEC
    assert flags == [want], (flags, want)                                            # ONE open, with exactly these flags
    class S:                                                                         # the same file, but fstat says another user's
        def __init__(s, r): s.st_mode, s.st_uid = r.st_mode, r.st_uid + 1
    tc.os.fstat = lambda fd: S(real_fstat(fd))
    assert tc.first_cwd(f) is None
finally:
    tc.os.open, tc.os.fstat = real_open, real_fstat
PY
head -c $((16 * 1024 * 1024 + 1)) /dev/zero | LC_ALL=C tr '\0' x > "$T/huge.jsonl"; printf '\n{"cwd":"/x/y"}\n' >> "$T/huge.jsonl"
python3 -I "$ROOT/scripts/lib/transcript_cwd.py" "$T/huge.jsonl" > "$T/out" 2>&1; [ "$?" = 1 ] && [ ! -s "$T/out" ] && ok "the shipped limit, for real: a 16 MiB + 1 line with no newline in it refuses the transcript, silently" || bad "huge line: $(head -c 100 "$T/out")"
rm -f "$T/huge.jsonl"
#    round 3 (6): the getent answer is capped in size and in time, and the child is gone afterwards
fresh; mkdir -p "$T/open/lanes" "$T/gbin"; chmod 770 "$T/open/lanes"; ME=$(id -un); GID=$(id -g)
GQ=("${E[@]}" "PATH=$T/gbin:$T/bin:$PATH" "DREAMTEAM_LANE_REGISTRY=$T/open/lanes")
printf '#!/bin/bash\nprintf "%%s:x:%%s:\\n" "%s" "%s"; head -c 5000 /dev/zero | tr "\\0" "#"\n' "$ME" "$GID" > "$T/gbin/getent"; chmod +x "$T/gbin/getent"
"${GQ[@]}" bash "$REG" list > "$T/out" 2> "$T/err"; [ "$?" = 1 ] && grep -q "which is not this user's private group: refused" "$T/err" && ok "a getent answer over 4 KiB is not believed, even when it starts with the right line" || bad "oversized getent: $(cat "$T/err")"
printf '#!/bin/bash\nprintf "%%s:x:%%s:\\n" "%s" "%s"; echo $$ > "%s/getent.pid"; sleep 300 & echo $! > "%s/getent.child"; wait\n' "$ME" "$GID" "$T" "$T" > "$T/gbin/getent"
t0=$(date +%s); "${GQ[@]}" bash "$REG" list > "$T/out" 2> "$T/err"; rc=$?; t1=$(date +%s)
[ "$rc" = 1 ] && [ $((t1 - t0)) -le 5 ] && [ -s "$T/getent.pid" ] && ! kill -0 "$(cat "$T/getent.pid")" 2>/dev/null && ! kill -0 "$(cat "$T/getent.child")" 2>/dev/null \
  && ok "a getent that prints the right line and then hangs: refused after 3 s ($((t1 - t0)) s measured), and neither it nor the process it started is left running" || { bad "hanging getent: rc=$rc $((t1 - t0)) s $(cat "$T/err")"; kill "$(cat "$T/getent.pid" 2>/dev/null)" "$(cat "$T/getent.child" 2>/dev/null)" 2>/dev/null; }
python3 -I - "$ROOT/scripts/lib/trusted_path.py" <<'PY' && ok "the capped read by itself: a short answer comes back whole, exactly 4096 bytes pass, 4097 do not, a non-zero exit and a missing program are no answer" || bad "capped_output"
import importlib.util, sys
sp = importlib.util.spec_from_file_location("tp", sys.argv[1]); tp = importlib.util.module_from_spec(sp); sp.loader.exec_module(tp)
assert tp.capped_output(["/bin/sh", "-c", "printf ok"]) == b"ok"
assert tp.capped_output(["/bin/sh", "-c", "head -c 4096 /dev/zero"]) == b"\0" * 4096
assert tp.capped_output(["/bin/sh", "-c", "head -c 4097 /dev/zero"]) is None
assert tp.capped_output(["/bin/sh", "-c", "printf ok; exit 3"]) is None
assert tp.capped_output(["/nonexistent/getent"]) is None
PY
rm -rf "$T/open" "$T/gbin"

# 7. the CHECK line by itself
fresh; reg record up --cwd "$T/work/a" --sid "$SID1"; reg record down --cwd "$T/work/a" --sid "$SID2"; running up
reg check; L=$(cat "$T/checks/lane-liveness-hosta.line")
[ "$L" = "CHECK lane-liveness-hosta fail · 1 of 2 registered lanes running, 0 of 1 lanes scoped, not running: down · run scripts/lane-relaunch.sh, owner Sen" ] && [ "$(cat "$T/out")" = "$L" ] && ok "check: one of two running is fail, the missing lane named, three segments" || bad "check fail: $L"
reg forget down; printf 'junk\n' > "$T/lanes/odd.lane"; reg check; L=$(cat "$T/checks/lane-liveness-hosta.line")
[ "$L" = "CHECK lane-liveness-hosta warn · 1 of 1 registered lanes running, 0 of 1 lanes scoped, 1 records refused · look at the records in the lane registry, owner Sen" ] && ok "check: every lane running but a record refused is warn" || bad "check warn: $L"
rm -f "$T/lanes/odd.lane"; reg check; L=$(cat "$T/checks/lane-liveness-hosta.line"); [ "$L" = "CHECK lane-liveness-hosta ok · 1 of 1 registered lanes running, 0 of 1 lanes scoped · every 10 min, owner Sen" ] && ok "check: all running is ok" || bad "check ok: $L"
# 7b. scope drift: a running lane whose Claude sits in its own lane-<name>.scope is counted; the count never moves the status
printf '0::/user.slice/user-1000.slice/user@1000.service/app.slice/lane-up.scope\n' > "$T/proc/4301/cgroup"; reg check; L=$(cat "$T/checks/lane-liveness-hosta.line")
[ "$L" = "CHECK lane-liveness-hosta ok · 1 of 1 registered lanes running, 1 of 1 lanes scoped · every 10 min, owner Sen" ] && ok "check: a lane in its own lane-<name>.scope is counted scoped" || bad "scoped: $L"
printf '0::/user.slice/user-1000.slice/user@1000.service/app.slice/tmux-spawn-0b1c.scope\n' > "$T/proc/4301/cgroup"; reg check; L=$(cat "$T/checks/lane-liveness-hosta.line")
[ "$L" = "CHECK lane-liveness-hosta ok · 1 of 1 registered lanes running, 0 of 1 lanes scoped · every 10 min, owner Sen" ] && ok "check: tmux's anonymous scope is not scoped, and the status stays ok" || bad "anonymous scope: $L"
printf '0::/user.slice/user-1000.slice/user@1000.service/app.slice/lane-other.scope\n' > "$T/proc/4301/cgroup"; reg check; L=$(cat "$T/checks/lane-liveness-hosta.line")
[ "$L" = "CHECK lane-liveness-hosta ok · 1 of 1 registered lanes running, 0 of 1 lanes scoped · every 10 min, owner Sen" ] && ok "check: another lane's scope does not count for this one" || bad "other lane's scope: $L"
printf '0::/app.slice/lane-up.scope/sub\n1:name=x:/lane-up.scope\n' > "$T/proc/4301/cgroup"; reg check; L=$(cat "$T/checks/lane-liveness-hosta.line")
[ "$L" = "CHECK lane-liveness-hosta ok · 1 of 1 registered lanes running, 0 of 1 lanes scoped · every 10 min, owner Sen" ] && ok "check: only the last component of the v2 line counts (a child cgroup or a v1 line does not)" || bad "v2 last component: $L"
rm -f "$T/proc/4301/cgroup"

# 8. wiring: the hook entry, the units, the docs
python3 -I -c 'import json, sys
h = json.load(open(sys.argv[1]))["hooks"]["SessionStart"]
e = [x for g in h for x in g["hooks"] if "lane-registry.sh" in x["command"]]
g = [g["matcher"] for g in h for x in g["hooks"] if "lane-registry.sh" in x["command"]]
assert len(e) == 1 and e[0]["command"].endswith("lane-registry.sh\" record --hook") and 1 <= e[0]["timeout"] <= 30 and g == ["startup|resume"]' "$ROOT/hooks/hooks.json" \
  && ok "hooks.json runs the hook once, at startup and resume, with a timeout in seconds" || bad "hooks.json entry"
U="$ROOT/systemd"
! grep -qE '^(RequiresMountsFor|ConditionPathExists|After)=' "$U/dreamteam-lane-relaunch.service" && grep -qx 'WantedBy=default.target' "$U/dreamteam-lane-relaunch.service" && grep -qx 'Type=oneshot' "$U/dreamteam-lane-relaunch.service" \
  && [ "$(grep -c '^ExecStartPre=' "$U/dreamteam-lane-relaunch.service")" = 1 ] && [ "$(grep -c '^ExecStart=' "$U/dreamteam-lane-relaunch.service")" = 1 ] && grep -q 'enable-linger' "$U/dreamteam-lane-relaunch.service" \
  && ok "the boot unit: a oneshot of the user manager, no ordering on a mount it cannot see, one wait line and one run line, lingering named" || bad "relaunch unit"
#    the unit's own two command lines, run as systemd would run them ($$ is systemd's escape for $, %h the home dir),
#    with a stand-in `sleep` as the clock: the mount is "there" when the script file exists
unitcmd() { local l; l=$(sed -n "s/^$1=//p" "$U/dreamteam-lane-relaunch.service"); l=${l//\$\$/\$}; printf '%s' "${l//%h/$T/uh}"; }
mkdir -p "$T/sbin"; cat > "$T/sbin/sleep" <<EOS
#!/bin/bash
n=\$(( \$(cat "$T/sleeps" 2>/dev/null || echo 0) + 1 )); echo \$n > "$T/sleeps"; echo "\$*" >> "$T/sleep.args"
[ "\$n" != "\$(cat "$T/appear-at" 2>/dev/null)" ] || { mkdir -p "$T/uh/Projects/dreamteam/scripts"; printf 'echo ran > "%s/ran"\n' "$T" > "$T/uh/Projects/dreamteam/scripts/lane-relaunch.sh"; }
EOS
chmod +x "$T/sbin/sleep"
world() { rm -rf "$T/uh" "$T/sleeps" "$T/sleep.args" "$T/ran" "$T/appear-at"; mkdir -p "$T/uh"; }
pre() { PATH="$T/sbin:$PATH" bash -c "$(unitcmd ExecStartPre)" > "$T/out" 2>&1; }
run() { PATH="$T/sbin:$PATH" bash -c "$(unitcmd ExecStart)" > "$T/out2" 2>&1; }
world; echo 3 > "$T/appear-at"; pre; r1=$?; run; r2=$?
[ "$r1$r2" = 00 ] && [ "$(cat "$T/sleeps")" = 3 ] && [ ! -s "$T/out" ] && [ "$(cat "$T/ran" 2>/dev/null)" = ran ] && [ "$(sort -u "$T/sleep.args")" = 1 ] && ok "the mount comes late (after 3 s): the unit waits one second at a time, says nothing, then runs the script" || bad "late mount: $r1$r2 sleeps=$(cat "$T/sleeps" 2>&1) $(cat "$T/out" "$T/out2")"
world; pre; r1=$?; run; r2=$?
[ "$r1$r2" = 00 ] && [ "$(cat "$T/sleeps")" = 120 ] && [ "$(wc -l < "$T/out")" = 1 ] && grep -q "is not there after 120 s: nothing relaunched" "$T/out" && [ ! -e "$T/ran" ] && [ ! -s "$T/out2" ] \
  && ok "the mount never comes: 120 waits, ONE line for the journal, both steps exit 0 (not a failed unit) and nothing is run" || bad "absent mount: $r1$r2 sleeps=$(cat "$T/sleeps" 2>&1) $(cat "$T/out")"
world; echo 0 > "$T/appear-at"; mkdir -p "$T/uh/Projects/dreamteam/scripts"; printf 'echo ran > "%s/ran"; exit 7\n' "$T" > "$T/uh/Projects/dreamteam/scripts/lane-relaunch.sh"; pre; r1=$?; run; r2=$?
[ "$r1$r2" = 07 ] && [ ! -e "$T/sleeps" ] && [ -e "$T/ran" ] && ok "the script is there at once: no wait, and the unit's result is the script's own exit code" || bad "mount present: $r1$r2"
grep -q 'scripts/lane-registry.sh check$' "$U/dreamteam-lane-liveness.service" && grep -qx 'OnUnitActiveSec=10min' "$U/dreamteam-lane-liveness.timer" && grep -qx 'WantedBy=timers.target' "$U/dreamteam-lane-liveness.timer" && ok "the liveness pair: the check every 10 min" || bad "liveness units"
if command -v systemd-analyze >/dev/null 2>&1; then
  V="$T/verify"; mkdir -p "$V"; cp "$U/dreamteam-lane-relaunch.service" "$V/"       # verified exactly as shipped: both command lines run /usr/bin/bash
  for u in dreamteam-lane-liveness.service dreamteam-lane-liveness.timer; do sed 's|^ExecStart=.*|ExecStart=/bin/true|; /^ConditionPathExists=/d' "$U/$u" > "$V/$u"; done
  cmp -s "$U/dreamteam-lane-relaunch.service" "$V/dreamteam-lane-relaunch.service" && grep -q '^ExecStartPre=' "$V/dreamteam-lane-relaunch.service" || bad "the verified boot unit is not the shipped one"
  out=$(systemd-analyze --user verify "$V"/dreamteam-lane-relaunch.service "$V"/dreamteam-lane-liveness.timer 2>&1); [ "$?" = 0 ] && ok "the units pass systemd-analyze verify" || bad "verify: $out"
  printf '[Unit]\nDescription=x\n[Timer]\nOnCalendar=not a time\n' > "$V/dreamteam-lane-liveness.timer"; systemd-analyze --user verify "$V/dreamteam-lane-liveness.timer" >/dev/null 2>&1 && bad "the verifier accepts a broken unit: the check above proves nothing" || ok "control: a broken unit is refused by the verifier"
else ok "systemd-analyze not on this host: unit verification skipped (the key checks above still ran)"; ok "(no verifier control)"; fi
grep -q '| lane-liveness |' "$ROOT/docs/CHECKS.md" && grep -q 'lane-relaunch.sh' "$ROOT/docs/CHECKS.md" && grep -q 'lane-registry.sh' "$ROOT/docs/CHECKS.md" && ok "docs/CHECKS.md has the lane-liveness row and names both scripts" || bad "docs/CHECKS.md row"

# 9. EVERY LANE ON OPUS (JP 2026-12-27 18:30, a hard rule; Flow b6616c9d) and NO LANE ON ubox0 (JP 18:36). lane-launch.sh
#    and lane-relaunch.sh start nothing when the lane's model is not a claude-opus-* id (none = the fleet default, which
#    is Opus), and nothing on ubox0 without a dated reason. Refused = no session, no record written, exit 1, ONE line on
#    stderr that names the rule.
RULE='every lane runs on Opus'; HRULE='ubox0 carries no lane'
one_err() { [ "$(wc -l < "$T/err")" = 1 ] && grep -qF -- "$1" "$T/err"; }
for m in claude-sonnet-5-5 claude-haiku-5-5 claude-fable-5-2 claude-mythos-5-1 opus 'opus[1m]' sonnet claude-opus claude-opus- Claude-Opus-5-5 xclaude-opus-5-5 'claude-sonnet-5-5[1m]'; do
  fresh; lau money --cwd "$T/work/a" --sid "$SID1" --model "$m" --brief hi; rc=$?
  [ "$rc" = 1 ] && [ ! -s "$T/out" ] && one_err "$RULE" && grep -qF -- "$m" "$T/err" && [ "$(calls '^new-session')" = 0 ] && [ -z "$(lsl "$T/lanes" 2>/dev/null)" ] \
    && ok "lane-launch --model $m: refused, exit 1, one line naming the rule, nothing started or recorded" || bad "lane-launch --model $m: rc=$rc [$(cat "$T/err")] starts=$(calls '^new-session')"
done
for m in claude-opus-5-5 claude-opus-5-6 'claude-opus-5-5[1m]' ''; do
  fresh; printf 'money:0.0' > "$T/st/display"
  if [ -n "$m" ]; then lau money --cwd "$T/work/a" --sid "$SID1" --model "$m"; else lau money --cwd "$T/work/a" --sid "$SID1"; fi; rc=$?
  [ "$rc" = 0 ] && [ "$(calls '^new-session')" = 1 ] && grep -qxF "model=$m" "$T/lanes/money.lane" \
    && ok "lane-launch with ${m:-no model (the fleet default)}: started, and the record holds that model" || bad "lane-launch ${m:-no model}: rc=$rc $(cat "$T/err") $(cat "$T/lanes/money.lane" 2>&1)"
done
fresh; reg record money --cwd "$T/work/a" --sid "$SID1" --model claude-opus-5-5; before=$(cat "$T/lanes/money.lane"); lau money --cwd "$T/work/b" --model claude-sonnet-5-5
[ "$?" = 1 ] && [ "$(cat "$T/lanes/money.lane")" = "$before" ] && ok "a refused launch leaves an older record byte for byte as it was" || bad "refused launch touched the record: $(cat "$T/lanes/money.lane")"
#    no model named: the fleet default is passed as an explicit --model (review r1 on PR 827, B1). Left out, whatever else names
#    a model decides: ANTHROPIC_MODEL from the env file launch() sources, or the lane's settings sidecar. The command the
#    launch gave tmux is RUN here, with a stand-in claude that picks as the real one does (measured on 2.1.358 against a
#    local stub API: --model, else ANTHROPIC_MODEL from the environment or the settings' env, else the settings' model).
mkdir -p "$T/cbin"
cat > "$T/cbin/claude" <<'EOC'
#!/usr/bin/env bash
m=""; s=""
while [ "$#" -gt 0 ]; do case "$1" in --model) m=$2; shift ;; --settings) s=$2; shift ;; esac; shift; done
[ -n "$m" ] || m=${ANTHROPIC_MODEL:-}
[ -n "$m" ] || [ -z "$s" ] || m=$(python3 -I -c 'import json, sys; d = json.load(open(sys.argv[1])); print(d.get("env", {}).get("ANTHROPIC_MODEL") or d.get("model") or "")' "$s")
echo "model=${m:-the user settings}"
EOC
chmod +x "$T/cbin/claude"
runs_on() { env -i "HOME=$T/home" PATH=/usr/bin:/bin bash -c "$(cut -f2- "$T/st/log" | grep '^new-session' | sed 's/^.* bash -lc /bash -lc /')" 2>&1; }
[[ "$DEFM" == claude-opus-* ]] && ok "the fleet default is read from lane-launch-lib.sh and is Opus ($DEFM)" || bad "no fleet default: [$DEFM]"
for src in env-file sidecar-model sidecar-env; do for how in launch relaunch; do for m in "" claude-opus-5-6; do
  fresh; printf 'money:0.0' > "$T/st/display"; mkdir -p "$T/lanes"; chmod 700 "$T/lanes"; printf 'PATH=%s:$PATH\n' "$T/cbin" > "$T/cenv.sh"
  case "$src" in
    env-file)      echo 'export ANTHROPIC_MODEL=claude-sonnet-5-5' >> "$T/cenv.sh" ;;
    sidecar-model) printf '{"model":"claude-sonnet-5-5"}\n' > "$T/lanes/money.settings" ;;
    sidecar-env)   printf '{"env":{"ANTHROPIC_MODEL":"claude-sonnet-5-5"}}\n' > "$T/lanes/money.settings" ;;
  esac
  if [ "$how" = launch ]; then "${E[@]}" "LEAD_LAUNCH_ENV=$T/cenv.sh" bash "$LAU" money --cwd "$T/work/a" --sid "$SID1" ${m:+--model "$m"} > "$T/out" 2> "$T/err"; rc=$?
  else reg record money --cwd "$T/work/a" --sid "$SID1" --model "$m"; "${E[@]}" "LEAD_LAUNCH_ENV=$T/cenv.sh" bash "$REL" > "$T/out" 2> "$T/err"; rc=$?; fi
  got=$(runs_on)
  [ "$rc" = 0 ] && [ "$got" = "model=${m:-$DEFM}" ] && ok "$how with ${m:-no model} and Sonnet named by the $src: the lane runs ${m:-$DEFM}" || bad "$how, ${m:-no model}, $src: rc=$rc runs [$got] $(cat "$T/err")"
done; done; done
#    the relaunch: the model comes from the record
fresh; reg record money --cwd "$T/work/a" --sid "$SID1" --model claude-sonnet-5-5; reg record next --cwd "$T/work/a" --sid "$SID5" --model claude-opus-5-5; reg record plain --cwd "$T/work/b" --sid "$SID6"
rel; rc=$?
[ "$rc" = 1 ] && grep -F "lane money: not started" "$T/err" | grep -F "$RULE" | grep -qF claude-sonnet-5-5 && [ "$(grep -c "$RULE" "$T/err")" = 1 ] && [ "$(calls '^new-session.* -s money')" = 0 ] \
  && ok "relaunch: a record on claude-sonnet-5-5 is not started, exit 1, one stderr line naming the lane, the model and the rule" || bad "relaunch sonnet: rc=$rc out=[$(cat "$T/out")] err=[$(cat "$T/err")]"
[ "$(calls '^new-session.* -s next')" = 1 ] && [ "$(calls '^new-session.* -s plain')" = 1 ] && ok "…and the other lanes (Opus, and no model) still come back in the same run" || bad "others: $(cat "$T/out")"
grep -q "lane money: not started.*$RULE" "$T/rlog/relaunch.log" && ok "…and the refusal is in the run log" || bad "run log lacks the refusal"
rel --dry-run --as-if-down --only money; rc=$?; [ "$rc" = 1 ] && grep -q "$RULE" "$T/err" && ! grep -q 'would relaunch' "$T/out" && ok "a dry run says the refusal a boot would give" || bad "dry: rc=$rc [$(cat "$T/out")] [$(cat "$T/err")]"
fresh; reg record money --cwd "$T/work/a" --sid "$SID1" --model claude-sonnet-5-5; running money; rel; [ "$(cat "$T/out")" = "lane money: already running" ] && [ "$(calls '^send-keys')" = 0 ] && [ "$(calls '^kill')" = 0 ] \
  && ok "a running lane is left alone whatever its record says (CHECK lane-model reports it)" || bad "running sonnet: $(cat "$T/out") $(cat "$T/err")"
#    the host
onhost() { local h=$1; shift; "${E[@]}" "DREAMTEAM_CHECK_HOST=$h" bash "$@" > "$T/out" 2> "$T/err"; }
TODAY=$(date +%F); TOMORROW=$(date -d "$TODAY +1 day" +%F); STALE=$(date -d "$TODAY -8 days" +%F); WEEK=$(date -d "$TODAY -7 days" +%F)
for h in ubox0 UBOX0 ubox0.lan; do
  fresh; onhost $h "$LAU" money --cwd "$T/work/a" --sid "$SID1"; rc=$?
  [ "$rc" = 1 ] && one_err "$HRULE" && [ "$(calls '^new-session')" = 0 ] && [ -z "$(lsl "$T/lanes" 2>/dev/null)" ] && ok "lane-launch on $h: refused, exit 1, one line naming the rule, nothing started or recorded" || bad "launch on $h: rc=$rc [$(cat "$T/err")]"
done
for r in 'because' "$TODAY" "$TODAY:" "$TODAY:   " "$TOMORROW: next day" '2026-02-30: no such day' '12-27: short' "$TODAY why" "x $TODAY: why" '2001-01-01: long ago' "$STALE: eight days old" "$TODAY: ." "$TODAY: 12 -- ab"; do
  fresh; onhost ubox0 "$LAU" money --cwd "$T/work/a" --sid "$SID1" --host-reason "$r"; rc=$?
  [ "$rc" = 1 ] && one_err "$HRULE" && [ "$(calls '^new-session')" = 0 ] && ok "ubox0 with the reason '$r': not a dated reason, refused" || bad "reason '$r': rc=$rc [$(cat "$T/err")]"
done
fresh; onhost ubox0 "$LAU" money --cwd "$T/work/a" --sid "$SID1" --host-reason "$TODAY: the other hosts are down"; rc=$?
[ "$rc" = 0 ] && [ "$(calls '^new-session')" = 1 ] && grep -qF "$TODAY: the other hosts are down" "$T/err" && ok "ubox0 with a dated reason: started, and the reason is said" || bad "dated reason: rc=$rc [$(cat "$T/err")]"
#    a day that does not exist, inside the 7 days: only where a month has just ended, so "today" is 2026-03-02 here
mkdir -p "$T/dbin"; printf '#!/bin/bash\n[ "$*" = +%%F ] && { echo 2026-03-02; exit 0; }\nexec %s "$@"\n' "$(command -v date)" > "$T/dbin/date"; chmod +x "$T/dbin/date"
for r in 2026-02-30 2026-02-28; do
  fresh; "${E[@]}" DREAMTEAM_CHECK_HOST=ubox0 "PATH=$T/dbin:$T/bin:$PATH" bash "$LAU" money --cwd "$T/work/a" --sid "$SID1" --host-reason "$r: the other hosts are down" > "$T/out" 2> "$T/err"; rc=$?
  case "$r:$rc" in
    2026-02-30:1) one_err "$HRULE" && [ "$(calls '^new-session')" = 0 ] && ok "on 2026-03-02 the reason date 2026-02-30 is refused: no such day" || bad "02-30: [$(cat "$T/err")]" ;;
    2026-02-28:0) ok "…and 2026-02-28 is accepted (control)" ;;
    *) bad "on 2026-03-02, reason date $r: rc=$rc [$(cat "$T/err")]" ;;
  esac
done
fresh; onhost ubox0.lan "$LAU" money --cwd "$T/work/a" --sid "$SID1" --host-reason "$WEEK: the other hosts are down"; rc=$?
[ "$rc" = 0 ] && [ "$(calls '^new-session')" = 1 ] && grep -qF "$WEEK: the other hosts are down" "$T/err" && ok "a reason seven days old still counts, and under the host's full name it is said too" || bad "week-old reason: rc=$rc [$(cat "$T/err")]"
fresh; onhost ubox0 "$LAU" money --cwd "$T/work/a" --sid "$SID1" --model claude-sonnet-5-5 --host-reason "$TODAY: why"; [ "$?" = 1 ] && one_err "$RULE" && ok "a host reason never buys another model" || bad "reason and sonnet: $(cat "$T/err")"
for h in familiar serialhub gpu0 katana ubox01 xubox0; do
  fresh; onhost $h "$LAU" money --cwd "$T/work/a" --sid "$SID1"; [ "$?" = 0 ] && [ "$(calls '^new-session')" = 1 ] && ok "lane-launch on $h: no reason needed" || bad "launch on $h: $(cat "$T/err")"
done
fresh; onhost ubox0 "$REG" record money --cwd "$T/work/a" --sid "$SID1"; onhost ubox0 "$REL"; rc=$?
[ "$rc" = 1 ] && [ "$(grep -c "$HRULE" "$T/err")" = 1 ] && [ "$(calls '^new-session')" = 0 ] && ok "relaunch on ubox0: the lane is not started, exit 1, one stderr line naming the rule" || bad "relaunch on ubox0: rc=$rc [$(cat "$T/out")] [$(cat "$T/err")]"
onhost ubox0 "$REL" --host-reason "$TODAY: the other hosts are down"; rc=$?; [ "$rc" = 0 ] && [ "$(calls '^new-session')" = 1 ] && grep -qF "$TODAY: the other hosts are down" "$T/rlog/relaunch.log" && ok "relaunch on ubox0 with a dated reason: started, the reason in the run log" || bad "relaunch reason: rc=$rc [$(cat "$T/out")] [$(cat "$T/err")]"
fresh; onhost ubox0 "$REL"; [ "$?" = 0 ] && ok "relaunch on ubox0 with no lane registered there: nothing to refuse, exit 0" || bad "empty ubox0: $(cat "$T/err")"
rel --session-keys --host-reason "$TODAY: x"; [ "$?" = 22 ] && ok "--host-reason does not go with --session-keys (it starts nothing)" || bad "keys and reason"
#    after a relaunch the model check runs for this host, into the run log and stderr; it never changes the exit code
fresh; : > "$T/rlog/relaunch.log"; reg record money --cwd "$T/work/a" --sid "$SID1" --model claude-opus-5-5; rel; rc=$?
[ "$rc" = 0 ] && grep -q 'lane-model' "$T/rlog/relaunch.log" && grep -q 'lane-model' "$T/err" && ! grep -q 'lane-model' "$T/out" && [ ! -e "$T/checks/lane-model-hosta.line" ] && ok "a run that relaunched a lane ends with the lane-model result of this host (run log and stderr, no CHECK line)" || bad "check after relaunch: rc=$rc [$(cat "$T/err")]"
: > "$T/rlog/relaunch.log"; rel; ! grep -q 'lane-model' "$T/rlog/relaunch.log" && ok "a run that relaunched nothing does not run it" || bad "check ran for nothing"
grep -q '^## Lane hosts' "$ROOT/docs/MODEL-POLICY.md" && ! sed -n '/^## Per-lane assignment/,/^## /p' "$ROOT/docs/MODEL-POLICY.md" | grep -v '^| subagents' | grep -qE '^\|.*\| (Sonnet|Haiku|Fable)' \
  && ok "MODEL-POLICY: a Lane hosts section, and no lane row on Sonnet, Haiku or Fable" || bad "MODEL-POLICY text"

# 12. a lane whose tmux session is not its name (Flow deeae0d0, R12): lane `squire` runs in tmux session `ember`.
#     The record carries session=<tmux session> only when it differs from the name, so a record of an ordinary lane is
#     written exactly as before, and a reader that predates the field still reads every record but such a lane's.
fresh; reg record squire --cwd "$T/work/a" --sid "$SID1" --session ember; rc=$?
[ "$rc" = 0 ] && grep -qx 'session=ember' "$T/lanes/squire.lane" && ok "R12 record --session: the record carries session=ember" || bad "R12 record --session: rc=$rc [$(cat "$T/err")] [$(cat "$T/lanes/squire.lane" 2>/dev/null)]"
reg session squire; [ "$?" = 0 ] && [ "$(cat "$T/out")" = ember ] && ok "R12 session <name>: prints the lane's tmux session" || bad "R12 session verb: [$(cat "$T/out")] [$(cat "$T/err")]"
reg record money --cwd "$T/work/a" --sid "$SID2"; ! grep -q '^session=' "$T/lanes/money.lane" && reg session money && [ "$(cat "$T/out")" = money ] \
  && ok "R12 a lane recorded without --session: no session line written, and its session is its name" || bad "R12 default session: [$(cat "$T/lanes/money.lane")] [$(cat "$T/out")]"
reg record squire --session squire; ! grep -q '^session=' "$T/lanes/squire.lane" && ok "R12 --session equal to the name: the line is dropped (the default)" || bad "R12 same-name session: $(cat "$T/lanes/squire.lane")"
reg record squire --session ember; reg record squire --session ""; ! grep -q '^session=' "$T/lanes/squire.lane" && ok "R12 --session \"\" clears it" || bad "R12 clear: $(cat "$T/lanes/squire.lane")"
reg record squire --session ember
#    one session, one lane: names and sessions are one namespace on a host
reg record other --cwd "$T/work/a" --session ember; [ "$?" != 0 ] && [ ! -e "$T/lanes/other.lane" ] && ok "R12 a second lane may not claim a session another lane runs in" || bad "R12 session taken twice: $(cat "$T/err")"
reg record ember --cwd "$T/work/a"; [ "$?" != 0 ] && [ ! -e "$T/lanes/ember.lane" ] && ok "R12 a lane may not be NAMED for a session another lane runs in" || bad "R12 name = another's session: $(cat "$T/err")"
reg record squire --session money; [ "$?" != 0 ] && grep -qx 'session=ember' "$T/lanes/squire.lane" && ok "R12 a session named for another lane is refused, the record unchanged" || bad "R12 session = another's name: $(cat "$T/lanes/squire.lane")"
for s in spire 'a b' '-x' ''; do
  [ -n "$s" ] || continue
  reg record squire --session "$s"; [ "$?" = 22 ] || { bad "R12 --session '$s' not refused with 22"; continue; }
done; grep -qx 'session=ember' "$T/lanes/squire.lane" && ok "R12 --session: the lead and a name that is not plain are refused (22), the record unchanged" || bad "R12 bad sessions changed the record"
cp "$T/lanes/squire.lane" "$T/sq.keep"
sed -i 's/^session=ember$/session=spire/' "$T/lanes/squire.lane"; reg get squire; [ "$?" != 0 ] && ok "R12 a record whose session is the lead is refused by every reader" || bad "R12 session=spire read"
sed -i 's/^session=spire$/session=a b/' "$T/lanes/squire.lane"; reg get squire; [ "$?" != 0 ] && ok "R12 a record whose session is not plain is refused" || bad "R12 session=a b read"
cp "$T/sq.keep" "$T/lanes/squire.lane"; chmod 600 "$T/lanes/squire.lane"
#    alive: by the record's session, never by the name alone
rm -rf "$T/proc"; : > "$T/st/ps"; running ember; reg alive squire; [ "$?" = 0 ] && ok "R12 alive: a Claude in tmux session ember is lane squire, whose record names that session" || bad "R12 alive via session: $(cat "$T/err")"
reg record squire --session ""; reg alive squire; [ "$?" = 1 ] && ok "R12 alive control: without the session field, a Claude in ember is not squire" || bad "R12 alive control"
reg record squire --session ember; reg check; grep -q 'not running: money' "$T/checks/lane-liveness-hosta.line" && ! grep -q 'squire' "$T/checks/lane-liveness-hosta.line" \
  && ok "R12 CHECK lane-liveness: squire counts as running through its session; only money is named down" || bad "R12 check: $(cat "$T/checks/lane-liveness-hosta.line" 2>/dev/null)"
#    the SessionStart hook in session ember refreshes lane squire's record, never writes an ember record
fresh; reg record squire --cwd "$T/work/b" --sid "$SID1" --session ember
hook ember:0.0 "{\"session_id\":\"$SID5\",\"model\":\"claude-opus-x\",\"cwd\":\"$T/work/a\",\"source\":\"resume\"}"
[ "$(cat "$T/rc")" = 0 ] && grep -qx "sid=$SID5" "$T/lanes/squire.lane" && grep -qx "pane=ember:0.0" "$T/lanes/squire.lane" && grep -qx 'session=ember' "$T/lanes/squire.lane" && [ ! -e "$T/lanes/ember.lane" ] \
  && ok "R12 hook in tmux session ember: lane squire's record gets the session id and pane; no ember record appears" || bad "R12 hook: [$(cat "$T/lanes/squire.lane")] [$(ls "$T/lanes")] [$(cat "$T/hook.log" 2>/dev/null)]"
#    #856 r1 R1: a Claude in a tmux session NAMED squire is not lane squire when squire's record names session ember: the record is
#    left as it was (it took that session's pane and id, and the next relaunch would start ember resuming a stranger's session)
fresh; reg record squire --cwd "$T/work/b" --sid "$SID1" --session ember; before=$(sha256sum < "$T/lanes/squire.lane")
hook squire:0.0 "{\"session_id\":\"$SID5\",\"model\":\"claude-opus-x\",\"cwd\":\"$T/work/a\",\"source\":\"resume\"}"
[ "$(cat "$T/rc")" = 0 ] && [ "$(sha256sum < "$T/lanes/squire.lane")" = "$before" ] && grep -qx "sid=$SID1" "$T/lanes/squire.lane" && ! grep -q '^pane=squire:' "$T/lanes/squire.lane" \
  && grep -q 'record names tmux session ember' "$T/hook.log" 2>/dev/null \
  && ok "R12 hook in a tmux session named squire, record session=ember: nothing written, the refusal logged" || bad "R12 hook in session squire took a record of session ember: [$(cat "$T/lanes/squire.lane")] [$(cat "$T/hook.log" 2>/dev/null)]"
#    relaunch and launch start the lane IN its session, and its mail goes out under its name
grep -qx squire "$T/raven.known" || echo squire >> "$T/raven.known"      # squire is a raven agent, as it is on the fleet
fresh; reg record squire --cwd "$T/work/a" --sid "$SID1" --session ember --model claude-opus-5-5; rel; rc=$?
[ "$rc" = 0 ] && [ "$(calls '^new-session.* -s ember ')" = 1 ] && [ "$(calls '^new-session.* -s squire ')" = 0 ] && grep -q 'AGENT_MAIL_FROM=squire' "$T/st/log" \
  && ok "R12 relaunch: lane squire is started in tmux session ember, AGENT_MAIL_FROM=squire" || bad "R12 relaunch: rc=$rc [$(cut -f2- "$T/st/log" | grep new-session)] [$(cat "$T/err")]"
rel; [ "$(calls '^new-session')" = 1 ] && grep -q 'lane squire: already running' "$T/out" && ok "R12 relaunch again: already running in ember, nothing started" || bad "R12 relaunch twice: [$(cat "$T/out")]"
fresh; printf 'ember:0.0' > "$T/st/display"; lau squire --cwd "$T/work/a" --sid "$SID1" --session ember; rc=$?
[ "$rc" = 0 ] && [ "$(calls '^new-session.* -s ember ')" = 1 ] && grep -qx 'session=ember' "$T/lanes/squire.lane" && grep -qx 'pane=ember:0.0' "$T/lanes/squire.lane" \
  && ok "R12 lane-launch --session ember: started in ember, recorded with its session and pane" || bad "R12 launch: rc=$rc [$(cat "$T/err")] [$(cat "$T/lanes/squire.lane" 2>/dev/null)]"
fresh; running ember; lau squire --cwd "$T/work/a" --sid "$SID1" --session ember; [ "$?" = 1 ] && [ "$(calls '^new-session')" = 0 ] && [ ! -e "$T/lanes/squire.lane" ] \
  && ok "R12 lane-launch --session ember while a session ember exists: refused, nothing started, nothing recorded" || bad "R12 launch over a live session: [$(cat "$T/err")]"

echo "lane-registry: $PASS passed, $FAIL failed"; [ "$FAIL" -eq 0 ]
