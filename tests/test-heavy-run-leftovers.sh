#!/usr/bin/env bash
# heavy-run.sh: a job's processes end with its slot (Flow d7eec8fa). When the job ends, or its cap stops it, every process
# the job started is ended before the slot is let go: TERM, then KILL after HEAVY_RUN_KILL_GRACE seconds. A child that
# leaves the job's process group (setsid) and ignores TERM and HUP used to outlive the slot: only the job's top process
# and its group were stopped. A process the job did not start is never touched.
set -u
R="$(cd "$(dirname "$0")/.." && pwd)"; S="$R/scripts/heavy-run.sh"
pass=0; fail=0
ok()  { echo "PASS: $*"; pass=$((pass + 1)); }
bad() { echo "FAIL: $*"; fail=$((fail + 1)); }
T=$(mktemp -d "${XDG_RUNTIME_DIR:-$HOME/.cache}/test-heavy-leftovers.XXXXXX") || { echo "FAIL: mktemp"; exit 1; }
trap '[ "$BASHPID" != "$$" ] || { for f in "$T"/pid*; do [ -s "$f" ] && kill -KILL "$(cat "$f")" 2>/dev/null; done; rm -rf -- "$T"; }' EXIT
mkdir -p "$T/cwd" "$T/home/.cache" "$T/shim" && cd -- "$T/cwd" || { echo "FAIL: cd"; exit 1; }
export HOME="$T/home" HEAVY_RUN_LOCK="$T/lock" HEAVY_RUN_SMALL_LOCK="$T/small" HEAVY_RUN_POLL=1 HEAVY_RUN_QPOLL=1
unset LANE LANE_TMP_BASE LANE_TMP_ALLOW_TMPFS AGENT_MAIL_FROM ASK_WHO CLAUDECODE HEAVY_RUN_SLOTS HEAVY_RUN_HOST_SLOTS HEAVY_RUN_MAX_HOLD HEAVY_RUN_LANE_CAP HEAVY_RUN_MEMINFO HEAVY_RUN_ADMIT_SETTLE HEAVY_RUN_ADMIT_POLL HEAVY_RUN_JOB_IDS
export HEAVY_RUN_MEM_FLOOR_MB=0 HEAVY_RUN_MIN_FREE_GB=0 HEAVY_RUN_CONFIG=/nonexistent/config.json HEAVY_RUN_HOSTS="gate-a"
export HEAVY_RUN_SMALL_SLOTS=1   # one small slot whatever this host's overlay says (test-heavy-run-small-slots.sh covers more)
export HEAVY_RUN_QPOLL_MIN=1 HEAVY_RUN_MAX_LOAD=0 HEAVY_RUN_MAX_PAYLOAD=0 HEAVY_RUN_KILL_GRACE=1
printf '#!/bin/sh\nprintf "Type\\next4\\n"\n' > "$T/shim/df"; chmod +x "$T/shim/df"; export PATH="$T/shim:$PATH"

# the job: a child in a session of its own (out of the job's process group) that ignores TERM, HUP and INT, writes its pid
# to $1 and sleeps; then the job sleeps $2 seconds and exits $3
cat > "$T/job.sh" <<'EOF'
#!/usr/bin/env bash
setsid bash -c 'trap "" TERM HUP INT; echo $$ > "$1.tmp"; mv "$1.tmp" "$1"; exec sleep 120' _ "$1" < /dev/null > /dev/null 2>&1 &
for _ in $(seq 1 100); do [ -s "$1" ] && break; sleep 0.05; done
sleep "$2"; exit "$3"
EOF
# live <pidfile>: 0 when the pid it names is a live process (a zombie is not)
live() { local p; p=$(cat "$1" 2>/dev/null) || return 1; [ -n "$p" ] || return 1; kill -0 "$p" 2>/dev/null || return 1
  [ "$(awk '{print $3}' "/proc/$p/stat" 2>/dev/null)" != Z ]; }
# the live-pid count of a case, for the report line
count() { local n=0 f; for f in "$@"; do live "$f" && n=$((n + 1)); done; echo "$n"; }

# 1. the job exits 0 and leaves its child: the child is ended, the run keeps the job's own status and says what it ended
bash "$S" --wait 10 -- bash "$T/job.sh" "$T/pid1" 0 0 > /dev/null 2> "$T/err1"; rc=$?
n1=$(count "$T/pid1")
[ -s "$T/pid1" ] || bad "case 1 never started its child: $(cut -c1-200 "$T/err1")"
[ "$n1" = 0 ] && ok "a child that ignores TERM and left the job's group is ended with the job (live pids 0)" \
  || bad "a child outlived the job: live pids $n1 (pid $(cat "$T/pid1" 2>/dev/null))"
[ "$rc" = 0 ] && ok "the run keeps the job's own status (0)" || bad "rc $rc, want 0: $(cut -c1-200 "$T/err1")"
grep -q '^heavy-run: 1 process outlived the job' "$T/err1" && ok "the run says it ended a process the job left" \
  || bad "no line about the process the job left: $(cut -c1-300 "$T/err1")"

# 2. a --small job stopped at its cap: the child it left is ended too, and the cap's 76 stays
HEAVY_RUN_SMALL_CAP=2 bash "$S" --small --wait 10 -- bash "$T/job.sh" "$T/pid2" 30 0 > /dev/null 2> "$T/err2"; rc=$?
n2=$(count "$T/pid2")
[ "$n2" = 0 ] && ok "at the --small cap the job's child is ended too (live pids 0)" || bad "a child outlived the capped job: live pids $n2"
[ "$rc" = 76 ] && ok "the cap's status stays 76" || bad "rc $rc, want 76: $(cut -c1-200 "$T/err2")"

# 3. a process the job did not start (here the suite's own) is left alone
setsid sleep 120 < /dev/null > /dev/null 2>&1 & echo $! > "$T/pid3"
bash "$S" --wait 10 -- bash "$T/job.sh" "$T/pid3b" 0 0 > /dev/null 2> "$T/err3"
live "$T/pid3" && ok "a process the job did not start is left running" || bad "the run ended a process its job did not start"
[ "$(count "$T/pid3b")" = 0 ] && ok "beside it, the job's own child is ended" || bad "case 3: the job's child outlived it"

# 4. a job that leaves nothing behind: nothing said
bash "$S" --wait 10 -- true > /dev/null 2> "$T/err4"; rc=$?
[ "$rc" = 0 ] && ! grep -q 'outlived the job' "$T/err4" && ok "a job that leaves nothing: rc 0, nothing said" \
  || bad "a clean job: rc $rc, $(cut -c1-200 "$T/err4")"

echo "live pids after the job: case1=$n1 case2=$n2"
echo "heavy-run leftovers: $pass passed, $fail failed"; [ "$fail" = 0 ]
