#!/usr/bin/env bash
# lane-tmp-run.sh <command...>: run a command (a test suite, a mutant run, a gate) with a PRIVATE TMPDIR and
# PYTHONPYCACHEPREFIX on disk, ~/.cache/hr/<6-char id>, and remove that directory on every way out (success, failure,
# SIGTERM, SIGINT, SIGHUP). Never a tmpfs: on the lead host /tmp is 512 MB of RAM, where mutant and gate runs left
# directories of 10-25 MB each and test runs about 1,600 more, until it failed a backup (2026-12-20); XDG_RUNTIME_DIR
# is a tmpfs too (1-3 GB of RAM on the lane hosts), so it is not used either.
# Short, so a unix socket a job makes under it keeps its headroom under the 108-byte limit: the default (no
# LANE_TMP_BASE) is 17 bytes after HOME, 25 for a HOME of 8 bytes. The first version, ~/.cache/<lane>/tmp/run.XXXXXX,
# put a tmux socket at 132 bytes and turned two socket suites red (2026-12-20). A --host job runs the far host's own
# copy of this script. Nothing is said about the length: this script's stderr is the job's.
# Every lane shares the base: the tmpfs check reads the nearest directory that exists BEFORE anything is made, so a
# refusal makes and removes nothing, and never removes a base another job made meanwhile (xreview r1 of 568). The base
# is checked through its canonical path (realpath -m), so a ".." after a missing name or a symlinked parent cannot take
# the check to another filesystem, while TMPDIR keeps the base's own spelling (a symlinked HOME stays short); the base
# itself is checked again after the mkdir (a mount made in between), and that refusal leaves the empty base, which
# another job may be using (xreview r2, r3 of 568). A filesystem type df cannot read (no answer, or df fails) counts as
# a tmpfs: never assumed to be a disk; a df without GNU --output (busybox) therefore needs LANE_TMP_ALLOW_TMPFS=1. The
# run directory is checked a third time once made (removed on a refusal). A tmpfs mounted over the base after that
# check (before the command starts, or while it runs) is not watched. A base holding a control character (a newline a
# $( ) would drop) refuses (r4).
# The base is made 0700 (umask 077) and an owned base loses group and other write: ssh-mux trusts no socket root under a
# group- or other-writable directory (main red 12-20, a 0775 base made under umask 002).
# heavy-run.sh runs every job through this script.
#
# Env: LANE_TMP_BASE (default ~/.cache/hr); LANE_TMP_ALLOW_TMPFS=1 to allow a tmpfs base. LANE and HEAVY_RUN_WHO are
# not read: the path does not name the lane. The command gets TMPDIR, PYTHONPYCACHEPREFIX (inside it) and LANE_TMP
# (the same directory).
# Exit: the command's status (128+n when a signal n ended it); 64 usage; 70 cannot make the directory; 78 the base is
# on a tmpfs (the command never ran); 143 / 130 when this wrapper got TERM / INT or HUP (the command gets TERM, then
# KILL after about 5 s of polling, sent before the wrapper exits; a df still running in a check is waited for first).
# The command starts with SIGINT and SIGQUIT at their default: bash would run a background command with both ignored,
# and a suite that tests its own signal handling must get them (an env without --default-signal is said).
# Tests: tests/test-lane-tmp-run.sh; mutants: tests/perturb-lane-tmp-run.sh.
set -u
[ $# -ge 1 ] || { echo "usage: lane-tmp-run.sh <command...>" >&2; exit 64; }
base="${LANE_TMP_BASE:-${HOME:-$(cd ~ && pwd)}/.cache/hr}"
case "$base" in *[[:cntrl:]]*) echo "lane-tmp-run: the base holds a control character; not run" >&2; exit 70 ;; esac
canon=$(realpath -m -- "$base") || { echo "lane-tmp-run: cannot resolve $base" >&2; exit 70; }
ram() {   # true when $1 is on a tmpfs, or df cannot say (unless a tmpfs is allowed)
  local fs
  [ "${LANE_TMP_ALLOW_TMPFS:-0}" != 1 ] || return 1
  fs=$(df --output=fstype -- "$1" 2>/dev/null) || return 0
  fs=$(printf '%s\n' "$fs" | tail -n +2 | tail -1 | tr -d ' ')
  [ -z "$fs" ] || [ "$fs" = tmpfs ]
}
near=$canon; while [ ! -e "$near" ] && [ "$near" != / ]; do near=$(dirname -- "$near"); done
if ram "$near"; then
  echo "lane-tmp-run: $base is on a tmpfs (RAM), or df cannot tell; pick a disk base (LANE_TMP_BASE) or set LANE_TMP_ALLOW_TMPFS=1; not run" >&2
  exit 78
fi
# The base is never writable by group or others: ssh-mux's trust check refuses a socket root under such an ancestor,
# and a base made 0775 under umask 002 sent every job without the mux (main red 12-20). Made under umask 077 (each
# directory -p makes is 0700); one this user already owns loses only its group and other write bits.
(umask 077 && mkdir -p -- "$base") 2>/dev/null || { echo "lane-tmp-run: cannot create $base" >&2; exit 70; }
if [ -O "$base" ]; then
  m=$(stat -c %a -- "$base" 2>/dev/null) && [ $(( 8#$m & 8#022 )) -ne 0 ] && chmod go-w -- "$base" 2>/dev/null
fi
if ram "$canon"; then
  echo "lane-tmp-run: $base is on a tmpfs (RAM), or df cannot tell, found after making it (left: another job may use it); not run" >&2
  exit 78
fi
child="" d=""
# on every way out: the command gets TERM, then KILL if it is still there after about 5 s of polling (the KILL is sent
# before the wrapper exits; its own children are its own to end); then the run directory goes. TERM, INT and HUP are
# ignored once cleanup starts. Armed before mktemp, so a
# signal during the run-dir check below still removes the directory (xreview r5 of 568).
cleanup() {
  local i
  trap '' TERM INT HUP   # a second signal must not cut the teardown short (xreview r6 of 568)
  if [ -n "$child" ] && kill "$child" 2>/dev/null; then
    for i in $(seq 1 50); do kill -0 "$child" 2>/dev/null || break; sleep 0.1; done
    kill -KILL "$child" 2>/dev/null
  fi
  [ -n "$d" ] && rm -rf -- "$d"
}
trap cleanup EXIT
trap 'exit 143' TERM
trap 'exit 130' INT HUP
d=$(mktemp -d "$base/XXXXXX") || { d=""; echo "lane-tmp-run: cannot make a directory in $base" >&2; exit 70; }
if ram "$d"; then
  echo "lane-tmp-run: $d is on a tmpfs (RAM), or df cannot tell, found once made (removed); not run" >&2
  exit 78
fi
export TMPDIR="$d" PYTHONPYCACHEPREFIX="$d/pyc" LANE_TMP="$d"
if env --default-signal=INT,QUIT true 2>/dev/null; then
  env --default-signal=INT,QUIT -- "$@" &
else
  echo "lane-tmp-run: this env has no --default-signal; the command runs with SIGINT and SIGQUIT ignored" >&2
  "$@" &
fi
child=$!
wait "$child"
rc=$?
child=""
exit "$rc"
