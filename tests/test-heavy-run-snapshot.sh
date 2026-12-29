#!/usr/bin/env bash
# scripts/heavy-run.sh: the job script is snapshotted at start (friction a95b35a, 2026-12-29: a gate script rewritten in place
# while its run was open made the shell read on at its old byte offset; the run died on a syntax error with no summary).
# Covers: a sh/bash job script edited in place after the job started still runs as it was at the start (1); $0 is still the
# path as given, so a script that finds its repo from dirname "$0" works (2); arguments arrive exactly (3); the snapshot is
# a 0400 file in a 0700 directory while the job runs and is gone after (4); the exit status is the script's own (5); an
# interpreter option still applies (bash -e, 6); a script that reads BASH_SOURCE is run as given and the run says so (7);
# a python job is run as given (python compiles the whole file at start, 8); an edit made before the job starts reaches it
# (9); a --small job is snapshotted too (10); an option word it cannot keep before -c (bash --) runs as given, said (11).
set -uo pipefail
R="$(cd "$(dirname "$0")/.." && pwd)"; S="$R/scripts/heavy-run.sh"
pass=0; fail=0
ok()  { echo "PASS: $*"; pass=$((pass + 1)); }
bad() { echo "FAIL: $*"; fail=$((fail + 1)); }
T=$(mktemp -d "${XDG_RUNTIME_DIR:-$HOME/.cache}/test-heavy-run-snapshot.XXXXXX") || { echo "FAIL: mktemp"; exit 1; }
cleanup() { [ "$BASHPID" = "$$" ] || return 0; [ -n "${BG:-}" ] && kill "$BG" 2>/dev/null; wait 2>/dev/null; rm -rf -- "$T"; }
trap cleanup EXIT
mkdir -p -- "$T/cwd" && cd -- "$T/cwd" || { echo "FAIL: cd to the test's own directory"; exit 1; }
export HOME="$T/home"; mkdir -p "$HOME/.cache" "$T/shim"
printf '#!/bin/sh\nprintf "Type\\next4\\n"\n' > "$T/shim/df"
# --small runs the job under ionice -c3 nice -n 15: the shims run it as given
printf '#!/bin/sh\nwhile [ $# -gt 0 ]; do case $1 in --) shift; break;; -c*|-n*) case $1 in -c|-n) shift;; esac; shift;; *) break;; esac; done\nexec "$@"\n' > "$T/shim/ionice"
cp "$T/shim/ionice" "$T/shim/nice"; chmod +x "$T/shim/"*; export PATH="$T/shim:$PATH"
unset LANE LANE_TMP_BASE LANE_TMP_ALLOW_TMPFS AGENT_MAIL_FROM ASK_WHO CLAUDECODE HEAVY_RUN_HOST_SLOTS HEAVY_RUN_MAX_HOLD HEAVY_RUN_LANE_CAP
export HEAVY_RUN_LOCK="$T/lock" HEAVY_RUN_POLL=1 HEAVY_RUN_SLOTS=1 HEAVY_RUN_MEM_FLOOR_MB=0 HEAVY_RUN_MAX_LOAD=0 HEAVY_RUN_MAX_PAYLOAD=0
export HEAVY_RUN_QPOLL=2 HEAVY_RUN_QPOLL_MIN=1 HEAVY_RUN_MIN_FREE_GB=0 HEAVY_RUN_CONFIG=/nonexistent/config.json
export HEAVY_RUN_JOBLOG="$T/jobs.log" HEAVY_RUN_HOSTS=gate-only.invalid HEAVY_RUN_LANE_HOSTS="$(hostname -s)"
waitfor() { local i; for i in $(seq 1 100); do [ -e "$1" ] && return 0; sleep 0.1; done; return 1; }

# 1: the in-place edit (same inode, same length up to the changed line, as scp over a live file does)
mkdir -p j1
cat > j1/job.sh <<'EOF'
echo start > j1/out; while [ ! -e j1/go ]; do sleep 0.1; done
echo ORIGINAL >> j1/out
EOF
bash "$S" --wait 5 -- bash j1/job.sh > j1/log 2>&1 & BG=$!
if waitfor j1/out; then
  ino=$(stat -c %i j1/job.sh)
  printf '%s\n%s\n' 'echo start > j1/out; while [ ! -e j1/go ]; do sleep 0.1; done' 'echo EDITED__ >> j1/out' > j1/job.sh
  [ "$(stat -c %i j1/job.sh)" = "$ino" ] || bad "1 setup: the edit changed the inode"
  touch j1/go; wait "$BG"; rc=$?; BG=
  if [ "$rc" = 0 ] && grep -qx ORIGINAL j1/out && ! grep -q EDITED j1/out; then ok "1: a job script edited in place mid-run still runs as it was at the start"
  else bad "1: rc $rc, out: $(tr '\n' ' ' < j1/out)"; fi
else bad "1: the job never started"; kill "$BG" 2>/dev/null; wait "$BG" 2>/dev/null; BG=; fi

# 2: $0 is the path as given; dirname "$0" finds the script's own directory
mkdir -p j2/sub; echo sibling > j2/sub/data.txt
printf 'printf "%%s\\n" "$0" > "$(dirname "$0")/zero"; cat "$(dirname "$0")/data.txt" > "$(dirname "$0")/read"\n' > j2/sub/job.sh
bash "$S" --wait 5 -- bash j2/sub/job.sh > j2/log 2>&1; rc=$?
[ "$rc" = 0 ] && [ "$(cat j2/sub/zero 2>/dev/null)" = j2/sub/job.sh ] && [ "$(cat j2/sub/read 2>/dev/null)" = sibling ] \
  && ok "2: \$0 is the path as given and dirname \"\$0\" finds the script's siblings" || bad "2: rc $rc, zero '$(cat j2/sub/zero 2>/dev/null)', read '$(cat j2/sub/read 2>/dev/null)'"

# 3: arguments exactly
mkdir -p j3; printf 'for a in "$@"; do printf "[%%s]" "$a"; done > j3/args; echo $# >> j3/args\n' > j3/job.sh
bash "$S" --wait 5 -- bash j3/job.sh 'a b' '' '$x' '-c' > j3/log 2>&1; rc=$?
[ "$rc" = 0 ] && [ "$(cat j3/args)" = '[a b][][$x][-c]4' ] && ok "3: arguments arrive exactly" || bad "3: rc $rc, args '$(cat j3/args 2>/dev/null)'"

# 4: what the job runs is a 0400 file in a 0700 directory, and both are gone after the run
mkdir -p j4
printf 's=${HEAVY_RUN_SNAPSHOT:-none}; echo "$s" > j4/path; stat -c %%a "$s" > j4/fmode 2>&1; stat -c %%a "$(dirname "$s")" > j4/dmode 2>&1; cmp -s "$s" j4/job.sh && echo same > j4/cmp\n' > j4/job.sh
bash "$S" --wait 5 -- bash j4/job.sh > j4/log 2>&1; rc=$?
p=$(cat j4/path 2>/dev/null)
if [ "$rc" = 0 ] && [ "$p" != none ] && [ "$(cat j4/fmode)" = 400 ] && [ "$(cat j4/dmode)" = 700 ] && [ -e j4/cmp ] && [ ! -e "$p" ] && [ ! -e "$(dirname "$p")" ]; then
  ok "4: the job runs a 0400 copy in a 0700 directory, removed after the run"
else bad "4: rc $rc, path '$p', modes $(cat j4/fmode 2>/dev/null)/$(cat j4/dmode 2>/dev/null), cmp $([ -e j4/cmp ] && echo same || echo differs), left $([ -n "$p" ] && [ -e "$p" ] && echo yes || echo no)"; fi

# 5: the script's own exit status
mkdir -p j5; printf 'exit 7\n' > j5/job.sh
bash "$S" --wait 5 -- bash j5/job.sh > j5/log 2>&1; rc=$?
[ "$rc" = 7 ] && ok "5: the exit status is the script's own (7)" || bad "5: rc $rc"

# 6: an interpreter option still applies
mkdir -p j6; printf 'false\necho after > j6/after\n' > j6/job.sh
bash "$S" --wait 5 -- bash -e j6/job.sh > j6/log 2>&1; rc=$?
[ "$rc" = 1 ] && [ ! -e j6/after ] && ok "6: bash -e still stops the script at its first failure" || bad "6: rc $rc, after $([ -e j6/after ] && echo ran || echo no)"

# 7: a script that reads BASH_SOURCE (which a snapshot would change) runs as given, and the run says so
mkdir -p j7; printf 'printf "%%s\\n" "${BASH_SOURCE[0]}" > j7/src; echo "${HEAVY_RUN_SNAPSHOT:-unset}" > j7/snap\n' > j7/job.sh
bash "$S" --wait 5 -- bash j7/job.sh > j7/log 2>&1; rc=$?
[ "$rc" = 0 ] && [ "$(cat j7/src)" = j7/job.sh ] && [ "$(cat j7/snap)" = unset ] && grep -q 'BASH_SOURCE.*not snapshotted' j7/log \
  && ok "7: a script that reads BASH_SOURCE runs as given, and the run says it is not snapshotted" || bad "7: rc $rc, src '$(cat j7/src 2>/dev/null)', snap '$(cat j7/snap 2>/dev/null)', log: $(tr '\n' ' ' < j7/log)"

# 8: a python job runs as given
mkdir -p j8; printf 'import os, sys\nopen("j8/out", "w").write(sys.argv[0] + " " + os.environ.get("HEAVY_RUN_SNAPSHOT", "unset"))\n' > j8/job.py
bash "$S" --wait 5 -- python3 j8/job.py > j8/log 2>&1; rc=$?
[ "$rc" = 0 ] && [ "$(cat j8/out)" = "j8/job.py unset" ] && ok "8: a python job runs as given (python compiles the whole file at start)" || bad "8: rc $rc, out '$(cat j8/out 2>/dev/null)'"

# 9: an edit made while the job waits for the lock reaches it (the snapshot is taken at the start, not at submit)
mkdir -p j9; printf 'echo FIRST > j9/out\n' > j9/job.sh
exec 8>>"$T/lock"; flock 8
bash "$S" --wait 20 -- bash j9/job.sh > j9/log 2>&1 & BG=$!
sleep 1.5; printf 'echo SECOND > j9/out\n' > j9/job.sh; flock -u 8; exec 8>&-
wait "$BG"; rc=$?; BG=
grep -qiE "held|wait|busy" j9/log || bad "9 setup: the job never waited for the lock: $(tr "\n" " " < j9/log)"
[ "$rc" = 0 ] && [ "$(cat j9/out 2>/dev/null)" = SECOND ] && ok "9: an edit made before the job starts reaches it" || bad "9: rc $rc, out '$(cat j9/out 2>/dev/null)'"

# 10: a --small job is snapshotted too
mkdir -p j10; printf 'echo "${HEAVY_RUN_SNAPSHOT:-unset}" > j10/snap\n' > j10/job.sh
bash "$S" --small --wait 5 -- bash j10/job.sh > j10/log 2>&1; rc=$?
s10=$(cat j10/snap 2>/dev/null)
[ "$rc" = 0 ] && [ -n "$s10" ] && [ "$s10" != unset ] && [ "$(basename "$s10")" = job.sh ] && ok "10: a --small job runs its snapshot too" || bad "10: rc $rc, snap '$s10', log: $(tr '\n' ' ' < j10/log | cut -c1-300)"

# 11: an interpreter option word it cannot keep in front of -c (here "--") runs the script as given, and the run says so
mkdir -p j11; printf 'echo "${HEAVY_RUN_SNAPSHOT:-unset} $1" > j11/out\n' > j11/job.sh
bash "$S" --wait 5 -- bash -- j11/job.sh arg > j11/log 2>&1; rc=$?
[ "$rc" = 0 ] && [ "$(cat j11/out 2>/dev/null)" = "unset arg" ] && grep -q 'not snapshotted' j11/log \
  && ok "11: bash -- SCRIPT runs as given and the run says it is not snapshotted" || bad "11: rc $rc, out '$(cat j11/out 2>/dev/null)', log: $(tr '\n' ' ' < j11/log | cut -c1-300)"

echo "heavy-run snapshot: $pass passed, $fail failed"
[ "$fail" -eq 0 ]
