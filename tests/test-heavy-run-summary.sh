#!/usr/bin/env bash
# scripts/heavy-run.sh --summary LOG / --failed LOG (Sen 2026-12-23 10:3x, Flow 1e52c57e): a lane's pane went 0% -> 61%
# of its context in 38 min of three gates, every suite's output landing in it. With --summary LOG the run (the job's
# output and heavy-run's own lines) is APPENDED to LOG and the caller sees exactly ONE line:
#   heavy-run: <host> exit <N> in <S>s · <counts> · log <LOG>
# <counts> are read from this run's part of LOG: run.sh's "ALL SUITES PASS (n/n)" or "FAILED: k/n suites — names",
# the bash suites' "<name>: N passed, M failed" lines (summed), pytest's last "N passed, …" line, and how many FAIL lines
# there are (named, on request, by --failed LOG). No counts: "no counts" and the run's last heavy-run line or log line.
# The exit status is the run's own. --failed LOG prints the failing lines of the LAST --summary run in LOG.
set -uo pipefail
R="$(cd "$(dirname "$0")/.." && pwd)"; S="$R/scripts/heavy-run.sh"
pass=0; fail=0
ok()  { echo "PASS: $*"; pass=$((pass + 1)); }
bad() { echo "FAIL: $*"; fail=$((fail + 1)); }
T=$(mktemp -d "${XDG_RUNTIME_DIR:-$HOME/.cache}/test-heavy-summary.XXXXXX") || { echo "FAIL: mktemp"; exit 1; }
trap 'rm -rf -- "$T"' EXIT
mkdir -p -- "$T/cwd" && cd -- "$T/cwd" || { echo "FAIL: cd"; exit 1; }
export HEAVY_RUN_LOCK="$T/lock" HEAVY_RUN_SMALL_LOCK="$T/small" HEAVY_RUN_POLL=1 HEAVY_RUN_QPOLL=1 HEAVY_RUN_JOBLOG="$T/jobs.log"
export HOME="$T/home"; mkdir -p "$HOME/.cache" "$T/dfshim"
printf '#!/bin/sh\nprintf "Type\\next4\\n"\n' > "$T/dfshim/df"; chmod +x "$T/dfshim/df"; export PATH="$T/dfshim:$PATH"
unset LANE LANE_TMP_BASE LANE_TMP_ALLOW_TMPFS AGENT_MAIL_FROM ASK_WHO CLAUDECODE HEAVY_RUN_HOST_SLOTS HEAVY_RUN_MAX_HOLD HEAVY_RUN_MIN_FREE_GB
export HEAVY_RUN_SLOTS=1 HEAVY_RUN_MEM_FLOOR_MB=0 HEAVY_RUN_HOSTS="gate-a gate-b" HEAVY_RUN_LANE_HOSTS="" HEAVY_RUN_MIN_FREE_GB=0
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

echo "heavy-run-summary: $pass passed, $fail failed"
[ "$fail" = 0 ]
