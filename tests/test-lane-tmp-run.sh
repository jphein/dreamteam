#!/usr/bin/env bash
# scripts/lane-tmp-run.sh: a job gets a PRIVATE TMPDIR (and PYTHONDONTWRITEBYTECODE=1) under the lane's cache on disk, never a
# RAM-backed /tmp, and the directory is removed on every way out. On the lead host /tmp is a 512 MB tmpfs: mutant and
# gate runs left 27 directories of 10-25 MB each there, and test runs about 1,600 more; it failed a backup (2026-12-20).
# Covers: the job's TMPDIR and LANE_TMP sit under the base (no bytecode, no prefix of ours: Flow 2467f0f1, case 1b) and are gone after success, failure and a
# job killed by a signal; the job's exit status is passed through; TERM, INT and HUP to the wrapper remove the directory
# and kill the job; the job starts with SIGINT and SIGQUIT at their default (an async job in bash would ignore them); a
# tmpfs base is refused (78) unless allowed, and the command never runs; a base that cannot be made is 70; no command is
# 64; the default TMPDIR is ~/.cache/hr/<6-char id>, 17 bytes after HOME (25 for a HOME of 8 bytes), which gives a unix
# socket made under it back the headroom the 108-byte limit needs (raven's tmux socket under the old ~/.cache/<lane>/tmp/run.XXXXXX
# was 132, 2026-12-20); LANE and HEAVY_RUN_WHO no longer shape the path; nothing is said about the length.
# LTR_SCRIPT runs the checks on a mutant copy (tests/perturb-lane-tmp-run.sh).
set -uo pipefail
R="$(cd "$(dirname "$0")/.." && pwd)"; S="${LTR_SCRIPT:-$R/scripts/lane-tmp-run.sh}"
pass=0; fail=0
ok()  { echo "PASS: $*"; pass=$((pass + 1)); }
bad() { echo "FAIL: $*"; fail=$((fail + 1)); }
T=$(mktemp -d "${XDG_RUNTIME_DIR:-$HOME/.cache}/tlr.XXXXXX") || { echo "FAIL: mktemp"; exit 1; }
BG=""
cleanup() { [ -n "$BG" ] && kill "$BG" 2>/dev/null; wait 2>/dev/null; rm -rf -- "$T"; }
trap cleanup EXIT
cd -- "$T" || exit 1
unset LANE HEAVY_RUN_WHO LANE_TMP_ALLOW_TMPFS
B="$T/base"
export LANE_TMP_BASE="$B"
# df is a PATH shim for the whole suite: the tmpfs check reads df, and this test's own directory may itself be on a tmpfs
# (XDG_RUNTIME_DIR). It says ext4 unless STUB_FSTYPE says otherwise, or the path it is asked about (its third argument,
# as `df --output=fstype -- PATH`) is STUB_TMPFS_UNDER or below it, or STUB_TMPFS_SECOND names a counter file and this
# is its second call or later (STUB_TMPFS_FROM=N: its (N+1)th call or later; a mount that appears between the checks).
# STUB_DF_MKDIR makes a directory while df runs (another job making the base); STUB_DF_FAIL makes df fail with no
# output; STUB_DF_RC makes df print its answer and then exit with that status; STUB_DF_HANG names a counter file, and
# df's third call or later writes <file>.on and hangs 5 s (the run-dir check, held open). Section 5.
mkdir -p "$T/shim"
cat > "$T/shim/df" <<'SH'
#!/bin/sh
[ -n "${STUB_DF_FAIL:-}" ] && exit 1
[ -n "${STUB_DF_MKDIR:-}" ] && mkdir -p "$STUB_DF_MKDIR"
t=${STUB_FSTYPE:-ext4}
if [ -n "${STUB_TMPFS_UNDER:-}" ]; then case "$3" in "$STUB_TMPFS_UNDER"|"$STUB_TMPFS_UNDER"/*) t=tmpfs ;; esac; fi
if [ -n "${STUB_TMPFS_SECOND:-}" ]; then n=$(cat "$STUB_TMPFS_SECOND" 2>/dev/null || echo 0); [ "$n" -ge "${STUB_TMPFS_FROM:-1}" ] && t=tmpfs; echo $((n + 1)) > "$STUB_TMPFS_SECOND"; fi
printf 'Type\n%s\n' "$t"
if [ -n "${STUB_DF_HANG:-}" ]; then n=$(cat "$STUB_DF_HANG" 2>/dev/null || echo 0); echo $((n + 1)) > "$STUB_DF_HANG"; [ "$n" -ge 2 ] && { : > "$STUB_DF_HANG.on"; exec sleep 5; }; fi
exit "${STUB_DF_RC:-0}"
SH
chmod +x "$T/shim/df"
export PATH="$T/shim:$PATH"
empty() { [ -d "$1" ] && [ -r "$1" ] && [ -x "$1" ] && ( shopt -s dotglob nullglob; set -- "$1"/*; [ $# -eq 0 ] ); }   # hidden and newline names too
waitfor() { local _i; for _i in $(seq 1 100); do eval "$1" && return 0; sleep 0.05; done; return 1; }
gone() { local _i; for _i in $(seq 1 60); do kill -0 "$1" 2>/dev/null || return 0; sleep 0.05; done; return 1; }

# 1. success: TMPDIR under the base, LANE_TMP the same dir; all gone after. Python writes no bytecode in the job
# (PYTHONDONTWRITEBYTECODE=1), and the wrapper sets no PYTHONPYCACHEPREFIX: a prefix the caller had is left as it was
# (Flow 2467f0f1: the per-run prefix let a kept work dir read the previous mutant's bytecode, case 1b).
PYTHONPYCACHEPREFIX=/dev/null/inherited bash "$S" bash -c 'echo "$TMPDIR"; echo "${PYTHONPYCACHEPREFIX-unset}"; echo "$LANE_TMP"; echo "${PYTHONDONTWRITEBYTECODE-unset}"; touch "$TMPDIR/x"' > "$T/o1" 2> "$T/e1"; rc=$?
{ read -r t1; read -r p1; read -r l1; read -r w1; } < "$T/o1"
[ $rc -eq 0 ] && ok "success: rc 0" || bad "success: rc $rc $(cat "$T/e1")"
[[ "$t1" =~ ^"$B"/[A-Za-z0-9]{6}$ ]] && ok "TMPDIR is <base>/<6-char id> ($t1)" || bad "TMPDIR '$t1' not <base>/<6-char id> ($B)"
[ "$w1" = 1 ] && ok "the job gets PYTHONDONTWRITEBYTECODE=1" || bad "the job's PYTHONDONTWRITEBYTECODE is '$w1', want 1"
[ "$p1" = /dev/null/inherited ] && ok "the caller's PYTHONPYCACHEPREFIX is left as it was" || bad "PYTHONPYCACHEPREFIX is '$p1', want the caller's /dev/null/inherited"
( unset PYTHONPYCACHEPREFIX; bash "$S" bash -c 'echo "${PYTHONPYCACHEPREFIX-unset}"' ) > "$T/o1p" 2>/dev/null
[ "$(cat "$T/o1p")" = unset ] && ok "no PYTHONPYCACHEPREFIX is set when the caller had none" || bad "the wrapper set PYTHONPYCACHEPREFIX='$(cat "$T/o1p")'"
[ "$l1" = "$t1" ] && ok "LANE_TMP names the same dir" || bad "LANE_TMP '$l1' != '$t1'"
[ -n "$t1" ] && [ ! -e "$t1" ] && empty "$B" && ok "the dir is gone after success, the base left empty" || bad "after success: $(ls -A "$B" 2>&1)"

# 1b. Flow 2467f0f1: a mutant runner that keeps ONE work dir, under the unit's env, does not run the previous mutant's
# bytecode. Two mutants of an imported module, the same size and the same whole-second mtime (a runner applies them
# within one second), run in ONE job: Python trusts a .pyc by mtime and size, so with bytecode written the second run
# prints the first mutant's value. The runner itself sets nothing (no PYTHONDONTWRITEBYTECODE of its own). Not covered:
# `python3 -I` ignores both variables (-I implies -E), so an isolated run keeps whatever bytecode rule it sets itself.
W="$T/work1b"; mkdir -p "$W"
printf 'import os, sys\nsys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))\nimport mod\nprint(mod.V)\n' > "$W/main.py"
printf 'V = "A"\n' > "$W/mod.py"; touch -d @1700000000 "$W/mod.py"
cat > "$W/runner.sh" <<'RUN'
cd "$1" || exit 9
python3 main.py
printf 'V = "B"\n' > mod.py; touch -d @1700000000 mod.py
python3 main.py
RUN
( unset PYTHONDONTWRITEBYTECODE PYTHONPYCACHEPREFIX; bash "$S" bash "$W/runner.sh" "$W" ) > "$T/o1b" 2> "$T/e1b"; rc=$?
[ $rc -eq 0 ] && [ "$(tr '\n' ' ' < "$T/o1b")" = "A B " ] && ok "two same-size, same-second mutants in one work dir: the second runs its own code (A then B)" \
  || bad "two same-size, same-second mutants in one work dir printed '$(tr '\n' ' ' < "$T/o1b")' (rc $rc), want 'A B ': the second ran stale bytecode $(head -c 200 "$T/e1b")"
[ -z "$(find "$W" -name '__pycache__' -o -name '*.pyc' 2>/dev/null)" ] && ok "no bytecode written into the work dir" || bad "bytecode left in the work dir: $(find "$W" -name '*.pyc' | head -3)"

# 2. the job's exit status is passed through; the dir is gone after a failure too
for want in 0 7 42 1; do
  bash "$S" bash -c "touch \"\$TMPDIR/x\"; exit $want" 2>/dev/null; rc=$?
  [ $rc -eq "$want" ] && empty "$B" && ok "status $want passed through, dir gone" || bad "status $want: rc $rc, base $(ls -A "$B")"
done
bash "$S" bash -c 'touch "$TMPDIR/x"; kill -KILL $$' 2>/dev/null; rc=$?
[ $rc -eq 137 ] && empty "$B" && ok "a job killed by SIGKILL: 137, dir gone" || bad "killed job: rc $rc, base $(ls -A "$B")"

# 3. TERM, INT and HUP to the wrapper: the dir is removed and the job is killed. The wrapper is started with INT and HUP
#    at their default (an async command in this test would inherit INT ignored, and a trap cannot catch that).
for sig in TERM INT HUP; do
  rm -f "$T/jobpid"
  env --default-signal=INT,HUP bash "$S" bash -c 'touch "$TMPDIR/x"; echo $$ > "$0"; exec sleep 30' "$T/jobpid" 2>/dev/null & BG=$!
  waitfor "[ -s '$T/jobpid' ]" || bad "$sig: the job never started"
  jobp=$(cat "$T/jobpid" 2>/dev/null)
  kill -"$sig" "$BG"; wait "$BG"; rc=$?; BG=""
  case $sig in TERM) want=143 ;; *) want=130 ;; esac
  [ $rc -eq "$want" ] && ok "$sig to the wrapper: rc $want" || bad "$sig to the wrapper: rc $rc"
  empty "$B" && ok "$sig to the wrapper: the dir is gone" || bad "$sig: base holds $(ls -A "$B")"
  [ -n "$jobp" ] && gone "$jobp" && ok "$sig to the wrapper: the job ($jobp) is killed too" || { bad "$sig: the job $jobp outlived the wrapper"; kill "$jobp" 2>/dev/null; }
done

# 3b. a job that ignores TERM is still ended when the wrapper is (TERM, then KILL after a short wait; xreview r5 of 568)
rm -f "$T/jobpid"
env --default-signal=INT,HUP bash "$S" bash -c 'trap "" TERM; echo $$ > "$0"; exec sleep 30' "$T/jobpid" 2>/dev/null & BG=$!
waitfor "[ -s '$T/jobpid' ]" || bad "3b: the job never started"
jobp=$(cat "$T/jobpid" 2>/dev/null)
kill -TERM "$BG"; wait "$BG"; rc=$?; BG=""
[ $rc -eq 143 ] && [ -n "$jobp" ] && gone "$jobp" && empty "$B" && ok "a job that ignores TERM is ended with the wrapper, dir gone" \
  || { bad "3b: rc $rc, job $jobp $(kill -0 "$jobp" 2>/dev/null && echo ALIVE)"; kill -KILL "$jobp" 2>/dev/null; }
# 3d. a second TERM while cleanup waits on a job that ignores TERM does not cut cleanup short (xreview r6 of 568)
rm -f "$T/jobpid"
env --default-signal=INT,HUP bash "$S" bash -c 'trap "" TERM; echo $$ > "$0"; exec sleep 30' "$T/jobpid" 2>/dev/null & BG=$!
waitfor "[ -s '$T/jobpid' ]" || bad "3d: the job never started"
jobp=$(cat "$T/jobpid" 2>/dev/null)
kill -TERM "$BG"; sleep 0.5; kill -TERM "$BG" 2>/dev/null; kill -HUP "$BG" 2>/dev/null; wait "$BG"; rc=$?; BG=""
[ -n "$jobp" ] && gone "$jobp" && empty "$B" && ok "TERM then TERM and HUP during cleanup: the job ended, the dir gone" \
  || { bad "3d: rc $rc, job $jobp $(kill -0 "$jobp" 2>/dev/null && echo ALIVE), base [$(ls -A "$B")]"; kill -KILL "$jobp" 2>/dev/null; }
# 3c. TERM while the run directory is being checked (df held open): the directory is still removed (xreview r5 of 568)
rm -f "$T/hang" "$T/hang.on"
env --default-signal=INT,HUP STUB_DF_HANG="$T/hang" LANE_TMP_BASE="$T/hb" bash "$S" touch "$T/ran3c" 2>/dev/null & BG=$!
waitfor "[ -e '$T/hang.on' ]" || bad "3c: df never hung"
kill -TERM "$BG"; wait "$BG"; rc=$?; BG=""
[ $rc -eq 143 ] && [ ! -e "$T/ran3c" ] && empty "$T/hb" && ok "TERM during the run-dir check: 143, the dir removed, not run" || bad "3c: rc $rc, left [$(ls -A "$T/hb" 2>&1)]"

# 4. the job starts with SIGINT and SIGQUIT at their default, even though the wrapper runs it in the background
bash "$S" bash -c 'grep "^SigIgn:" /proc/$$/status' > "$T/o4" 2>/dev/null
ign=$(awk '{print $2}' "$T/o4")
if [ -n "$ign" ] && [ $(( 0x$ign & 0x6 )) -eq 0 ]; then ok "the job's SIGINT and SIGQUIT are not ignored (SigIgn $ign)"
else bad "the job ignores SIGINT or SIGQUIT (SigIgn '${ign}')"; fi

# 5. a tmpfs base is refused (78), the command never runs and the new base is not left behind; allowed when asked.
#    df is the PATH shim above, so the check is the script's reading of df, not this host's mounts.
STUB_FSTYPE=tmpfs LANE_TMP_BASE="$T/tb" bash "$S" touch "$T/ran5" 2> "$T/e5"; rc=$?
[ $rc -eq 78 ] && ok "a tmpfs base: 78" || bad "tmpfs base: rc $rc"
[ ! -e "$T/ran5" ] && ok "a tmpfs base: the command never ran" || bad "tmpfs base: the command ran"
grep -q 'tmpfs' "$T/e5" && ok "a tmpfs base: said" || bad "tmpfs base said: $(cat "$T/e5")"
[ ! -e "$T/tb" ] && ok "a tmpfs base: nothing is made" || bad "tmpfs base: $T/tb left behind"
# another job (tmpfs allowed) makes the same base while this one is deciding (the df shim makes it, xreview r1 of 568):
# the refusing job leaves it alone, so the other job's mktemp still has its base
STUB_FSTYPE=tmpfs STUB_DF_MKDIR="$T/tr" LANE_TMP_BASE="$T/tr" bash "$S" touch "$T/ran5r" 2>/dev/null; rc=$?
[ $rc -eq 78 ] && [ -d "$T/tr" ] && [ ! -e "$T/ran5r" ] && ok "a tmpfs refusal never removes a base another job made meanwhile" \
  || bad "race: rc $rc, base $([ -d "$T/tr" ] && echo kept || echo REMOVED)"
STUB_FSTYPE=tmpfs LANE_TMP_ALLOW_TMPFS=1 LANE_TMP_BASE="$T/tb" bash "$S" touch "$T/ran5b" 2>/dev/null; rc=$?
[ $rc -eq 0 ] && [ -e "$T/ran5b" ] && ok "a tmpfs base with LANE_TMP_ALLOW_TMPFS=1 runs" || bad "allowed tmpfs: rc $rc"
STUB_FSTYPE=ext4 LANE_TMP_BASE="$T/tb" bash "$S" touch "$T/ran5c" 2>/dev/null; rc=$?
[ $rc -eq 0 ] && [ -e "$T/ran5c" ] && ok "control: the same shim saying ext4 runs" || bad "ext4 control: rc $rc"

# a base whose path reaches a tmpfs only through ".." after a missing name, or through a symlink (xreview r2 of 568):
# the check reads the canonical path, so both refuse and the command never runs
mkdir -p "$T/ram"; ln -s "$T/ram" "$T/lnk"
STUB_TMPFS_UNDER="$T/ram" LANE_TMP_BASE="$T/missing/../ram/b1" bash "$S" touch "$T/ran5d" 2>/dev/null; rc=$?
[ $rc -eq 78 ] && [ ! -e "$T/ran5d" ] && ok "a base reaching a tmpfs through missing/..: 78, not run" || bad "missing/.. base: rc $rc"
STUB_TMPFS_UNDER="$T/ram" LANE_TMP_BASE="$T/lnk/b2" bash "$S" touch "$T/ran5e" 2>/dev/null; rc=$?
[ $rc -eq 78 ] && [ ! -e "$T/ran5e" ] && ok "a base reaching a tmpfs through a symlinked parent: 78, not run" || bad "symlinked base: rc $rc"
# a tmpfs that appears between the check and the mkdir: refused after the mkdir, the command never runs, and the base
# is left (another job may be using it)
STUB_TMPFS_SECOND="$T/dfn" LANE_TMP_BASE="$T/late/b3" bash "$S" touch "$T/ran5f" 2> "$T/e5f"; rc=$?
[ $rc -eq 78 ] && [ ! -e "$T/ran5f" ] && empty "$T/late/b3" \
  && ok "a tmpfs found after the mkdir: 78, not run, the empty base left" || bad "late tmpfs: rc $rc [$(cat "$T/e5f")]"

# a filesystem type that cannot be read is not taken for a disk (xreview r3 of 568): 78, not run; allowed when asked
STUB_DF_FAIL=1 LANE_TMP_BASE="$T/nodf" bash "$S" touch "$T/ran5g" 2> "$T/e5g"; rc=$?
[ $rc -eq 78 ] && [ ! -e "$T/ran5g" ] && ok "df fails: 78, not run" || bad "df fails: rc $rc [$(cat "$T/e5g")]"
STUB_DF_FAIL=1 LANE_TMP_ALLOW_TMPFS=1 LANE_TMP_BASE="$T/nodf" bash "$S" touch "$T/ran5h" 2>/dev/null; rc=$?
[ $rc -eq 0 ] && [ -e "$T/ran5h" ] && ok "df fails with LANE_TMP_ALLOW_TMPFS=1: runs" || bad "df fails, allowed: rc $rc"

# xreview r4 of 568: a df that answers and then fails is not believed; a base whose name ends in a newline (a $( )
# would drop it, so the check and the mkdir would name two directories) refuses; a tmpfs that appears after the second
# check is caught on the run directory itself, which is removed, and the command never runs
STUB_DF_RC=1 LANE_TMP_BASE="$T/dfrc" bash "$S" touch "$T/ran5i" 2>/dev/null; rc=$?
[ $rc -eq 78 ] && [ ! -e "$T/ran5i" ] && ok "df answers ext4 but exits 1: 78, not run" || bad "df rc 1: rc $rc"
STUB_TMPFS_UNDER="$T/nl
" LANE_TMP_BASE="$T/nl
" bash "$S" touch "$T/ran5j" 2>/dev/null; rc=$?
[ $rc -eq 70 ] && [ ! -e "$T/ran5j" ] && [ ! -e "$T/nl
" ] && ok "a base ending in a newline: 70, nothing made, not run" || bad "newline base: rc $rc"
LANE_TMP_BASE="$T/t$(printf '\t')ab/b" bash "$S" touch "$T/ran5l" 2>/dev/null; rc=$?
[ $rc -eq 70 ] && [ ! -e "$T/ran5l" ] && [ ! -e "$T/t$(printf '\t')ab" ] && ok "a base holding a tab: 70, nothing made, not run" || bad "tab base: rc $rc"
rm -f "$T/dfn3"
STUB_TMPFS_SECOND="$T/dfn3" STUB_TMPFS_FROM=2 LANE_TMP_BASE="$T/late3/b" bash "$S" touch "$T/ran5k" 2>/dev/null; rc=$?
[ $rc -eq 78 ] && [ ! -e "$T/ran5k" ] && empty "$T/late3/b" && ok "a tmpfs found on the run dir: 78, not run, the run dir removed" || bad "run-dir tmpfs: rc $rc"

# 6. a base that cannot be made: 70, the command never runs; no command: 64
: > "$T/afile"
LANE_TMP_BASE="$T/afile/sub" bash "$S" touch "$T/ran6" 2>/dev/null; rc=$?
[ $rc -eq 70 ] && [ ! -e "$T/ran6" ] && ok "a base that cannot be made: 70, the command never ran" || bad "unmakeable base: rc $rc"
bash "$S" 2>/dev/null; rc=$?
[ $rc -eq 64 ] && ok "no command: 64" || bad "no command: rc $rc"

# 7. the default TMPDIR is ~/.cache/hr/<id>: on disk (XDG_RUNTIME_DIR is a tmpfs, refused above) and short, so a unix
#    socket made under it keeps headroom under the 108-byte limit (the layout and its arithmetic, not a bind test). The
#    length is pinned: 17 bytes after HOME. LANE and HEAVY_RUN_WHO do not shape it.
h="$T/home"; mkdir -p "$h"
dflt() { env -u LANE_TMP_BASE "$@" HOME="$h" bash "$S" bash -c 'echo "$TMPDIR"' 2>/dev/null; }   # "$@": -u first
t=$(dflt -u LANE -u HEAVY_RUN_WHO)
[[ "$t" =~ ^"$h"/\.cache/hr/[A-Za-z0-9]{6}$ ]] && ok "default TMPDIR: ~/.cache/hr/<6-char id> (${t#"$h/"})" || bad "default TMPDIR: '$t'"
[ $(( ${#t} - ${#h} )) -eq 17 ] && ok "default TMPDIR: 17 bytes after HOME (25 for a HOME of 8 bytes, under 40)" \
  || bad "default TMPDIR: $(( ${#t} - ${#h} )) bytes after HOME, not 17"
for e in LANE=testlane HEAVY_RUN_WHO=whoz LANE=../escape 'LANE=x y'; do
  t=$(dflt "$e")
  [[ "$t" =~ ^"$h"/\.cache/hr/[A-Za-z0-9]{6}$ ]] && ok "$e: the same short default (${t#"$h/"})" || bad "$e: '$t'"
done
empty "$h/.cache/hr" && ok "nothing is left under the default base (hidden names too)" || bad "left: $(ls -A "$h/.cache/hr")"
[ "$(ls -A "$h/.cache")" = hr ] && [ ! -e "$h/escape" ] && ok "nothing made under ~/.cache but hr (hidden names too)" || bad "made: $(ls -A "$h/.cache")"
# a HOME that is a symlink keeps its own short spelling in TMPDIR (the check reads the canonical path; xreview r3 of 568)
hlong="$T/$(printf 'r%.0s' $(seq 1 40))"; mkdir -p "$hlong"; ln -s "$hlong" "$T/hs"
t=$(env -u LANE_TMP_BASE HOME="$T/hs" bash "$S" bash -c 'echo "$TMPDIR"' 2>/dev/null)
[[ "$t" =~ ^"$T/hs"/\.cache/hr/[A-Za-z0-9]{6}$ ]] && ok "a symlinked HOME: TMPDIR keeps HOME's spelling (${#t} bytes)" || bad "symlinked HOME: '$t'"
# a long HOME still runs, and nothing is said (this script's stderr is the job's)
hl="$T/$(printf 'L%.0s' $(seq 1 40))"; mkdir -p "$hl"
t=$(env -u LANE_TMP_BASE HOME="$hl" bash "$S" bash -c 'echo "$TMPDIR"' 2> "$T/e7l"); rc=$?
[ $rc -eq 0 ] && [[ "$t" =~ ^"$hl"/\.cache/hr/[A-Za-z0-9]{6}$ ]] && [ ! -s "$T/e7l" ] && ok "a long HOME (${#t}-byte TMPDIR) runs, nothing said" \
  || bad "long HOME: rc $rc '$t' [$(cat "$T/e7l")]"

echo "lane-tmp-run: $pass passed, $fail failed"
[ $fail -eq 0 ]
