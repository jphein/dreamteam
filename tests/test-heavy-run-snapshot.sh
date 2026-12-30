#!/usr/bin/env bash
# scripts/heavy-run.sh: the job script is snapshotted at start (friction a95b35a, 2026-12-29: a gate script rewritten in place
# while its run was open made the shell read on at its old byte offset; the run died on a syntax error with no summary).
# Covers: a bash job script edited in place after the job started still runs as it was at the start (1); $0 is still the
# path as given, so a script that finds its repo from dirname "$0" works (2); arguments arrive exactly (3); the snapshot is
# a 0400 file in a 0700 directory while the job runs, the script behind a BASH_ARGV0 prefix, gone after (4); the exit status
# is the script's own (5, 18); an interpreter option still applies (bash -e 6, -o errexit 21); a script that reads
# BASH_SOURCE runs as given and the run says so (7), also over 200 KB (12), but not for a comment (20); a python job runs as
# given (8); an edit made before the job starts reaches it (9); a --small job is snapshotted too (10); an option it cannot
# keep (--init-file FILE) runs as given, said (11); env -C DIR runs DIR's script (13), in every spelling (13b); bash -n and -o noexec still check
# (14); a sourced-or-run script runs its main (15); env -i works and no snapshot variable reaches the job (16, 17); the
# sweep takes only old s.XXXXXX dirs (19); bash -ec WORD runs WORD and bash -s WORD is not snapshotted (22, 22b); a program script runs as
# given (23). Rows 12-23 answer the Oracle r1 on dreamteam#855.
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
true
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

# 5: the script's own exit status
mkdir -p j5; printf 'exit 7\n' > j5/job.sh
bash "$S" --wait 5 -- bash j5/job.sh > j5/log 2>&1; rc=$?
[ "$rc" = 7 ] && ok "5: the exit status is the script's own (7)" || bad "5: rc $rc"

# 6: an interpreter option still applies
mkdir -p j6; printf 'false\necho after > j6/after\n' > j6/job.sh
bash "$S" --wait 5 -- bash -e j6/job.sh > j6/log 2>&1; rc=$?
[ "$rc" = 1 ] && [ ! -e j6/after ] && ok "6: bash -e still stops the script at its first failure" || bad "6: rc $rc, after $([ -e j6/after ] && echo ran || echo no)"


# 9: an edit made while the job waits for the lock reaches it (the snapshot is taken at the start, not at submit)
mkdir -p j9; printf 'echo FIRST > j9/out\n' > j9/job.sh
exec 8>>"$T/lock"; flock 8
bash "$S" --wait 20 -- bash j9/job.sh > j9/log 2>&1 & BG=$!
sleep 1.5; printf 'echo SECOND > j9/out\n' > j9/job.sh; flock -u 8; exec 8>&-
wait "$BG"; rc=$?; BG=
grep -qiE "held|wait|busy" j9/log || bad "9 setup: the job never waited for the lock: $(tr "\n" " " < j9/log)"
[ "$rc" = 0 ] && [ "$(cat j9/out 2>/dev/null)" = SECOND ] && ok "9: an edit made before the job starts reaches it" || bad "9: rc $rc, out '$(cat j9/out 2>/dev/null)'"


# What a job ran is read from its own argv (/proc/$$/cmdline): a snapshot's path is under heavy-run-snap/, and the job's
# environment never carries it (17).
# 4: what the job runs is a 0400 file in a 0700 directory: the script as it was, behind a BASH_ARGV0 prefix; both gone after
mkdir -p j4
cat > j4/job.sh <<'EOF'
p=$(tr '\0' '\n' < /proc/$$/cmdline | grep 'heavy-run-snap/' || echo none); echo "$p" > j4/path
stat -c %a "$p" > j4/fmode 2>&1; stat -c %a "$(dirname "$p")" > j4/dmode 2>&1
sed '1s/^BASH_ARGV0=[^;]*; //' "$p" | cmp -s - j4/job.sh && echo same > j4/cmp
true
EOF
bash "$S" --wait 5 -- bash j4/job.sh > j4/log 2>&1; rc=$?
p=$(cat j4/path 2>/dev/null)
if [ "$rc" = 0 ] && [ "$p" != none ] && [ "$(cat j4/fmode)" = 400 ] && [ "$(cat j4/dmode)" = 700 ] && [ -e j4/cmp ] && [ ! -e "$p" ] && [ ! -e "$(dirname "$p")" ]; then
  ok "4: the job runs a 0400 copy in a 0700 directory, removed after the run"
else bad "4: rc $rc, path '$p', modes $(cat j4/fmode 2>/dev/null)/$(cat j4/dmode 2>/dev/null), cmp $([ -e j4/cmp ] && echo same || echo differs), left $([ -n "$p" ] && [ -e "$p" ] && echo yes || echo no)"; fi

# 7: a script that reads BASH_SOURCE (which a snapshot would change) runs as given, and the run says so
mkdir -p j7
cat > j7/job.sh <<'EOF'
printf '%s\n' "${BASH_SOURCE[0]}" > j7/src; tr '\0' '\n' < /proc/$$/cmdline | grep -c 'heavy-run-snap/' > j7/n
true
EOF
bash "$S" --wait 5 -- bash j7/job.sh > j7/log 2>&1; rc=$?
[ "$rc" = 0 ] && [ "$(cat j7/src)" = j7/job.sh ] && [ "$(cat j7/n)" = 0 ] && grep -q 'BASH_SOURCE.*not snapshotted' j7/log \
  && ok "7: a script that reads BASH_SOURCE runs as given, and the run says it is not snapshotted" || bad "7: rc $rc, src '$(cat j7/src 2>/dev/null)', n '$(cat j7/n 2>/dev/null)', log: $(tr '\n' ' ' < j7/log)"

# 8: a python job runs as given
mkdir -p j8; printf 'import sys\nopen("j8/out", "w").write(sys.argv[0] + " " + str("heavy-run-snap/" in open("/proc/self/cmdline").read()))\n' > j8/job.py
bash "$S" --wait 5 -- python3 j8/job.py > j8/log 2>&1; rc=$?
[ "$rc" = 0 ] && [ "$(cat j8/out)" = "j8/job.py False" ] && ! grep -q 'snapshot' j8/log && ok "8: a python job runs as given, and the run says nothing of a snapshot (python compiles the whole file at start)" || bad "8: rc $rc, out '$(cat j8/out 2>/dev/null)', log: $(tr '\n' ' ' < j8/log | cut -c1-200)"

# 10: a --small job is snapshotted too
mkdir -p j10
cat > j10/job.sh <<'EOF'
tr '\0' '\n' < /proc/$$/cmdline | grep 'heavy-run-snap/' > j10/snap
true
EOF
bash "$S" --small --wait 5 -- bash j10/job.sh > j10/log 2>&1; rc=$?
s10=$(cat j10/snap 2>/dev/null)
[ "$rc" = 0 ] && [ -n "$s10" ] && [ "$(basename "$s10")" = job.sh ] && ok "10: a --small job runs its snapshot too" || bad "10: rc $rc, snap '$s10', log: $(tr '\n' ' ' < j10/log | cut -c1-300)"

# 11: an interpreter option it cannot keep (one that takes a value it does not know: --init-file FILE) runs as given, said
mkdir -p j11; : > j11/rc
cat > j11/job.sh <<'EOF'
echo "$(tr '\0' '\n' < /proc/$$/cmdline | grep -c 'heavy-run-snap/') $1" > j11/out
true
EOF
bash "$S" --wait 5 -- bash --init-file j11/rc j11/job.sh arg > j11/log 2>&1; rc=$?
[ "$rc" = 0 ] && [ "$(cat j11/out 2>/dev/null)" = "0 arg" ] && grep -q 'not snapshotted' j11/log \
  && ok "11: bash --init-file FILE SCRIPT runs as given and the run says it is not snapshotted" || bad "11: rc $rc, out '$(cat j11/out 2>/dev/null)', log: $(tr '\n' ' ' < j11/log | cut -c1-300)"

# 12 (Oracle r1 #1): a script over 200 KB that reads BASH_SOURCE on its first line is still seen (a grep -q under pipefail
# missed it: the reader died of SIGPIPE, read as no match)
mkdir -p j12
{ echo 'src=${BASH_SOURCE[0]}'; for i in $(seq 1 9000); do echo ': padding-padding-padding'; done; echo 'printf "%s\n" "$src" > j12/src'; } > j12/job.sh
[ "$(stat -c %s j12/job.sh)" -gt 204800 ] || bad "12 setup: the script is not over 200 KB"
bash "$S" --wait 5 -- bash j12/job.sh > j12/log 2>&1; rc=$?
[ "$rc" = 0 ] && [ "$(cat j12/src 2>/dev/null)" = j12/job.sh ] && grep -q 'BASH_SOURCE.*not snapshotted' j12/log \
  && ok "12: a 200 KB+ script reading BASH_SOURCE on line 1 runs as given, said" || bad "12: rc $rc, src '$(cat j12/src 2>/dev/null)', log: $(tr '\n' ' ' < j12/log | cut -c1-200)"

# 13 (Oracle r1 #2): env -C DIR bash SCRIPT runs DIR's script, never the one in the wrapper's directory
mkdir -p j13; printf 'echo OUTER > "$PWD/out13"\n' > job13.sh; printf 'echo INNER > "$PWD/out13"\n' > j13/job13.sh
bash "$S" --wait 5 -- env -C j13 bash job13.sh > j13/log 2>&1; rc=$?
r13a="rc $rc $(cat j13/out13 2>/dev/null)"; rm -f j13/out13
bash "$S" --wait 5 -- env --chdir=j13 bash job13.sh > j13/log2 2>&1; rc=$?
r13b="rc $rc $(cat j13/out13 2>/dev/null)"
[ "$r13a" = "rc 0 INNER" ] && [ "$r13b" = "rc 0 INNER" ] && ok "13: env -C DIR / --chdir=DIR runs DIR's script" || bad "13: -C: $r13a; --chdir=: $r13b"

# 13b (Oracle r2): the other spellings of env's chdir option (a long-option prefix, -C inside a flag cluster) run DIR's script too
r13c=""
for f in --chd=j13 --ch=j13 -iCj13 -vCj13 '--chd j13' '-iC j13'; do
  rm -f j13/out13
  # shellcheck disable=SC2086  # $f is one or two words on purpose
  bash "$S" --wait 5 -- env $f bash job13.sh > j13/log3 2>&1; rc=$?
  r="rc $rc $(cat j13/out13 2>/dev/null)"; [ "$r" = "rc 0 INNER" ] || r13c="$r13c [$f: $r]"
done
[ -z "$r13c" ] && ok "13b: env --chd=DIR, --ch=DIR, -iCDIR, -vCDIR, --chd DIR, -iC DIR run DIR's script" || bad "13b:$r13c"

# 14 (Oracle r1 #3): a syntax check still checks (bash -n and bash -o noexec: the syntax error and rc 2)
mkdir -p j14; printf 'echo ok\nif then\n' > j14/bad.sh
bash "$S" --wait 5 -- bash -n j14/bad.sh > j14/log 2>&1; rc=$?
bash "$S" --wait 5 -- bash -o noexec j14/bad.sh > j14/log2 2>&1; rc2=$?
[ "$rc" = 2 ] && grep -q 'line 2: syntax error' j14/log && [ "$rc2" = 2 ] && grep -q 'line 2: syntax error' j14/log2 \
  && ok "14: bash -n and -o noexec still report the syntax error with rc 2" || bad "14: -n rc $rc ($(tr '\n' ' ' < j14/log | cut -c1-200)); noexec rc $rc2"

# 15 (Oracle r1 #4): a script that tests whether it is sourced still runs its main
mkdir -p j15
cat > j15/job.sh <<'EOF'
main() { echo ran > j15/out; }
(return 0 2>/dev/null) && sourced=1 || sourced=0
[ "$sourced" = 1 ] || main
true
EOF
bash "$S" --wait 5 -- bash j15/job.sh > j15/log 2>&1; rc=$?
[ "$rc" = 0 ] && [ "$(cat j15/out 2>/dev/null)" = ran ] && ok "15: a sourced-or-run script runs its main" || bad "15: rc $rc, out '$(cat j15/out 2>/dev/null)'"

# 16 (Oracle r1 #5): env -i bash SCRIPT runs (the copy is named in argv, not in an environment variable)
mkdir -p j16; printf 'echo ok > j16/out\n' > j16/job.sh
bash "$S" --wait 5 -- env -i bash j16/job.sh > j16/log 2>&1; rc=$?
[ "$rc" = 0 ] && [ "$(cat j16/out 2>/dev/null)" = ok ] && ok "16: env -i bash SCRIPT runs" || bad "16: rc $rc, out '$(cat j16/out 2>/dev/null)', log: $(tr '\n' ' ' < j16/log | cut -c1-200)"

# 17 (Oracle r1 #5): the job and its children inherit no snapshot variable
mkdir -p j17
cat > j17/job.sh <<'EOF'
env > j17/env; tr '\0' '\n' < /proc/$$/cmdline | grep -c 'heavy-run-snap/' > j17/n
true
EOF
bash "$S" --wait 5 -- bash j17/job.sh > j17/log 2>&1; rc=$?
[ "$rc" = 0 ] && [ "$(cat j17/n)" = 1 ] && ! grep -q '^HEAVY_RUN_SNAPSHOT' j17/env && ok "17: a snapshotted job's environment carries no snapshot variable" \
  || bad "17: rc $rc, snapshotted $(cat j17/n 2>/dev/null), env: $(grep '^HEAVY_RUN_SNAPSHOT' j17/env 2>/dev/null)"

# 18 (Oracle r1, exit status): set -u on an unset variable ends with the script's 1, not a -c string's 127
mkdir -p j18; printf 'set -u\necho "$NOPE"\n' > j18/job.sh
bash "$S" --wait 5 -- bash j18/job.sh > j18/log 2>&1; rc=$?
[ "$rc" = 1 ] && ok "18: set -u on an unset variable exits 1, as the script does" || bad "18: rc $rc"

# 19 (Oracle r1, the sweep): a later run removes only s.XXXXXX directories older than 7 days, nothing else named s.*
SD="$T/snapdir"; mkdir -p "$SD/s.AbC123" "$SD/s.my-project" "$SD/s.DeF456"; : > "$SD/s.Gh1234"
touch -d '8 days ago' "$SD/s.AbC123" "$SD/s.my-project" "$SD/s.Gh1234"
mkdir -p j19; printf 'echo ok > j19/out\n' > j19/job.sh
HEAVY_RUN_SNAPSHOT_DIR="$SD" bash "$S" --wait 5 -- bash j19/job.sh > j19/log 2>&1; rc=$?
[ "$rc" = 0 ] && [ ! -e "$SD/s.AbC123" ] && [ -d "$SD/s.my-project" ] && [ -d "$SD/s.DeF456" ] && [ -f "$SD/s.Gh1234" ] \
  && ok "19: the sweep removes an old s.XXXXXX dir and keeps s.my-project, a young one and a file" || bad "19: rc $rc, left: $(ls "$SD" | tr '\n' ' ')"

# 20: BASH_SOURCE in a comment only does not keep a script from its snapshot
mkdir -p j20
cat > j20/job.sh <<'EOF'
# BASH_SOURCE is named here only
tr '\0' '\n' < /proc/$$/cmdline | grep -c 'heavy-run-snap/' > j20/n
true
EOF
bash "$S" --wait 5 -- bash j20/job.sh > j20/log 2>&1; rc=$?
[ "$rc" = 0 ] && [ "$(cat j20/n)" = 1 ] && ok "20: a script naming BASH_SOURCE only in a comment is snapshotted" || bad "20: rc $rc, n '$(cat j20/n 2>/dev/null)'"

# 21: bash -o OPT SCRIPT is snapshotted with the option kept
mkdir -p j21
cat > j21/job.sh <<'EOF'
tr '\0' '\n' < /proc/$$/cmdline | grep -c 'heavy-run-snap/' > j21/n; case $- in *e*) echo e >> j21/n;; esac
true
EOF
bash "$S" --wait 5 -- bash -o errexit j21/job.sh > j21/log 2>&1; rc=$?
[ "$rc" = 0 ] && [ "$(tr '\n' ' ' < j21/n)" = "1 e " ] && ok "21: bash -o errexit SCRIPT is snapshotted and keeps errexit" || bad "21: rc $rc, n '$(tr '\n' ' ' < j21/n 2>/dev/null)', log: $(tr '\n' ' ' < j21/log | cut -c1-200)"

# 22: bash -ec WORD runs WORD as a command (here an executable script's name): never replaced by the copy
mkdir -p j22; printf '#!/bin/bash\necho ran > j22/out\n' > j22/job.sh; chmod +x j22/job.sh
bash "$S" --wait 5 -- bash -ec j22/job.sh > j22/log 2>&1; rc=$?
[ "$rc" = 0 ] && [ "$(cat j22/out 2>/dev/null)" = ran ] && ok "22: bash -ec WORD runs WORD as given" || bad "22: rc $rc, out '$(cat j22/out 2>/dev/null)', log: $(tr '\n' ' ' < j22/log | cut -c1-200)"

# 22b: bash -s WORD reads its script from stdin and WORD is its $1: WORD is never replaced by a copy, and the run says so
mkdir -p j22b; printf 'echo x\n' > j22b/arg.sh
bash "$S" --wait 5 -- bash -s j22b/arg.sh > j22b/log 2>&1 < /dev/null; rc=$?
[ "$rc" = 0 ] && grep -q 'arg.sh is not snapshotted' j22b/log && ok "22b: bash -s WORD is not snapshotted, said" || bad "22b: rc $rc, log: $(tr '\n' ' ' < j22b/log | cut -c1-200)"

# 23: a script that is CMD's program runs as given, whatever its last argument is named
mkdir -p j23; printf '#!/bin/bash\necho "ran $1" > j23/out\n' > j23/job.sh; chmod +x j23/job.sh
bash "$S" --wait 5 -- j23/job.sh bash > j23/log 2>&1; rc=$?
[ "$rc" = 0 ] && [ "$(cat j23/out 2>/dev/null)" = "ran bash" ] && ok "23: a program script runs as given (its last argument named bash)" || bad "23: rc $rc, out '$(cat j23/out 2>/dev/null)', log: $(tr '\n' ' ' < j23/log | cut -c1-200)"

echo "heavy-run snapshot: $pass passed, $fail failed"
[ "$fail" -eq 0 ]
