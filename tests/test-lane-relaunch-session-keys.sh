#!/usr/bin/env bash
# lane-relaunch.sh --session-keys: put the env file's PLACEHOLDER ANTHROPIC_API_KEY into the tmux SESSION env of every
# registered lane of this host that is RUNNING (a Claude process under its session), through the launch's own helper
# (lane_session_key: the same allowlist, the same notes). Why (friction row 2026-12-25 20:0x): a pane teammate inherits
# the session env, and a lane whose session was made before lane_session_key existed, or before the host's allowlist
# did, has no key there: its named teammates start "Not logged in" while the pool is fine. Nothing put the key into a
# live session; launch() only writes it at new-session time.
# What it touches: ONE set-environment per running lane, then a presence read-back (the value is never printed). It never
# starts, types into or ends a session; a session without Claude in it is left alone (it may be a person's shell); a
# parked lane, a lane that is down and another host's lane get nothing. --dry-run says what it would do and writes
# nothing; --only <name> narrows it; --as-if-down does not go with it.
# Hermetic: the registry, parked file, projects dir, run log and env file are in a temp dir; tmux and ps are stubs on
# PATH and /proc is a fake tree (DREAMTEAM_LANE_PROC_ROOT). Every value here is an obviously fake string.
# The last line is "lane-relaunch-session-keys: N passed, M failed"; exit 1 on any FAIL.
set -uo pipefail
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
REG="$ROOT/scripts/lane-registry.sh"; REL="${LANE_RELAUNCH_SH:-$ROOT/scripts/lane-relaunch.sh}"   # LANE_RELAUNCH_SH: the perturb runner's copy
T=$(mktemp -d "${XDG_RUNTIME_DIR:-$HOME/.cache}/lrsk.XXXXXX") || exit 2
trap 'rm -rf -- "${T:?}"' EXIT
umask 077
P=0; F=0
ok()  { P=$((P + 1)); echo "PASS: $1"; }
bad() { F=$((F + 1)); echo "FAIL: $1"; }

PH="placeholder-for-a-no-login-host"        # a placeholder: not a credential
REALISH="sk-ant-FAKE-test-only-not-a-key"     # shaped like a real credential (fake), never on the allowlist
mkdir -p "$T/bin" "$T/home"
cat > "$T/bin/tmux" <<'EOS'
#!/usr/bin/env bash
# stub tmux: a session is a file $ST/sess/<name> holding its pane pid; its session env is $ST/env/<name> (NAME=VALUE
# lines). set-environment fails when $ST/setenv.fail exists. Every call is logged, argv joined by |.
ST="$TMUX_STUB"; mkdir -p "$ST/sess" "$ST/env"
(IFS='|'; echo "$*") >> "$ST/log"
tgt() { local a; for a in "$@"; do case "$a" in =*) printf '%s' "${a#=}"; return;; esac; done; }
case "$1" in
  has-session) [ -e "$ST/sess/$(tgt "$@")" ] ;;
  list-panes)  n=$(tgt "$@"); [ -e "$ST/sess/$n" ] && cat "$ST/sess/$n" ;;
  set-environment) [ ! -e "$ST/setenv.fail" ] || exit 1
               n=$(tgt "$@"); [ -e "$ST/sess/$n" ] || exit 1
               shift; while [ "$#" -gt 0 ]; do case "$1" in -t) shift 2;; -*) shift;; *) break;; esac; done
               { grep -v "^$1=" "$ST/env/$n" 2>/dev/null; printf '%s=%s\n' "$1" "$2"; } > "$ST/env/$n.new"; mv "$ST/env/$n.new" "$ST/env/$n" ;;
  show-environment) n=$(tgt "$@"); [ -e "$ST/sess/$n" ] || exit 1
               v=${*: -1}; if [ "$v" = "=$n" ] || [ "$v" = show-environment ]; then cat "$ST/env/$n" 2>/dev/null; exit 0; fi
               grep "^$v=" "$ST/env/$n" 2>/dev/null || { echo "unknown variable: $v" >&2; exit 1; } ;;
  *) exit 1 ;;
esac
EOS
cat > "$T/bin/ps" <<'EOP'
#!/usr/bin/env bash
cat "$TMUX_STUB/ps" 2>/dev/null; exit 0
EOP
chmod +x "$T/bin/tmux" "$T/bin/ps"
printf '%s' "$PH" | sha256sum | cut -d' ' -f1 > "$T/ph.sha256"; chmod 600 "$T/ph.sha256"
CC=/opt/u/.local/share/claude/versions/2.1.345
exe() { local p=$1 t=$2; shift 2; mkdir -p "$T/proc/$p"; ln -sfn -- "$t" "$T/proc/$p/exe"; [ "$#" = 0 ] || printf '%s\0' "$@" > "$T/proc/$p/cmdline"; }
# running <name> <pane pid>: a session with Claude Code under its pane · shell <name> <pane pid>: a session with a shell only
running() { echo "$2" > "$T/st/sess/$1"; printf '%s 1 bash\n%s %s 2.1.345\n' "$2" "$(($2 + 1))" "$2" >> "$T/st/ps"; exe "$(($2 + 1))" "$CC" 2.1.345 --resume x; }
shell()   { echo "$2" > "$T/st/sess/$1"; printf '%s 1 bash\n' "$2" >> "$T/st/ps"; exe "$2" /usr/bin/bash; }
E=(env -u TMUX -u TMUX_PANE -u DREAMTEAM_TMUX_SOCKET -u DREAMTEAM_LEAD_SESSION -u LANE_REGISTRY_INNER -u CLAUDE_CODE_ENTRYPOINT
   -u DREAMTEAM_LANE_HOOK_SELF -u ANTHROPIC_API_KEY "PATH=$T/bin:$PATH" "TMUX_STUB=$T/st" "DREAMTEAM_LANE_REGISTRY=$T/lanes"
   "DREAMTEAM_PARKED_LANES=$T/parked" "DREAMTEAM_CLAUDE_PROJECTS=$T/projects" "DREAMTEAM_CHECK_HOST=hosta"
   "DREAMTEAM_CHECKS_DIR=$T/checks" "DREAMTEAM_CONFIG=$T/cfg.json" "DREAMTEAM_LANE_PROC_ROOT=$T/proc" "LEAD_LAUNCH_ENV=$T/env.sh"
   "LANE_PLACEHOLDER_LIST=$T/ph.sha256" "LANE_RELAUNCH_SCOPE=off" "LANE_RELAUNCH_LOG=$T/relaunch.log" "HOME=$T/home"
   "DREAMTEAM_LANE_REGISTRY_LOG=$T/hook.log")
reg() { "${E[@]}" bash "$REG" "$@" > "$T/out" 2> "$T/err"; }
rel() { "${E[@]}" timeout --kill-after=5 60 bash "$REL" "$@" > "$T/out" 2> "$T/err"; }
fresh() {   # up1, up2 running; napper running but parked; shelly a shell-only session; gone down (no session)
  rm -rf "$T/st" "$T/lanes" "$T/projects" "$T/checks" "$T/proc" "$T/parked" "$T/relaunch.log"
  mkdir -p "$T/st/sess" "$T/st/env" "$T/projects" "$T/checks" "$T/proc" "$T/work"; : > "$T/st/ps"; : > "$T/parked"; echo '{}' > "$T/cfg.json"
  printf 'export ANTHROPIC_API_KEY=%s\n' "$PH" > "$T/env.sh"
  local n; for n in up1 up2 napper shelly gone; do reg record "$n" --cwd "$T/work" || bad "setup: record $n ($(cat "$T/err"))"; done
  reg record napper --cwd "$T/work" --parked yes || bad "setup: park napper ($(cat "$T/err"))"
  running up1 4100; running up2 4200; running napper 4300; shell shelly 4400
  : > "$T/st/log"
}
setenvs() { grep -c '^set-environment' "$T/st/log" || true; }
keyed() { grep -qx "ANTHROPIC_API_KEY=$PH" "$T/st/env/$1" 2>/dev/null; }
no_value() { ! grep -qF -- "$PH" "$T/out" "$T/err" "$T/relaunch.log" && ! grep -qF -- FAKE "$T/out" "$T/err" "$T/relaunch.log"; }

bash -n "$REL" && ok "bash -n lane-relaunch.sh" || bad "bash -n"

# 1. the backfill: each running lane gets the key once; nothing else is touched or started
fresh; rel --session-keys; rc=$?
if [ "$rc" = 0 ] && keyed up1 && keyed up2 && [ "$(setenvs)" = 2 ] && ! keyed napper && ! keyed shelly \
   && grep -qx 'lane up1: session key set' "$T/out" && grep -qx 'lane up2: session key set' "$T/out" \
   && grep -qx 'lane napper: parked' "$T/out" && grep -qx 'lane shelly: session exists, no Claude in it: left alone' "$T/out" \
   && grep -qx 'lane gone: not running: nothing to set' "$T/out" \
   && ! grep -qE '^(new-session|send-keys|kill-session|kill-server)' "$T/st/log" && no_value; then
  ok "running lanes get the key once each; parked, shell-only and down lanes get nothing; nothing started; no value shown"
else bad "backfill: rc=$rc setenvs=$(setenvs) out [$(tr '\n' ';' < "$T/out")] err [$(cat "$T/err")]"; fi
grep -q 'session key set' "$T/relaunch.log" 2>/dev/null && ok "the run log records it" || bad "run log: [$(cat "$T/relaunch.log" 2>/dev/null)]"
[ -z "$(ls -A "$T/checks")" ] && ok "a key run leaves the lane-liveness CHECK line to the boot path" || bad "checks dir: [$(ls -A "$T/checks")]"

# 2. run again: idempotent, same lines, still one value per session
rel --session-keys; rc=$?
[ "$rc" = 0 ] && keyed up1 && [ "$(grep -c '^ANTHROPIC_API_KEY=' "$T/st/env/up1")" = 1 ] && grep -qx 'lane up1: session key set' "$T/out" \
  && ok "a second run is idempotent" || bad "second run: rc=$rc out [$(tr '\n' ';' < "$T/out")]"

# 3. --dry-run writes nothing
fresh; rel --session-keys --dry-run; rc=$?
[ "$rc" = 0 ] && [ "$(setenvs)" = 0 ] && grep -qx 'lane up1: would set the session key' "$T/out" && grep -qx 'lane up2: would set the session key' "$T/out" \
  && ok "--dry-run: would-lines, no set-environment" || bad "dry-run: rc=$rc setenvs=$(setenvs) out [$(tr '\n' ';' < "$T/out")]"

# 4. --only narrows it
fresh; rel --session-keys --only up2; rc=$?
[ "$rc" = 0 ] && keyed up2 && ! keyed up1 && [ "$(setenvs)" = 1 ] && [ "$(cat "$T/out")" = "lane up2: session key set" ] \
  && ok "--only up2: that lane alone" || bad "only: rc=$rc setenvs=$(setenvs) out [$(tr '\n' ';' < "$T/out")]"

# 5. an env file value that is not a listed placeholder: nothing set, the lane says so, exit 1, no value anywhere
fresh; printf 'export ANTHROPIC_API_KEY=%s\n' "$REALISH" > "$T/env.sh"; rel --session-keys; rc=$?
[ "$rc" = 1 ] && [ "$(setenvs)" = 0 ] && grep -qx 'lane up1: session key NOT set (the note above says why)' "$T/out" \
  && grep -q 'not a listed placeholder' "$T/err" && no_value \
  && ok "unlisted value: not set, said, exit 1, never shown" || bad "unlisted: rc=$rc setenvs=$(setenvs) out [$(tr '\n' ';' < "$T/out")] err [$(cat "$T/err")]"

# 6. set-environment fails: the lane says NOT set, exit 1
fresh; : > "$T/st/setenv.fail"; rel --session-keys; rc=$?
[ "$rc" = 1 ] && ! keyed up1 && grep -qx 'lane up1: session key NOT set (the note above says why)' "$T/out" && no_value \
  && ok "a failed set-environment: NOT set, exit 1" || bad "setenv fail: rc=$rc out [$(tr '\n' ';' < "$T/out")]"

# 7. the read-back is the instrument: a set-environment that 'succeeds' but leaves nothing is NOT set
fresh; printf '#!/usr/bin/env bash\n(IFS="|"; echo "$*") >> "$TMUX_STUB/log"; case "$1" in set-environment) exit 0;; *) exec %q "$@";; esac\n' "$T/bin/tmux" > "$T/bin2-tmux"
mkdir -p "$T/bin2"; mv "$T/bin2-tmux" "$T/bin2/tmux"; chmod +x "$T/bin2/tmux"
"${E[@]}" "PATH=$T/bin2:$T/bin:$PATH" timeout --kill-after=5 60 bash "$REL" --session-keys > "$T/out" 2> "$T/err"; rc=$?
[ "$rc" = 1 ] && grep -qx 'lane up1: session key NOT set (the note above says why)' "$T/out" \
  && ok "a set that left nothing reads back as NOT set" || bad "read-back: rc=$rc out [$(tr '\n' ';' < "$T/out")]"
rm -rf "$T/bin2"
# 7b. a set that leaves an EMPTY value is NOT set either
fresh; mkdir -p "$T/bin2"
printf '#!/usr/bin/env bash\ncase "$1" in set-environment) (IFS="|"; echo "$*") >> "$TMUX_STUB/log"; n=; for a in "$@"; do case "$a" in =*) n=${a#=};; esac; done; echo ANTHROPIC_API_KEY= > "$TMUX_STUB/env/$n";; *) exec %q "$@";; esac\n' "$T/bin/tmux" > "$T/bin2/tmux"; chmod +x "$T/bin2/tmux"
"${E[@]}" "PATH=$T/bin2:$T/bin:$PATH" timeout --kill-after=5 60 bash "$REL" --session-keys > "$T/out" 2> "$T/err"; rc=$?
[ "$rc" = 1 ] && grep -qx 'lane up1: session key NOT set (the note above says why)' "$T/out" \
  && ok "a set that left an empty value reads back as NOT set" || bad "empty read-back: rc=$rc out [$(tr '\n' ';' < "$T/out")]"
rm -rf "$T/bin2"

# 8. --as-if-down does not go with it; the boot path never writes a session env
fresh; rel --session-keys --dry-run --as-if-down; rc=$?
[ "$rc" = 22 ] && [ "$(setenvs)" = 0 ] && ok "--session-keys with --as-if-down: refused, exit 22" || bad "as-if-down: rc=$rc out [$(cat "$T/out")] err [$(cat "$T/err")]"
fresh; rel --dry-run; rc=$?
[ "$(setenvs)" = 0 ] && grep -qx 'lane up1: already running' "$T/out" && ok "the boot path (dry) keeps 'already running' and sets nothing" \
  || bad "boot dry: rc=$rc setenvs=$(setenvs) out [$(tr '\n' ';' < "$T/out")]"

echo "lane-relaunch-session-keys: $P passed, $F failed"; [ "$F" = 0 ]
