# lane-launch-lib.sh — how a lane is started and briefed: ONE implementation, sourced by scripts/lane-launch.sh (the
# lead starts a lane) and scripts/lane-relaunch.sh (a boot brings the registered ones back). Sourced, never run.
#
# The caller sets: ROOT, HOST (this host's name, lower case: lane_prio reads it; unset is any host but familiar),
# ENVF (the env file a lane's shell sources: a plain absolute path, checked by the caller),
# PROJECTS (Claude Code's projects dir), PANE_PLAIN, READY_S, PAUSE_S, STEP_S, and BRIEF before calling brief().
#
# What this is NOT: an authorization boundary. Every process of this user can run `claude --resume <any session id>`
# by itself; nothing here grants anything the user id does not already have, and nothing here can stop one lane of
# this user from resuming another's session. The checks below exist so that a STALE or MISTAKEN record does not
# start the wrong session in the wrong place: they are correctness, not security.
# Same-uid tmux interference is outside the claim: a pane id pins where the brief is typed, but any process of
# this user can kill, rename or type into that pane meanwhile, and nothing here detects or prevents it.

tm() { tmux ${DREAMTEAM_TMUX_SOCKET:+-L "$DREAMTEAM_TMUX_SOCKET"} "$@"; }
LANE_SLICE_SH="${DREAMTEAM_LANE_SLICE:-${BASH_SOURCE[0]%/*}/../lane-slice.sh}"   # beside this lib's dir (seam: tests)

# The ONE reader of the box is scripts/lib/pane_plain.py, which ships beside this lib: a missing parser is a broken
# install, not a mode (#340 round 3: the no-parser grep/awk fallbacks misread the hint and multibyte borders and are
# gone). Without it typed() and ready() answer unknown (exit 4) with one log line naming the missing file.
parser() {
  [ -f "$PANE_PLAIN" ] && return 0
  echo "lane-launch-lib: no parser at $PANE_PLAIN (scripts/lib/pane_plain.py ships beside this lib)" >&2
  return 4
}
# the box as a person sees it: what is really typed on the input line (nothing when it is empty or only a suggestion)
typed() {
  local raw
  parser || return 4
  raw=$(tm capture-pane -p -e -t "$1" 2>/dev/null) || return 1
  printf '%s' "$raw" | python3 -I "$PANE_PLAIN" --typed 2>/dev/null
}
ready() {   # the input box is on the screen: only a box state the parser recognises is a yes (#340 round 2); a ❯ line in
  local raw st  # conversation text, a failed interpreter or an empty answer is not; no parser is 4
  parser || return 4
  raw=$(tm capture-pane -p -e -t "$1" 2>/dev/null) || return 1
  st=$(printf '%s' "$raw" | python3 -I "$PANE_PLAIN" --state 2>/dev/null) || return 1
  case "$st" in typed|queued|ghost|empty) return 0;; *) return 1;; esac
}

# The fleet default: what launch() passes as --model for a lane that names no model. Never left out (review r1 on PR 827):
# without --model, ANTHROPIC_MODEL from the env file or from the settings sidecar's env, or the sidecar's own model, decides,
# and `cc sonnet` on a host would start its lanes on Sonnet. --model outranks all three (measured on Claude Code 2.1.358
# against a local stub API). docs/MODEL-POLICY.md "Fleet default" names this id; CHECK model-default accepts any Opus
# id in settings.json (lane_model_ok below), so this one need not follow JP's pick there.
LANE_DEFAULT_MODEL="claude-opus-5-5"   # docs/MODEL-POLICY.md "Fleet default"
# lane_model_ok <model>: may a LANE run on it? 0 for none (launch() then passes LANE_DEFAULT_MODEL) and for a
# claude-opus-* id, with a [1m]-style suffix or without; 1 for anything else, the CLI's short names (opus, sonnet)
# included: what they mean changes with the CLI. JP 2026-12-27 18:30, a hard rule (Flow b6616c9d): "lanes themselves have
# to be opus". The one test; lane-launch.sh, lane-relaunch.sh and lane-model-check.sh all ask it.
lane_model_ok() { [ -z "$1" ] || [[ "$1" =~ ^claude-opus-[A-Za-z0-9._-]+(\[[A-Za-z0-9]+\])?$ ]]; }
LANE_MODEL_RULE="every lane runs on Opus (docs/MODEL-POLICY.md): Sonnet and Haiku are for a lane's subagents"

# lane_host_ok <host> <reason>: may a lane start on this host? Every host but ubox0, the production VM host (JP 2026-12-27
# 18:36; docs/MODEL-POLICY.md "Lane hosts"). ubox0 (its full name too) needs a dated reason, "YYYY-MM-DD: why": a real date,
# not in the future and at most 7 days old, so a reason kept in a script or a shell history runs out, and a word in the why.
# A boot relaunch gives none, so it starts nothing there. A host given as an address is not recognised.
lane_host_is_ubox0() { [ "${1%%.*}" = ubox0 ]; }
lane_host_ok() {
  lane_host_is_ubox0 "$1" || return 0
  [[ "$2" =~ ^([0-9]{4}-[0-9]{2}-[0-9]{2}):\ *(.*)$ ]] && [[ "$2" != *[[:cntrl:]]* ]] || return 1
  local d=${BASH_REMATCH[1]} why=${BASH_REMATCH[2]}
  [[ "$why" =~ [[:alpha:]]{3} ]] || return 1
  [ "$(date -d "$d" +%F 2>/dev/null)" = "$d" ] && [[ ! "$d" > "$(date +%F)" ]] && [[ ! "$d" < "$(date -d "$(date +%F) -7 days" +%F)" ]]
}
LANE_HOST_RULE='ubox0 carries no lane (docs/MODEL-POLICY.md "Lane hosts") without --host-reason "YYYY-MM-DD: why" (a date of the last 7 days, and a word or more)'

# lane_prio <host> <lane>: what a lane's Claude is started under on this host: "ionice -c3 nice -n 15 " on familiar (its
# full name too), nothing anywhere else. Friction 2026-12-31 07:06: a lane there ran at I/O class none, and its reads (1 GB a
# minute) stalled the NVMe until the lead set the class by hand. The fleet's rule for heavy work on familiar, given at the
# start: every process the lane starts inherits both, and a user cannot take a nice value back.
# What the class does there: familiar's disks run mq-deadline (read 2026-12-31), which has read the class since Linux 5.14
# (block/mq-deadline.c, dd_dispatch_request): an idle request goes out only when no request of a higher class is queued, or
# after prio_aging_expire (10 s). Nice alone would not do it: mq-deadline takes the class only, and `none` takes neither.
# What it does NOT do: it orders a queue, it is no cap. A lane that reads alone still gets the whole disk, and what is
# already in the device is not called back. A bound on lanes is io.cost with a weight (scripts/host/io-shield, lanes.slice).
# Nor does it reach a server the lane asks, or a pane teammate: tmux starts that one, not the lane.
# Without ionice or nice on PATH: nothing and one stderr note, since a lane that does not start is worse.
lane_prio() {
  [ "${1%%.*}" = familiar ] || return 0
  if command -v ionice >/dev/null 2>&1 && command -v nice >/dev/null 2>&1; then printf 'ionice -c3 nice -n 15 '; return 0; fi
  echo "lane-launch-lib: lane $2: no ionice or nice on PATH: it starts without the idle I/O class" >&2
}

# resumable <cwd> <sid>: may this session id be resumed in this directory?
#   0 yes: its transcript is a plain file under the project dir Claude Code derives from <cwd> (every character
#     that is not a letter or a digit becomes -), AND the transcript's own first recorded cwd equals <cwd> byte for
#     byte (the dir name is a lossy key: /x/a_b and /x/a-b share one project dir)
#   1 no transcript of that id anywhere on this host (a stale record)
#   2 a transcript exists, but not of a session started in <cwd> (a stale or foreign record)
resumable() {
  local proj t got
  proj=$(printf '%s' "$1" | LC_ALL=C sed 's/[^A-Za-z0-9]/-/g')
  t="$PROJECTS/$proj/$2.jsonl"
  if [ ! -f "$t" ] || [ -L "$t" ] || [ -L "$PROJECTS/$proj" ]; then
    compgen -G "$PROJECTS/*/$2.jsonl" >/dev/null 2>&1 && return 2
    return 1
  fi
  got=$(timeout --kill-after=1 10 python3 -I "$ROOT/scripts/lib/transcript_cwd.py" "$t" 2>/dev/null) || return 2
  [ "$got" = "$1" ] || return 2
}

# lane_settings <name>: the lane's own settings file, if it has one: the sidecar $DIR/<name>.settings beside its
# record. Why (Flow 66ef3aa9, 2026-12-08): some Claude Code settings are read ONCE at startup and ONLY from
# --settings or ~/.claude/settings.json (Code Mode on 2.1.336 refuses a project's own settings, why=own_settings),
# so a per-lane setting must ride on the launch command, and must survive a boot relaunch. A sidecar, not a record
# key: every reader refuses a record with an unknown key, and older copies glob only *.lane and never see this file.
# Prints the path when there is one to pass; prints nothing when there is none.
#   0 none, or a usable one (printed) · 1 refused, with one line on stderr: a symlink, not a regular file, not this
#   user's, writable by group or others, a path that is not plain, or not a JSON object. A refused sidecar starts
#   NOTHING: a lane started without the settings it was given would be a silent change of what it runs as.
lane_settings() {
  local f="$DIR/$1.settings" m
  [ -e "$f" ] || [ -L "$f" ] || return 0
  if [ -L "$f" ] || [ ! -f "$f" ]; then echo "lane-launch-lib: $f is not a plain file: refused" >&2; return 1; fi
  [[ "$f" =~ ^/[A-Za-z0-9_./-]+$ ]] || { echo "lane-launch-lib: the path $f is not plain: refused" >&2; return 1; }
  [ "$(stat -c %u -- "$f" 2>/dev/null)" = "$(id -u)" ] || { echo "lane-launch-lib: $f is not this user's: refused" >&2; return 1; }
  m=$(stat -c %a -- "$f" 2>/dev/null) || { echo "lane-launch-lib: $f could not be read: refused" >&2; return 1; }
  (( (8#$m & 8#022) == 0 )) || { echo "lane-launch-lib: $f is writable by others: refused" >&2; return 1; }
  python3 -I -c 'import json, sys; sys.exit(0 if isinstance(json.load(open(sys.argv[1])), dict) else 1)' "$f" 2>/dev/null \
    || { echo "lane-launch-lib: $f is not a JSON object: refused" >&2; return 1; }
  printf '%s' "$f"
}

# lane_session_key <name>: put the env file's PLACEHOLDER ANTHROPIC_API_KEY into lane <name>'s tmux SESSION env.
# Why: the launch command sources the env file only inside the lane's own pane, but a pane teammate (a named Agent
# spawn with teammateMode auto, from a lead running in tmux) is a NEW pane of the session: it gets the session env
# plus settings.json env, and neither carries the key. On a no-login host (no credentials file) that teammate starts
# "Not logged in". Panes split later in the session inherit the session env, so the key is set there once.
# Only a LISTED placeholder is copied (xreview r1 on dt#545, finding 1: a prefix test let ' sk-ant-…', '"sk-ant-…"' and
# a leading newline through): the value's sha256 must be a line (its first field) of the host's allowlist,
# LANE_PLACEHOLDER_LIST, default ${XDG_CONFIG_HOME:-~/.config}/dreamteam/placeholder-keys.sha256: a regular file, not a
# symlink, this user's, writable by nobody else. No file, or a value not on it, copies nothing; a value that spans
# lines copies nothing; each gives one stderr note naming the variable, never the value. Hashes only: the file never
# holds a value, and this repo holds neither.
# The allowlist is opened ONCE (xreview r2 on dt#545, finding 1: checked by path and then read by path, a file swapped
# in between was read unchecked, and a FIFO swapped in hung the launch): python3 opens it O_NOFOLLOW | O_NONBLOCK, and
# the checks (regular file, owned by the judge's EFFECTIVE uid, no group or other write) are made on that OPENED
# descriptor, which is the one read, whole: os.read is repeated to EOF, since one call may return less (xreview r3,
# finding 1); more than 1 MiB lists nothing. Ownership is the effective uid of the python3 that judges: in a launch
# that changes privilege it is not the invoking user. O_NOFOLLOW guards the last component only: the directories above
# it are trusted as the user's own. The value reaches python3 on stdin, never argv; the check is time-boxed with the
# read (LANE_ENV_READ_SECS), except I/O the kernel will not interrupt (an uninterruptible filesystem wait, which even
# SIGKILL waits out: then timeout waits too). No python3, or any error: nothing is listed (fail closed).
# The env file is read in a child shell with the launcher's own ANTHROPIC_API_KEY removed (only the env file
# counts), its output discarded (it never reaches the value or launch's stdout), time-boxed (LANE_ENV_READ_SECS, 1-9999,
# anything else is 10: 0 would disable timeout(1)); the value is printed only when the source succeeded, with a
# sentinel so a trailing newline is kept and refused rather than stripped. Nothing is exported here.
# set-environment is time-boxed too (LANE_TMUX_SECS, same rule): a stopped or wedged server is killed at the bound
# (the same exception: a process in uninterruptible I/O outlives SIGKILL, and timeout waits for it).
# Proxy variables are not copied: settings.json env already carries them.
# What this guarantees: THIS helper's write never puts an unlisted value in a tmux env. It does not clean a tmux env:
# a tmux server inherits the environment of whatever started it (its global env), so a key the launcher itself carried
# can reach every session of a server new-session started here, and an existing server may hold one already.
# Limits (findings 4 and 6), not handled here:
#  - a startup race: the lane's first pane starts before this write, so a teammate split before it finishes misses it;
#  - tmux without the exact =name target (older than the documented syntax) fails the write: one note, nothing set;
#    existing panes are never updated, and a pane's own env or a later session-env change can supersede the value;
#  - the set-environment argv holds the listed placeholder while it runs (visible in ps), as at launch;
#  - the env file is sourced a second time here (the pane sources it too): a file that is not idempotent can give a
#    different value or repeat side effects; it is trusted shell, not sandboxed (it can redefine printf, set traps, or
#    leave descendants that hold the capture pipe past the time box).
# The target is '=<name>:' (relaunch r2, probed on tmux 3.6): without the colon tmux reads '=a.1' as session a, pane 1,
# and set-environment there writes into session a with exit 0; with it, only a session of exactly that name matches
# (tmux never names one with a dot, so a dotted lane name gets the note and nothing is set).
# xtrace is off inside the helper (relaunch r2, finding 2) and restored after: a caller's set -x, or an exported
# xtrace, never traces the value, listed or not; the env file's child shell and every command it starts run after it.
# LANE_SESSION_KEY_RESULT (for a caller that must tell why; launch() ignores it): none (the env file sets no key, or
# could not be read) · multiline · unlisted · set-failed · set · verified · readback-failed. With
# LANE_SESSION_KEY_READBACK=1 the session env is read back after the set and compared, in memory, with the value just
# set: verified on an exact match, else readback-failed, one note and status 1. The value never leaves the helper.
# 0 set, or nothing to set · 1 set-environment failed or timed out, or the read-back did not match (one stderr note).
# launch() never takes its status.
lane_placeholder_listed() {   # lane_placeholder_listed <value> <secs>: 0 when its sha256 is on the host's allowlist
  local f="${LANE_PLACEHOLDER_LIST:-${XDG_CONFIG_HOME:-$HOME/.config}/dreamteam/placeholder-keys.sha256}"
  printf '%s' "$1" | timeout --kill-after=1 "$2" python3 -I -c 'import hashlib, os, stat, sys
LIMIT = 1 << 20
h = hashlib.sha256(sys.stdin.buffer.read()).hexdigest()
try:
    fd = os.open(sys.argv[1], os.O_RDONLY | os.O_NOFOLLOW | os.O_NONBLOCK | os.O_NOCTTY)
except OSError:
    sys.exit(1)
try:
    st = os.fstat(fd)
    if not stat.S_ISREG(st.st_mode) or st.st_uid != os.geteuid() or st.st_mode & 0o022:
        sys.exit(1)
    b = b""
    while len(b) <= LIMIT:
        c = os.read(fd, LIMIT + 1 - len(b))
        if not c:
            break
        b += c
finally:
    os.close(fd)
if len(b) > LIMIT:
    sys.exit(1)
for line in b.split(b"\n"):
    w = line.split()
    if w and w[0].decode("ascii", "replace").lower() == h:
        sys.exit(0)
sys.exit(1)' "$f" 2>/dev/null
}
lane_session_key() {
  local _lsk_x=0 _lsk_r=0
  case $- in *x*) _lsk_x=1; { set +x; } 2>/dev/null ;; esac
  _lane_session_key "$@" || _lsk_r=$?
  [ "$_lsk_x" = 0 ] || set -x
  return "$_lsk_r"
}
_lane_session_key() {   # the body; only lane_session_key calls it, with xtrace off
  local v got rs="${LANE_ENV_READ_SECS:-10}" ts="${LANE_TMUX_SECS:-10}"
  LANE_SESSION_KEY_RESULT=none
  [[ "$rs" =~ ^[1-9][0-9]{0,3}$ ]] || rs=10
  [[ "$ts" =~ ^[1-9][0-9]{0,3}$ ]] || ts=10
  v=$(env -u ANTHROPIC_API_KEY timeout --kill-after=1 "$rs" \
        bash -c 'set +u; . "$1" >/dev/null 2>&1 && printf "%s." "${ANTHROPIC_API_KEY-}"' _ "$ENVF" 2>/dev/null) || v=""
  v=${v%.}
  [ -n "$v" ] || return 0
  case "$v" in
    *$'\n'*|*$'\r'*)
      LANE_SESSION_KEY_RESULT=multiline
      echo "lane-launch-lib: lane $1: ANTHROPIC_API_KEY in the env file spans more than one line; not copied into the tmux session env" >&2
      return 0 ;;
  esac
  if ! lane_placeholder_listed "$v" "$rs"; then
    LANE_SESSION_KEY_RESULT=unlisted
    echo "lane-launch-lib: lane $1: ANTHROPIC_API_KEY in the env file is not a listed placeholder; not copied into the tmux session env" >&2
    return 0
  fi
  if ! timeout --kill-after=1 "$ts" tmux ${DREAMTEAM_TMUX_SOCKET:+-L "$DREAMTEAM_TMUX_SOCKET"} \
         set-environment -t "=$1:" ANTHROPIC_API_KEY "$v" 2>/dev/null; then
    LANE_SESSION_KEY_RESULT=set-failed
    echo "lane-launch-lib: lane $1: ANTHROPIC_API_KEY could not be set in its tmux session env; a pane teammate there may start not logged in" >&2
    return 1
  fi
  LANE_SESSION_KEY_RESULT=set
  [ "${LANE_SESSION_KEY_READBACK:-}" = 1 ] || return 0
  got=$(timeout --kill-after=1 "$ts" tmux ${DREAMTEAM_TMUX_SOCKET:+-L "$DREAMTEAM_TMUX_SOCKET"} \
          show-environment -t "=$1:" ANTHROPIC_API_KEY 2>/dev/null) || got=""
  if [ "$got" = "ANTHROPIC_API_KEY=$v" ]; then LANE_SESSION_KEY_RESULT=verified; return 0; fi
  LANE_SESSION_KEY_RESULT=readback-failed
  echo "lane-launch-lib: lane $1: ANTHROPIC_API_KEY read back from its tmux session env is not the value just set" >&2
  return 1
}

# launch <name> <cwd> <sid or ""> <model or "" for LANE_DEFAULT_MODEL>: a detached tmux session of that name in that directory running
# Claude Code (resuming <sid> when one is given, with --settings <its sidecar> when lane_settings names one), and
# the env file's placeholder key in the session env (lane_session_key); prints the new pane's id (%N).
# Exit: tmux's, or 3 when the sidecar is refused (nothing is started).
# lane_diff_panel_closed (Flow a842ef11, friction ed3aff4 and 9e5802c, Sen 2026-12-27 10:1x): the host's store of Claude
# Code's builtin diff plugin says {"open": false} before a lane starts. The plugin opens its side panel by itself on a
# session's first edit when that stored preference is not false, the session is fullscreen and the pane is 144+ columns
# (openOnFirstEdit in its register.ts, 2.1.358); while it was open a lane pane read every key and dropped it (gpu0, gpu1,
# exchange, 12-27: orders sat 1-5 h at the prompt). One file per host, never synced, shared by every session there.
# A missing store is created (0600); other keys are kept; open false is left untouched; a symlink, a file that is not
# a regular file of ours or a malformed one is never written (one stderr note). Always 0: never the launch's result.
lane_diff_panel_closed() {
  local f="${DREAMTEAM_DIFF_STORE:-$HOME/.claude/plugins/store/cc-plugin-diff_builtin-3903e77c01b1.json}"
  timeout --kill-after=1 "${LANE_DIFF_STORE_SECS:-5}" python3 -I - "$f" <<'PY' \
    || echo "lane-launch-lib: diff panel store $f: not set to open false (the helper failed or timed out)" >&2
import json, os, stat, sys, tempfile
f = sys.argv[1]
def note(why):
    print("lane-launch-lib: diff panel store %s: %s: left as it is" % (f, why), file=sys.stderr)
    sys.exit(0)
d = os.path.dirname(f)
os.makedirs(d, mode=0o700, exist_ok=True)
data = {}
try:
    st = os.lstat(f)
except FileNotFoundError:
    st = None
if st is not None:
    if not stat.S_ISREG(st.st_mode) or st.st_uid != os.geteuid():   # lstat: a symlink is never regular, never followed
        note("not a regular file of ours")
    try:
        with open(f, encoding="utf-8") as fh:
            data = json.load(fh)
    except (OSError, ValueError):
        note("not readable as JSON")
    if not isinstance(data, dict):
        note("not a JSON object")
    if data.get("open") is False:
        sys.exit(0)
data["open"] = False
fd, tmp = tempfile.mkstemp(dir=d, prefix=".diff-store.")
try:
    with os.fdopen(fd, "w", encoding="utf-8") as fh:
        fh.write(json.dumps(data, indent=2) + "\n")
    os.replace(tmp, f)
except BaseException:
    os.unlink(tmp)
    raise
PY
  return 0
}

# launch <name> <cwd> [sid] [model] [session]: the lane <name> started in tmux session <session> (default: its name;
# Flow deeae0d0, lane squire runs in session ember). The lane's NAME stays its identity (settings sidecar, AGENT_MAIL_FROM,
# the systemd unit); the SESSION is what tmux, the session key and the scope name are given.
launch() {
  local s ts=${5:-$1}; s=$(lane_settings "$1") || return 3
  # AGENT_MAIL_FROM=<lane>: every mail the lane sends by agent-mail carries its own name (Flow row e57241c9: with it unset
  # 2273 of sen.md's mails read from=agent, and a lane's reply could not be told from any other's). The lane name is the
  # tmux session name and already matches RX_NAME (letters, digits . _ -), so it is safe inside the single quotes.
  # Only for a name raven does not refuse (friction 207c3ea): raven rejects a sender that is no raven agent, so a worker
  # lane (<lane>-w1) given its own name could not send at all. `raven where --json` reads the local registry (no
  # network). Only its own answer for THIS name drops the export: exit 22 with the envelope
  # {"code":22,"error":"<name> is not a raven agent","ok":false} on stdout. raven exits 22 too when its config.yaml or
  # registry fails to load (#758 r1: a config key a newer raven wrote, read by an older binary's strict decoder), with
  # nothing on stdout: that 22, any other 22, no raven (LANE_RAVEN, default raven, not found) and any other failure keep
  # the name, so a registered lane never falls back to from=agent; a kept 22 says raven's first stderr line. So does exit
  # 78, which raven is giving a config or registry that fails to load (with a JSON error naming the config).
  local mf="export AGENT_MAIL_FROM=$1; " r=${LANE_RAVEN:-raven} wrc=0 wout=""
  if command -v "$r" >/dev/null 2>&1; then wout=$(timeout -k 2 10 "$r" where --json "$1" 2>/dev/null 9>&-) || wrc=$?; fi
  if [ "$wrc" = 22 ] && [[ $wout == "{"*"\"error\":\"$1 is not a raven agent\""*"}" ]]; then
    mf=""
    echo "lane-launch-lib: lane $1 is no raven agent: AGENT_MAIL_FROM left unset (send with raven --as <a registered agent>)" >&2
  elif [ "$wrc" = 22 ] || [ "$wrc" = 78 ]; then
    echo "lane-launch-lib: raven where $1 failed (exit $wrc: $(timeout -k 2 10 "$r" where "$1" 2>&1 >/dev/null 9>&- | head -1)): AGENT_MAIL_FROM=$1 kept" >&2
  fi
  lane_diff_panel_closed 9>&- || :   # the diff panel never opens by itself in this lane (a842ef11); never the result
  mf+=$(lane_prio "${HOST:-}" "$1")   # familiar: the idle I/O class and nice 15, right before the word claude
  local cmd="bash -lc '. $ENVF; ${mf}claude${3:+ --resume $3} --permission-mode bypassPermissions --model \"${4:-$LANE_DEFAULT_MODEL}\"${s:+ --settings \"$s\"}'"
  local -a run=()
  if [ "${LANE_RELAUNCH_SCOPE:-auto}" != off ] && command -v systemd-run >/dev/null 2>&1; then
    run=(systemd-run --user --scope --quiet --collect "--unit=lane-tmux-$1-$(date +%s)")
  fi
  "${run[@]}" tmux ${DREAMTEAM_TMUX_SOCKET:+-L "$DREAMTEAM_TMUX_SOCKET"} new-session -d -P -F '#{pane_id}' -s "$ts" -x 200 -y 50 -c "$2" "$cmd" 2>/dev/null 9>&-
  local rc=$?
  # 9>&-: a tmux SERVER started here lives on after this run and would otherwise keep the run's lock descriptor
  # open for ever; every later run would then be refused as "another run holds the lock" (found on a real tmux)
  # The lane's OWN processes get their name, lane-<name>.scope, when the branch below runs: tmux started the lane,
  # LANE_RELAUNCH_SCOPE is not off and systemd-run is on PATH (Flow cfcc5233, Sen 2026-12-11 20:40). The script run
  # is lane-slice.sh beside this lib, or DREAMTEAM_LANE_SLICE when set; it names nothing where lanes are enabled
  # (attach places the lane there). tmux 3.6 puts
  # every pane in an anonymous tmux-spawn-<uuid>.scope, so the scope around the server above never reaches the lane.
  # lane-slice.sh is the ONE creator of that scope (xreview #389 r1 item 1: a scope started here carried no record,
  # so a pane split later could never be named into it). Time-boxed, silent, and never the launch's result: a lane
  # that could not be named still runs, in tmux's scope, until the next `lane-slice.sh name`.
  # the placeholder key for pane teammates (friction 5a263cd): after the session exists, never the launch's result
  # 9>&- for the whole helper (xreview r2 on dt#545, finding 2): every command it starts runs without the lock
  if [ "$rc" = 0 ]; then lane_session_key "$ts" 9>&- || :; fi   # || : so a caller with set -e is never stopped by it
  if [ "$rc" = 0 ] && [ "${#run[@]}" -gt 0 ]; then
    timeout --kill-after=1 "${LANE_NAME_SECS:-10}" bash "$LANE_SLICE_SH" name "$ts" > /dev/null 2>&1 9>&- \
      || echo "lane-launch-lib: lane $1 is not named yet (lane-slice.sh name did not finish); it runs in tmux's own scope" >&2
  fi
  # lexicon's validate pre-commit hook in this host's lexicon clones (Flow 6ea8e0bf): never the launch's result
  if [ "$rc" = 0 ]; then lane_lexicon_hooks "$2" 3>&2 > /dev/null 2>&1 9>&- || true; fi
  return "$rc"
}

# brief <pane id>: type $BRIEF into THAT pane and see it taken.
#   0 taken · 1 Claude never showed its prompt (nothing typed) · 2 the line is still in the box
#   3 no input box on the screen afterwards (an empty read there proves nothing) · 4 no parser (nothing typed)
brief() {
  local waited=0 left r
  until ready "$1"; do
    r=$?; [ "$r" = 4 ] && return 4
    [ "$waited" -lt "$READY_S" ] || return 1
    sleep "$STEP_S"; waited=$((waited + 1))
  done
  tm send-keys -t "$1" C-u 2>/dev/null || return 1
  tm send-keys -t "$1" -l "$BRIEF" 2>/dev/null || return 1
  sleep "$PAUSE_S"                                      # the pause: without it the line does not submit
  tm send-keys -t "$1" Enter 2>/dev/null || return 1
  sleep "$STEP_S"
  ready "$1"; r=$?; [ "$r" = 4 ] && return 4
  [ "$r" = 0 ] || return 3                              # no input box to read: "empty" would not mean "taken"
  left=$(typed "$1") || return 2
  [ -z "$left" ] && return 0
  sleep "$PAUSE_S"; tm send-keys -t "$1" Enter 2>/dev/null; sleep "$STEP_S"
  ready "$1"; r=$?; [ "$r" = 4 ] && return 4
  [ "$r" = 0 ] || return 3
  left=$(typed "$1") || return 2
  [ -z "$left" ]  && return 0
  return 2
}

# lane_lexicon_hooks <start dir>: install lexicon's own `lexicon validate` pre-commit hook in the lane's own lexicon
# clone (Flow 6ea8e0bf, Sen 2026-12-19; scoped to the lane's own clone, Sen 2026-12-27). The candidate is the start dir,
# and nothing else unless the launcher is given roots: only when LANE_LEXICON_ROOTS is set and not empty are the git
# work trees one or two levels under each listed root candidates too. The list is split on blanks into literal paths:
# a glob character is not expanded, ~ is not expanded, and a path holding a space cannot be named. There is no default
# root: a launch never reaches clones in HOME it was not pointed at. Each candidate is taken at its work-tree top,
# which must hold hooks/lexicon-validate-precommit.sh and catalog/projects.yaml.
# The install is lexicon's hooks/README.md "Install: git pre-commit": <git dir>/hooks/pre-commit ->
# ../../hooks/lexicon-validate-precommit.sh. A worktree shares its main clone's COMMON git dir (git runs hooks from
# there, for the main clone and every worktree of it), so the link goes there, but only when the main clone's work
# tree is the start dir, under it, or under a listed root: a worktree whose main clone lies anywhere else is left out
# and reported, since that link would land in another clone (Oracle row 1 on #547, 2026-12-27; a per-worktree
# core.hooksPath is no way round it: it needs extensions.worktreeConfig in the SHARED config). The link also needs
# that dir to be <a checkout>/.git with the script beside it (a bare or
# separate git dir: left out, reported). Never overwritten: an existing pre-commit (anything but that exact link) is
# kept and reported; a set core.hooksPath (local or global) means git never reads .git/hooks: nothing written,
# reported. Idempotent: the link already there is silent. Notes go to fd 3 (launch points it at its stderr); nothing
# reaches stdout. Always 0: launch() never takes its status (none of its callers sets errexit).
_llh_git() { env -u GIT_DIR -u GIT_WORK_TREE -u GIT_COMMON_DIR -u GIT_INDEX_FILE git "$@"; }
lane_lexicon_hooks() {
  local want=../../hooks/lexicon-validate-precommit.sh d top common gd wt in hk hp r f s seen=" "
  local -a cands=("$1") roots=() scopes=()
  # no default root: unset or empty is the start dir alone. read splits on blanks and never expands a glob or ~
  read -ra roots <<< "${LANE_LEXICON_ROOTS-}"
  s=$(cd -- "$1" 2>/dev/null && pwd -P) && scopes+=("$s")
  for r in "${roots[@]}"; do
    s=$(cd -- "$r" 2>/dev/null && pwd -P) && scopes+=("$s")
    for f in "$r"/*/hooks/lexicon-validate-precommit.sh "$r"/*/*/hooks/lexicon-validate-precommit.sh; do
      [ -f "$f" ] && cands+=("${f%/hooks/lexicon-validate-precommit.sh}")
    done
  done
  for d in "${cands[@]}"; do
    [ -d "$d" ] || continue
    top=$(_llh_git -C "$d" rev-parse --show-toplevel 2>/dev/null) || continue
    [ -f "$top/hooks/lexicon-validate-precommit.sh" ] && [ -f "$top/catalog/projects.yaml" ] || continue
    common=$(_llh_git -C "$top" rev-parse --path-format=absolute --git-common-dir 2>/dev/null) || continue
    case "$seen" in *" $common "*) continue ;; esac
    seen="$seen$common "
    gd=$(_llh_git -C "$top" rev-parse --path-format=absolute --git-dir 2>/dev/null) || continue
    if [ "$gd" != "$common" ]; then   # a linked worktree: its hooks are the main clone's
      wt=$(cd -- "${common%/.git}" 2>/dev/null && pwd -P) || wt=""; in=""
      [ -n "$wt" ] && for s in "${scopes[@]}"; do case "$wt/" in "$s/"*) in=1; break ;; esac; done
      if [ -z "$in" ]; then
        echo "lane-launch-lib: the worktree $top has its main clone's git dir ($common) outside the start dir and every root; a link there would reach another clone, so the lexicon validate hook was left out" >&3
        continue
      fi
    fi
    hp=$(_llh_git -C "$top" config --get core.hooksPath 2>/dev/null)
    if [ -n "$hp" ]; then
      echo "lane-launch-lib: core.hooksPath is set in $top ($hp): git reads no .git/hooks there; the lexicon validate hook was left out" >&3
      continue
    fi
    if [ "${common##*/}" != .git ] || [ ! -f "${common%/.git}/hooks/lexicon-validate-precommit.sh" ]; then
      echo "lane-launch-lib: the git dir of $top ($common) is not a checkout's .git with the hook script; the lexicon validate hook was left out" >&3
      continue
    fi
    hk=$common/hooks/pre-commit
    if [ -L "$hk" ] && [ "$(readlink -- "$hk")" = "$want" ]; then continue; fi
    if [ -e "$hk" ] || [ -L "$hk" ]; then
      echo "lane-launch-lib: kept the existing pre-commit of $top ($hk); the lexicon validate hook was left out" >&3
      continue
    fi
    if mkdir -p -- "$common/hooks" && ln -sT -- "$want" "$hk"; then
      echo "lane-launch-lib: lexicon validate pre-commit installed for $top ($hk -> $want)" >&3
    else
      echo "lane-launch-lib: could not install the lexicon validate pre-commit for $top ($hk)" >&3
    fi
  done
  return 0
}
