#!/usr/bin/env bash
# scripts/heavy-run.sh --summary LOG / --failed LOG (Sen 2026-12-23 10:3x, Flow 1e52c57e): a lane's pane went 0% -> 61%
# of its context in 38 min of three gates, every suite's output landing in it. With --summary LOG the run (the job's
# output and heavy-run's own lines) is APPENDED to LOG and the caller sees exactly ONE line:
#   heavy-run: <host> exit <N> in <S>s · <counts> · log <LOG>
# <counts> are read from this run's part of LOG: run.sh's "ALL SUITES PASS (n/n)" or "FAILED: k/n suites — names" (a
# shard's "SHARD R PASS (n/n of T suites)" or "SHARD R FAILED: k/n of T suites — names" reads "shard R: …", never as these),
# the bash suites' "<name>: N passed, M failed" lines (summed), pytest's last "N passed, …" line, and how many FAIL lines
# there are (named, on request, by --failed LOG). No counts: "no counts" and the run's last heavy-run line or log line.
# The exit status is the run's own. --failed LOG prints the failing lines of the LAST --summary run in LOG.
set -uo pipefail
R="$(cd "$(dirname "$0")/.." && pwd)"; S="$R/scripts/heavy-run.sh"
pass=0; fail=0
ok()  { echo "PASS: $*"; pass=$((pass + 1)); }
bad() { echo "FAIL: $*"; fail=$((fail + 1)); }
T=$(mktemp -d "${XDG_RUNTIME_DIR:-$HOME/.cache}/test-heavy-summary.XXXXXX") || { echo "FAIL: mktemp"; exit 1; }
trap '[ "$BASHPID" != "$$" ] || rm -rf -- "$T"' EXIT
mkdir -p -- "$T/cwd" && cd -- "$T/cwd" || { echo "FAIL: cd"; exit 1; }
export HEAVY_RUN_LOCK="$T/lock" HEAVY_RUN_SMALL_LOCK="$T/small" HEAVY_RUN_POLL=1 HEAVY_RUN_QPOLL=1 HEAVY_RUN_JOBLOG="$T/jobs.log"
export HEAVY_RUN_QPOLL_MIN=1   # a test seam: the 30 s floor between queue looks is test-heavy-run-admit.sh's; here looks stay quick
export HOME="$T/home"; mkdir -p "$HOME/.cache" "$T/dfshim"
printf '#!/bin/sh\nprintf "Type\\next4\\n"\n' > "$T/dfshim/df"; chmod +x "$T/dfshim/df"; export PATH="$T/dfshim:$PATH"
unset LANE LANE_TMP_BASE LANE_TMP_ALLOW_TMPFS AGENT_MAIL_FROM ASK_WHO CLAUDECODE HEAVY_RUN_HOST_SLOTS HEAVY_RUN_MAX_HOLD HEAVY_RUN_LANE_CAP HEAVY_RUN_MIN_FREE_GB
export HEAVY_RUN_SLOTS=1 HEAVY_RUN_MEM_FLOOR_MB=0 HEAVY_RUN_HOSTS="gate-a gate-b" HEAVY_RUN_LANE_HOSTS="" HEAVY_RUN_MIN_FREE_GB=0
export HEAVY_RUN_MAX_LOAD=0 HEAVY_RUN_MAX_PAYLOAD=0   # the admission cap is test-heavy-run-admit.sh's; here the host's load and units never decide
export HEAVY_RUN_CONFIG="$T/no-config.json"
ME=$(hostname -s 2>/dev/null || hostname); ME=${ME%%.*}
L="$T/logs/run.log"; mkdir -p "$T/logs"
# a job that prints like a suite: 300 noise lines, two failing tests, a bash-suite tally, then its exit
cat > "$T/suite.sh" <<'EOF'
for i in $(seq 300); do echo "PASS: noise $i"; done
echo "FAIL: alpha breaks"; echo "FAIL: beta breaks"; echo "PASS: gamma"
echo "one: 5 passed, 2 failed"; echo "two: 7 passed, 0 failed"
echo "to stderr" >&2
exit 1
EOF
hr() { bash "$S" --wait 5 --who t-sum "$@"; }
re() { [[ "$1" =~ $2 ]]; }

# 1. one line on stdout, nothing on stderr, the run's exit status, everything in the log
out=$(hr --summary "$L" -- bash "$T/suite.sh" 2>"$T/err"); rc=$?
[ $rc = 1 ] && ok "the run's own exit status comes back (1)" || bad "rc $rc"
[ "$(printf '%s\n' "$out" | wc -l)" = 1 ] && [ ! -s "$T/err" ] && ok "exactly one line on stdout, nothing on stderr" \
  || bad "lines $(printf '%s\n' "$out" | wc -l), stderr [$(head -c 300 "$T/err")]"
re "$out" "^heavy-run: $ME exit 1 in [0-9]+s · 12 passed, 2 failed · 2 FAIL lines \(heavy-run.sh --failed $L\) · log $L\$" \
  && ok "the line: host, exit, seconds, summed counts, FAIL lines with how to name them, log path" || bad "line [$out]"
grep -qx "PASS: noise 300" "$L" && grep -qx "to stderr" "$L" && grep -q "^heavy-run: --summary run who=t-sum started 20" "$L" \
  && ok "the log holds the run's marker line, the job's stdout and its stderr" || bad "log [$(tail -3 "$L")]"

# 2. --failed LOG names the failing tests of the last run only
fl=$(bash "$S" --failed "$L"); rc=$?
[ $rc = 0 ] && [ "$fl" = "FAIL: alpha breaks"$'\n'"FAIL: beta breaks" ] && ok "--failed names the two failing tests" || bad "--failed rc $rc [$fl]"
printf 'echo "FAIL: delta"\necho "x: 0 passed, 1 failed"\nexit 3\n' > "$T/s2.sh"
out=$(hr --summary "$L" -- bash "$T/s2.sh" 2>/dev/null); rc=$?
[ $rc = 3 ] && re "$out" " exit 3 in [0-9]+s · 0 passed, 1 failed · 1 FAIL line \(" && ok "an appended run is summarised on its own" || bad "second run rc $rc [$out]"
[ "$(bash "$S" --failed "$L")" = "FAIL: delta" ] && ok "--failed reads only the last run in the log" || bad "--failed last [$(bash "$S" --failed "$L")]"
grep -qx "FAIL: alpha breaks" "$L" && ok "the first run's lines stay in the log (appended, never truncated)" || bad "log truncated"

# 3. the shapes: run.sh's suite tally, its FAILED line, pytest's last line, and none at all
printf 'echo "a: 3 passed, 0 failed"\necho "ALL SUITES PASS (128/128)"\n' > "$T/s3.sh"
out=$(hr --summary "$T/logs/3.log" -- bash "$T/s3.sh" 2>/dev/null); rc=$?
[ $rc = 0 ] && re "$out" " exit 0 in [0-9]+s · suites 128/128 pass · 3 passed, 0 failed · log " && ok "run.sh: suites n/n pass, tests summed" || bad "run.sh pass [$out]"
printf 'echo "FAIL: t1"\necho "FAILED: 2/128 suites — test-a.sh test-b.sh"\nexit 1\n' > "$T/s4.sh"
out=$(hr --summary "$T/logs/4.log" -- bash "$T/s4.sh" 2>/dev/null)
re "$out" " · suites FAILED 2/128: test-a.sh test-b.sh · 1 FAIL line \(" && ok "run.sh: the failed suites named" || bad "run.sh failed [$out]"
printf 'echo "tests/test_x.py::test_a FAILED"\necho "FAILED tests/test_x.py::test_a - assert 1 == 2"\necho "=== 1 failed, 9767 passed, 37 skipped in 120.31s ==="\nexit 1\n' > "$T/s5.sh"
out=$(hr --summary "$T/logs/5.log" -- bash "$T/s5.sh" 2>/dev/null)
re "$out" " · pytest 1 failed, 9767 passed, 37 skipped · 1 FAIL line \(" && ok "pytest: its last tally, the FAILED test counted" || bad "pytest [$out]"
[ "$(bash "$S" --failed "$T/logs/5.log")" = "FAILED tests/test_x.py::test_a - assert 1 == 2" ] && ok "--failed names pytest's FAILED line" || bad "pytest --failed [$(bash "$S" --failed "$T/logs/5.log")]"
printf 'echo building\necho "done: 3 files"\n' > "$T/s6.sh"
out=$(hr --summary "$T/logs/6.log" -- bash "$T/s6.sh" 2>/dev/null)
re "$out" " exit 0 in [0-9]+s · no counts; last: done: 3 files · log " && ok "no tallies: says so, with the run's last line" || bad "none [$out]"
# a shard of the gate (tests/run.sh under RUN_SHARD, Oracle r1 on dreamteam#802) is named as a shard with its total,
# never "suites n/n pass": the one line must not read as the full gate
printf 'echo "SHARD a-g PASS (21/21 of 157 suites)"\n' > "$T/s9.sh"
out=$(hr --summary "$T/logs/9.log" -- bash "$T/s9.sh" 2>/dev/null)
re "$out" " exit 0 in [0-9]+s · shard a-g: 21/21 suites pass \(of 157\) · log " && [[ "$out" != *"suites 21/21 pass"* ]] \
  && ok "run.sh shard: shard a-g: 21/21 suites pass (of 157), never suites 21/21 pass" || bad "shard pass [$out]"
printf 'echo "SHARD s-s FAILED: 2/21 of 157 suites — test-sa.sh test-sb.sh"\nexit 1\n' > "$T/s10.sh"
out=$(hr --summary "$T/logs/10.log" -- bash "$T/s10.sh" 2>/dev/null)
re "$out" " exit 1 in [0-9]+s · shard s-s: FAILED 2/21 suites \(of 157\): test-sa.sh test-sb.sh · log " && [[ "$out" != *"suites FAILED 2/21"* ]] \
  && ok "run.sh shard failing: shard s-s: FAILED 2/21 suites (of 157), the suites named" || bad "shard failed [$out]"

# a shard line names its head (money r2 N1 on dreamteam#802): the one line says which head, first 8 hex
printf 'echo "SHARD a-g PASS (21/21 of 157 suites) at 0123456789abcdef0123456789abcdef01234567"\n' > "$T/s11.sh"
out=$(hr --summary "$T/logs/11.log" -- bash "$T/s11.sh" 2>/dev/null)
re "$out" " exit 0 in [0-9]+s · shard a-g: 21/21 suites pass \(of 157\) at 01234567 · log " \
  && ok "run.sh shard with its head: shard a-g: 21/21 suites pass (of 157) at 01234567" || bad "shard head pass [$out]"
printf 'echo "SHARD s-s FAILED: 2/21 of 157 suites — test-sa.sh test-sb.sh at 0123456789abcdef0123456789abcdef01234567"\nexit 1\n' > "$T/s12.sh"
out=$(hr --summary "$T/logs/12.log" -- bash "$T/s12.sh" 2>/dev/null)
re "$out" " exit 1 in [0-9]+s · shard s-s: FAILED 2/21 suites \(of 157\) at 01234567: test-sa.sh test-sb.sh · log " \
  && ok "run.sh shard failing with its head: the head, then the suites named" || bad "shard head failed [$out]"

# 4. a run heavy-run refuses or gives up on is one line too, with heavy-run's own reason
exec 7>> "$HEAVY_RUN_LOCK"; flock 7
out=$(bash "$S" --wait 0 --who t-sum --summary "$T/logs/7.log" -- true 2>"$T/err"); rc=$?
exec 7>&-
[ $rc = 75 ] && [ ! -s "$T/err" ] && re "$out" " exit 75 in [0-9]+s · no counts; last: heavy-run: busy: " \
  && ok "a give-up: exit 75, one line, heavy-run's reason as the last line" || bad "give-up rc $rc [$out] err [$(head -c 200 "$T/err")]"
# a --host run names the host the job ran on (heavy-run's "on <host> (…)" line), not this one; a stub ssh plays it
mkdir -p "$T/stub" "$T/hosts"
cat > "$T/stub/ssh" <<'EOF'
#!/usr/bin/env bash
while [ "${1:-}" = -o ]; do shift 2; done
h=$1; shift; mkdir -p "$STUB_HOSTS/$h/.cache"
exec env -u HEAVY_RUN_LOCK -u CLAUDECODE HOME="$STUB_HOSTS/$h" bash -c "$*"
EOF
chmod +x "$T/stub/ssh"
out=$(HEAVY_RUN_SSH="$T/stub/ssh" STUB_HOSTS="$T/hosts" bash "$S" --wait 5 --who t-sum --host gate-b --dir "$T/cwd" --summary "$T/logs/h.log" -- bash "$T/s3.sh" 2>"$T/err"); rc=$?
[ $rc = 0 ] && [ ! -s "$T/err" ] && re "$out" "^heavy-run: gate-b exit 0 in [0-9]+s · suites 128/128 pass" && ok "a --host run: the far host named, one line" || bad "host rc $rc [$out] err [$(head -c 200 "$T/err")]"
# a control byte or a newline in the log's last line never reaches the one line raw
printf 'printf "evil\\033[31m\\tx\\n"\n' > "$T/s8.sh"
out=$(hr --summary "$T/logs/8.log" -- bash "$T/s8.sh" 2>/dev/null)
case "$out" in *$'\e'*|*$'\t'*) bad "a control byte reached the line" ;; *"last: evil?[31m?x"*) ok "the last line is cleaned" ;; *) bad "clean [$out]" ;; esac

# 5. refused (22, said, nothing run): a relative LOG, a missing directory, a LOG that is a link or not a regular file,
#    with --detach (which already writes a log), --probe or --queue; --failed of a log with no --summary run
for args in "--summary rel.log" "--summary $T/nodir/x.log" "--summary $T/logs/link" "--summary $T/logs" \
            "--summary $L --detach $T/logs/d.log" "--summary $L --probe" "--summary $L --queue"; do
  ln -sfn "$T/victim" "$T/logs/link"
  # shellcheck disable=SC2086 # word-split on purpose: each case is a list of options
  bash "$S" --who t-sum $args -- touch "$T/ran" > /dev/null 2>"$T/err"; rc=$?
  [ $rc = 22 ] && [ ! -e "$T/ran" ] && [ ! -e "$T/victim" ] && grep -q "^heavy-run: .*summary" "$T/err" && ok "refused, said: $args" || bad "[$args] rc $rc ran=$([ -e "$T/ran" ] && echo y) err [$(head -c 200 "$T/err")]"
done
printf 'plain\n' > "$T/logs/plain.log"
bash "$S" --failed "$T/logs/plain.log" > /dev/null 2>"$T/err"; rc=$?
[ $rc = 22 ] && grep -q "no --summary run" "$T/err" && ok "--failed of a log with no --summary run: 22, said" || bad "--failed plain rc $rc"
bash "$S" --failed "$T/logs/none.log" > /dev/null 2>"$T/err"; rc=$?
[ $rc = 22 ] && grep -q "^heavy-run: .*none.log" "$T/err" && ok "--failed of a missing log: 22, said" || bad "--failed missing rc $rc"

# the shell between them is on purpose: a run whose parent is timeout(1) says so on stderr (test-heavy-run-timeout-parent.sh)
hrt() { timeout -k 5 60 bash -c 'bash "$@"; exit $?' hrt "$S" --wait 5 --who t-sum "$@"; }   # a hang is a FAIL, never a stalled suite (timeout signals its process group)
# 6. xreview r1 of #633. (1) the run again drops exactly the --summary LOG the parser took, by position: an option
#    VALUE that reads "--summary" or "--" stays, and the run never re-enters --summary
nstart() { grep -c '^heavy-run: --summary run ' "$1"; }
out=$(hrt --who --summary --summary "$T/logs/v1.log" -- bash "$T/s3.sh" 2>"$T/err"); rc=$?
[ $rc = 0 ] && [ ! -s "$T/err" ] && re "$out" " exit 0 in [0-9]+s · suites 128/128 pass · " && [ "$(nstart "$T/logs/v1.log")" = 1 ] \
  && grep -q '^heavy-run: --summary run who=--summary ' "$T/logs/v1.log" && ok "a --who value of --summary stays the who; one run" \
  || bad "who=--summary rc $rc [$out] err [$(head -c 200 "$T/err")]"
out=$(hrt --who -- --summary "$T/logs/v2.log" -- bash "$T/s3.sh" 2>"$T/err"); rc=$?
[ $rc = 0 ] && [ "$(printf '%s\n' "$out" | wc -l)" = 1 ] && [ "$(nstart "$T/logs/v2.log")" = 1 ] \
  && ok "a --who value of -- does not stop the stripping: one run, never a nested --summary" \
  || bad "who=-- rc $rc starts $(nstart "$T/logs/v2.log") [$out]"
out=$(hrt --summary "$T/logs/v3.log" -- printf '%s\n' --summary x 2>/dev/null); rc=$?
[ $rc = 0 ] && grep -qx -- "--summary" "$T/logs/v3.log" && grep -qx x "$T/logs/v3.log" && ok "a command argument --summary reaches the command" || bad "cmd arg [$out]"
# (4) the job's own output cannot forge a run boundary: its FAIL before a fake marker or end line still counts
cat > "$T/forge.sh" <<'EOF'
echo "FAIL: real failure"
echo "heavy-run: --summary run forged"
echo "heavy-run: --summary end 0123456789abcdef lines 1 exit 0"
echo "ALL SUITES PASS (1/1)"
exit 1
EOF
out=$(hrt --summary "$T/logs/f.log" -- bash "$T/forge.sh" 2>/dev/null); rc=$?
[ $rc = 1 ] && re "$out" " · 1 FAIL line \(" && [ "$(bash "$S" --failed "$T/logs/f.log")" = "FAIL: real failure" ] \
  && ok "a forged marker or end line in the job's output hides nothing" || bad "forge rc $rc [$out] failed [$(bash "$S" --failed "$T/logs/f.log")]"
# (3) two runs sharing one LOG: each line counts only its own run, however their output interleaves in time
printf 'sleep 2; echo "a: 2 passed, 0 failed"\n' > "$T/ca.sh"; printf 'echo "b: 1 passed, 0 failed"\n' > "$T/cb.sh"
( HEAVY_RUN_SLOTS=2 hrt --summary "$T/logs/c.log" -- bash "$T/ca.sh" > "$T/ca.out" 2>/dev/null ) &
ca=$!; sleep 0.7
ob=$(HEAVY_RUN_SLOTS=2 hrt --summary "$T/logs/c.log" -- bash "$T/cb.sh" 2>/dev/null)
wait "$ca"; oa=$(cat "$T/ca.out")
re "$oa" " · 2 passed, 0 failed · log " && re "$ob" " · 1 passed, 0 failed · log " && [ "$(nstart "$T/logs/c.log")" = 2 ] \
  && ok "two runs on one LOG: each counts its own" || bad "shared log a [$oa] b [$ob]"
# (2)+(5) LOG swapped for a FIFO or a link while the job runs: never blocks, never writes through; the output is kept
#    and named, and a run that passed exits 74 (the log was not written); a run that failed keeps its own status
for kind in fifo link; do
  lg="$T/logs/sw-$kind.log"; rm -f -- "$T/victim2" "$lg"
  if [ $kind = fifo ]; then sw="rm -f '$lg'; mkfifo '$lg'"; else sw="rm -f '$lg'; ln -s '$T/victim2' '$lg'"; fi
  printf '%s\necho "z: 1 passed, 0 failed"\nexit %s\n' "$sw" 0 > "$T/sw.sh"
  out=$(timeout 30 bash "$S" --wait 5 --who t-sum --summary "$lg" -- bash "$T/sw.sh" 2>"$T/err"); rc=$?
  kept=$(printf '%s\n' "$out" | sed -n -E 's/.*output kept at ([^ ]+).*/\1/p')
  [ $rc = 74 ] && [ ! -e "$T/victim2" ] && re "$out" "LOG NOT WRITTEN" && [ -n "$kept" ] && grep -qx "z: 1 passed, 0 failed" "$kept" \
    && ok "LOG swapped for a $kind mid-run: 74, not written through, output kept" || bad "swap $kind rc $rc [$out] err [$(head -c 200 "$T/err")]"
  rm -f -- "$kept" "$lg"
done
printf '%s\nexit 3\n' "rm -f '$T/logs/sw3.log'; mkfifo '$T/logs/sw3.log'" > "$T/sw.sh"
out=$(timeout 30 bash "$S" --wait 5 --who t-sum --summary "$T/logs/sw3.log" -- bash "$T/sw.sh" 2>/dev/null); rc=$?
[ $rc = 3 ] && re "$out" "LOG NOT WRITTEN" && ok "a failed run whose LOG was not written keeps its own status (3)" || bad "swap rc3 $rc [$out]"
rm -f -- "$(printf '%s\n' "$out" | sed -n -E 's/.*output kept at ([^ ]+).*/\1/p')"
# (6) a control byte in a FAILED suite name never reaches the one line raw
printf 'printf "FAILED: 1/1 suites \\342\\200\\224 ev\\033[31mil \\302\\233x\\n"\nexit 1\n' > "$T/s9.sh"
out=$(hrt --summary "$T/logs/9.log" -- bash "$T/s9.sh" 2>/dev/null)
case "$out" in *$'\e'*|*$'\302\233'*) bad "a control byte (C0 or C1) in the counts reached the line" ;; *"suites FAILED 1/1"*) ok "the counts are cleaned" ;; *) bad "counts clean [$out]" ;; esac
printf 'printf "SHARD s-s FAILED: 1/2 of 9 suites \\342\\200\\224 ev\\033[31mil \\302\\233x\\n"\nexit 1\n' > "$T/s13.sh"
out=$(hrt --summary "$T/logs/13.log" -- bash "$T/s13.sh" 2>/dev/null)
case "$out" in *$'\e'*|*$'\302\233'*) bad "a control byte (C0 or C1) in a shard's counts reached the line" ;; *"shard s-s: FAILED 1/2"*": ev?[31mil ??x"*) ok "a shard's counts are cleaned" ;; *) bad "shard counts clean [$out]" ;; esac
# a log whose last block lost its end line (an append cut short) is not read as a run
printf 'heavy-run: --summary run who=x started t id 0123456789abcdef\nFAIL: half\n' > "$T/logs/cut.log"
bash "$S" --failed "$T/logs/cut.log" > /dev/null 2>"$T/err"; rc=$?
[ $rc = 22 ] && ok "--failed of a block without its end line: 22" || bad "--failed cut rc $rc"
# ... nor an end line whose opening line is not there with the same id
printf 'plain\nFAIL: x\nheavy-run: --summary end 0123456789abcdef lines 1 exit 0\n' > "$T/logs/lone.log"
bash "$S" --failed "$T/logs/lone.log" > "$T/out" 2>"$T/err"; rc=$?
[ $rc = 22 ] && [ ! -s "$T/out" ] && ok "--failed of an end line with no matching start: 22" || bad "--failed lone rc $rc [$(cat "$T/out")]"
# a FIFO that HAS a reader opens without blocking: only the regular-file check keeps the run out of it
lg="$T/logs/sw-fr.log"
printf '%s\necho "z: 1 passed, 0 failed"\n' "rm -f '$lg'; mkfifo '$lg'; ( exec env -u HEAVY_RUN_JOB_IDS cat '$lg' > '$T/fr.got' ) & sleep 0.3" > "$T/sw.sh"
out=$(timeout 30 bash "$S" --wait 5 --who t-sum --summary "$lg" -- bash "$T/sw.sh" 2>/dev/null); rc=$?
[ $rc = 74 ] && re "$out" "LOG NOT WRITTEN \(.*not a regular file\)" && ! grep -q 'z: 1 passed' "$T/fr.got" 2>/dev/null \
  && ok "LOG swapped for a FIFO with a reader: refused as not a regular file, nothing sent" || bad "fifo+reader rc $rc [$out]"
rm -f -- "$(printf '%s\n' "$out" | sed -n -E 's/.*output kept at ([^ ]+).*/\1/p')"; timeout 2 cat "$lg" > /dev/null 2>&1 || true
# a job that leaves a background child holding its output: the line comes when the run ends, not when the child does
# (the child clears HEAVY_RUN_JOB_IDS, so the run's leftovers sweep leaves it alone, as one that cleared its environment;
# the FIFO's reader above does the same)
printf 'env -u HEAVY_RUN_JOB_IDS sleep 40 & echo $! > "%s"\necho "k: 1 passed, 0 failed"\n' "$T/bg.pid" > "$T/bg.sh"
t0=$SECONDS; out=$(hrt --summary "$T/logs/bg.log" -- bash "$T/bg.sh" 2>/dev/null); rc=$?
kill "$(cat "$T/bg.pid" 2>/dev/null)" 2>/dev/null; printf '%s\n' "$out" > "$T/bg.out"
[ $rc = 0 ] && [ $((SECONDS - t0)) -lt 20 ] && re "$out" " · 1 passed, 0 failed · log " && ok "a background child left holding the output does not hold the line" \
  || bad "bg child rc $rc in $((SECONDS - t0))s [$out]"
# a capture lost before the append: LOG is left exactly as it was (no half block), 74, said
lg="$T/logs/lost.log"; printf 'before\n' > "$lg"
printf '%s\necho "z: 1 passed, 0 failed"\n' "rm -f '$T/logs/'.heavy-run-summary.*" > "$T/sw.sh"
out=$(timeout 30 bash "$S" --wait 5 --who t-sum --summary "$lg" -- bash "$T/sw.sh" 2>/dev/null); rc=$?
[ $rc = 74 ] && re "$out" "LOG NOT WRITTEN" && [ "$(cat "$lg")" = before ] && ok "a capture lost before the append: LOG untouched, 74" \
  || bad "lost capture rc $rc [$out] log [$(head -c 200 "$lg")]"

# 7. xreview r2 of #633. (1) the capture is written by heavy-run's own copier, never by the job: a job that limits its
#    own file size (and ignores its write errors) still has every line kept ...
cat > "$T/fsz.py" <<'EOF'
import os, resource, signal
signal.signal(signal.SIGXFSZ, signal.SIG_IGN)
resource.setrlimit(resource.RLIMIT_FSIZE, (4096, 4096))
for i in range(16):
    try:
        os.write(1, b"x" * 1023 + b"\n")
    except OSError:
        pass
print("k: 1 passed, 0 failed")
EOF
lg="$T/logs/fsz.log"; out=$(hr --summary "$lg" -- python3 -I "$T/fsz.py" 2>/dev/null); rc=$?
[ $rc = 0 ] && [ "$(grep -c '^xxxx' "$lg")" = 16 ] && ! re "$out" INCOMPLETE && re "$out" " · 1 passed, 0 failed · log " \
  && ok "a job's own file-size limit does not cut its capture (16 of 16 lines kept)" || bad "fsz rc $rc lines $(grep -c '^xxxx' "$lg") [$out]"
#    ... and a write to the capture that DOES fail (heavy-run itself under a file-size limit) is said, and a run that
#    passed is 74, not 0
printf 'import os\nfor i in range(64): os.write(1, b"y" * 1023 + b"\\n")\n' > "$T/big.py"
lg="$T/logs/fsz2.log"
out=$(HEAVY_RUN_JOBLOG="$T/jobs-fsz.log" bash -c 'ulimit -f 16; exec bash "$1" --wait 5 --who t-sum --summary "$2" -- python3 -I "$3"' _ "$S" "$lg" "$T/big.py" 2>/dev/null); rc=$?
[ $rc = 74 ] && re "$out" "capture INCOMPLETE \(capture write failed: File too large\)" \
  && ok "a capture write that fails is said (INCOMPLETE, the reason) and a passing run is 74" || bad "capture fail rc $rc [$out]"
rm -f -- "$T/logs/".heavy-run-summary.*
# (2) a NUL in the job's output: the FAIL line is still counted and named, and nothing reaches stderr
lg="$T/logs/nul.log"
out=$(hr --summary "$lg" -- bash -c 'printf "FAIL: real failure\n\0noise\nz: 0 passed, 1 failed\n"; exit 1' 2>"$T/err"); rc=$?
[ $rc = 1 ] && [ ! -s "$T/err" ] && re "$out" " · 0 passed, 1 failed · 1 FAIL line \(" && ok "a NUL in the output: the run is still counted, stderr empty" \
  || bad "nul rc $rc [$out] err [$(head -c 200 "$T/err")]"
fl=$(bash "$S" --failed "$lg" 2>"$T/err"); rc=$?
[ $rc = 0 ] && [ "$fl" = "FAIL: real failure" ] && [ ! -s "$T/err" ] && ok "a NUL in the output: --failed still reads the block and names the line" \
  || bad "nul --failed rc $rc [$fl] err [$(head -c 200 "$T/err")]"
# (3) a LOG whose last line has no newline: the block still opens on a line of its own and is read
lg="$T/logs/nonl.log"; printf 'previous output' > "$lg"
out=$(hr --summary "$lg" -- bash -c 'echo "FAIL: new failure"; exit 1' 2>/dev/null); rc=$?
fl=$(bash "$S" --failed "$lg" 2>/dev/null); frc=$?
[ $rc = 1 ] && [ $frc = 0 ] && [ "$fl" = "FAIL: new failure" ] && [ "$(head -n 1 "$lg")" = "previous output" ] \
  && ok "a LOG without a final newline: the earlier text kept whole, the new block read" || bad "nonl rc $rc/$frc [$fl] head [$(head -c 120 "$lg")]"
# ... and a last line with a NUL, no counts: the line shows it as "?", nothing on stderr
out=$(hr --summary "$T/logs/nul2.log" -- bash -c 'printf "a\0b\n"' 2>"$T/err"); rc=$?
[ $rc = 0 ] && [ ! -s "$T/err" ] && re "$out" " · no counts; last: a\?b · log " && ok "a NUL in a last line with no counts: shown as ?, stderr empty" \
  || bad "nul2 rc $rc [$out] err [$(head -c 200 "$T/err")]"
# the capture never holds a descriptor of the caller's: a background child that closed its own copy of fd 5 leaves the
# caller's reader of fd 5 at EOF when heavy-run exits
printf 'exec 5>&-\nsleep 40 & echo $! > "%s"\necho "k: 1 passed, 0 failed"\n' "$T/bg5.pid" > "$T/bg5.sh"
t0=$SECONDS; got=$(hrt --summary "$T/logs/bg5.log" -- bash "$T/bg5.sh" 5>&1 > /dev/null 2>&1); rc=$?
kill "$(cat "$T/bg5.pid" 2>/dev/null)" 2>/dev/null
[ $rc = 0 ] && [ -z "$got" ] && [ $((SECONDS - t0)) -lt 20 ] && ok "the capture holds no other descriptor of the caller's (fd 5 at EOF with heavy-run)" \
  || bad "fd 5 held rc $rc in $((SECONDS - t0))s"
# the background child of section 6 is said: its later output is not in LOG, and the line says so
re "$(cat "$T/bg.out" 2>/dev/null)" "output after the run's end not kept \(a background process held it\)" \
  && ok "a background process still holding the output is said on the line" || bad "bg not said [$(cat "$T/bg.out" 2>/dev/null)]"

# 8. xreview r3 of #633. (1) a stop takes only what was queued: the copier is held in its open of the capture (a FIFO
#    with no reader yet) while a writer fills the pipe and keeps 10 MB more waiting; after SIGUSR1 it keeps at most one
#    pipe's worth and says the rest was still coming
eval "$(sed -n '/^summary_copy() {/,/^}/p' "$S")"
mkfifo "$T/cf.fifo"
python3 -I -c 'import os
for _ in range(160): os.write(1, b"w" * 65536)' 2>/dev/null | ( trap '' USR1; summary_copy "$T/cf.fifo" "$T/cf.st" ) &
cfp=$!; sleep 0.5; kill -USR1 "$cfp" 2>/dev/null; pkill -USR1 -P "$cfp" 2>/dev/null; sleep 0.2
timeout 20 cat "$T/cf.fifo" > "$T/cf.got"
w=0; while [ ! -e "$T/cf.st" ] && [ "$w" -lt 100 ]; do sleep 0.1; w=$((w + 1)); done
cfs=$(stat -c %s "$T/cf.got" 2>/dev/null || echo -1)
[ "$cfs" -ge 0 ] && [ "$cfs" -le 1048576 ] && [ "$(cat "$T/cf.st" 2>/dev/null)" = "0 1 -" ] \
  && ok "a stop with a writer still filling the pipe keeps at most one pipe's worth ($cfs bytes) and says the rest came" \
  || bad "stop kept $cfs bytes, status [$(cat "$T/cf.st" 2>/dev/null)]"
kill "$cfp" 2>/dev/null; wait "$cfp" 2>/dev/null
# (2) the copier cannot write its STATUS (its .tmp is a directory): nothing on stderr, said INCOMPLETE, 74, and the
#     line comes when the copier is gone, not after the 32 s wait
mkdir -p "$T/logs/st"
printf 'for c in "%s"/.heavy-run-summary.??????; do mkdir -- "$c.status.tmp"; done\necho "k: 1 passed, 0 failed"\n' "$T/logs/st" > "$T/st.sh"
t0=$SECONDS; out=$(hrt --summary "$T/logs/st/st.log" -- bash "$T/st.sh" 2>"$T/err"); rc=$?
[ $rc = 74 ] && [ ! -s "$T/err" ] && [ $((SECONDS - t0)) -lt 20 ] && re "$out" "capture INCOMPLETE \(the capture never reported\)" \
  && ok "a STATUS the copier cannot write: said, 74, stderr empty, no 32 s wait" \
  || bad "no status rc $rc in $((SECONDS - t0))s [$out] err [$(head -c 200 "$T/err")]"
rmdir -- "$T/logs/st/".heavy-run-summary.*.status.tmp 2>/dev/null
# (3) a NUL in the job's own "on this host" line: the host shows it as "?", nothing on stderr
out=$(hr --summary "$T/logs/nulh.log" -- bash -c 'printf "heavy-run: on this host (a\0b), class heavy\nk: 1 passed, 0 failed\n"' 2>"$T/err"); rc=$?
[ $rc = 0 ] && [ ! -s "$T/err" ] && re "$out" "^heavy-run: a\?b exit 0 in " && ok "a NUL in the host line: shown as ?, stderr empty" \
  || bad "nul host rc $rc [$out] err [$(head -c 200 "$T/err")]"

echo "heavy-run-summary: $pass passed, $fail failed"
[ "$fail" = 0 ]
