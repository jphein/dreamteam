#!/usr/bin/env bash
# lane-registry.sh — one record per lane: where it runs and how to bring it back (dreamteam issue 336).
#
# Why (2026-12-04 07:37): a reboot of the fleet host ended every lane session there and nothing brought them back.
# The lead's own session had a record and a watchdog; the lanes had neither, and the mail bridge went on showing
# them "present" (a mailbox is a file, not a session), so mail to them sat unread for two hours.
#
#   lane-registry.sh record <name> [--cwd DIR] [--sid UUID] [--pane S:W.P] [--model M] [--parked yes|no]
#                                    register a lane or change its record (lane-launch.sh; by hand). A field that
#                                    is not named keeps its value; --sid "", --pane "" and --model "" clear theirs
#   lane-registry.sh record --hook   SessionStart hook: refresh the record of the lane THIS session runs as (its
#                                    session id, pane, model, and the directory that session's TRANSCRIPT is keyed
#                                    on; when that cannot be read nothing is written and one line goes to
#                                    ~/.claude/state/dreamteam/lane-registry.log). At source clear it takes the
#                                    marker its SessionEnd half left: the same Claude process (pid and start time)
#   lane-registry.sh record --hook-end   SessionEnd hook, /clear only: mark which lane THIS Claude process ran
#   lane-registry.sh list [--all]    this host's records, one tab-separated line each (name, parked, sid, cwd, model)
#   lane-registry.sh get <name>      one record as it is stored
#   lane-registry.sh parked <name>   exit 0 when that lane is parked (its record, or the parked-lanes file), record or not
#   lane-registry.sh forget <name>   remove a record (and its settings sidecar <name>.settings, lane-launch-lib.sh)
#   lane-registry.sh alive <name>    exit 0 only when an interactive Claude in some pane of this tmux server runs the session the
#                                    record names (sid=, by that Claude's own sessions file), or its tmux session exists AND a Claude process runs in one of its panes; 1 otherwise. THE instrument for "is this lane there": a
#                                    mailbox, a socket, a pane position or a session name alone never answers it
#   lane-registry.sh trust           exit 0 only when the registry dir and every directory above it can be believed
#   lane-registry.sh check           CHECK lane-liveness[-<host>]: every registered, unparked lane of this host is
#                                    alive, else fail naming the ones that are not (docs/CHECKS.md)
#                                    (the line also counts 'N of M lanes scoped': running lanes in their own
#                                    lane-<name>.scope; a count only, it never changes the status)
#
# A record is $DIR/<name>.lane (0600, written whole to a temp file and renamed), KEY=VALUE lines that nobody sources:
#   name=    the lane's name = its tmux session name
#   host=    the host it runs on (a record synced or copied from another host is never acted on here)
#   pane=    the tmux pane it was last seen in (session:window.pane)
#   cwd=     the directory its Claude Code runs in
#   sid=     its Claude Code session id (what `claude --resume` takes)
#   model=   the model it was last started with, or empty (resume then keeps the session's own)
#   parked=  yes|no. A lane named in the parked-lanes file is parked whatever the record says
#   updated= when the record was last written
#
# Who gets a record. REGISTRATION IS EXPLICIT: `record <name>` (scripts/lane-launch.sh, the lead's way to start a
# lane, does it), or the name stands in
# `.laneRegistry.lanes` of the host's config. The hook only REFRESHES such a lane: a tmux session nobody registered
# (one a person opened) is never written down, so the boot relaunch can never start something nobody asked for.
# The lead is never a lane (`spire`, $DREAMTEAM_LEAD_SESSION). The session's name comes from tmux, asked about the
# hook's own pane; no variable can say who a session is.
#
# A record that is not in this exact form (a symlink, an unknown or doubled key, a value outside its pattern, a
# name that is not the file's, the lead's name, a file that is not this user's or that others can write) is REFUSED
# by every reader, named on stderr, and never acted on.
#
# The registry dir is trusted or nothing is read (scripts/lib/trusted_path.py, every verb, and the relaunch through
# the verb `trust`; `alive` with a dir it cannot believe reads no record and answers by the session name alone):
# the dir and EVERY directory above it must be a real directory (a symlink
# anywhere refuses), this user's or root's, and writable by nobody else (sticky and the user's private group are
# the two stated exceptions there). Whoever could rename one component could hand us another registry.
#
# What `alive` is NOT: an authorization. It is an instrument for "is a Claude process there": a process can give
# itself the name `claude`, and write any sessions file of this user's (the session id alive matches comes from one),
# and a process fact says nothing about whether it answers.
# Nothing may be allowed because `alive` said yes. What the relaunch may resume is decided by the record's
# directory (lane-relaunch.sh: the session's transcript must live under THAT directory's project dir), never by
# this verb. The registry is a convenience for ONE user id, never an authorization boundary: every process of this
# user can write a record and can resume any of the user's sessions without it. The checks here keep a stale,
# damaged or foreign-host record from being acted on; they do not protect one lane of this user from another.
# Exit: 0 ok · 1 not there / not alive / a failed write · 22 bad arguments. The hook form always exits 0.
set -uo pipefail
ROOT="${CLAUDE_PLUGIN_ROOT:-$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)}"
DIR="${DREAMTEAM_LANE_REGISTRY:-$HOME/.claude/state/dreamteam/lanes}"
PARKED_FILE="${DREAMTEAM_PARKED_LANES:-$HOME/.claude/scripts/parked-lanes.txt}"
LEAD="${DREAMTEAM_LEAD_SESSION:-spire}"
HOST="${DREAMTEAM_CHECK_HOST:-$(hostname -s 2>/dev/null || hostname 2>/dev/null || echo unknown)}"; HOST=$(printf '%s' "$HOST" | tr 'A-Z' 'a-z')
TRUST="$ROOT/scripts/lib/trusted_path.py"; MYUID=$(id -u)
LR_TRUSTED=0                     # set to 1 below only when trust_dir passed in THIS run (never taken from the environment)
PROJECTS="${DREAMTEAM_CLAUDE_PROJECTS:-$HOME/.claude/projects}"
SESSIONS="${DREAMTEAM_CLAUDE_SESSIONS:-$HOME/.claude/sessions}"
HOOKLOG="${DREAMTEAM_LANE_REGISTRY_LOG:-$HOME/.claude/state/dreamteam/lane-registry.log}"
CLEARD="${DREAMTEAM_LANE_CLEAR_DIR:-${XDG_RUNTIME_DIR:+$XDG_RUNTIME_DIR/dreamteam-lane-clear}}"   # /clear markers: this host's tmpfs, never synced
tm() { tmux ${DREAMTEAM_TMUX_SOCKET:+-L "$DREAMTEAM_TMUX_SOCKET"} "$@"; }

RX_NAME='^[A-Za-z0-9][A-Za-z0-9_.-]{0,62}$'
RX_HOST='^[a-z0-9][a-z0-9.-]{0,62}$'
RX_PANE='^[A-Za-z0-9_.-]+:[0-9]+\.[0-9]+$'
RX_CWD='^/[A-Za-z0-9_./ +@-]*$'
RX_SID='^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$'
RX_MODEL='^[A-Za-z0-9][][A-Za-z0-9_.:-]{0,62}$'
RX_TIME='^[0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9]{2}:[0-9]{2}:[0-9]{2}[+-][0-9]{2}:?[0-9]{2}$'

usage() { sed -n '8,23p' "${BASH_SOURCE[0]}" | sed 's/^# \{0,1\}//' >&2; exit 22; }
fail() { echo "lane-registry: $1" >&2; exit "${2:-1}"; }
case "$HOST" in *[!a-z0-9.-]*|"") fail "the host name '$HOST' is not plain" 22 ;; esac

# trust_dir [--create]: 0 when the registry dir can be believed. With no dir yet there is nothing to read (0), and
# --create makes it (0700) after the part of the chain that exists has passed.
trust_dir() {
  local why
  if [ ! -e "$DIR" ] && [ ! -L "$DIR" ]; then
    [ "${1:-}" = --create ] || return 0
    why=$(timeout --kill-after=1 5 python3 -I "$TRUST" dir --existing "$DIR" 2>&1) || { echo "lane-registry: the registry dir $DIR: ${why:-the check did not run}: refused" >&2; return 1; }
    ( umask 077; mkdir -p -- "$DIR" ) 2>/dev/null || { echo "lane-registry: no registry dir $DIR" >&2; return 1; }
  fi
  why=$(timeout --kill-after=1 5 python3 -I "$TRUST" dir "$DIR" 2>&1) || { echo "lane-registry: the registry dir $DIR: ${why:-the check did not run}: refused" >&2; return 1; }
}
# record_lock: a record is read, changed and written back; two writers (the lead's launch and the lane's own
# SessionStart hook) must not interleave, or the later write silently undoes the earlier one's field.
record_lock() {
  [ -d "$DIR" ] || return 0            # no registry yet: there is no record to read, and the first write makes the dir
  [ ! -L "$DIR/.record.lock" ] || return 1
  exec 8>> "$DIR/.record.lock" || return 1
  flock -w 10 8
}
# Three facts about Claude Code, MEASURED 2026-12-05 on version 2.1.334 (two real `claude -p` runs with a hook that
# logged its payload); the rule below rests on them, so measure again when the version moves:
#   1. At the SessionStart of a NEW session (source "startup") its transcript file does not exist yet.
#   2. A session started through a path that reaches its directory by a symlink is keyed on the PHYSICAL path, and
#      the payload's cwd is the physical path. (A transcript keyed on a symlink spelling is an older start's
#      artefact; it corrects itself the next time that lane starts a new session.)
#   3. `claude --resume <sid>` from ANOTHER directory works: the session is found by its id, goes on appending to
#      its ORIGINAL transcript under the original key, and the payload's transcript_path then names a file that is
#      never made. So the file found by the session id is the key, never the payload's path on a resume.
# session_dir <sid> <payload cwd> <payload transcript_path> <payload source>: sets SD_CWD to the directory that
# session is keyed on, or returns 1 with the reason in SD_WHY.
#   - exactly ONE transcript <projects>/*/<sid>.jsonl exists, a plain file in a plain dir: its first recorded cwd
#     (scripts/lib/transcript_cwd.py). Measured 2026-12-05 on Claude Code 2.1.334: a session resumed from another
#     directory keeps appending to that one file, and the hook's own transcript_path then names a file that is
#     never made; so the file found by its id is the key, not the payload and not this process's directory.
#   - NO transcript exists and the payload says source "startup": a new session, whose transcript is not written
#     yet when this hook runs (measured, same day). Then Claude Code's own statement is taken: the payload cwd,
#     and only when the payload transcript_path is exactly <projects>/<the key derived from that cwd>/<sid>.jsonl.
#   - anything else (two transcripts with that id, an unreadable one, a resume with none): nothing.
# The trust boundary. The payload on stdin is Claude Code's own, as for every SessionStart hook. An actor running as
# this user who forges it can already resume any of the user's sessions without this hook; nothing here defends
# against that. The transcript_path equality guards against a STALE or inconsistent payload (a path that is not
# where that cwd is keyed), it is not authentication.
session_dir() {
  local -a f=(); local x key
  SD_CWD=""; SD_WHY=""
  for x in "$PROJECTS"/*/"$1.jsonl"; do [ -e "$x" ] || [ -L "$x" ] || continue; f+=("$x"); done
  case "${#f[@]}" in
    1) [ ! -L "${f[0]%/*}" ] || { SD_WHY="its transcript's project dir is a symlink"; return 1; }
       # the reader gets the exact path enumerated above and opens it ONCE, without following a symlink, and checks
       # what it opened (a regular file of this user): nothing checked here about the name is relied on there
       SD_CWD=$(timeout --kill-after=1 3 python3 -I "$ROOT/scripts/lib/transcript_cwd.py" "${f[0]}" 2>/dev/null) || { SD_WHY="its transcript cannot be read as this user's plain file, or names no starting directory"; return 1; } ;;
    0) [ "$4" = startup ] || [ "$4" = clear ] || { SD_WHY="no transcript of it on this host, and it is not a new session"; return 1; }
       key=$(printf '%s' "$2" | LC_ALL=C sed 's/[^A-Za-z0-9]/-/g')
       [ -n "$2" ] && [ "$3" = "$PROJECTS/$key/$1.jsonl" ] || { SD_WHY="a new session whose payload does not say where it will be keyed"; return 1; }
       SD_CWD=$2 ;;
    *) SD_WHY="${#f[@]} transcripts carry its id"; return 1 ;;
  esac
  [[ "$SD_CWD" =~ $RX_CWD ]] && [[ "$SD_CWD" != *..* ]] || { SD_WHY="its directory is not a plain path"; SD_CWD=""; return 1; }
}
hooklog() { printf '%s hook %s: %s\n' "$(date +%Y-%m-%dT%H:%M:%S%:z)" "$1" "$2" >> "$HOOKLOG" 2>/dev/null || true; }
# read_record <name>: sets R_name … R_updated from $DIR/<name>.lane; returns 1 (reason on stderr) when it is not a
# record in the exact form. Nothing is sourced or evaluated: each line is matched, key by key.
read_record() {
  local f="$DIR/$1.lane" line k v n=0 seen=" "
  R_name=""; R_host=""; R_pane=""; R_cwd=""; R_sid=""; R_model=""; R_parked=""; R_updated=""
  [ ! -L "$f" ] && [ -f "$f" ] && [ -r "$f" ] || { echo "lane-registry: $f is not a plain readable file: refused" >&2; return 1; }
  line=$(stat -c '%u %a' -- "$f" 2>/dev/null) && [ "${line%% *}" = "$MYUID" ] && [[ "${line##* }" =~ ^[0-7]+$ ]] && (( (8#${line##* } & 8#022) == 0 )) || {
    echo "lane-registry: $f is not this user's file, or others can write it: refused" >&2; return 1; }
  while IFS= read -r line || [ -n "$line" ]; do
    n=$((n + 1)); [ "$n" -le 16 ] || { echo "lane-registry: $f has too many lines: refused" >&2; return 1; }
    k=${line%%=*}; v=${line#*=}
    [ "$k" != "$line" ] || { echo "lane-registry: $f line $n is not KEY=VALUE: refused" >&2; return 1; }
    case "$seen" in *" $k "*) echo "lane-registry: $f holds $k twice: refused" >&2; return 1 ;; esac
    seen="$seen$k "
    case "$k" in
      name)    [[ "$v" =~ $RX_NAME ]] || { echo "lane-registry: $f: bad name: refused" >&2; return 1; }; R_name=$v ;;
      host)    [[ "$v" =~ $RX_HOST ]] || { echo "lane-registry: $f: bad host: refused" >&2; return 1; }; R_host=$v ;;
      pane)    [ -z "$v" ] || [[ "$v" =~ $RX_PANE ]] || { echo "lane-registry: $f: bad pane: refused" >&2; return 1; }; R_pane=$v ;;
      cwd)     [[ "$v" =~ $RX_CWD ]] && [[ "$v" != *..* ]] || { echo "lane-registry: $f: bad cwd: refused" >&2; return 1; }; R_cwd=$v ;;
      sid)     [ -z "$v" ] || [[ "$v" =~ $RX_SID ]] || { echo "lane-registry: $f: bad sid: refused" >&2; return 1; }; R_sid=$v ;;
      model)   [ -z "$v" ] || [[ "$v" =~ $RX_MODEL ]] || { echo "lane-registry: $f: bad model: refused" >&2; return 1; }; R_model=$v ;;
      parked)  [ "$v" = yes ] || [ "$v" = no ] || { echo "lane-registry: $f: parked is not yes or no: refused" >&2; return 1; }; R_parked=$v ;;
      updated) [[ "$v" =~ $RX_TIME ]] || { echo "lane-registry: $f: bad updated: refused" >&2; return 1; }; R_updated=$v ;;
      *)       echo "lane-registry: $f: unknown key '$k': refused" >&2; return 1 ;;
    esac
  done < "$f"
  [ "$R_name" = "$1" ] || { echo "lane-registry: $f names '$R_name', not $1: refused" >&2; return 1; }
  [ "$R_name" != "$LEAD" ] && [ "$R_name" != spire ] || { echo "lane-registry: $f names the lead, which is never a lane: refused" >&2; return 1; }
  [ -n "$R_host" ] && [ -n "$R_cwd" ] && [ -n "$R_parked" ] || { echo "lane-registry: $f lacks host, cwd or parked: refused" >&2; return 1; }
}
write_record() {   # from the R_ variables; atomic, 0600
  local tmp
  umask 077; trust_dir --create || return 1
  tmp=$(mktemp "$DIR/.lane.XXXXXX" 2>/dev/null) || { echo "lane-registry: no temp file in $DIR" >&2; return 1; }
  printf 'name=%s\nhost=%s\npane=%s\ncwd=%s\nsid=%s\nmodel=%s\nparked=%s\nupdated=%s\n' \
    "$R_name" "$R_host" "$R_pane" "$R_cwd" "$R_sid" "$R_model" "$R_parked" "$(date +%Y-%m-%dT%H:%M:%S%:z)" > "$tmp" \
    && mv -T -f -- "$tmp" "$DIR/$R_name.lane" 2>/dev/null || { rm -f -- "$tmp"; echo "lane-registry: the record could not be written" >&2; return 1; }
}
names() {          # every record file's name, sorted (the file's name, not what it claims)
  local f b
  for f in "$DIR"/*.lane; do [ -e "$f" ] || [ -L "$f" ] || continue; b=${f##*/}; b=${b%.lane}; [[ "$b" =~ $RX_NAME ]] && printf '%s\n' "$b"; done | LC_ALL=C sort
}
is_parked() {      # is_parked <name>: the record says so (R_parked), or the parked-lanes file names it
  [ "${R_parked:-no}" = yes ] && return 0
  [ -f "$PARKED_FILE" ] && [ ! -L "$PARKED_FILE" ] && grep -qxF -- "$1" <(sed -e 's/#.*//' -e 's/[[:space:]]*$//' -e 's/^[[:space:]]*//' "$PARKED_FILE" 2>/dev/null)
}
# cc_pid <pid> [interactive]: that process is Claude Code, known by what /proc/<pid>/exe points at: a binary named
# claude, or <...>/claude/versions/<N.N.N> (how the native install runs it), or node running
# .../@anthropic-ai/claude-code/cli.js (an npm install), with the " (deleted)" the kernel adds once
# an update replaced the file. NEVER by its comm: since 2.1.334 the comm IS the version (2.1.345 on 2026-12-11), and
# the comm == "claude" test read 0 of 7 lanes running while all 7 ran (lane-liveness 2026-12-10 23:56 to 12-11 08:0x;
# memory reference_claude_process_comm_is_version). An exe that cannot be read is not a Claude: nothing is guessed
# from a name. With "interactive", a run whose command line holds -p or --print before any -- (a headless run) does not count.
cc_pid() {
  local root="${DREAMTEAM_LANE_PROC_ROOT:-/proc}" x a cli=0
  x=$(readlink -- "$root/$1/exe" 2>/dev/null) || return 1
  x=${x% (deleted)}
  if [[ "$x" =~ ^/.*/claude$ ]] || [[ "$x" =~ ^/.*/claude/versions/[0-9]+\.[0-9]+\.[0-9]+$ ]]; then cli=1
  elif [[ "$x" =~ ^/.*/node[0-9.]*$ ]]; then        # an npm install: node running the package's cli.js (xreview r1 #1)
    [ -r "$root/$1/cmdline" ] || return 1
    while IFS= read -r -d '' a; do [[ "$a" =~ /@anthropic-ai/claude-code/cli\.m?js$ ]] && { cli=1; break; }; done < "$root/$1/cmdline"
  fi
  [ "$cli" = 1 ] || return 1
  [ "${2:-}" = interactive ] || return 0
  [ -r "$root/$1/cmdline" ] || return 1
  while IFS= read -r -d '' a; do case "$a" in --) return 0 ;; -p|--print) return 1 ;; esac; done < "$root/$1/cmdline"
  return 0
}
# sid_of <pid>: SID_OF is the session id that process's own sessions file names (<sessions>/<pid>.json, which Claude
# Code 2.1.x writes for every interactive session), read as lead-watchdog's session_meta() reads it: a plain file, not
# a symlink, opened ONCE; the open descriptor a regular file of this user's, at most 64 KiB; the bytes unchanged to
# lib/session_meta.py (one strict JSON document, kind "interactive", its pid this pid). Its procStart must equal the
# process's own start time (field 22 of /proc/<pid>/stat): a file left by a dead process whose pid was reused is not
# believed. Anything else: 1, SID_OF empty. Before the open only a symlink and a FIFO (whose open would block) are
# refused by name; whether it is a regular file is decided on the open descriptor alone (Flow da151ab1: a path test
# first made that guard unreachable, so its removal went unseen).
sid_of() {
  local root="${DREAMTEAM_LANE_PROC_ROOT:-/proc}" f="$SESSIONS/$1.json" size row sid cwd pst st
  local -a fld=()
  SID_OF=""
  [ -e "$f" ] && [ ! -L "$f" ] && [ ! -p "$f" ] || return 1
  exec 4< "$f" 2>/dev/null || return 1
  if [ ! -f /dev/fd/4 ] || [ "$(stat -L -c %u /dev/fd/4 2>/dev/null)" != "$MYUID" ]; then exec 4<&-; return 1; fi
  size=$(stat -L -c %s /dev/fd/4 2>/dev/null)
  if ! { [[ "$size" =~ ^[0-9]+$ ]] && [ "$size" -le 65536 ]; }; then exec 4<&-; return 1; fi
  row=$(timeout --kill-after=1 2 head -c 65537 < /dev/fd/4 2>/dev/null | timeout --kill-after=1 3 python3 -I "$ROOT/scripts/lib/session_meta.py" "$1" 2>/dev/null)
  exec 4<&-
  read -r _ sid cwd pst <<< "$row"          # session_meta.py printed nothing unless the file names THIS pid
  [[ "$sid" =~ $RX_SID ]] && [[ "$pst" =~ ^[0-9]+$ ]] || return 1
  st=$(cat -- "$root/$1/stat" 2>/dev/null) || return 1
  read -r -a fld <<< "${st##*) }"          # the fields after the comm's closing parenthesis: state is 3, starttime 22
  [ "${fld[19]:-}" = "$pst" ] || return 1
  SID_OF=$sid
}
# under <root pids> [interactive [<sid>]]: some Claude Code process (cc_pid) is one of these pids or descends from one;
# with a third argument it must also be running THAT session (sid_of; an empty one is never matched). The one found
# is left in UNDER_PID (empty when none)
under() {
  local p
  UNDER_PID=""
  for p in $(ps -e -o pid=,ppid= 2>/dev/null | PANES="$1" awk '
      BEGIN { n = split(ENVIRON["PANES"], r, " "); for (i = 1; i <= n; i++) root[r[i]] = 1 }
      { pid[NR] = $1; par[$1] = $2 }
      END { for (i = 1; i <= NR; i++) { c = pid[i]
              for (d = 0; d < 64 && c != "" && c != 0; d++) { if (c in root) { print pid[i]; break } c = par[c] } } }'); do
    cc_pid "$p" "${2:-}" || continue
    [ "$#" -lt 3 ] || { sid_of "$p" && [ "$SID_OF" = "$3" ]; } || continue
    UNDER_PID=$p; return 0
  done
  return 1
}
# scoped <name>: the Claude process alive() last found (UNDER_PID) sits in that lane's own named scope,
# lane-<name>.scope (lane-launch-lib.sh), read from the cgroup v2 line of /proc/<pid>/cgroup. A lane started
# before the launcher named scopes sits in tmux's anonymous tmux-spawn-<uuid>.scope until its next natural
# relaunch (Sen 2026-12-14 17:01): this is the count that keeps that drift visible, never a reason to relaunch.
scoped() {
  local root="${DREAMTEAM_LANE_PROC_ROOT:-/proc}" line cg
  [ -n "${UNDER_PID:-}" ] || return 1
  [ -r "$root/$UNDER_PID/cgroup" ] || return 1
  while IFS= read -r line; do
    case "$line" in 0::/*) cg=${line#0::}; [ "${cg##*/}" = "lane-$1.scope" ] && return 0 ;; esac
  done < "$root/$UNDER_PID/cgroup"
  return 1
}
# alive <name>: the session its record names (sid=) is the one an interactive Claude runs in some pane of this tmux
# server, or the tmux session of that exact name exists and a Claude process runs under one of its panes
alive() {
  local pids
  # (friction row 2026-12-08 09:04) a lane that lives in ANOTHER lane's tmux session has no session of its own name.
  # It is found by IDENTITY (round 1 on PR 695), never by its recorded pane=: that is a position, and another Claude
  # can sit there once the lane is gone (indexes shift when a sibling pane closes; tmux 3.6 even answers a missing
  # window or pane index with another pane, measured 2026-12-26). So every pane of the server is searched for an
  # interactive Claude whose own sessions file names the record's sid= (sid_of). No sid, no answer here.
  if [ "$LR_TRUSTED" = 1 ] && read_record "$1" 2>/dev/null && [ "$R_host" = "$HOST" ]; then     # another host's record is never answered here
    pids=$(tm list-panes -a -F '#{pane_pid}' 2>/dev/null | tr '\n' ' ')
    under "$pids" interactive "$R_sid" && return 0
  fi
  tm has-session -t "=$1" 2>/dev/null || return 1
  pids=$(tm list-panes -s -t "=$1" -F '#{pane_pid}' 2>/dev/null | tr '\n' ' ') || return 1
  [ -n "${pids// /}" ] || return 1
  under "$pids"
}
# Which Claude Code process is this hook running under, and is it the kind that IS a lane? The NEAREST Claude Code
# process above the hook in the process table decides:
#   interactive  a session a person or the lead types into: Claude Code by its exe (cc_pid), started without -p/--print, with no
#                other Claude Code process above it, and CLAUDE_CODE_ENTRYPOINT (when set) is `cli`
#   headless     a `claude -p` run: its command line holds -p or --print, or the entrypoint variable says something
#                other than `cli` (measured 2026-12-05 on 2.1.337: `sdk-cli`). A version-number comm says nothing: since
#                2.1.334 EVERY Claude Code process has one (read as headless until 12-11, the hook refused all 7 lanes' own
#                sessions at the 12-10 23:47 relaunch). On 2.1.337 a headless run looked like any other process, and
#                Claude Code's own sessions/<pid>.json calls it "interactive": neither can tell them apart.
#   child        another Claude Code process stands above it: a run one session started, never the lane itself
#   unknown      no Claude Code process above this hook, or the table or the command line cannot be read
# Found 2026-12-05 on two of nine lanes, and reproduced: a headless run started from a lane's own pane (a probe, a
# tool's `claude -p`) inherits the pane, fires SessionStart, and the hook wrote ITS session id and directory into
# the lane's record; a second Claude in another pane of the lane's tmux session did the same with its pane. A
# relaunch at boot would then resume the wrong session, or none. (DREAMTEAM_LANE_HOOK_SELF and
# DREAMTEAM_LANE_PROC_ROOT are the tests' seams for "this process" and /proc; they prove nothing to anyone: any
# process of the user can write a record without them.)
session_kind() {           # session_kind [pid]: with "pid", the interactive answer also names that Claude's pid
  local chain p a f first="" n=0 args=0 root="${DREAMTEAM_LANE_PROC_ROOT:-/proc}" me
  me=$(id -u)
  chain=$(ps -e -o pid=,ppid= 2>/dev/null | SELF="${DREAMTEAM_LANE_HOOK_SELF:-$$}" awk '
    { par[$1] = $2 }
    END { c = ENVIRON["SELF"]
          for (d = 0; d < 64 && c != "" && c != 0; d++) { printf "%s ", c; c = par[c] }
          if (c != "" && c != 0) printf "DEEP" }') || { echo unknown; return; }
  for p in $chain; do                     # the pids awk walked; DEEP: the walk hit its limit before the top
    [ "$p" != DEEP ] || { echo unknown; return; }
    [[ "$p" =~ ^[0-9]+$ ]] || continue
    if cc_pid "$p"; then n=$((n + 1)); [ -n "$first" ] || first=$p
    elif [ -d "$root/$p" ] && [ "$(stat -c %u -- "$root/$p" 2>/dev/null)" = "$me" ] && ! readlink -- "$root/$p/exe" >/dev/null 2>&1; then
      # one of OURS whose exe cannot be read (xreview r1 #2). The user's systemd manager is one (non-dumpable, measured
      # 12-11: pid 2449 on familiar), and is no Claude; a process whose command line names Claude Code, or cannot be
      # read either, could be a Claude above: no guess.
      [ -r "$root/$p/cmdline" ] || { echo unknown; return; }
      args=0
      while IFS= read -r -d '' a; do
        args=$((args + 1))
        [[ "$a" =~ (^|/)claude$ ]] || [[ "$a" =~ /claude/versions/[0-9]+\.[0-9]+\.[0-9]+$ ]] || [[ "$a" =~ /@anthropic-ai/claude-code/cli\.m?js$ ]] && { echo unknown; return; }
      done < "$root/$p/cmdline"
      [ "$args" -gt 0 ] || { echo unknown; return; }   # an empty read is no "not Claude" (xreview r2 #1)
      args=0
    fi
  done
  [ "$n" -ge 1 ] || { echo unknown; return; }
  [ "$n" -eq 1 ] || { echo child; return; }
  [ "${CLAUDE_CODE_ENTRYPOINT:-cli}" = cli ] || { echo headless; return; }
  f="$root/$first/cmdline"
  [ -r "$f" ] || { echo unknown; return; }
  while IFS= read -r -d '' a; do args=$((args + 1)); case "$a" in --) break ;; -p|--print) echo headless; return ;; esac; done < "$f"
  [ "$args" -gt 0 ] || { echo unknown; return; }   # an empty read (it exited, or the read failed) is no interactive (r1 #3)
  if [ "${1:-}" = pid ]; then echo "interactive $first"; else echo interactive; fi
}
pstart() {         # pstart <pid>: field 22 of /proc/<pid>/stat (its start time), the fields after the comm's last ") "
  local st; local -a fld=()
  st=$(cat -- "${DREAMTEAM_LANE_PROC_ROOT:-/proc}/$1/stat" 2>/dev/null) || return 1
  read -r -a fld <<< "${st##*) }"
  [[ "${fld[19]:-}" =~ ^[0-9]+$ ]] || return 1
  printf '%s' "${fld[19]}"
}
# The /clear hand-over (dt#695 Oracle r2 row 2, Flow cc41c02a). /clear gives the SAME Claude process a new session id;
# the record kept the old one, so alive read a lane down and the relaunch resumed the old session as a second Claude.
# A guest lane (one in another lane's tmux session) cannot be found by its pane's session name either. Claude Code runs
# SessionEnd (reason clear, the old id) and then SessionStart (source clear, the new id) in that process: record
# --hook-end writes $CLEARD/<pid> = "<start time> <lane> <old id>" for the one record of this host naming the old id,
# and record --hook at source clear takes it when the pid AND its start time are this hook's own Claude's and the
# record still names that old id. Identity is the process, never a pane position. No marker: nothing changes.
clear_dir() {      # the marker dir: ours, 0700, not a symlink (made on first use)
  [ -n "$CLEARD" ] || return 1
  [ -d "$CLEARD" ] || mkdir -m 700 -- "$CLEARD" 2>/dev/null || [ -d "$CLEARD" ] || return 1
  [ ! -L "$CLEARD" ] && [ "$(stat -c '%u %a' -- "$CLEARD" 2>/dev/null)" = "$MYUID 700" ]
}
clear_take() {     # clear_take: CT_NAME, CT_OLD and the R_ fields of the record, when this hook's Claude left a marker
  local kind="" ccpid="" f line="" pst name old now
  read -r kind ccpid <<< "$(session_kind pid)"
  [ "$kind" = interactive ] && [[ "$ccpid" =~ ^[0-9]+$ ]] || return 1
  clear_dir || return 1
  f="$CLEARD/$ccpid"
  [ -f "$f" ] && [ ! -L "$f" ] && [ "$(stat -c %u -- "$f" 2>/dev/null)" = "$MYUID" ] || return 1
  IFS= read -r line < "$f" || [ -n "$line" ] || line=""
  rm -f -- "$f"                                            # taken once, whatever it says
  read -r pst name old _ <<< "$line"
  [[ "$name" =~ $RX_NAME ]] && [[ "$old" =~ $RX_SID ]] || return 1
  now=$(pstart "$ccpid") && [ "$now" = "$pst" ] || { hooklog "$name" "a /clear marker for pid $ccpid of another start time (pid reused): ignored"; return 1; }
  read_record "$name" 2>/dev/null && [ "$R_host" = "$HOST" ] && [ "$R_sid" = "$old" ] \
    || { hooklog "$name" "after /clear: the record no longer names session ${old%%-*}: the record is left as it was"; return 1; }
  CT_NAME=$name; CT_OLD=$old
}
# pane_live <session:window.pane>: that pane exists (the session by its EXACT name) and an interactive Claude Code
# runs under it. tmux 3.6 answers a target whose window or pane index is missing with ANOTHER pane of the session, rc 0,
# and a missing session with empty fields (measured 2026-12-26 on a private server): so the pane tmux names must be
# the one asked for, with a pid.
pane_live() {
  local out
  out=$(timeout --kill-after=1 2 tmux ${DREAMTEAM_TMUX_SOCKET:+-L "$DREAMTEAM_TMUX_SOCKET"} display -p -t "=$1" '#{session_name}:#{window_index}.#{pane_index} #{pane_pid}' 2>/dev/null) || return 1
  [[ "$out" =~ ^([^\ ]+)\ ([0-9]+)$ ]] && [ "${BASH_REMATCH[1]}" = "$1" ] || return 1
  under "${BASH_REMATCH[2]}" interactive
}
listed() {         # listed <name>: the host's config names it in .laneRegistry.lanes
  local py="$ROOT/scripts/lib/config_merge.py"
  [ -f "$py" ] || return 1
  timeout --kill-after=1 3 python3 -I "$py" "${DREAMTEAM_CONFIG:-$ROOT/config.json}" 2>/dev/null | NAME="$1" timeout --kill-after=1 3 python3 -I -c 'import json, os, sys
try:
    l = (json.load(sys.stdin).get("laneRegistry") or {}).get("lanes")
except Exception:
    sys.exit(1)
sys.exit(0 if isinstance(l, list) and os.environ["NAME"] in l else 1)' 2>/dev/null
}

verb="${1:-}"; [ -n "$verb" ] || usage; shift
case "$verb" in
  alive) ! trust_dir 2>/dev/null || LR_TRUSTED=1 ;;             # an untrusted dir: no record is read, the session name alone answers
  trust) ;;
  record) [ "${1:-}" = --hook ] || [ "${1:-}" = --hook-end ] || { trust_dir || exit 1; LR_TRUSTED=1; } ;;      # the hook checks for itself: it is silent and always 0
  *) trust_dir || exit 1; LR_TRUSTED=1 ;;
esac
case "$verb" in
  record)
    if [ "${1:-}" = --hook-end ]; then
      # SessionEnd: bounded, silent, always 0; only a /clear of the lane's own interactive Claude leaves a marker
      if [ -z "${LANE_REGISTRY_INNER:-}" ]; then LANE_REGISTRY_INNER=1 timeout --kill-after=1 4 bash "${BASH_SOURCE[0]}" record --hook-end >/dev/null 2>&1; exit 0; fi
      [ -n "${TMUX_PANE:-}" ] || exit 0
      trust_dir || exit 0
      input=$(timeout --kill-after=1 2 cat 2>/dev/null || true)
      got=$(printf '%s' "$input" | timeout --kill-after=1 2 python3 -I -c 'import json, sys
try:
    d = json.load(sys.stdin)
    one = lambda v: v if isinstance(v, str) and "\n" not in v and "\r" not in v else ""
    print(one(d.get("session_id"))); print(one(d.get("reason")))
except Exception:
    pass' 2>/dev/null) || exit 0
      sid=$(printf '%s\n' "$got" | sed -n 1p); why=$(printf '%s\n' "$got" | sed -n 2p)
      [ "$why" = clear ] && [[ "$sid" =~ $RX_SID ]] || exit 0
      kind=""; ccpid=""; read -r kind ccpid <<< "$(session_kind pid)"
      [ "$kind" = interactive ] && [[ "$ccpid" =~ ^[0-9]+$ ]] || exit 0
      pst=$(pstart "$ccpid") || exit 0
      found=""
      for n in $(names); do
        read_record "$n" 2>/dev/null && [ "$R_host" = "$HOST" ] && [ "$R_sid" = "$sid" ] || continue
        [ -z "$found" ] || { hooklog "$n" "/clear of session ${sid%%-*}: $found names it too: no marker"; exit 0; }
        found=$n
      done
      [ -n "$found" ] || exit 0
      clear_dir || { hooklog "$found" "/clear of session ${sid%%-*}: no usable marker dir: the record will keep the old id"; exit 0; }
      tmp=$(mktemp "$CLEARD/.m.XXXXXX" 2>/dev/null) || exit 0
      printf '%s %s %s\n' "$pst" "$found" "$sid" > "$tmp" && mv -T -f -- "$tmp" "$CLEARD/$ccpid" 2>/dev/null || { rm -f -- "$tmp"; exit 0; }
      exit 0
    fi
    if [ "${1:-}" = --hook ]; then
      # a hook never blocks or fails a session start: bounded, silent, always 0
      if [ -z "${LANE_REGISTRY_INNER:-}" ]; then LANE_REGISTRY_INNER=1 timeout --kill-after=1 6 bash "${BASH_SOURCE[0]}" record --hook >/dev/null 2>&1; exit 0; fi
      [ -n "${TMUX_PANE:-}" ] || exit 0
      trust_dir || exit 0
      record_lock || exit 0
      input=$(timeout --kill-after=1 2 cat 2>/dev/null || true)
      got=$(printf '%s' "$input" | timeout --kill-after=1 2 python3 -I -c 'import json, sys
try:
    d = json.load(sys.stdin); m = d.get("model"); m = m.get("id") if isinstance(m, dict) else m
    one = lambda v: v if isinstance(v, str) and "\n" not in v and "\r" not in v else ""
    print(one(d.get("session_id"))); print(one(m)); print(one(d.get("cwd"))); print(one(d.get("transcript_path"))); print(one(d.get("source")))
except Exception:
    pass' 2>/dev/null) || exit 0
      sid=$(printf '%s\n' "$got" | sed -n 1p); model=$(printf '%s\n' "$got" | sed -n 2p)
      pcwd=$(printf '%s\n' "$got" | sed -n 3p); ptp=$(printf '%s\n' "$got" | sed -n 4p); psrc=$(printf '%s\n' "$got" | sed -n 5p)
      [[ "$sid" =~ $RX_SID ]] || exit 0
      [[ "$model" =~ $RX_MODEL ]] || model=""
      pane=$(timeout --kill-after=1 2 tmux ${DREAMTEAM_TMUX_SOCKET:+-L "$DREAMTEAM_TMUX_SOCKET"} display -p -t "$TMUX_PANE" '#{session_name}:#{window_index}.#{pane_index}' 2>/dev/null) || exit 0
      [[ "$pane" =~ $RX_PANE ]] || exit 0
      if [ "$psrc" = clear ] && clear_take; then             # the same Claude process, after /clear: wherever its pane is
        session_dir "$sid" "$pcwd" "$ptp" "$psrc" || { hooklog "$CT_NAME" "session ${sid%%-*} after /clear: $SD_WHY: the record is left as it was"; exit 0; }
        R_pane=$pane; R_cwd=$SD_CWD; R_sid=$sid; [ -z "$model" ] || R_model=$model
        write_record && hooklog "$CT_NAME" "session ${sid%%-*} follows /clear of ${CT_OLD%%-*} in the same Claude process: recorded"
        exit 0
      fi
      name=${pane%%:*}
      [[ "$name" =~ $RX_NAME ]] && [ "$name" != "$LEAD" ] && [ "$name" != spire ] || exit 0
      if [ -e "$DIR/$name.lane" ] || [ -L "$DIR/$name.lane" ]; then
        read_record "$name" || exit 0                          # a bad record is left for a person, never overwritten
        [ "$R_host" = "$HOST" ] || exit 0                      # another host's lane of the same name: not ours to touch
      else
        listed "$name" || exit 0                               # nobody registered this session: nothing is written
        R_name=$name; R_host=$HOST; R_parked=no; R_model=""; R_pane=""
      fi
      # Only the lane's OWN interactive session refreshes its record (see session_kind):
      #   - a headless run, a run another session started, or a hook with no Claude Code process above it, never does;
      #   - a session in ANOTHER pane of the lane's tmux session does not, while the recorded pane still holds an
      #     interactive session. When that pane is gone, or holds no interactive session any more, the lane has
      #     moved or was restarted elsewhere, and the new pane is taken.
      kind=$(session_kind) || kind=unknown
      [ "$kind" = interactive ] || { hooklog "$name" "session ${sid%%-*}: not the lane's own interactive session (${kind:-unknown}): the record is left as it was"; exit 0; }
      if [ -n "$R_pane" ] && [ "$R_pane" != "$pane" ] && pane_live "$R_pane"; then
        hooklog "$name" "session ${sid%%-*} runs in $pane, and the recorded pane $R_pane still holds the lane's interactive session: the record is left as it was"; exit 0
      fi
      # The directory is the one THIS session's transcript is keyed on, read from the transcript: the record must
      # hold a (directory, session id) pair the relaunch can resume. Never this process's own directory (a session
      # resumed from elsewhere keeps its transcript where it was made, and a path through a symlink is spelled as
      # the session was started), never the old record's.
      session_dir "$sid" "$pcwd" "$ptp" "$psrc" || { hooklog "$name" "session ${sid%%-*}: $SD_WHY: the record is left as it was"; exit 0; }
      R_pane=$pane; R_cwd=$SD_CWD; R_sid=$sid; [ -z "$model" ] || R_model=$model
      write_record; exit 0
    fi
    name="${1:-}"; [[ "$name" =~ $RX_NAME ]] || fail "record needs a plain lane name" 22; shift
    [ "$name" != "$LEAD" ] && [ "$name" != spire ] || fail "the lead is not a lane: refused" 22
    record_lock || fail "another writer held the registry for 10 s: nothing written"
    if [ -e "$DIR/$name.lane" ] || [ -L "$DIR/$name.lane" ]; then
      read_record "$name" || fail "the record that is there is refused: look at it, then forget $name and record again"
      [ "$R_host" = "$HOST" ] || fail "$name is recorded for host $R_host, not $HOST: refused (forget it here first)"
    else R_name=$name; R_host=$HOST; R_pane=""; R_cwd=""; R_sid=""; R_model=""; R_parked=no; fi
    while [ "$#" -gt 0 ]; do
      [ "$#" -ge 2 ] || fail "$1 needs a value" 22
      case "$1" in
        --cwd)    [[ "$2" =~ $RX_CWD ]] && [[ "$2" != *..* ]] || fail "the cwd must be an absolute plain path" 22; R_cwd=$2 ;;
        --sid)    [ -z "$2" ] || [[ "$2" =~ $RX_SID ]] || fail "the session id is not a uuid" 22; R_sid=$2 ;;      # "" clears it
        --pane)   [ -z "$2" ] || [[ "$2" =~ $RX_PANE ]] || fail "the pane must be session:window.pane" 22; R_pane=$2 ;;
        --model)  [ -z "$2" ] || [[ "$2" =~ $RX_MODEL ]] || fail "the model name is not plain" 22; R_model=$2 ;;
        --parked) [ "$2" = yes ] || [ "$2" = no ] || fail "--parked takes yes or no" 22; R_parked=$2 ;;
        *) fail "unknown option $1" 22 ;;
      esac; shift 2
    done
    [ -n "$R_cwd" ] || fail "a new lane needs --cwd" 22
    write_record || exit 1
    echo "lane-registry: $name recorded on $HOST (cwd $R_cwd, sid ${R_sid:-none}, parked $R_parked)" ;;
  list)
    all=0; [ "${1:-}" != --all ] || { all=1; shift; }; [ "$#" -eq 0 ] || usage
    rc=0
    while IFS= read -r n; do
      [ -n "$n" ] || continue
      read_record "$n" || { rc=1; continue; }
      [ "$all" = 1 ] || [ "$R_host" = "$HOST" ] || continue
      p=no; is_parked "$n" && p=yes
      printf '%s\t%s\t%s\t%s\t%s\t%s\n' "$n" "$R_host" "$p" "${R_sid:--}" "$R_cwd" "${R_model:--}"
    done < <(names)
    exit "$rc" ;;
  get)
    [ "$#" -eq 1 ] && [[ "$1" =~ $RX_NAME ]] || usage
    [ -e "$DIR/$1.lane" ] || [ -L "$DIR/$1.lane" ] || fail "no record for $1"
    read_record "$1" || exit 1
    cat -- "$DIR/$1.lane" ;;
  parked)          # for lane-relaunch.sh --only (Flow f6601a3e): a lane the parked-lanes file names is parked with no record too
    [ "$#" -eq 1 ] && [[ "$1" =~ $RX_NAME ]] || usage
    R_parked=""
    if [ -e "$DIR/$1.lane" ] || [ -L "$DIR/$1.lane" ]; then read_record "$1" || exit 2; fi
    is_parked "$1" ;;
  forget)
    [ "$#" -eq 1 ] && [[ "$1" =~ $RX_NAME ]] || usage
    [ -e "$DIR/$1.lane" ] || [ -L "$DIR/$1.lane" ] || fail "no record for $1"
    rm -f -- "$DIR/$1.lane" "$DIR/$1.settings" && echo "lane-registry: $1 forgotten" ;;   # its sidecar too: a new lane of that name never inherits it
  trust)           # for lane-relaunch.sh: the registry dir exists and can be believed (made 0700 when it is not there)
    [ "$#" -eq 0 ] || usage
    trust_dir --create ;;
  alive)
    [ "$#" -eq 1 ] && [[ "$1" =~ $RX_NAME ]] || usage
    alive "$1" ;;
  check)
    [ "$#" -eq 0 ] || usage
    . "$ROOT/scripts/lib/check-line.sh"
    NAME=$(check_name lane-liveness)
    total=0; up=0; parked=0; down=""; bad=0; inscope=0
    while IFS= read -r n; do
      [ -n "$n" ] || continue
      if ! read_record "$n" 2>/dev/null; then bad=$((bad + 1)); continue; fi
      [ "$R_host" = "$HOST" ] || continue
      if is_parked "$n"; then parked=$((parked + 1)); continue; fi
      total=$((total + 1))
      if alive "$n"; then up=$((up + 1)); ! scoped "$n" || inscope=$((inscope + 1)); else down="$down${down:+, }$n"; fi
    done < <(names)
    fact="$up of $total registered lanes running"; [ "$parked" = 0 ] || fact="$fact, $parked parked"
    # scope drift, a count only: it never changes the status (lanes take their scope at a natural relaunch, Sen 12-14)
    fact="$fact, $inscope of $up lanes scoped"
    refused=""; [ "$bad" = 0 ] || refused=", $bad records refused"
    if [ -n "$down" ]; then check_line "$NAME" fail "$fact, not running: $down$refused" "run scripts/lane-relaunch.sh, owner Sen"
    elif [ "$bad" -gt 0 ]; then check_line "$NAME" warn "$fact, $bad records refused" "look at the records in the lane registry, owner Sen"
    else check_line "$NAME" ok "$fact" "every 10 min, owner Sen"; fi ;;
  *) usage ;;
esac
