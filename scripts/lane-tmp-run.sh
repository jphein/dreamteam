#!/usr/bin/env bash
# lane-tmp-run.sh <command...>: run a command (a test suite, a mutant run, a gate) with a PRIVATE TMPDIR and
# PYTHONPYCACHEPREFIX under the lane's cache on disk, and remove that directory on every way out (success, failure,
# SIGTERM, SIGINT, SIGHUP). Never a tmpfs: on the lead host /tmp is 512 MB of RAM, where mutant and gate runs left
# directories of 10-25 MB each and test runs about 1,600 more, until it failed a backup (2026-12-20).
# heavy-run.sh runs every job through this script, as LANE=<its --who>.
#
# Env: LANE (default HEAVY_RUN_WHO, else "lane"; any byte outside [A-Za-z0-9._-] becomes "_", and a leading dot gets a
# "_" before it, so the name is one plain directory under ~/.cache); LANE_TMP_BASE (default ~/.cache/$LANE/tmp);
# LANE_TMP_ALLOW_TMPFS=1 to allow a tmpfs base. The command gets TMPDIR, PYTHONPYCACHEPREFIX (inside it) and LANE_TMP
# (the same directory).
# Exit: the command's status (128+n when a signal n ended it); 64 usage; 70 cannot make the directory; 78 the base is
# on a tmpfs (the command never ran); 143 / 130 when this wrapper got TERM / INT or HUP (the command is killed first).
# The command starts with SIGINT and SIGQUIT at their default: bash would run a background command with both ignored,
# and a suite that tests its own signal handling must get them (an env without --default-signal is said).
# Tests: tests/test-lane-tmp-run.sh; mutants: tests/perturb-lane-tmp-run.sh.
set -u
[ $# -ge 1 ] || { echo "usage: lane-tmp-run.sh <command...>" >&2; exit 64; }
lane=${LANE:-${HEAVY_RUN_WHO:-lane}}
lane=${lane//[^A-Za-z0-9._-]/_}
case "$lane" in .*) lane="_$lane" ;; esac
base="${LANE_TMP_BASE:-${HOME:-$(cd ~ && pwd)}/.cache/$lane/tmp}"
made=""; [ -d "$base" ] || made=1
mkdir -p -- "$base" 2>/dev/null || { echo "lane-tmp-run: cannot create $base" >&2; exit 70; }
if [ "${LANE_TMP_ALLOW_TMPFS:-0}" != 1 ] && [ "$(df --output=fstype -- "$base" 2>/dev/null | tail -1 | tr -d ' ')" = tmpfs ]; then
  echo "lane-tmp-run: $base is on a tmpfs (RAM); pick a disk base (LANE_TMP_BASE) or set LANE_TMP_ALLOW_TMPFS=1; not run" >&2
  [ -n "$made" ] && rmdir -- "$base" 2>/dev/null
  exit 78
fi
d=$(mktemp -d "$base/run.XXXXXX") || { echo "lane-tmp-run: cannot make a directory in $base" >&2; exit 70; }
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
