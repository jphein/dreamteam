#!/usr/bin/env bash
# lane-relaunch.sh — bring back every registered lane of THIS host that is not running (dreamteam issue 336).
#
# Why (2026-12-04 07:37): the fleet host rebooted, seven lane sessions ended, and nothing started them again until
# the lead did it by hand two and a half hours later. This is that hand procedure as a script: at boot (the user unit
# dreamteam-lane-relaunch.service) and by hand.
#
#   lane-relaunch.sh [--dry-run [--as-if-down]] [--only <name>] [--host-reason "YYYY-MM-DD: why"]
#   lane-relaunch.sh --session-keys [--dry-run] [--only <name>]
#
# --session-keys (friction row 2026-12-25 20:0x): for every registered lane of this host that is RUNNING (a Claude
# process under its session, as `already running` means), put the env file's placeholder ANTHROPIC_API_KEY into its
# tmux SESSION env through the launch's own helper, lane_session_key (the same allowlist, the same notes, never the
# value). Why: a pane teammate inherits the session env, and launch() writes the key only at new-session time, so a
# lane whose session was made before lane_session_key existed (dreamteam #545), or before the host's allowlist did,
# has none, and its named teammates start "Not logged in" while the pool is fine; nothing put it into a live session.
# After the write the helper reads the session env back and compares it, in memory, with the value it just set (round
# 2: a value already there never counts): `session key set`, or `session key NOT set: <the reason>` and exit 1 (no key
# in the env file, an unlisted or multi-line value, a failed write, or a read-back that differs). The value is never
# printed or logged, never leaves the helper's locals, and is never traced (the helper turns xtrace off). It starts,
# types into and ends nothing; a session without Claude in it is left alone, a parked lane, a lane that is down and
# another host's lane get nothing. Panes that already exist keep their own env: only panes made after it see the key. With --dry-run: one `would set` line per
# running lane, nothing written. --as-if-down does not go with it (exit 22).
#
# --as-if-down (only with --dry-run; Flow 86d17e27, 2026-12-22): the proof a reboot needs while every lane is up. A
# plain --dry-run stops at "already running" for a live lane, so it never reaches the checks a boot would run. With
# --as-if-down every lane is judged as if its tmux session were gone: parked, record, session id, directory,
# transcript and settings are all checked, and the line ends with what is there NOW ([now: running], [now: session
# without Claude], [now: down]). Nothing is started, typed or written but the run log.
#
# The run log (LANE_RELAUNCH_LOG, default ~/.claude/state/dreamteam/lane-relaunch.log): every line this script prints
# about a lane, every refusal before the loop, and one start and one end line per run go there too, each stamped
# with the time, the host and the mode (boot, hand, dry, dry-as-if-down). Why: a boot run's only record was the user
# journal, which rotates; on 2026-12-22 the unit's last run (12-10 23:47, status 0) could not be read back, and status
# 0 also covers "the script was not there after 120 s". Every line goes through scripts/lib/runlog_append.py, its own
# process under a 3 s time box (xreview r1 on PR 587): the directory chain must pass trusted_path.py's rule, the log is
# opened without following a symlink and the OPENED file must be a regular file of ours, rotation and append share
# one lock, and over 1 MiB the log is renamed to <log>.prev (one generation) only when <log>.prev is absent or a
# regular file of ours. A log that cannot be written is skipped silently: the log never stops a relaunch, and no
# signal from its write (SIGXFSZ) reaches this shell.
#
# It RESUMES (claude --resume <the record's sid>). Only a record with NO session id is started FRESH, the lane-launch.sh
# form without --sid (friction row 2026-12-30 16:46: after a cold boot two registered lanes were skipped for a missing
# id and stayed down two hours); the line and the brief both say that nothing was resumed, and the new session's own
# SessionStart hook writes its id into the record. A record whose session id cannot be resumed is still skipped, never
# started fresh: a conversation exists somewhere, and a person decides. To replace a lane's session with a fresh one,
# end the lane, then scripts/lane-launch.sh <name> --cwd DIR [--model M] [--brief ...] with no --sid.
#
# For every record of scripts/lane-registry.sh whose host is this host, in name order, ONE line says what happened:
#   parked                         never started (the record says so, or the parked-lanes file names it)
#   already running                its tmux session has a Claude process: nothing is touched (never started twice)
#   session exists, no Claude      a tmux session of that name is there without Claude in it: LEFT ALONE and said
#                                  (it may be a person's shell; this tool never types into or ends what it did not start)
#   not started: … on Opus         the record's model is not a claude-opus-* id (none is the fleet default); said on
#                                  stderr. Change the record: lane-registry.sh record <name> --model <a claude-opus id>
#   not started: ubox0 …           this host is ubox0, which carries no lane, and no dated --host-reason was given; stderr
#   not started: its settings …    the lane's sidecar <name>.settings is refused (lane_settings in the lib says why)
#   started fresh (no session …)   as "relaunched" below, for a record with no session id (see above)
#   not started: Claude (pid N) …  the record names no session id and an interactive Claude already runs in its directory, which
#                                  no other record's session id explains: it may be this lane, so no second one is started
#   skipped: …                     a cwd that is gone, a session id whose transcript is gone or is
#                                  NOT under the project dir of the record's own directory (see "What may be resumed")
#   relaunched, brief submitted    started in its own tmux session, and the one-line brief was typed and taken
#   relaunched, brief NOT …        started, but Claude did not show its prompt in time, the line is still in the box,
#                                  or no input box could be found on the screen afterwards (never read as "taken"),
#                                  or the box reader scripts/lib/pane_plain.py is missing (a broken install: nothing
#                                  is typed; the lib's log line names the file)
# How a lane is started (the lead's 12-04 procedure, verbatim):
#   tmux new-session -d -s <name> -c <cwd> "bash -lc '. ~/.config/claude-code/env.sh; claude --resume <sid>
#                                                     --permission-mode bypassPermissions --model <model>
#                                                     [--settings <registry dir>/<name>.settings]'"
# <model> is the record's, or the fleet default when it names none: always said, or the env file or the sidecar decides.
# On familiar `ionice -c3 nice -n 15` stands before claude (lane_prio in the lib).
# then, once the prompt is there, the brief: C-u, the text typed literally, a PAUSE of 2 s, Enter, and the input box
# read back. A line typed without the pause does not submit on Claude Code 2.1.335 and later (TOOLING-FRICTION rows
# ce77238, bbec73a); if the text is still in the box after Enter, Enter is pressed once more, and what is true then
# is what the line says. The box is read through scripts/lib/pane_plain.py (a faint suggestion is not typed text).
#
# What may be resumed, and what this is NOT. The registry is a convenience for ONE user id, never an authorization
# boundary: every process of this user can run `claude --resume <any of its session ids>` by itself, so the
# relaunch grants nothing the user id does not already have, and nothing here can keep one lane of this user from
# another's session. What the check below does is keep a STALE or MISTAKEN record from starting the wrong session
# in the wrong place. Claude Code keeps a session's transcript at
#   <projects>/<the directory it runs in, every character that is not a letter or a digit turned into ->/<sid>.jsonl
# The relaunch resumes a session ONLY when its transcript is a plain file under the project dir derived from the
# record's cwd AND the transcript's own first recorded cwd equals the record's cwd byte for byte (the dir name is
# a lossy key: /x/a_b and /x/a-b share one). Anything else is "a stale or foreign record": skipped, named.
# (`resumable` in scripts/lib/lane-launch-lib.sh, shared with scripts/lane-launch.sh, which is how a lane is
# started and REGISTERED in the first place.)
#
# The pane. The new session's pane id (%N, from `new-session -P -F '#{pane_id}'`) is taken once and EVERY capture
# and keystroke targets it: a window or pane that becomes active in that session meanwhile is never typed into, and
# "brief submitted" is said only about the pane this run started.
#
# The lock covers relaunch runs only. The lead's own launch does not take it and does not need to: tmux refuses a
# second session of the same name, a lane that is already running is never touched, and a session of the lane's
# name without Claude in it is left alone and said. If this run wins the race against a launch by hand, the lane
# is running, resumed from its record, and the hand launch's new-session fails with "duplicate session".
# The lock file is opened only after the registry dir has passed `lane-registry.sh trust`, so nobody else can have
# put a symlink or another file at its name.
#
# Under systemd the tmux SERVER this may have to start must not live in the unit's control group (a oneshot's group
# is ended when it finishes): tmux is started through `systemd-run --user --scope` when that is available.
# Session crons (Flow 7fbc9806, Sen 2026-12-10 20:10). Claude Code keeps a CronCreate job in the session's memory only,
# so it ends with the session. A relaunch BY HAND (--only) follows a session someone ended on purpose, and on
# 2026-12-10 money held five crons that the exit would have dropped. So --only starts a lane only when it has dumped
# them first to <its cwd>/scratch/rearm-crons-<today>.md: a regular file of ours, not empty, at most
# LANE_RELAUNCH_REARM_MAX_S old (default 7200 s); a lane that holds none writes "none". Its brief then ends with
# "Re-arm your session crons from <that file> now, then CronList to confirm." The boot path (no --only) is unchanged:
# after a reboot no dump can exist.
# A run that relaunched a lane ends with scripts/lane-model-check.sh --local (Flow b6616c9d): this host's lanes, their pane
# titles and records, on Opus or named. Its line goes to stderr and the run log; it never changes the exit code.
# One run at a time (a lock in the registry dir; a second run exits 75). Records that are refused are named and
# skipped. The CHECK line lane-liveness is written at the end by `lane-registry.sh check`.
# Exit: 0 every lane is running, parked or was relaunched with its brief · 1 at least one lane could not be brought
# back or its brief did not land · 22 bad arguments · 75 another run holds the lock.
set -uo pipefail
ROOT="${CLAUDE_PLUGIN_ROOT:-$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)}"
REG="$ROOT/scripts/lane-registry.sh"
DIR="${DREAMTEAM_LANE_REGISTRY:-$HOME/.claude/state/dreamteam/lanes}"
ENVF="${LEAD_LAUNCH_ENV:-$HOME/.config/claude-code/env.sh}"
PROJECTS="${DREAMTEAM_CLAUDE_PROJECTS:-$HOME/.claude/projects}"
PANE_PLAIN="${DREAMTEAM_PANE_PLAIN:-$ROOT/scripts/lib/pane_plain.py}"
READY_S="${LANE_RELAUNCH_READY_S:-90}"; PAUSE_S="${LANE_RELAUNCH_PAUSE_S:-2}"; STEP_S="${LANE_RELAUNCH_STEP_S:-1}"
REARM_MAX_S="${LANE_RELAUNCH_REARM_MAX_S:-7200}"
RUNLOG="${LANE_RELAUNCH_LOG:-$HOME/.claude/state/dreamteam/lane-relaunch.log}"
MODE=run
# logline <text>: one stamped line into the run log; never fails the run (see the header)
logline() {
  [ -n "$RUNLOG" ] || return 0
  timeout -k 1 3 python3 -I "$ROOT/scripts/lib/runlog_append.py" "$RUNLOG" "$(date '+%F %T%z') ${HOST:-?} $MODE $1" </dev/null >/dev/null 2>&1 || true; }
say() { echo "$1"; logline "$1"; }
HOST="${DREAMTEAM_CHECK_HOST:-$(hostname -s 2>/dev/null || hostname 2>/dev/null || echo unknown)}"; HOST=$(printf '%s' "$HOST" | tr 'A-Z' 'a-z')
BRIEF="${LANE_RELAUNCH_BRIEF:-You were relaunched after a restart of $HOST ($(date '+%a %m-%d %H:%M')). Read your HANDOFF and your mail, then continue where you were.}"
fail() { echo "lane-relaunch: $1" >&2; logline "refused: $1 (exit ${2:-1})"; exit "${2:-1}"; }
. "$ROOT/scripts/lib/lane-launch-lib.sh" || fail "no lane-launch-lib.sh beside this script"     # tm, typed, ready, resumable, launch, brief

DRY=0; ONLY=""; DOWN=0; KEYS=0; HREASON=""; started=0
while [ "$#" -gt 0 ]; do
  case "$1" in
    --dry-run) DRY=1; shift ;;
    --as-if-down) DOWN=1; shift ;;
    --session-keys) KEYS=1; shift ;;
    --host-reason) [ "$#" -ge 2 ] || fail "--host-reason needs a value" 22; HREASON=$2; shift 2 ;;
    --only) [ "$#" -ge 2 ] && [[ "$2" =~ ^[A-Za-z0-9][A-Za-z0-9_.-]{0,62}$ ]] || fail "--only needs a plain lane name" 22; ONLY=$2; shift 2 ;;
    *) fail "usage: lane-relaunch.sh [--dry-run [--as-if-down]] [--only <name>] [--host-reason \"YYYY-MM-DD: why\"] | --session-keys [--dry-run] [--only <name>]" 22 ;;
  esac
done
[ "$DOWN" = 0 ] || [ "$DRY" = 1 ] || fail "--as-if-down goes only with --dry-run" 22
[ "$KEYS" = 0 ] || [ "$DOWN" = 0 ] || fail "--session-keys does not go with --as-if-down" 22
[ "$KEYS" = 0 ] || [ -z "$HREASON" ] || fail "--session-keys does not go with --host-reason" 22
if [ "$DRY" = 1 ]; then MODE=dry; [ "$DOWN" = 0 ] || MODE=dry-as-if-down; elif [ -n "$ONLY" ]; then MODE=hand; else MODE=boot; fi
[ "$KEYS" = 0 ] || { if [ "$DRY" = 1 ]; then MODE=dry-keys; else MODE=keys; fi; }
[[ "$ENVF" =~ ^/[A-Za-z0-9_./-]+$ ]] || fail "the env file path is not plain" 22
[[ "$READY_S" =~ ^[0-9]+$ ]] && [[ "$PAUSE_S" =~ ^[0-9]+(\.[0-9]+)?$ ]] && [[ "$STEP_S" =~ ^[0-9]+(\.[0-9]+)?$ ]] || fail "the wait settings must be numbers" 22
# read only by --only (xreview r1 on PR 380: a bad value must not stop the boot path, which never uses it)
[ -z "$ONLY" ] || [[ "$REARM_MAX_S" =~ ^[0-9]+$ ]] || fail "LANE_RELAUNCH_REARM_MAX_S must be a number of seconds" 22
case "$BRIEF" in *$'\n'*|*$'\r'*|"") fail "the brief must be one line" 22 ;; esac
[ -x "$REG" ] || [ -f "$REG" ] || fail "no lane-registry.sh beside this script"

why=$(bash "$REG" trust 2>&1) || fail "${why#lane-registry: }"
LOCK="$DIR/.relaunch.lock"
[ ! -L "$LOCK" ] || fail "the lock file is a symlink: refused"
exec 9>> "$LOCK" || fail "the lock file could not be opened"
flock -n 9 || fail "another relaunch run holds the lock" 75
logline "run start (pid $$${ONLY:+, only $ONLY})"

# rearm_dump <cwd>: prints the cron dump the lane wrote before it was ended and exits 0, or prints today's name and
# exits 1. Fresh: a regular file of ours, not a link, not empty, written between now and REARM_MAX_S ago (never in
# the future: xreview r1 on PR 380). Yesterday's name counts too, under the same age limit, so a dump written just
# before midnight still serves a relaunch just after it.
rearm_dump() { local f d m now; now=$(date +%s)
  # yesterday as a CALENDAR date (r2 on 380): now - 86400 s skips one across a spring-forward night
  local today; today=$(date -d "@$now" +%F)
  for d in "$today" "$(date -d "$today -1 day" +%F)"; do
    f="$1/scratch/rearm-crons-$d.md"
    [ -f "$f" ] && [ ! -L "$f" ] && [ -O "$f" ] && [ -s "$f" ] || continue
    m=$(stat -c %Y -- "$f" 2>/dev/null) || continue
    [ "$m" -le "$now" ] && [ $(( now - m )) -le "$REARM_MAX_S" ] && { printf '%s' "$f"; return 0; }
  done
  printf '%s' "$1/scratch/rearm-crons-$today.md"; return 1; }
BRIEF0=$BRIEF
FRESH_NOTE="No session id was recorded for this lane, so this is a NEW session and nothing was resumed."
# as if down: what is there NOW ends every line of a lane (xreview r1+r2 on PR 587: parked, --only and refused records too).
# alive and has-session read tmux by the lane's name alone, so a refused record gets its note too.
now_of() {   # now_of <name> [session]
  [ "$DOWN" = 1 ] || return 0
  if bash "$REG" alive "$1"; then printf ' [now: running]'
  elif tm has-session -t "=${2:-$1}" 2>/dev/null; then printf ' [now: session without Claude]'
  else printf ' [now: down]'; fi; }
rc=0; n=0
while IFS= read -r name; do
  [ -n "$name" ] || continue
  [ -z "$ONLY" ] || [ "$name" = "$ONLY" ] || continue
  rec=$(bash "$REG" get "$name" 2>/dev/null) || { n=$((n + 1)); say "lane $name: record refused, skipped (lane-registry.sh get $name says why)$(now_of "$name")"; rc=1; continue; }
  val() { printf '%s\n' "$rec" | sed -n "s/^$1=//p" | head -n 1; }
  [ "$(val host)" = "$HOST" ] || continue                 # another host's lane: not a word, not a keystroke
  n=$((n + 1))
  cwd=$(val cwd); sid=$(val sid); model=$(val model); ses=$(val session); ses=${ses:-$name}   # session=: Flow deeae0d0
  now=$(now_of "$name" "$ses")
  if [ "$(bash "$REG" list 2>/dev/null | awk -F '\t' -v n="$name" '$1 == n { print $3 }')" = yes ]; then
    if [ "$KEYS" = 1 ]; then say "lane $name: parked: nothing set"
    elif [ -n "$ONLY" ]; then say "lane $name: not started: lane is parked$now"; else say "lane $name: parked$now"; fi   # Flow f6601a3e
    continue
  fi
  if [ "$KEYS" = 1 ]; then
    if bash "$REG" alive "$name"; then
      if [ "$DRY" = 1 ]; then say "lane $name: would set the session key"; continue; fi
      # set only when the helper wrote it in THIS run and read the same value back (r2 finding 1): its status and its
      # result both; the comparison is the helper's, in memory, so the value never reaches this script
      LANE_SESSION_KEY_RESULT=""
      if LANE_SESSION_KEY_READBACK=1 lane_session_key "$ses" 9>&- && [ "$LANE_SESSION_KEY_RESULT" = verified ]; then
        say "lane $name: session key set"
      else
        case "$LANE_SESSION_KEY_RESULT" in
          none)      why="the env file sets no ANTHROPIC_API_KEY" ;;
          multiline) why="the env file's value spans more than one line" ;;
          unlisted)  why="the env file's value is not a listed placeholder" ;;
          set-failed) why="the session env could not be written" ;;
          readback-failed) why="the session env does not hold the value just set" ;;
          *)         why="the helper gave no result" ;;
        esac
        say "lane $name: session key NOT set: $why"; rc=1
      fi
    elif tm has-session -t "=$ses" 2>/dev/null; then say "lane $name: session exists, no Claude in it: left alone"
    else say "lane $name: not running: nothing to set"; fi
    continue
  fi
  if [ "$DOWN" = 0 ]; then
    if bash "$REG" alive "$name"; then say "lane $name: already running"; continue; fi
    if tm has-session -t "=$ses" 2>/dev/null; then say "lane $name: session exists, no Claude in it: left alone"; rc=1; continue; fi
  fi
  lane_model_ok "$model" || { say "lane $name: not started: its record says $model, and $LANE_MODEL_RULE$now" >&2; rc=1; continue; }
  lane_host_ok "$HOST" "$HREASON" || { say "lane $name: not started: $LANE_HOST_RULE$now" >&2; rc=1; continue; }
  ! lane_host_is_ubox0 "$HOST" || say "lane $name: on $HOST, reason given: $HREASON" >&2
  [ -d "$cwd" ] || { say "lane $name: skipped: its directory $cwd is not there$now"; rc=1; continue; }
  if [ -z "$sid" ] && [ "$DOWN" = 0 ]; then p=$(bash "$REG" indir "$name" 2>/dev/null); st=$?
    [ "$st" -le 1 ] || { say "lane $name: not started: cannot tell whether Claude already runs in its directory $cwd (lane-registry.sh indir: exit $st), and the record names no session"; rc=1; continue; }
    [ "$st" = 1 ] || { shared=""; set -f
    case "$p" in *" "*) for t in ${p#* }; do shared="$shared${shared:+,} lane ${t%%:*}"; case "$t" in *:other) shared="$shared (its record names another session)" ;; esac; done ;; esac; set +f
    say "lane $name: not started: Claude (pid ${p%% *}) already runs in its directory $cwd and the record names no session: if that is the lane, record its id (lane-registry.sh record $name --sid ...)${shared:+; recorded in this directory too, so it may be one of these:$shared}"; rc=1; continue; }
  fi
  if [ -n "$sid" ]; then resumable "$cwd" "$sid"; else true; fi     # no session id: nothing to resume, a fresh start
  case "$?" in
    0) ;;
    1) say "lane $name: skipped: session ${sid%%-*} has no transcript on this host (a stale record)$now"; rc=1; continue ;;
    *) say "lane $name: skipped: session ${sid%%-*} was not made in this lane's directory $cwd (a stale or foreign record)$now"; rc=1; continue ;;
  esac
  if ! st=$(lane_settings "$name"); then say "lane $name: not started: its settings file $DIR/$name.settings is refused$now"; rc=1; continue; fi
  BRIEF=$BRIEF0; dump=""; did="relaunched (resume ${sid%%-*})"
  [ -n "$sid" ] || { did="started fresh (no session id recorded)"; BRIEF="$BRIEF0 $FRESH_NOTE"; }
  if [ -n "$ONLY" ]; then
    if ! dump=$(rearm_dump "$cwd"); then
      say "lane $name: not started: no fresh cron dump at $dump (the lane writes its CronList there before it is ended; none: write none)$now"; rc=1; continue
    fi
    BRIEF="$BRIEF Re-arm your session crons from $dump now, then CronList to confirm."
    case "$BRIEF" in *[[:cntrl:]]*) say "lane $name: not started: the brief with the dump path is not one plain line$now"; rc=1; continue ;; esac
  fi
  if [ "$DRY" = 1 ]; then w="would relaunch (resume ${sid%%-*} in"; [ -n "$sid" ] || w="would start fresh (no session id recorded, in"
    say "lane $name: $w $cwd${model:+, model $model}${st:+, settings $st}${dump:+, crons from $dump})$now"; continue; fi
  if ! pane=$(launch "$name" "$cwd" "$sid" "$model" "$ses"); then say "lane $name: tmux could not start its session"; rc=1; continue; fi
  started=$((started + 1))
  [[ "$pane" =~ ^%[0-9]+$ ]] || { say "lane $name: $did, brief NOT typed: tmux did not name the new pane"; rc=1; continue; }
  brief "$pane"
  case "$?" in
    0) say "lane $name: $did, brief submitted" ;;
    1) say "lane $name: $did, brief NOT typed: no prompt after ${READY_S} s"; rc=1 ;;
    3) say "lane $name: $did, brief NOT confirmed: no input box on its screen after Enter"; rc=1 ;;
    4) say "lane $name: $did, brief NOT confirmed: no parser"; rc=1 ;;
    *) say "lane $name: $did, brief NOT submitted: the line is still in the input box"; rc=1 ;;
  esac
done < <(for f in "$DIR"/*.lane; do [ -e "$f" ] || [ -L "$f" ] || continue; b=${f##*/}; printf '%s\n' "${b%.lane}"; done | LC_ALL=C sort)
# an explicit --only that matches no lane of this host is a failure, never "no lane is registered" (xreview r3 on PR 587).
# Flow f6601a3e: before that line, one line per reason that holds for a lane with no record here at all (a record for
# another host is a record: it keeps the one line): the parked-lanes file names it, and it has no registry record.
if [ "$n" -eq 0 ] && [ -n "$ONLY" ]; then
  if [ ! -e "$DIR/$ONLY.lane" ] && [ ! -L "$DIR/$ONLY.lane" ]; then
    if bash "$REG" parked "$ONLY" 2>/dev/null; then say "lane $ONLY: lane is parked"; fi
    say "lane $ONLY: lane has no registry record"
  fi
  say "lane-relaunch: no lane named $ONLY is registered for $HOST: nothing done"; rc=1
elif [ "$n" -eq 0 ]; then say "lane-relaunch: no lane is registered for $HOST"; fi
[ "$DRY" = 1 ] || [ "$KEYS" = 1 ] || bash "$REG" check >/dev/null 2>&1 || true
if [ "$started" -gt 0 ]; then
  lm=$(DREAMTEAM_LANE_MODEL_LOCAL="$HOST" timeout -k 2 60 bash "$ROOT/scripts/lane-model-check.sh" --local 2>&1 9>&-) || :
  say "${lm:-lane-model: the check gave no answer}" >&2
fi
logline "run end (exit $rc, $n lane(s) of this host)"
exit "$rc"
