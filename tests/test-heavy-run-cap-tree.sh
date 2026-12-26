#!/usr/bin/env bash
# heavy-run.sh: a cap ends the job's whole tree (friction 2026-12-25 21:17, the --small cap stop; design from #655,
# Flow 221f413b). Both caps run the job under `timeout -k 30 N`, which signals only its own process group: a child that
# took a group of its own (a nested timeout, setsid) outlived the stop and ran on outside any slot. Every process the job
# starts carries the run's tag in its environment; at either cap (the hold cap of a heavy job, the 900 s cap of a --small
# job) each tagged process still running is named, sent TERM, KILL after HEAVY_RUN_CAP_GRACE seconds (default 30, as
# timeout's own -k 30), and one still running after that is named as running outside any slot. A pid is signalled only
# while its start time matches the one it was found with. Only a cap sweeps: a job that ends by itself leaves what it
# leaves. --detach runs are not covered here: their systemd unit ends its whole cgroup when the run exits.
set -u
R="$(cd "$(dirname "$0")/.." && pwd)"; S="$R/scripts/heavy-run.sh"
pass=0; fail=0
ok()  { echo "PASS: $*"; pass=$((pass + 1)); }
bad() { echo "FAIL: $*"; fail=$((fail + 1)); }
T=$(mktemp -d "${XDG_RUNTIME_DIR:-$HOME/.cache}/test-heavy-captree.XXXXXX") || { echo "FAIL: mktemp"; exit 1; }
PIDS=()   # every pid a case recorded: a red run leaves no stray
trap 'for p in "${PIDS[@]}"; do [ -n "$p" ] && kill -KILL "$p" 2>/dev/null; done; rm -rf -- "$T"' EXIT
mkdir -p "$T/cwd" "$T/home/.cache" && cd -- "$T/cwd" || { echo "FAIL: cd"; exit 1; }
export HOME="$T/home" HEAVY_RUN_LOCK="$T/lock" HEAVY_RUN_SMALL_LOCK="$T/small" HEAVY_RUN_LONG_LOCK="$T/long" HEAVY_RUN_POLL=1 HEAVY_RUN_QPOLL=1
unset LANE LANE_TMP_BASE AGENT_MAIL_FROM ASK_WHO CLAUDECODE HEAVY_RUN_SLOTS HEAVY_RUN_HOST_SLOTS HEAVY_RUN_MAX_HOLD \
  HEAVY_RUN_MEMINFO HEAVY_RUN_SMALL_CAP HEAVY_RUN_CAP_GRACE HEAVY_RUN_PROC
export LANE_TMP_ALLOW_TMPFS=1 HEAVY_RUN_MEM_FLOOR_MB=0 HEAVY_RUN_MIN_FREE_GB=0 HEAVY_RUN_CONFIG=/nonexistent/config.json HEAVY_RUN_HOSTS="gate-a" \
  HEAVY_RUN_LANE_HOSTS="" HEAVY_RUN_SMALL_WARN=0 HEAVY_RUN_JOBLOG="$T/jobs.log"
waitfor() { local i; for i in $(seq 1 100); do eval "$1" && return 0; sleep 0.05; done; return 1; }
gone() { [ -n "$1" ] && ! kill -0 "$1" 2>/dev/null; }
rec() { local p; p=$(cat "$1" 2>/dev/null); PIDS+=("$p"); printf '%s' "$p"; }

# a. the hold cap: a nested timeout (a process group of its own) and its child both end at the cap; the escapee is named
cat > "$T/job-a.sh" <<'EOF'
timeout 300 bash -c 'echo $$ > "$1"; exec sleep 300' x "$1/in-a" &
echo $! > "$1/to-a"
sleep 30
EOF
t0=$SECONDS
HEAVY_RUN_MAX_HOLD=1 HEAVY_RUN_CAP_GRACE=2 bash "$S" --wait 10 -- bash "$T/job-a.sh" "$T" 2> "$T/e-a"; rc=$?; el=$((SECONDS - t0))
to=$(rec "$T/to-a"); in=$(rec "$T/in-a")
[ $rc -eq 124 ] && ok "a: a capped heavy job with a nested timeout: 124" || bad "a: rc $rc $(cat "$T/e-a")"
[ -n "$to" ] && [ -n "$in" ] && waitfor "gone '$to' && gone '$in'" && ok "a: the nested timeout and its child ended at the hold cap" \
  || bad "a: still running after the cap: timeout [$to] $(kill -0 "$to" 2>/dev/null && echo alive) child [$in] $(kill -0 "$in" 2>/dev/null && echo alive)"
grep -q "hold cap: .*outlived.*pid=$to timeout 300 " "$T/e-a" && ok "a: the escaped timeout is named (pid and command)" || bad "a: escapee not named: $(cat "$T/e-a")"
[ $el -le 12 ] && ok "a: ended in ${el}s" || bad "a: took ${el}s"

# b. the --small cap (the friction row's path): a setsid child ends at the cap too; 76 as before, the sweep said as the
# small cap's (2 s stands for 900: HEAVY_RUN_SMALL_CAP may only lower it)
cat > "$T/job-b.sh" <<'EOF'
setsid sleep 300 < /dev/null > /dev/null 2>&1 &
echo $! > "$1/in-b"
sleep 30
EOF
t0=$SECONDS
HEAVY_RUN_SMALL_CAP=2 HEAVY_RUN_CAP_GRACE=2 bash "$S" --small --wait 10 -- bash "$T/job-b.sh" "$T" 2> "$T/e-b"; rc=$?; el=$((SECONDS - t0))
in=$(rec "$T/in-b")
[ $rc -eq 76 ] && grep -q 'stopped at the --small cap' "$T/e-b" && ok "b: a capped --small job: 76, said as before" || bad "b: rc $rc $(cat "$T/e-b")"
[ -n "$in" ] && waitfor "gone '$in'" && ok "b: its setsid child ended at the small cap" || bad "b: setsid child [$in] still runs after the small cap"
grep -q -- "--small cap: .*outlived.*pid=$in sleep 300" "$T/e-b" && ok "b: the escapee is named under the small cap's name" || bad "b: escapee not named: $(cat "$T/e-b")"
[ $el -le 12 ] && ok "b: ended in ${el}s" || bad "b: took ${el}s"

# c. an escapee that ignores TERM gets KILL after HEAVY_RUN_CAP_GRACE, and the KILL is said; no survivor claimed
cat > "$T/job-c.sh" <<'EOF'
setsid bash -c 'trap "" TERM; echo $$ > "$1"; while :; do sleep 0.2; done' x "$1/in-c" < /dev/null > /dev/null 2>&1 &
sleep 30
EOF
t0=$SECONDS
HEAVY_RUN_MAX_HOLD=1 HEAVY_RUN_CAP_GRACE=1 bash "$S" --wait 10 -- bash "$T/job-c.sh" "$T" 2> "$T/e-c"; rc=$?; el=$((SECONDS - t0))
in=$(rec "$T/in-c")
[ $rc -eq 124 ] && [ -n "$in" ] && waitfor "gone '$in'" && ok "c: a TERM-ignoring escapee is ended (124)" || bad "c: rc $rc, [$in] still runs: $(cat "$T/e-c")"
[ $el -le 10 ] && ok "c: KILL came after HEAVY_RUN_CAP_GRACE=1, not the default (${el}s)" || bad "c: took ${el}s"
grep -q "hold cap: KILL .*pid=$in " "$T/e-c" && ok "c: its KILL after the grace is said" || bad "c: no KILL line: $(cat "$T/e-c")"
! grep -q 'still running after KILL' "$T/e-c" && ok "c: no survivor claimed when KILL worked" || bad "c: a survivor claimed: $(cat "$T/e-c")"
gg=$(sed -n 's/.*HEAVY_RUN_CAP_GRACE:-\([0-9]*\)}.*/\1/p' "$S" | sed -n 1p)
[ "$gg" = 30 ] && ok "c: the default grace is 30 s (timeout's own -k 30)" || bad "c: default grace [$gg]"

# d. one still running after KILL is named (the process table seam HEAVY_RUN_PROC: a pid above pid_max never dies)
F=$T/proc; mkdir -p "$F"
HEAVY_RUN_PROC="$F" HEAVY_RUN_MAX_HOLD=1 HEAVY_RUN_CAP_GRACE=1 bash "$S" --wait 10 -- bash -c '
  mkdir -p "$1/4194999"; cat /proc/$$/environ > "$1/4194999/environ"; cat /proc/$$/stat > "$1/4194999/stat"
  printf "fake\0survivor\0" > "$1/4194999/cmdline"; sleep 30' x "$F" 2> "$T/e-d"; rc=$?
[ $rc -eq 124 ] && grep -q 'hold cap: still running after KILL, outside any slot: pid=4194999 fake survivor' "$T/e-d" \
  && ok "d: a process still running after KILL is named as outside any slot" || bad "d: rc $rc $(cat "$T/e-d")"

# e. negative controls: a capped job whose children all end with its group says nothing more; a job that ends under its
# cap leaves what it leaves (no sweep: only a cap ends a job's processes), heavy and small alike
HEAVY_RUN_MAX_HOLD=1 HEAVY_RUN_CAP_GRACE=1 bash "$S" --wait 10 -- bash -c 'sleep 30 & sleep 30' 2> "$T/e-e"; rc=$?
[ $rc -eq 124 ] && ! grep -q 'outlived\|KILL' "$T/e-e" && ok "e: children in the job's group: no escapee line" || bad "e: rc $rc $(cat "$T/e-e")"
for cls in heavy small; do
  a=(); [ $cls = small ] && a=(--small)
  HEAVY_RUN_MAX_HOLD=30 HEAVY_RUN_SMALL_CAP=30 HEAVY_RUN_CAP_GRACE=1 bash "$S" "${a[@]}" --wait 10 -- \
    bash -c 'setsid sleep 30 < /dev/null > /dev/null 2>&1 & echo $! > "$1"' x "$T/in-e-$cls" 2> "$T/e-e-$cls"; rc=$?
  in=$(rec "$T/in-e-$cls"); sleep 0.3
  [ $rc -eq 0 ] && [ -n "$in" ] && kill -0 "$in" 2>/dev/null && ! grep -q 'cap:' "$T/e-e-$cls" \
    && ok "e: a $cls job that ends under its cap: its leftover is not swept (0)" || bad "e $cls: rc $rc in [$in] $(cat "$T/e-e-$cls")"
done

echo "heavy-run cap tree: $pass passed, $fail failed"
[ $fail -eq 0 ]
