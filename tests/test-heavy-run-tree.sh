#!/usr/bin/env bash
# heavy-run.sh: a job whose tree is removed under it never ends 0 (Flow 679c9075: three gates logged exit=0 while the
# caller's EXIT trap had removed the clone mid-run). The tree is the run's cwd and every CMD word that is an absolute
# directory when the job starts (the clone is often an argument, cd'd into by the job).
set -u
R="$(cd "$(dirname "$0")/.." && pwd)"; S=${HEAVY_RUN_UNDER_TEST:-$R/scripts/heavy-run.sh}
pass=0; fail=0
ok()  { echo "PASS: $*"; pass=$((pass + 1)); }
bad() { echo "FAIL: $*"; fail=$((fail + 1)); }
T=$(mktemp -d "${XDG_RUNTIME_DIR:-$HOME/.cache}/test-heavy-tree.XXXXXX") || { echo "FAIL: mktemp"; exit 1; }
trap 'rm -rf -- "$T"' EXIT
mkdir -p "$T/home/.cache" "$T/shim" || { echo "FAIL: mkdir"; exit 1; }
export HOME="$T/home" HEAVY_RUN_LOCK="$T/lock" HEAVY_RUN_SMALL_LOCK="$T/small" HEAVY_RUN_POLL=1 HEAVY_RUN_QPOLL=1
export HEAVY_RUN_JOBLOG="$T/jobs.log"
unset LANE LANE_TMP_BASE LANE_TMP_ALLOW_TMPFS AGENT_MAIL_FROM ASK_WHO CLAUDECODE HEAVY_RUN_SLOTS HEAVY_RUN_HOST_SLOTS HEAVY_RUN_MAX_HOLD HEAVY_RUN_MEMINFO
export HEAVY_RUN_MEM_FLOOR_MB=0 HEAVY_RUN_ADMIT_SETTLE=0 HEAVY_RUN_MIN_FREE_GB=0 HEAVY_RUN_CONFIG=/nonexistent/config.json HEAVY_RUN_HOSTS="gate-a"
printf '#!/bin/sh\nprintf "Type\\next4\\n"\n' > "$T/shim/df"; chmod +x "$T/shim/df"; export PATH="$T/shim:$PATH"

# $1: the status wanted; $2: what; $3: the path the run must name as vanished, or no; $4: the directory heavy-run is run
# from; then heavy-run's own arguments
run() {
  local want=$1 what=$2 gone=$3 from=$4 rc last; shift 4
  : > "$T/jobs.log"; rm -f -- "$T"/lock.last "$T"/small.last
  ( cd -- "$from" && exec bash "$S" --wait 10 "$@" ) > "$T/out" 2>&1; rc=$?
  last=$(tail -n 1 "$T/jobs.log")
  if [ "$gone" != no ]; then
    [ "$rc" = "$want" ] && grep -qF "exit=$want " <<<"$last" && grep -qF "tree vanished: $gone" <<<"$last" && grep -qF "heavy-run: tree vanished: $gone" "$T/out" \
      && cat "$T"/lock.last "$T"/small.last 2>/dev/null | grep -qF "tree vanished: $gone" \
      && ok "$what: $want, said and recorded" || bad "$what: rc $rc, log: ${last:0:200} out: $(tr '\n' '|' < "$T/out" | cut -c1-200)"
  else
    [ "$rc" = "$want" ] && ! cat "$T/jobs.log" "$T/out" "$T"/lock.last "$T"/small.last 2>/dev/null | grep -q 'tree vanished' \
      && ok "$what: $want, nothing said" || bad "$what: rc $rc, log: ${last:0:200} out: $(tr '\n' '|' < "$T/out" | cut -c1-200)"
  fi
}
tree() { rm -rf -- "$T/tree" "$T/at"; mkdir -p "$T/tree" "$T/at"; }

tree; run 66 "the cwd is removed mid-run" "$T/tree" "$T/tree" -- bash -c 'rm -rf -- "$1"; true' _ "$T/tree"
tree; run 66 "the cwd is removed and no word names it" "$T/tree" "$T/tree" -- bash -c 'rm -rf -- "$PWD"; true'
tree; run 66 "a tree passed as an argument is removed (the real shape)" "$T/tree" "$T/at" -- bash -c 'cd "$1" && rm -rf -- "$1"; true' _ "$T/tree"
tree; run 66 "the cwd is removed and made again" "$T/tree" "$T/tree" -- bash -c 'd=$PWD; mv -- "$d" "$d.old"; mkdir -- "$d"'
tree; run 66 "a --small job too" "$T/tree" "$T/at" --small -- bash -c 'rm -rf -- "$1"' _ "$T/tree"
tree; run 7 "a failing job keeps its own status and is still marked" "$T/tree" "$T/at" -- bash -c 'rm -rf -- "$1"; exit 7' _ "$T/tree"
tree; mkdir -p "$T/scratch"; run 66 "a job that removes the scratch dir it was given ends 66 (the intended trade)" "$T/scratch" "$T/at" -- bash -c 'rm -rf -- "$1"' _ "$T/scratch"
tree; run 0 "the same scratch dir passed relative is not watched" no "$T/at" -- bash -c 'rm -rf -- "$1"' _ ../tree
tree; run 0 "a tree that stays" no "$T/tree" -- bash -c 'true' _ "$T/at"
tree; run 0 "a directory the job makes and removes" no "$T/tree" -- bash -c 'mkdir -p x && rm -rf x'
tree; run 0 "an argument directory removed and made again" no "$T/at" -- bash -c 'rm -rf -- "$1"; mkdir -- "$1"' _ "$T/tree"
tree; run 0 "a removed file argument is not a tree" no "$T/at" -- bash -c ': > "$1/f"; rm -f -- "$1/f"' _ "$T/tree"
tree; run 3 "a failing job with its tree there" no "$T/tree" -- bash -c 'exit 3'

echo "heavy-run-tree: $pass passed, $fail failed"
[ "$fail" -eq 0 ]
