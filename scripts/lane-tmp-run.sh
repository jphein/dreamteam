#!/usr/bin/env bash
# lane-tmp-run.sh <command...>: run a command (a test suite, a mutant run, a gate) with a PRIVATE TMPDIR and
# PYTHONPYCACHEPREFIX on disk, ~/.cache/hr/<6-char id>, and remove that directory on every way out (success, failure,
# SIGTERM, SIGINT, SIGHUP). Never a tmpfs: on the lead host /tmp is 512 MB of RAM, where mutant and gate runs left
# directories of 10-25 MB each and test runs about 1,600 more, until it failed a backup (2026-12-20); XDG_RUNTIME_DIR
# is a tmpfs too (1-3 GB of RAM on the lane hosts), so it is not used either.
# Short, so a unix socket a job makes under it fits the 108-byte limit: 17 bytes after HOME, 25 where HOME is
# /home/<5 chars>. The first version, ~/.cache/<lane>/tmp/run.XXXXXX, put a tmux socket at 132 bytes and turned two
# socket suites red (2026-12-20). A TMPDIR of 40 bytes or more (a long HOME or LANE_TMP_BASE) is said on stderr.
# heavy-run.sh runs every job through this script.
#
# Env: LANE_TMP_BASE (default ~/.cache/hr); LANE_TMP_ALLOW_TMPFS=1 to allow a tmpfs base. LANE and HEAVY_RUN_WHO are
# not read: the path does not name the lane. The command gets TMPDIR, PYTHONPYCACHEPREFIX (inside it) and LANE_TMP
# (the same directory).
# Exit: the command's status (128+n when a signal n ended it); 64 usage; 70 cannot make the directory; 78 the base is
# on a tmpfs (the command never ran); 143 / 130 when this wrapper got TERM / INT or HUP (the command is killed first).
# The command starts with SIGINT and SIGQUIT at their default: bash would run a background command with both ignored,
# and a suite that tests its own signal handling must get them (an env without --default-signal is said).
# Tests: tests/test-lane-tmp-run.sh; mutants: tests/perturb-lane-tmp-run.sh.
set -u
[ $# -ge 1 ] || { echo "usage: lane-tmp-run.sh <command...>" >&2; exit 64; }
base="${LANE_TMP_BASE:-${HOME:-$(cd ~ && pwd)}/.cache/hr}"
made=""; [ -d "$base" ] || made=1
mkdir -p -- "$base" 2>/dev/null || { echo "lane-tmp-run: cannot create $base" >&2; exit 70; }
if [ "${LANE_TMP_ALLOW_TMPFS:-0}" != 1 ] && [ "$(df --output=fstype -- "$base" 2>/dev/null | tail -1 | tr -d ' ')" = tmpfs ]; then
  echo "lane-tmp-run: $base is on a tmpfs (RAM); pick a disk base (LANE_TMP_BASE) or set LANE_TMP_ALLOW_TMPFS=1; not run" >&2
  [ -n "$made" ] && rmdir -- "$base" 2>/dev/null
  exit 78
fi
d=$(mktemp -d "$base/XXXXXX") || { echo "lane-tmp-run: cannot make a directory in $base" >&2; exit 70; }
[ ${#d} -lt 40 ] || echo "lane-tmp-run: TMPDIR $d is ${#d} bytes; a unix socket made under it may pass the 108-byte limit (a shorter HOME or LANE_TMP_BASE helps)" >&2
child=""
cleanup() { [ -n "$child" ] && kill "$child" 2>/dev/null; rm -rf -- "$d"; }
trap cleanup EXIT
trap 'exit 143' TERM
trap 'exit 130' INT HUP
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
