#!/usr/bin/env bash
# dreamteam — copy THIS host's new session transcripts one way to where familiar reads them (sync replacement,
# phase 2). A transcript has one writer (the host whose session it is), so a one-way copy cannot conflict.
#
#   transcripts-push.sh --init <dest>   record the destination and set the cut: only transcripts changed AFTER this
#                                       moment are ever sent (everything older already reached familiar by sync)
#   transcripts-push.sh                 one pass: send every *.jsonl under the source changed since the cut
#
# <dest> is one of:
#   /abs/dir        a directory ON THE FLEET SHARE: it must lie under $TRANSCRIPTS_MOUNT (default /srv/fleet) after
#                   symlinks are resolved, and that mount point must be mounted. Any other local path is refused: an
#                   unmounted mount point is a plain local directory that would quietly swallow the files.
#   host:/abs/dir   rsync over ssh; the directory must exist and be writable there (probed on every pass).
# Files keep their path below the source (`<project>/<session>.jsonl`, subagent files included). It only ever ADDS
# or UPDATES files at the destination: no --delete, nothing is removed anywhere. Memory files, scratch and anything
# that is not a .jsonl are not sent.
#
# What "sent" means: rsync's size-and-time comparison. Transcripts are append-only, so a changed file has a new size;
# a checksum pass would re-read every transcript since the cut on both ends every ten minutes, so it is not used, and
# the line says "sent", not "identical".
#
# Line (docs/CHECKS.md):
#   CHECK transcripts-push[-<host>] ok   · N transcripts changed since the cut, all at <dest> (K copied this pass)[; A still being written, left for the next pass: <names>] · every 10 min, owner Sen
#   CHECK …                         warn · N transcripts changed since the cut, K copied this pass to <dest>; M over 300 MB not copied (token item): <every name (size)> · …
#   CHECK …                         warn · free space at <dest> unknown (<why>): nothing sent this pass · …
#   CHECK …                         warn · N listed for <dest>, some vanished mid-pass (next pass retries) · …
#   CHECK …                         fail · <not initialised | destination … | rsync exit R | …> · owner Sen
# HARDENED 2026-11-25 (Flow row 1de527eb; ubox0's root filled at 03:40: 43 rsync temp files, 32.5 GiB, under the
# share, because an 844 MB transcript was re-copied whole every pass and each pass, failing once the disk was full,
# left its temp file behind). On every pass, in this order:
#   1. stale rsync temp files at the destination (`.<name>.jsonl.XXXXXX`, regular files, older than 10 minutes)
#      are deleted, and only those; the line counts them; a sweep that did not finish is said (warn);
#   2. the destination's free space is measured (df there): under TRANSCRIPTS_MIN_FREE_GB (15) NOTHING is sent and
#      the line is a warn; a free space that is not KNOWN (df failed, was cut off, or answered no number) is the
#      same: nothing sent, warn, never read as plenty;
#   3. a transcript over TRANSCRIPTS_MAX_MB (300) is not copied: EVERY such file is named in the line with its
#      size as a token item (a session that large is a token-use finding, not a file to ship every ten minutes);
#      rsync's own --max-size holds the same limit for a file that grows past it after the walk, and rsync's
#      report of that file puts it in the same list;
#   4. rsync runs --partial-dir (a copy that is stopped keeps what arrived, in a directory OUTSIDE the
#      destination: <mount>/.transcripts-push-partial/… for the share; the next pass continues from it and
#      removes it; nothing half-copied is ever under the destination, where the palace miner walks),
#      --no-whole-file (the delta transfer also to a local destination) and --timeout=120. While a file is being
#      written rsync's temp file (.<name>.jsonl.XXXXXX, not a *.jsonl name) exists beside it; one left behind by
#      a killed pass is what step 1 sweeps. "K copied this pass" counts the files rsync FINISHED, and only when
#      rsync exited 0; any other exit reads "FAILED: rsync exit R …, N transfers finished before it, not counted
#      as copied";
#   5. a transcript changed within the last TRANSCRIPTS_QUIET_S (120 s) is still being written: it is left for
#      the next pass and named in the line, which stays ok (some session is always writing);
#   6. a pass budget (TRANSCRIPTS_PASS_BUDGET_S, 360): files go smallest first in batches; once the budget is
#      spent no further batch is STARTED and the rest waits for the next pass (warn). Nothing in flight is ended
#      by this script. The unit's own limit (45 min) is the last resort, not what ends a normal pass.
#   DESTINATION OVER SSH (2026-11-27): when the share's NFS is slow or stalls (1.1 MB/s, most writes timing out,
#   an rsync blocked in a flush that could not even keep its partial), point the host at the machine that
#   exports the share: `--set-dest host:/path/of/the/export/...` keeps the cut. Readers keep using the mount.
#   Every command run AT the destination (the sweep's find, df) is bounded by TRANSCRIPTS_DEST_TIMEOUT (60 s), and
#   over ssh each argument is quoted for the remote shell.
#   ONE LOGIN PER RUN (Flow row fca5321c): over ssh every pass used to log in once per rsync batch plus once per
#   command at the destination (34 a pass, 1,790 a day from serialhub). Now one explicit master (scripts/lib/ssh-mux.sh)
#   is opened first and the probe, every at_dest command and every rsync -e ride it; if it cannot be opened the pass
#   runs exactly as before (one login per call, the same CHECK line, one line on stderr). A local destination opens none.
#   Why --partial-dir and not --append-verify or --inplace: --append-verify sends only the new tail of an
#   append-only file, but a transcript that is rewritten (a compaction) fails its check and is sent whole;
#   --inplace leaves a half-written transcript under its real name when a pass stops, and rsync refuses it
#   beside --partial-dir. A partial is at most one per transcript and at most TRANSCRIPTS_MAX_MB.
#   That holds for the SHARE. For a destination read in place on an NVMe (familiar's ~/.claude/projects), the
#   whole-file rewrite is the cost: TRANSCRIPTS_APPEND=1 switches to --append (see APPEND MODE below).
# Environment: TRANSCRIPTS_SRC (default ~/.claude/projects), TRANSCRIPTS_MOUNT, TRANSCRIPTS_APPEND (0; 1 = append mode),
#   TRANSCRIPTS_VERIFY_H (24; append mode: hours between verify cycles, 0 = never), TRANSCRIPTS_VERIFY_CHUNK_MB (2048), TRANSCRIPTS_VERIFY_CHUNK_S (1200), TRANSCRIPTS_MAX_MB (300; append mode 999999),
#   TRANSCRIPTS_MIN_FREE_GB (15), TRANSCRIPTS_DEST_TIMEOUT (60), TRANSCRIPTS_QUIET_S (120; append mode 0), TRANSCRIPTS_PASS_BUDGET_S (360), TRANSCRIPTS_BATCH_MB (32), TRANSCRIPTS_PARTIAL_DIR (a remote destination only), TRANSCRIPTS_ORIGIN (syncthing; off = send other hosts' too). Test seams: TRANSCRIPTS_MOUNTPOINT_CMD,
#   TRANSCRIPTS_SSH, TRANSCRIPTS_CLOCK_CMD, TRANSCRIPTS_ST_CONFIG, TRANSCRIPTS_ST_API (scripts/lib/st_origin.py). State: ${XDG_STATE_HOME:-~/.local/state}/dreamteam/transcripts-push.{dest,cut,lock}.
# Exit: 0 line published (any status) / init done · 1 line not published · 22 bad arguments · 75 lock held.
set -uo pipefail
ROOT="${CLAUDE_PLUGIN_ROOT:-$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)}"
# shellcheck disable=SC1091
. "$ROOT/scripts/lib/check-line.sh"
CHECK="$(check_name transcripts-push)"
OWNER="every 10 min, owner Sen"
SRC="${TRANSCRIPTS_SRC:-$HOME/.claude/projects}"
case "${XDG_STATE_HOME:-/}" in /*) ;; *) echo "XDG_STATE_HOME must be absolute" >&2; exit 22 ;; esac
STATE="${XDG_STATE_HOME:-$HOME/.local/state}/dreamteam"
DESTF="$STATE/transcripts-push.dest"; CUT="$STATE/transcripts-push.cut"; LOCK="$STATE/transcripts-push.lock"
SSH="${TRANSCRIPTS_SSH:-ssh}"
umask 077
# ONE ssh login per run (Flow row fca5321c): a remote destination opens one explicit master (scripts/lib/ssh-mux.sh)
# and every ssh call and every rsync -e of the pass rides it; MUX/MUXE are empty when it cannot be opened, and then
# every call logs in on its own exactly as before. The master's remote `sleep` is held PAST the unit's own deadline
# (TimeoutStartSec=45min = 2700 s, +60 s), so the master of a killed run still ends by itself; a leftover run dir is
# reclaimed only after the master's sleep is long gone (50 min > 2760 s).
MUX_SLEEP_S=2760; MUX_STALE_MIN=50; MUX_NS=dreamteam-transcripts-push-mux
MUX=(); MUXE=""; MUXSPENT=0; CLOCKBAD=0
# the pass clock in whole seconds: $SECONDS, or what TRANSCRIPTS_CLOCK_CMD prints (a test seam: the suite drives the
# budget decision without wall time, which flaked under gate load, Flow fcc171b1)
# A clock that does not ANSWER fails CLOSED (xreview PR 621 r1-r2): a clock command that exits non-zero, outlives
# TRANSCRIPTS_CLOCK_SECS (5), leaves a child holding its output past that bound, or prints anything but a whole
# number makes pass_now print nothing and return 1; one such reading at the setup latches the budget as spent
# (CLOCKBAD) for the whole pass, and one in the batch loop ends it (the first batch always runs).
# A clock that answers WRONGLY is not caught: a seam printing a constant, or running backwards, overrides the
# budget. It is a test seam only; production never sets TRANSCRIPTS_CLOCK_CMD (unset or empty = $SECONDS).
pass_now() {
  local v cs
  if [ -z "${TRANSCRIPTS_CLOCK_CMD:-}" ]; then printf '%s\n' "$SECONDS"; return 0; fi
  cs="${TRANSCRIPTS_CLOCK_SECS:-5}"; [[ "$cs" =~ ^[1-9][0-9]{0,2}$ ]] || cs=5
  # the output is read through a bounded cat: a child of the clock that keeps the pipe open is not waited for; the
  # clock gets no lock fd (9), so a child it leaves behind never holds the run's lock against the next pass
  v=$(timeout -k 1 "$cs" "$TRANSCRIPTS_CLOCK_CMD" </dev/null 2>/dev/null 9>&- | timeout -k 1 "$cs" cat) || return 1
  [[ "$v" =~ ^[0-9]{1,12}$ ]] || return 1
  printf '%s\n' "$((10#$v))"
}
# rssh <secs> <host> <remote command words…>: ONE ssh call, bounded. A call that rides the master is bounded first by
# MUX_CLIENT_SECS (30, never above <secs>): ConnectTimeout does not cover the mux protocol, so a master that answered
# -O check and then wedges would hold a client forever. On a timeout or an ssh failure (124, 137, 255) the call is
# retried ONCE without the mux options (the old path, bounded by <secs>) and the mux is dropped from then on (in this
# shell; a call inside $( ) cannot say so to its parent and just retries the same way).
rssh() {
  local secs=$1 host=$2 rc mc="${MUX_CLIENT_SECS:-30}"; shift 2
  if [ "${#MUX[@]}" -gt 0 ]; then
    [[ "$mc" =~ ^[0-9]{1,4}$ ]] && [ "$mc" -ge 1 ] || mc=30
    [ "$mc" -le "$secs" ] || mc=$secs
    # the mux attempt's output is held back: if it fails halfway (a df header, then a stall) only the FINAL attempt's
    # output reaches the caller, never the two joined. What a failed attempt did at the destination stays done: a
    # sweep that deleted some temp files before it stalled leaves them deleted, and the retry's list (hence the line's
    # "swept N") does not include them: an undercount of a harmless cleanup, never an overcount.
    local out
    out=$(timeout -k 2 "$mc" "$SSH" -o BatchMode=yes -o ConnectTimeout=15 "${MUX[@]}" -- "$host" "$@" </dev/null); rc=$?
    case "$rc" in 124|137|255) MUX=(); MUXE="" ;; *) [ -z "$out" ] || printf '%s\n' "$out"; return "$rc" ;; esac
  fi
  timeout -k 5 "$secs" "$SSH" -o BatchMode=yes -o ConnectTimeout=15 -- "$host" "$@" </dev/null
}
# shellcheck disable=SC1090
. "${TRANSCRIPTS_MUX_LIB:-$ROOT/scripts/lib/ssh-mux.sh}" 2>/dev/null || { mux_open() { return 1; }; mux_close() { :; }; }
# These two reach rsync, which reads `host:path` as a REMOTE source and re-parses its -e string on spaces: so the
# source is an absolute plain path (never something rsync could read as remote or as an option), and the ssh command
# is the word `ssh` or an absolute plain path (no spaces, nothing a second parser could split).
envcheck() {
  case "$SRC" in /*) ;; *) return 1 ;; esac
  case "$SRC" in *[!A-Za-z0-9._/@+-]*) return 1 ;; esac
  case "$SSH" in ssh) ;; /*) case "$SSH" in *[!A-Za-z0-9._/+-]*) return 1 ;; esac ;; *) return 1 ;; esac
  return 0
}

valid_dest() {   # /abs/dir or host:/abs/dir, plain characters only, no `..`, `.` or empty components
  case "$1" in *[!A-Za-z0-9._:/@-]*|"") return 1 ;; esac
  local path="$1"
  case "$1" in
    /*) case "$1" in *:*) return 1 ;; esac ;;
    *:/*) case "${1%%:*}" in *[!A-Za-z0-9._@-]*|""|-*) return 1 ;; esac; path="${1#*:}"; case "$path" in *:*) return 1 ;; esac ;;
    *) return 1 ;;
  esac
  case "$path/" in *//*|*/../*|*/./*) return 1 ;; esac
  return 0
}
plainfile() { [ ! -L "$1" ] && { [ ! -e "$1" ] || [ -f "$1" ]; }; }   # absent or a regular file; never a symlink (even dangling)
lock() {
  mkdir -p -- "$STATE" 2>/dev/null && [ -d "$STATE" ] || return 1
  plainfile "$LOCK" || return 1
  exec 9>> "$LOCK" || return 1
  flock -n 9 || { echo "transcripts-push: another run holds the lock; nothing done" >&2; exit 75; }
}
publish_new() {   # publish_new <text> <path>: create <path> with <text>, never replacing or following anything there
  local tmp rc
  tmp=$(mktemp "$STATE/.transcripts-push.new.XXXXXX") && printf '%s' "$1" > "$tmp" && ln -T -- "$tmp" "$2" 2>/dev/null
  rc=$?; rm -f -- "${tmp:-}"; return "$rc"
}

if [ "${1:-}" = --init ]; then
  envcheck || { echo "transcripts-push: TRANSCRIPTS_SRC must be an absolute plain path and TRANSCRIPTS_SSH 'ssh' or an absolute plain path" >&2; exit 22; }
  [ "$#" -eq 2 ] && valid_dest "$2" || { echo "usage: transcripts-push.sh --init </abs/dir on the share | host:/abs/dir>" >&2; exit 22; }
  lock || { echo "transcripts-push: cannot take the lock in $STATE" >&2; exit 1; }
  if [ -e "$CUT" ] || [ -L "$CUT" ] || [ -e "$DESTF" ] || [ -L "$DESTF" ]; then
    echo "transcripts-push: already initialised, or a state path is in the way ($CUT, $DESTF); remove them by hand to start over" >&2; exit 22
  fi
  publish_new "$2"$'\n' "$DESTF" || { echo "transcripts-push: could not create $DESTF (something appeared there); nothing changed" >&2; exit 1; }
  # If the cut cannot be created, NOTHING is removed (the dest file may have been replaced by someone else since):
  # a destination without a cut is "not initialised" to every later pass, and the operator clears it by hand.
  publish_new "" "$CUT" || { echo "transcripts-push: could not create $CUT; $DESTF is left in place: remove both paths by hand, then run --init again" >&2; exit 1; }
  echo "transcripts-push: destination $2; cut set at $(date -r "$CUT" '+%F %T %Z'): only transcripts changed after it are sent"
  exit 0
fi
# --set-dest <dest>: move the destination and KEEP the cut (a second --init is refused so that the cut is never
# moved by accident; this is the deliberate way to point an initialised host somewhere else, e.g. from the share's
# mount to host:/path on the machine that exports it). Under the run lock; the new file replaces the old in one rename.
if [ "${1:-}" = --set-dest ]; then
  envcheck || { echo "transcripts-push: TRANSCRIPTS_SRC must be an absolute plain path and TRANSCRIPTS_SSH 'ssh' or an absolute plain path" >&2; exit 22; }
  [ "$#" -eq 2 ] && valid_dest "$2" || { echo "usage: transcripts-push.sh --set-dest </abs/dir on the share | host:/abs/dir>" >&2; exit 22; }
  [ -f "$CUT" ] && [ ! -L "$CUT" ] && [ -f "$DESTF" ] && [ ! -L "$DESTF" ] || { echo "transcripts-push: not initialised (run --init <dest> once); --set-dest only moves an existing destination" >&2; exit 22; }
  lock || { echo "transcripts-push: cannot take the lock in $STATE" >&2; exit 1; }
  nd="$(mktemp "$STATE/.transcripts-push.dest.XXXXXX")" && printf '%s\n' "$2" > "$nd" && mv -fT -- "$nd" "$DESTF" \
    || { rm -f -- "${nd:-}"; echo "transcripts-push: could not write $DESTF; nothing changed" >&2; exit 1; }
  echo "transcripts-push: destination now $2; the cut stays at $(date -r "$CUT" '+%F %T %Z')"
  exit 0
fi
[ "$#" -eq 0 ] || { echo "usage: transcripts-push.sh [--init <dest> | --set-dest <dest>]" >&2; exit 22; }

envcheck || { check_line "$CHECK" fail "TRANSCRIPTS_SRC or TRANSCRIPTS_SSH is not an absolute plain path" "$OWNER"; exit $?; }
lock || { check_line "$CHECK" fail "cannot take the lock (state dir or lock file not usable)" "$OWNER"; exit $?; }
# from here on a run that is stopped (timeout, shutdown) publishes fail: also while it waits on the share or on ssh
trap 'check_line "$CHECK" fail "stopped before it finished (timeout or signal)" "$OWNER" >/dev/null; exit 143' TERM INT HUP
[ -f "$CUT" ] && [ ! -L "$CUT" ] && [ -f "$DESTF" ] && [ ! -L "$DESTF" ] || { check_line "$CHECK" fail "not initialised (run --init <dest> once)" "$OWNER"; exit $?; }
IFS= read -r DEST < "$DESTF" || DEST=""
valid_dest "$DEST" || { check_line "$CHECK" fail "the recorded destination is not valid" "$OWNER"; exit $?; }
[ -d "$SRC" ] && [ -r "$SRC" ] || { check_line "$CHECK" fail "source ${SRC/#$HOME/\~} unreadable or absent" "$OWNER"; exit $?; }

# The destination must be proven reachable on EVERY pass, also when there is nothing to send.
case "$DEST" in
  /*)
    MNT="${TRANSCRIPTS_MOUNT-/srv/fleet}"; MNT="${MNT%/}"
    [ -n "$MNT" ] || { check_line "$CHECK" fail "no share mount point configured for a local destination" "$OWNER"; exit $?; }
    ls -- "$MNT" >/dev/null 2>&1                                   # wakes an automount
    "${TRANSCRIPTS_MOUNTPOINT_CMD:-mountpoint}" -q -- "$MNT" 2>/dev/null || { check_line "$CHECK" fail "$MNT is not mounted" "$OWNER"; exit $?; }
    rm=$(realpath -m -- "$MNT" 2>/dev/null) && rd=$(realpath -m -- "$DEST" 2>/dev/null) && [ -n "$rm" ] && [ -n "$rd" ] \
      || { check_line "$CHECK" fail "cannot resolve the destination" "$OWNER"; exit $?; }
    case "$rd/" in "$rm"/?*) ;; *) check_line "$CHECK" fail "destination $DEST is not under the share $MNT" "$OWNER"; exit $? ;; esac
    mkdir -p -- "$DEST" 2>/dev/null && [ -d "$DEST" ] && [ -w "$DEST" ] || { check_line "$CHECK" fail "destination $DEST unreachable or not writable" "$OWNER"; exit $?; }
    ;;
  *)
    rhost="${DEST%%:*}"; rpath="${DEST#*:}"
    BOX="$rhost"; trap 'mux_close' EXIT
    # the time the master takes to open (or to fail) is NOT part of the pass budget: MUXSPENT is taken off the clock
    mx0=$(pass_now) || mx0=""
    mux_open "${XDG_RUNTIME_DIR:-$HOME/.cache}" || echo "transcripts-push: no shared ssh master this run; each ssh call logs in on its own" >&2
    mx1=$(pass_now) || mx1=""
    # a failed clock reading takes nothing off and latches the budget as spent for the pass (xreview PR 621 r2 #2):
    # a clock that fails here and then recovers does not reopen it
    if [ -n "$mx0" ] && [ -n "$mx1" ]; then MUXSPENT=$(( mx1 - mx0 )); else MUXSPENT=0; CLOCKBAD=1; fi
    rssh 60 "$rhost" test -d "$rpath" -a -w "$rpath" >/dev/null 2>&1 \
      || { check_line "$CHECK" fail "destination $DEST unreachable or not a writable directory" "$OWNER"; exit $?; }
    ;;
esac

# APPEND MODE (TRANSCRIPTS_APPEND=1; NVMe endurance, Sen 2026-12-16 07:48): for a destination that is a host's live
# ~/.claude/projects (familiar's, read in place by the palace miner) instead of the share. An append pass runs rsync
# --append: a transcript that grew gets ONLY its new tail written, at its end, where the default mode (like Syncthing)
# writes a whole new copy of the file and renames it over the old one on every update (measured on familiar
# 2026-12-16: one 435 MB transcript rewritten 7 times in 10 min, 3.05 GB). What changes with it, and why:
#   - no --partial-dir and no --no-whole-file (rsync refuses --partial-dir beside --inplace, which --append implies);
#     the partial directory is not created by an append pass. A pass that stops mid-file leaves the file at its real
#     name, shorter than the source and possibly ending inside a record; the next pass appends the rest. A reader of
#     a live transcript already meets a last record still being written (the host's own sessions write in place too).
#   - --append, NOT --append-verify (xreview #474 r2): an append pass only ever adds bytes at the end of a file; it
#     never rewrites a byte a reader may already have read. --append-verify, on a failed whole-file check, resends the
#     file IN PLACE under a reader (and a resend stopped halfway leaves a copy that is no prefix of its source); it
#     also reads both whole files every time a file grows. So an append pass trusts what is there, and the verify
#     pass below is the ONE repair, and it repairs by rename.
#   - an append pass skips a file at the destination that is the SAME SIZE OR LONGER (rsync's --append rule) and does
#     not check that the bytes already there are the source's. Claude Code appends to a transcript, compactions
#     included (measured 2026-12-16: a transcript past 40 compactions still begins with its first day's records), but
#     a rewrite, a cut, or a copy written by something else would stay wrong until:
#   - THE VERIFY CYCLE (xreview #474 r1-r3): every TRANSCRIPTS_VERIFY_H hours (24; 0 = never) a cycle checks every
#     transcript of the list against its destination copy with --checksum, the default mode's copy: a copy whose whole
#     content differs (same size, longer, shorter or a wrong start) is replaced by a complete new copy, renamed over
#     the old one, so a reader sees the old file or the new one, never a mix. It reads files on both ends (reads, not
#     writes) and writes only the ones that differ. It needs the partial directory (on a host's live ~/.claude, point
#     TRANSCRIPTS_PARTIAL_DIR outside the synced tree, on the same filesystem). A cycle never stops the appends: each
#     pass first appends as always, then checks ONE CHUNK, the next files by name (C order) after a saved cursor
#     (transcripts-push.verify-cursor) up to TRANSCRIPTS_VERIFY_CHUNK_MB (2048; at least one file), in one rsync. A
#     chunk that rsync finished (exit 0, or 24: a file that vanished at the source has nothing left to check) moves
#     the cursor past it. A chunk is bounded by TRANSCRIPTS_VERIFY_CHUNK_S (1200 s, inside the unit's 45 min), and it
#     gets AT MOST TWO TRIES a cycle (xreview r4): the first failure (an rsync error or the time bound) keeps the
#     cursor and the next pass checks it again (transcripts-push.verify-retry names it); a second failure of the chunk
#     that starts at that name moves the cursor past it, and the line names it as not checked this cycle. So a cycle
#     always ends: no file, slow or failing, holds it. A chunk runs after the appends WHATEVER they returned, unless
#     the destination was out of reach (rsync 10, 12, 30, 35, 255: said in the line); its partial directory is made
#     there, after the appends, so a failure of it never keeps them from running. The chunk list is built whole and
#     counted before use: a sort or a write that failed makes no progress (said). A name that appears at or before the
#     cursor during a cycle waits for the next cycle: a cycle is not a snapshot. When no file is left after the cursor
#     the cycle is complete: its time goes to transcripts-push.verified and the cursor is removed. A file over the cap
#     or held back as still being written is not in the list (it is named in the line) and does not hold the cycle
#     up. A cursor or stamp that cannot be written, or a cursor that cannot be removed, is said in the line (warn).
#     None of the three state files is ever followed as a symlink:
#     a state path that is not a plain file reads as absent and is replaced by a rename. The interval is nominal, not
#     a bound on how long a wrong copy can stay: a cycle takes as many passes as it has chunks.
#   - the 300 MB cap is lifted (default 999999 MB): the cap kept a large transcript from being copied whole every
#     ten minutes; appending its tail costs what the tail costs. TRANSCRIPTS_MAX_MB still sets a cap when given.
#   - the quiet period defaults to 0 s: a session that writes more often than every 120 s would otherwise never be
#     sent while it runs, and a cut record is completed by the next pass. TRANSCRIPTS_QUIET_S still applies when given.
#   TRANSCRIPTS_VERIFY_H is a whole number without a leading zero (bash arithmetic reads 010 as octal 8).
# Any value other than 0, 1 or unset (empty included) is a fail line, never a guess.
APPEND="${TRANSCRIPTS_APPEND-0}"
case "$APPEND" in 0|1) ;; *) check_line "$CHECK" fail "TRANSCRIPTS_APPEND must be 0 or 1 (got '$APPEND')" "$OWNER"; exit $? ;; esac
ORIGIN="${TRANSCRIPTS_ORIGIN-syncthing}"
case "$ORIGIN" in syncthing|off) ;; *) check_line "$CHECK" fail "TRANSCRIPTS_ORIGIN must be syncthing or off (got '$ORIGIN')" "$OWNER"; exit $? ;; esac
# the origin phase's budget, checked as text before any arithmetic (xreview r3 on 498): bash arithmetic on a raw value
# evaluates names and subscripts, and an expansion error there skipped the whole filter block (every transcript sent)
OBUDGET="${TRANSCRIPTS_ORIGIN_BUDGET_S:-300}"
if ! [[ "$OBUDGET" =~ ^[1-9][0-9]{0,4}$ ]] || [ "$OBUDGET" -gt 86400 ]; then
  check_line "$CHECK" fail "TRANSCRIPTS_ORIGIN_BUDGET_S must be whole seconds from 1 to 86400" "$OWNER"; exit $?
fi
DEFMAX=300; DEFQUIET=120; [ "$APPEND" = 1 ] && { DEFMAX=999999; DEFQUIET=0; }
VERIFYH="${TRANSCRIPTS_VERIFY_H-24}"; VCHUNK="${TRANSCRIPTS_VERIFY_CHUNK_MB-2048}"; VCHUNKS="${TRANSCRIPTS_VERIFY_CHUNK_S-1200}"; VERIFY=0
VSTAMP="$STATE/transcripts-push.verified"; VCUR="$STATE/transcripts-push.verify-cursor"; VRETRY="$STATE/transcripts-push.verify-retry"
[[ "$VERIFYH" =~ ^(0|[1-9][0-9]{0,3})$ ]] || { check_line "$CHECK" fail "TRANSCRIPTS_VERIFY_H must be a whole number of hours, 0-9999, no leading zero (got '$VERIFYH')" "$OWNER"; exit $?; }
[[ "$VCHUNK" =~ ^(0|[1-9][0-9]{0,5})$ ]] || { check_line "$CHECK" fail "TRANSCRIPTS_VERIFY_CHUNK_MB must be a whole number of MB, 0-999999, no leading zero (got '$VCHUNK')" "$OWNER"; exit $?; }
[[ "$VCHUNKS" =~ ^[1-9][0-9]{0,3}$ ]] || { check_line "$CHECK" fail "TRANSCRIPTS_VERIFY_CHUNK_S must be a whole number of seconds, 1-9999, no leading zero (got '$VCHUNKS')" "$OWNER"; exit $?; }
plainstate() { [ -f "$1" ] && [ ! -L "$1" ]; }   # a state file that is really one (a symlink, even to a file, is not)
if [ "$APPEND" = 1 ] && [ "$VERIFYH" -gt 0 ]; then
  # a chunk is due while a cycle is under way (a cursor), when there is no stamp, or when the stamp is older than VERIFYH
  if plainstate "$VCUR" || ! plainstate "$VSTAMP" || [ -n "$(find "$VSTAMP" -maxdepth 0 -mmin +$(( VERIFYH * 60 )) 2>/dev/null)" ]; then VERIFY=1; fi
fi
MAXMB="${TRANSCRIPTS_MAX_MB:-$DEFMAX}"; MINGB="${TRANSCRIPTS_MIN_FREE_GB:-15}"
[[ "$MAXMB" =~ ^[0-9]{1,6}$ ]] && [ "$MAXMB" -ge 1 ] || { check_line "$CHECK" fail "TRANSCRIPTS_MAX_MB must be a whole number of MB, 1-999999 (got '$MAXMB')" "$OWNER"; exit $?; }
[[ "$MINGB" =~ ^[0-9]{1,6}$ ]] || { check_line "$CHECK" fail "TRANSCRIPTS_MIN_FREE_GB must be a whole number of GB (got '$MINGB')" "$OWNER"; exit $?; }
QUIET="${TRANSCRIPTS_QUIET_S:-$DEFQUIET}"
[[ "$QUIET" =~ ^[0-9]{1,5}$ ]] && [ "$QUIET" -le 86400 ] || { check_line "$CHECK" fail "TRANSCRIPTS_QUIET_S must be a whole number of seconds, 0-86400 (got '$QUIET')" "$OWNER"; exit $?; }
BUDGET="${TRANSCRIPTS_PASS_BUDGET_S:-360}"; BATCHMB="${TRANSCRIPTS_BATCH_MB:-32}"
[[ "$BUDGET" =~ ^[0-9]{1,5}$ ]] && [ "$BUDGET" -ge 1 ] || { check_line "$CHECK" fail "TRANSCRIPTS_PASS_BUDGET_S must be a whole number of seconds, 1-99999 (got '$BUDGET')" "$OWNER"; exit $?; }
[[ "$BATCHMB" =~ ^[0-9]{1,5}$ ]] || { check_line "$CHECK" fail "TRANSCRIPTS_BATCH_MB must be a whole number of MB (got '$BATCHMB')" "$OWNER"; exit $?; }
RSYNCTO="${TRANSCRIPTS_RSYNC_TIMEOUT:-120}"
[[ "$RSYNCTO" =~ ^[0-9]{1,4}$ ]] && [ "$RSYNCTO" -ge 1 ] || { check_line "$CHECK" fail "TRANSCRIPTS_RSYNC_TIMEOUT must be a whole number of seconds, 1-9999 (got '$RSYNCTO')" "$OWNER"; exit $?; }
DTO="${TRANSCRIPTS_DEST_TIMEOUT:-60}"
[[ "$DTO" =~ ^[0-9]{1,4}$ ]] && [ "$DTO" -ge 1 ] || { check_line "$CHECK" fail "TRANSCRIPTS_DEST_TIMEOUT must be a whole number of seconds, 1-9999 (got '$DTO')" "$OWNER"; exit $?; }
# Where to run a command against the destination: here, or over ssh on the destination's host. Two rules:
#   - it is BOUNDED (ConnectTimeout covers only the connection, not a df or find that hangs on a dead share);
#   - over ssh every argument is quoted: sshd joins the arguments into ONE string and the remote shell parses it,
#     so an unquoted pattern would be expanded there against the login directory.
at_dest() {
  case "$DEST" in
    /*) timeout -k 5 "$DTO" "$@" ;;
    *)  local q; q=$(printf '%q ' "$@")
        rssh "$DTO" "${DEST%%:*}" "$q" ;;
  esac
}
DPATH="$DEST"; case "$DEST" in /*) ;; *) DPATH="${DEST#*:}" ;; esac
# WHERE A STOPPED COPY IS KEPT (lead's ruling on #295): OUTSIDE the destination, so that no walk of the destination
# for transcripts, the palace miner's included, can ever list a half-copied one. A local destination: under the
# share's own root, <mount>/.transcripts-push-partial/<id of the destination>; a remote one: beside the destination
# directory, <parent>/.transcripts-push-partial/<its name>. Same filesystem as the destination in both cases
# (rsync renames out of it). rsync keeps a partial there under the file's base name; two transcripts of one name
# in different directories would share it, which costs a slower retry and nothing else (rsync checks the whole
# file before it publishes it).
case "$DEST" in
  /*) PDIR="$MNT/.transcripts-push-partial/$(printf '%s' "$rd" | sha256sum | cut -c1-16)" ;;
  *)  PDIR="${DPATH%/*}/.transcripts-push-partial/${DPATH##*/}"
      # the host that exports a share: beside the destination is still inside what a walk of the share's whole
      # transcripts directory would see, so the partials can be put elsewhere on that host
      if [ -n "${TRANSCRIPTS_PARTIAL_DIR:-}" ]; then
        valid_dest "$TRANSCRIPTS_PARTIAL_DIR" && [ "${TRANSCRIPTS_PARTIAL_DIR#/}" != "$TRANSCRIPTS_PARTIAL_DIR" ] || { check_line "$CHECK" fail "TRANSCRIPTS_PARTIAL_DIR is not an absolute plain path" "$OWNER"; exit $?; }
        PDIR="$TRANSCRIPTS_PARTIAL_DIR"
      fi ;;
esac
case "$PDIR/" in "$DPATH"/*) check_line "$CHECK" fail "the partial directory would be inside the destination" "$OWNER"; exit $? ;; esac
# the copy's own flags: the default mode keeps a stopped copy in the partial directory; an append pass needs none
# (a verify chunk, which does, has its own rsync below)
if [ "$APPEND" = 1 ]; then CPFLAGS=(--append); else CPFLAGS=(--partial-dir="$PDIR" --no-whole-file); fi
if [ "$APPEND" = 0 ]; then   # a verify chunk makes its own, after the appends (it must never keep them from running)
  at_dest mkdir -p -- "$PDIR" >/dev/null 2>&1 || { check_line "$CHECK" fail "cannot create the partial directory for $DEST" "$OWNER"; exit $?; }
fi
# 1. the sweep: before the free-space check, because it is what frees the space. find does not follow symlinks;
#    -type f keeps directories and symlinks of that name; the name pattern is rsync's temp name for a transcript.
#    A sweep that did not finish is said in the line and makes it a warn.
sw_out=$(at_dest find "$DPATH" -type f -name '.*.jsonl.??????' -mmin +10 -delete -print 2>/dev/null); swrc=$?
swept=$(printf '%s' "$sw_out" | grep -c .)
[[ "$swept" =~ ^[0-9]+$ ]] || swept=0
SW=""; [ "$swept" -gt 0 ] && SW="; swept $swept stale rsync temp file(s)"
SWBAD=""; [ "$swrc" -eq 0 ] || SWBAD="; the sweep of stale temp files did not finish (find exit $swrc)"
# 2. the free space at the destination, in KiB, from df -P's fourth column. Known only when df SUCCEEDED and
#    answered a number; anything else (failed, cut off, garbage) is unknown: nothing sent, warn.
df_out=$(at_dest df -Pk "$DPATH" 2>/dev/null); dfrc=$?
free=$(printf '%s\n' "$df_out" | awk 'NR == 2 {print $4}')
if [ "$dfrc" -ne 0 ] || ! [[ "$free" =~ ^[0-9]{1,15}$ ]]; then
  why="unreadable answer"; [ "$dfrc" -eq 0 ] || why="df exit $dfrc"; [ "$dfrc" -ne 124 ] || why="no answer in $DTO s"
  check_line "$CHECK" warn "free space at $DEST unknown ($why): nothing sent this pass$SW$SWBAD" "$OWNER"; exit $?
fi
freegb=$(( free / 1048576 ))
if [ "$free" -lt $(( MINGB * 1048576 )) ]; then
  check_line "$CHECK" warn "$DEST has $freegb GB free, under $MINGB GB: nothing sent this pass$SW$SWBAD" "$OWNER"; exit $?
fi

list="$(mktemp "$STATE/.transcripts-push.list.XXXXXX")" || { check_line "$CHECK" fail "cannot create a temp file" "$OWNER"; exit $?; }
big="$(mktemp "$STATE/.transcripts-push.big.XXXXXX")" || { rm -f -- "$list"; check_line "$CHECK" fail "cannot create a temp file" "$OWNER"; exit $?; }
rout="$(mktemp "$STATE/.transcripts-push.out.XXXXXX")" || { rm -f -- "$list" "$big"; check_line "$CHECK" fail "cannot create a temp file" "$OWNER"; exit $?; }
act="$(mktemp "$STATE/.transcripts-push.act.XXXXXX")" || { rm -f -- "$list" "$big" "$rout"; check_line "$CHECK" fail "cannot create a temp file" "$OWNER"; exit $?; }
trap 'rm -f -- "$list" "$big" "$rout" "$act"; mux_close' EXIT
# regular files only, changed since the cut; a walk that could not read a directory is not a complete list.
# STILL BEING WRITTEN (lead's ruling on #295): a transcript changed within the last TRANSCRIPTS_QUIET_S (120 s) is
#   left out of this pass and named; the next pass takes it once it has been quiet. A session appends to its
#   transcript record by record, so a copy taken mid-session can end inside a record: the share never gets one.
# 3. over the limit: listed apart (size and path, NUL-ended: a path may hold a space), never handed to rsync
KMAX=$(( MAXMB * 1024 )); QT=(); [ "$QUIET" -eq 0 ] || QT=(! -newermt "$QUIET seconds ago")
if ! ( cd "$SRC" && find . -type f -name '*.jsonl' -newer "$CUT" "${QT[@]}" ! -size +"${KMAX}"k -printf '%s %P\0' ) > "$list" 2>/dev/null \
   || ! ( cd "$SRC" && find . -type f -name '*.jsonl' -newer "$CUT" "${QT[@]}" -size +"${KMAX}"k -printf '%s %P\0' ) > "$big" 2>/dev/null \
   || ! ( cd "$SRC" && { [ "$QUIET" -eq 0 ] || find . -type f -name '*.jsonl' -newer "$CUT" -newermt "$QUIET seconds ago" -printf '0 %P\0'; } ) > "$act" 2>/dev/null; then
  check_line "$CHECK" fail "the walk of the source was incomplete" "$OWNER"; exit $?
fi
# 4. THIS HOST'S OWN TRANSCRIPTS ONLY (Flow row fa1cd859, Sen 2026-12-18 13:4x). ~/.claude syncs between the hosts, so
#    the source also holds every other host's transcripts; each host used to send those copies too (the share held
#    every transcript once per host, 1.04 GB a day of copies). scripts/lib/st_origin.py keeps a file only when
#    Syncthing's global record says this device last modified it AND every version counter is this device's: the
#    rule of claude-config#302 (stignore-live, origin_is_me), so the two tools agree on what "own session" means.
#    Unknown is not sent: a file Syncthing has not scanned yet (asked again next pass), a failed lookup, no version
#    vector or of the wrong shape; a session resumed on another host (a mixed vector) is nobody's. The API unusable
#    (status down, EVERY file lookup failing, or the phase past its deadline): nothing sent, a warn. Some lookups
#    failing (403, 5xx, timeout; not a 404): those files are not sent and the pass is a warn that counts them.
#    The phase has one deadline for its three calls: TRANSCRIPTS_ORIGIN_BUDGET_S (default 300) from here.
#    No Syncthing on the host, or a source in no Syncthing folder: nothing can have been received, all are kept
#    (the first adds nothing to the line, so a host without Syncthing reads as before; the second is said).
#    TRANSCRIPTS_ORIGIN=off turns the filter off (said in the line).
ORG=""; OWARN=""
if [ "$ORIGIN" = off ]; then
  ORG="; origin filter off (TRANSCRIPTS_ORIGIN=off): every transcript here was sent, other hosts' included"
else
  osum="$(mktemp "$STATE/.transcripts-push.osum.XXXXXX")" && ofil="$(mktemp "$STATE/.transcripts-push.ofil.XXXXXX")" \
    || { rm -f -- "${osum:-}"; check_line "$CHECK" fail "cannot create a temp file" "$OWNER"; exit $?; }
  trap 'rm -f -- "$list" "$big" "$rout" "$act" "$osum" "$ofil"; mux_close' EXIT
  ofor=0; ounk=0; ofl=0; omode=""
  odl=$(( $(date +%s) + OBUDGET ))
  for ol in "$list" "$big" "$act"; do
    if ! TRANSCRIPTS_ORIGIN_DEADLINE="$odl" python3 -I "$ROOT/scripts/lib/st_origin.py" --src "$SRC" --summary "$osum" \
         < "$ol" > "$ofil" 2>/dev/null \
       || ! read -r omode okept of ou ofa owhy < "$osum" || ! cat -- "$ofil" > "$ol"; then
      check_line "$CHECK" fail "the origin filter (scripts/lib/st_origin.py) did not finish: nothing sent this pass" "$OWNER"; exit $?
    fi
    of=${of#foreign=}; ou=${ou#unknown=}; ofa=${ofa#failed=}; omode=${omode#mode=}
    [[ "$of" =~ ^[0-9]+$ && "$ou" =~ ^[0-9]+$ && "$ofa" =~ ^[0-9]+$ ]] || { check_line "$CHECK" fail "the origin filter gave an unreadable summary: nothing sent this pass" "$OWNER"; exit $?; }
    ofor=$((ofor + of)); ounk=$((ounk + ou)); ofl=$((ofl + ofa))
    if [ "$omode" = error ]; then
      check_line "$CHECK" warn "the Syncthing API could not tell this host's transcripts from received ones (${owhy#why=}): nothing sent this pass (unknown = not sent)$SW$SWBAD" "$OWNER"; exit $?
    fi
  done
  case "$omode" in
    nofolder) ORG="; $SRC is in no Syncthing folder: every transcript here is its own" ;;
  esac
  [ $((ofor + ounk)) -eq 0 ] || ORG="$ORG; not sent by the origin rule: $ofor from other hosts, $ounk not known to Syncthing yet"
  [ "$ofl" -eq 0 ] || { OWARN=1; ORG="$ORG; $ofl Syncthing lookups failed (403/5xx/timeout): those files not sent"; }
fi
# a name as one safe word: plain when it is plain, shell-quoted (one line, nothing lost) when it is not
enc() { case "$1" in *[!A-Za-z0-9._/-]*) printf '%q' "$1" ;; *) printf '%s' "$1" ;; esac; }
mb() { echo $(( ($1 + 524288) / 1048576 )); }
nover=0; NAMES=""; nlate=0; LNAMES=""; nact=0; ANAMES=""
while IFS= read -r -d '' rec; do nover=$((nover + 1)); NAMES="$NAMES${NAMES:+, }$(enc "${rec#* }") ($(mb "${rec%% *}") MB)"; done < <(sort -z -rn "$big")
while IFS= read -r -d '' rec; do nact=$((nact + 1)); ANAMES="$ANAMES${ANAMES:+, }$(enc "${rec#* }")"; done < <(sort -z "$act")
n=$(tr -cd '\0' < "$list" | wc -c) && [[ "$n" =~ ^[0-9]+$ ]] || { check_line "$CHECK" fail "cannot count the list" "$OWNER"; exit $?; }

# 4. the copy.
#    --partial-dir (the directory above): a copy that is stopped leaves what arrived there; the next pass takes
#    it as the basis, sends the rest, and removes it. --no-whole-file: the delta transfer also to a local
#    destination, which is what lets that basis be used.
#    WHAT COUNTS AS COPIED: --out-format holds %b (bytes sent), which makes rsync write a file's line when that
#    file is FINISHED, not when it starts; and the count is called "copied" only when rsync exited 0. On any
#    other exit the line says FAILED and that the finished transfers are not counted as copied.
#    GREW PAST THE LIMIT DURING THE PASS: found by this script's own second walk (find, NUL-ended names), never
#    read from rsync's text. Whether rsync held such a file back or had copied an earlier, smaller state of it,
#    what is at the destination is not the whole file: it is reported "not copied in full", never as copied.
#    THE PASS BUDGET (lead's ruling of 2026-11-27 20:15): the files go smallest first, in batches of about
#    TRANSCRIPTS_BATCH_MB (32; one rsync, one connection each). Before a batch is STARTED the time this pass has run
#    is compared with TRANSCRIPTS_PASS_BUDGET_S (360): once it is spent no further batch is started, the rest is
#    counted and left for the next pass (warn). Nothing that is running is ever ended by this script: a file in
#    flight ends by finishing or by rsync's own I/O timeout. The first batch always starts.
rc=0; sent=0; left=0; vanished=0; batch="$act"; declare -A given=()
mapfile -d '' -t RECS < <(sort -z -n "$list")
i=0; started=0
while [ "$i" -lt "${#RECS[@]}" ]; do
  if [ "$started" -gt 0 ]; then
    now=$(pass_now) || now=""   # no reading = the budget is spent (fail closed)
    if [ "$CLOCKBAD" = 1 ] || [ -z "$now" ] || [ $(( now - MUXSPENT )) -ge "$BUDGET" ]; then left=$(( ${#RECS[@]} - i )); break; fi
  fi
  : > "$batch"; bsz=0
  while [ "$i" -lt "${#RECS[@]}" ]; do
    rec=${RECS[$i]}; i=$((i + 1)); printf '%s\0' "${rec#* }" >> "$batch"; given["${rec#* }"]=1; bsz=$(( bsz + ${rec%% *} ))
    [ "$bsz" -lt $(( BATCHMB * 1048576 )) ] || break
  done
  prev=""   # the finished-transfer lines of a failed first attempt: they count, the retry only finishes the rest
  for attempt in 1 2; do
    rsync -a --no-owner --no-group "${CPFLAGS[@]}" --max-size="${MAXMB}M" --timeout="$RSYNCTO" --out-format='%i %b %n' --from0 --files-from="$batch" -e "$SSH -o BatchMode=yes -o ConnectTimeout=15$MUXE" -- "$SRC/" "$DEST/" > "$rout" 2>/dev/null; brc=$?
    # a batch that rode a wedged master ends by rsync's own I/O timeout (30, 35) or an ssh failure (255): once more
    # without the mux, which is dropped for the rest of the pass (this loop runs in the main shell)
    if [ "$attempt" = 1 ] && [ -n "$MUXE" ] && { [ "$brc" = 30 ] || [ "$brc" = 35 ] || [ "$brc" = 255 ]; }; then
      prev=$(grep -E '^[<>]f[^ ]{9} [0-9]+ ' "$rout"); MUX=(); MUXE=""
    else break; fi
  done
  # copied = DISTINCT names finished by either attempt (a file both sent is one), by rsync's own lines
  started=$((started + 1)); sent=$(( sent + $( { [ -z "$prev" ] || printf '%s\n' "$prev"; grep -E '^[<>]f[^ ]{9} [0-9]+ ' "$rout"; } \
    | awk '{ n = $0; sub(/^[^ ]+ [0-9]+ /, "", n); if (!(n in s)) { s[n] = 1; c++ } } END { print c + 0 }') ))
  case "$brc" in 0) ;; 24) vanished=1 ;; *) rc=$brc; break ;; esac
done
[ "$rc" -ne 0 ] || [ "$vanished" -eq 0 ] || rc=24
if [ "$started" -gt 0 ]; then
  declare -A seen=()
  while IFS= read -r -d '' rec; do seen["${rec#* }"]=1; done < "$big"
  if ( cd "$SRC" && find . -type f -name '*.jsonl' -newer "$CUT" -size +"${KMAX}"k -printf '%s %P\0' ) > "$rout" 2>/dev/null; then
    while IFS= read -r -d '' rec; do
      [ -z "${seen["${rec#* }"]:-}" ] && [ -n "${given["${rec#* }"]:-}" ] || continue      # only what THIS pass handed to rsync
      nlate=$((nlate + 1)); LNAMES="$LNAMES${LNAMES:+, }$(enc "${rec#* }") ($(mb "${rec%% *}") MB)"
    done < <(sort -z -rn "$rout")
  else
    SWBAD="$SWBAD; the second walk for transcripts that grew past the limit was incomplete"
  fi
fi
LEFT=""; [ "$left" -eq 0 ] || LEFT="; $left not started, left for the next pass (the pass budget of $BUDGET s was spent)"
BIG=""; [ "$nover" -eq 0 ] || BIG="; $nover over $MAXMB MB not copied (token item): $NAMES"
[ "$nlate" -eq 0 ] || BIG="$BIG; $nlate grew past $MAXMB MB during the pass, not copied in full: $LNAMES"
ACT=""; [ "$nact" -eq 0 ] || ACT="; $nact still being written, left for the next pass: $ANAMES"
# THE VERIFY CYCLE (see APPEND MODE): after the appends, one chunk, only when the appends did not fail
VLINE=""; VWARN=""
publish_state() {   # publish_state <path> <content>: a new file renamed over <path> (never follows what is there)
  local t; t=$(mktemp "$STATE/.transcripts-push.vstate.XXXXXX") && printf '%s' "$2" > "$t" && mv -fT -- "$t" "$1" 2>/dev/null && return 0
  rm -f -- "${t:-}"; return 1
}
clear_retry() {   # the retry marker names one chunk; it goes when that chunk is done with, and one that stays is said
  rm -f -- "$VRETRY" 2>/dev/null
  if [ -e "$VRETRY" ] || [ -L "$VRETRY" ]; then VWARN="$VWARN; verify: the retry marker could not be removed ($VRETRY)"; fi
}
verify_chunk() {
  local LC_ALL=C cur="" rec p sz vb=0 taken=0 rest=0 full=0 firstp="" lastp="" vrc vsent chunkf sorted nrec=0 wbad=0 retry=""
  if plainstate "$VCUR"; then IFS= read -r -d '' cur < "$VCUR" || true; fi   # the whole file is the path (no NUL in it)
  if plainstate "$VRETRY"; then IFS= read -r -d '' retry < "$VRETRY" || true; fi
  at_dest mkdir -p -- "$PDIR" >/dev/null 2>&1 || { VWARN="; verify: cannot create the partial directory for $DEST, chunk not checked"; return; }
  chunkf=$(mktemp "$STATE/.transcripts-push.vchunk.XXXXXX") && sorted=$(mktemp "$STATE/.transcripts-push.vsorted.XXXXXX") \
    || { rm -f -- "${chunkf:-}"; VWARN="; verify: cannot create a temp file, chunk not checked"; return; }
  # the sorted list is made whole first and counted against the list: a sort that failed or came back short is not a
  # list to make progress on (it could read as "nothing left": a cycle complete with nothing checked)
  if ! LC_ALL=C sort -z -t " " -k2 "$list" > "$sorted" 2>/dev/null || [ "$(tr -cd '\0' < "$sorted" | wc -c)" != "$n" ]; then
    rm -f -- "$chunkf" "$sorted"; VWARN="; verify: the chunk list could not be built, no progress this pass"; return
  fi
  while IFS= read -r -d '' rec; do
    p=${rec#* }; sz=${rec%% *}
    if [ -n "$cur" ] && ! [[ "$p" > "$cur" ]]; then continue; fi
    if [ "$full" = 1 ] || { [ "$taken" -gt 0 ] && [ $(( vb + sz )) -gt $(( VCHUNK * 1048576 )) ]; }; then full=1; rest=$((rest + 1)); continue; fi
    printf '%s\0' "$p" >> "$chunkf" || wbad=1
    vb=$(( vb + sz )); taken=$((taken + 1)); lastp=$p; [ -n "$firstp" ] || firstp=$p
  done < "$sorted"
  rm -f -- "$sorted"
  if [ "$wbad" = 1 ] || [ "$(tr -cd '\0' < "$chunkf" | wc -c)" != "$taken" ]; then
    rm -f -- "$chunkf"; VWARN="; verify: the chunk's file list could not be written, no progress this pass"; return
  fi
  if [ "$taken" -gt 0 ]; then
    # bounded (TRANSCRIPTS_VERIFY_CHUNK_S, 1200): a chunk never runs into the unit's own limit
    timeout -k 10 "$VCHUNKS" rsync -a --no-owner --no-group --checksum --partial-dir="$PDIR" --no-whole-file --max-size="${MAXMB}M" --timeout="$RSYNCTO" --out-format='%i %b %n' --from0 --files-from="$chunkf" -e "$SSH -o BatchMode=yes -o ConnectTimeout=15$MUXE" -- "$SRC/" "$DEST/" > "$rout" 2>/dev/null; vrc=$?
    rm -f -- "$chunkf"
    vsent=$(grep -cE '^[<>]f[^ ]{9} [0-9]+ ' "$rout")
    case "$vrc" in
      0|24) clear_retry; VLINE="; verify: $taken checked this pass ($vsent replaced)" ;;
      *)  # AT MOST TWO TRIES a cycle: the first failure keeps the cursor (checked again next pass); a second failure of the
          # chunk that starts at the same name moves on past it, naming it as not checked this cycle. A first failure
          # whose marker cannot be written counts as the second (xreview r5): a retry that is never recorded would
          # otherwise be retried on every pass, the cycle never ending
          if [ "$retry" != "$firstp" ]; then
            if publish_state "$VRETRY" "$firstp"; then
              VWARN="; verify: rsync exit $vrc on a chunk of $taken file(s), checked again next pass"; return
            fi
            VWARN="; verify: the retry marker could not be written ($VRETRY), so the chunk is not tried again"
            clear_retry
            VWARN="$VWARN; verify: a chunk of $taken file(s) from $(enc "$firstp") failed (rsync exit $vrc), not checked this cycle"
          else
            clear_retry
            VWARN="$VWARN; verify: a chunk of $taken file(s) from $(enc "$firstp") failed twice (rsync exit $vrc), not checked this cycle"
          fi ;;
    esac
  else
    rm -f -- "$chunkf"
  fi
  if [ "$rest" -gt 0 ]; then
    if [ -n "$VLINE" ]; then VLINE="$VLINE, $rest left for later passes"; else VLINE="; verify: $rest left for later passes"; fi
    publish_state "$VCUR" "$lastp" || VWARN="$VWARN; verify: the cursor could not be written ($VCUR): this chunk is checked again"
  else
    if [ -n "$VLINE" ]; then VLINE="$VLINE, cycle complete"; else VLINE="; verify: cycle complete"; fi
    rm -f -- "$VCUR" 2>/dev/null
    if [ -e "$VCUR" ] || [ -L "$VCUR" ]; then VWARN="$VWARN; verify: the cursor could not be removed ($VCUR): the next pass checks again"; fi
    # a marker left from this cycle (its chunk gone from the list, say) must not cut the next cycle's first try (xreview r5)
    [ ! -e "$VRETRY" ] && [ ! -L "$VRETRY" ] || clear_retry
    publish_state "$VSTAMP" "" || VWARN="$VWARN; verify: the cycle is complete but its stamp could not be written ($VSTAMP): the next pass starts a new cycle"
  fi
}
# a chunk runs after the appends whatever they returned, unless the destination itself was out of reach (then it is
# said): one file the appends could not send (rsync 23) must not keep every other copy from its check
if [ "$VERIFY" = 1 ]; then
  case "$rc" in
    10|12|30|35|255) VWARN="; verify: no chunk this pass (the destination was out of reach: rsync exit $rc)" ;;
    *) verify_chunk ;;
  esac
fi
ACT="$ACT$VLINE$VWARN$ORG"
case "$rc" in
  0)  if [ "$nover" -gt 0 ] || [ "$nlate" -gt 0 ] || [ "$left" -gt 0 ] || [ -n "$SWBAD" ] || [ -n "$VWARN" ] || [ -n "$OWARN" ]; then check_line "$CHECK" warn "$n transcripts changed since the cut, $sent copied this pass to $DEST$LEFT$BIG$ACT$SW$SWBAD" "$OWNER"
      else check_line "$CHECK" ok "$n transcripts changed since the cut, all at $DEST ($sent copied this pass)$ACT$SW" "$OWNER"; fi ;;
  24) check_line "$CHECK" warn "$n listed for $DEST, some vanished mid-pass (next pass retries)$LEFT$BIG$ACT$SW$SWBAD" "$OWNER" ;;   # a session file rotated away while it was read
  *)  check_line "$CHECK" fail "FAILED: rsync exit $rc to $DEST: $sent transfers finished before it, not counted as copied ($n listed)$BIG$ACT$SW$SWBAD" "$OWNER" ;;
esac
