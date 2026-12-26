#!/usr/bin/env bash
# heavy-run.sh: a cap ends the job's whole tree through the job's own systemd scope (THE JOB'S SCOPE in its header;
# friction 2026-12-25 21:17; the rule is Sen's: exact membership, never a process group, session or pattern). Both caps
# run the job under `timeout -k 30 N`, which signals only its own process group: a child that took a group of its own
# (a nested timeout, setsid) or was orphaned to the user manager outlived the stop. A capped job now runs in a scope of
# its own; at either cap (the hold cap of a heavy job, the 900 s cap of a --small job) every process left in that scope
# is named, sent TERM, KILL after HEAVY_RUN_CAP_GRACE seconds (default 30), and one still there after that is named as
# running outside any slot. A process outside the scope is never touched, whatever its environment or command line.
# Where no scope can be made a capped run refuses (75, CMD not run). A run inside its own --detach unit makes no scope.
# Only a cap stops the scope: a job that ends by itself leaves what it leaves.
# THIS SUITE CREATES REAL USER SCOPES AND UNITS: run it only inside a throwaway unit (heavy-run --detach), never attached.
set -u
R="$(cd "$(dirname "$0")/.." && pwd)"; S="$R/scripts/heavy-run.sh"
pass=0; fail=0
ok()  { echo "PASS: $*"; pass=$((pass + 1)); }
bad() { echo "FAIL: $*"; fail=$((fail + 1)); }
T=$(mktemp -d "${TMPDIR:-${XDG_RUNTIME_DIR:-$HOME/.cache}}/test-heavy-captree.XXXXXX")   # TMPDIR first: systemd-run --user needs the real XDG_RUNTIME_DIR || { echo "FAIL: mktemp"; exit 1; }
PIDS=()   # every pid a case recorded (all started by this suite): a red run leaves no stray
trap 'for p in "${PIDS[@]}" $(cat "$T/pids" 2>/dev/null); do [ -n "$p" ] && kill -KILL "$p" 2>/dev/null; done; rm -rf -- "$T"' EXIT
mkdir -p "$T/cwd" "$T/home/.cache" "$T/bin" && cd -- "$T/cwd" || { echo "FAIL: cd"; exit 1; }
export HOME="$T/home" HEAVY_RUN_LOCK="$T/lock" HEAVY_RUN_SMALL_LOCK="$T/small" HEAVY_RUN_LONG_LOCK="$T/long" HEAVY_RUN_POLL=1 HEAVY_RUN_QPOLL=1
unset LANE LANE_TMP_BASE AGENT_MAIL_FROM ASK_WHO CLAUDECODE HEAVY_RUN_SLOTS HEAVY_RUN_HOST_SLOTS HEAVY_RUN_MAX_HOLD \
  HEAVY_RUN_MEMINFO HEAVY_RUN_SMALL_CAP HEAVY_RUN_CAP_GRACE HEAVY_RUN_SCOPE_RUN HEAVY_RUN_SYSTEMCTL HEAVY_RUN_CGROUP_ROOT \
  HEAVY_RUN_IN_UNIT HEAVY_RUN_SYSTEMD_RUN
export LANE_TMP_ALLOW_TMPFS=1 HEAVY_RUN_MEM_FLOOR_MB=0 HEAVY_RUN_MIN_FREE_GB=0 HEAVY_RUN_CONFIG=/nonexistent/config.json HEAVY_RUN_HOSTS="gate-a" \
  HEAVY_RUN_LANE_HOSTS="" HEAVY_RUN_SMALL_WARN=0 HEAVY_RUN_JOBLOG="$T/jobs.log"
waitfor() { local i; for i in $(seq 1 100); do eval "$1" && return 0; sleep 0.05; done; return 1; }
gone() { [ -n "$1" ] && ! kill -0 "$1" 2>/dev/null; }
rec() { local p; p=$(cat "$1" 2>/dev/null); [ -z "$p" ] || echo "$p" >> "$T/pids"; printf '%s' "$p"; }   # a file: rec runs in $( )
printf '#!/bin/sh\nexit 1\n' > "$T/bin/noscope"; chmod +x "$T/bin/noscope"   # a systemd-run that can make no scope
# the control: this host can make a user scope at all (else every case below says nothing)
systemd-run --user --scope --collect --quiet -- true 2>/dev/null || { echo "FAIL: CONTROL: no user scope can be made here (systemd-run --user --scope): no conclusion"; exit 3; }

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
grep -q "hold cap: .*outlived.*scope heavy-run-job-.*pid=$to timeout 300 " "$T/e-a" && ok "a: the escaped timeout is named (pid and command)" || bad "a: escapee not named: $(cat "$T/e-a")"
[ $el -le 12 ] && ok "a: ended in ${el}s" || bad "a: took ${el}s"

# b. the --small cap (the friction row's path): a setsid child ends at the cap too; 76 as before, said as the small cap's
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

# d. one still in the scope after KILL is named as outside any slot (seams: a systemctl that names a fake cgroup and
# signals nothing, HEAVY_RUN_CGROUP_ROOT holding that cgroup's list: a pid above pid_max never goes)
mkdir -p "$T/cg/fake"; echo 4194999 > "$T/cg/fake/cgroup.procs"
printf '#!/bin/sh\n[ "$2" = show ] && echo /fake\nexit 0\n' > "$T/bin/fakectl"; chmod +x "$T/bin/fakectl"
HEAVY_RUN_SYSTEMCTL="$T/bin/fakectl" HEAVY_RUN_CGROUP_ROOT="$T/cg" HEAVY_RUN_MAX_HOLD=1 HEAVY_RUN_CAP_GRACE=1 \
  bash "$S" --wait 10 -- sleep 30 2> "$T/e-d"; rc=$?
[ $rc -eq 124 ] && grep -q 'hold cap: still running after KILL, outside any slot: pid=4194999 ' "$T/e-d" \
  && ok "d: a process still in the scope after KILL is named as outside any slot" || bad "d: rc $rc $(cat "$T/e-d")"

# e. negative controls: a capped job whose children all end with its group says nothing more; a job that ends under its
# cap leaves what it leaves (no stop: only a cap ends a job's processes), heavy and small alike
HEAVY_RUN_MAX_HOLD=1 HEAVY_RUN_CAP_GRACE=1 bash "$S" --wait 10 -- bash -c 'sleep 30 & sleep 30' 2> "$T/e-e"; rc=$?
[ $rc -eq 124 ] && ! grep -q 'outlived\|KILL' "$T/e-e" && ok "e: children in the job's group: no escapee line" || bad "e: rc $rc $(cat "$T/e-e")"
for cls in heavy small; do
  a=(); [ $cls = small ] && a=(--small)
  HEAVY_RUN_MAX_HOLD=30 HEAVY_RUN_SMALL_CAP=30 HEAVY_RUN_CAP_GRACE=1 bash "$S" "${a[@]}" --wait 10 -- \
    bash -c 'setsid sleep 30 < /dev/null > /dev/null 2>&1 & echo $! > "$1"' x "$T/in-e-$cls" 2> "$T/e-e-$cls"; rc=$?
  in=$(rec "$T/in-e-$cls"); sleep 0.3
  [ $rc -eq 0 ] && [ -n "$in" ] && kill -0 "$in" 2>/dev/null && ! grep -q 'cap:' "$T/e-e-$cls" \
    && ok "e: a $cls job that ends under its cap: its leftover is not stopped (0)" || bad "e $cls: rc $rc in [$in] $(cat "$T/e-e-$cls")"
done

# f. an orphaned grandchild (its parent gone, so it hangs off the user manager, not the job) is still ended by the cap
cat > "$T/job-f.sh" <<'EOF'
bash -c 'setsid sleep 300 < /dev/null > /dev/null 2>&1 & echo $! > "$1/in-f"' x "$1"
sleep 0.5; ps -o ppid= -p "$(cat "$1/in-f")" | tr -d ' ' > "$1/pp-f"; echo $$ > "$1/job-f"
sleep 30
EOF
HEAVY_RUN_MAX_HOLD=2 HEAVY_RUN_CAP_GRACE=2 bash "$S" --wait 10 -- bash "$T/job-f.sh" "$T" 2> "$T/e-f"; rc=$?
in=$(rec "$T/in-f"); pp=$(cat "$T/pp-f" 2>/dev/null); jb=$(cat "$T/job-f" 2>/dev/null)
[ -n "$pp" ] && [ "$pp" != "$jb" ] && [ "$pp" != "$$" ] && ok "f: the grandchild was orphaned (parent $pp, not the job $jb)" || bad "f: not orphaned: parent [$pp] job [$jb]"
[ $rc -eq 124 ] && [ -n "$in" ] && waitfor "gone '$in'" && ok "f: the orphaned grandchild is ended by the cap" || bad "f: rc $rc, [$in] still runs: $(cat "$T/e-f")"

# g. a process OUTSIDE the scope with the job's own environment and the escapee's command line survives the cap
# (membership is the scope's, never a pattern or a tag); the escapee inside is ended
cat > "$T/job-g.sh" <<'EOF'
cat /proc/$$/environ > "$1/env-g"
setsid sleep 301 < /dev/null > /dev/null 2>&1 &
echo $! > "$1/in-g"
sleep 30
EOF
HEAVY_RUN_MAX_HOLD=3 HEAVY_RUN_CAP_GRACE=2 bash "$S" --wait 10 -- bash "$T/job-g.sh" "$T" 2> "$T/e-g" & hr=$!
if waitfor "[ -s '$T/env-g' ]"; then
  envs=(); while IFS= read -r -d '' kv; do envs+=("$kv"); done < "$T/env-g"
  setsid env -i "${envs[@]}" sleep 301 < /dev/null > /dev/null 2>&1 & sib=$!; PIDS+=("$sib")
fi
wait "$hr"; rc=$?
in=$(rec "$T/in-g"); sleep 0.5
[ $rc -eq 124 ] && [ -n "$in" ] && waitfor "gone '$in'" && ok "g: the escapee inside the scope is ended" || bad "g: rc $rc, inside [$in]: $(cat "$T/e-g")"
[ -n "${sib:-}" ] && kill -0 "$sib" 2>/dev/null && ok "g: a sibling outside the scope, same environment and command, survives the cap" \
  || bad "g: the outside sibling [${sib:-not started}] was ended: $(cat "$T/e-g")"
[ -n "${sib:-}" ] && ! grep -q "pid=$sib " "$T/e-g" && ok "g: the outside sibling is not named" || bad "g: sibling named: $(cat "$T/e-g")"

# h. no scope can be made: a capped run refuses (75, CMD not run, said); a run with no cap needs none and runs
for cls in heavy small; do
  a=(); [ $cls = small ] && a=(--small)
  rm -f "$T/ran-h"
  HEAVY_RUN_SCOPE_RUN="$T/bin/noscope" HEAVY_RUN_MAX_HOLD=5 HEAVY_RUN_SMALL_CAP=5 bash "$S" "${a[@]}" --wait 10 -- touch "$T/ran-h" 2> "$T/e-h-$cls"; rc=$?
  [ $rc -eq 75 ] && [ ! -e "$T/ran-h" ] && grep -q 'scope of its own, and none can be made here.*CMD not run' "$T/e-h-$cls" \
    && ok "h: $cls, no scope: refused (75), CMD not run, said" || bad "h $cls: rc $rc ran=$([ -e "$T/ran-h" ] && echo yes) $(cat "$T/e-h-$cls")"
done
rm -f "$T/ran-h"
HEAVY_RUN_SCOPE_RUN="$T/bin/noscope" HEAVY_RUN_MAX_HOLD=0 bash "$S" --wait 10 -- touch "$T/ran-h" 2> "$T/e-h0"; rc=$?
[ $rc -eq 0 ] && [ -e "$T/ran-h" ] && ok "h: no cap (HEAVY_RUN_MAX_HOLD=0): no scope needed, the job runs (0)" || bad "h0: rc $rc $(cat "$T/e-h0")"
grep -q ' exit=75 cmd=touch ' "$T/jobs.log" && ok "h: the refusal is a job record (exit 75, the cmd as given)" || bad "h record: $(cat "$T/jobs.log" 2>/dev/null)"

# i. the in-unit marker is honoured only inside that very unit, and never reaches the job
rm -f "$T/ran-i"
HEAVY_RUN_IN_UNIT=heavy-run-forged.service HEAVY_RUN_SCOPE_RUN="$T/bin/noscope" HEAVY_RUN_MAX_HOLD=5 bash "$S" --wait 10 -- touch "$T/ran-i" 2> "$T/e-i"; rc=$?
[ $rc -eq 75 ] && [ ! -e "$T/ran-i" ] && ok "i: a forged in-unit marker outside that unit still needs a scope (75)" || bad "i: rc $rc $(cat "$T/e-i")"
HEAVY_RUN_IN_UNIT=heavy-run-forged.service HEAVY_RUN_MAX_HOLD=0 bash "$S" --wait 10 -- bash -c 'env > "$1"' x "$T/env-i" 2>/dev/null
[ -s "$T/env-i" ] && ! grep -q '^HEAVY_RUN_IN_UNIT=' "$T/env-i" && ok "i: the marker never reaches the job's environment" || bad "i: marker in the job's env"

# j. a real --detach unit (a throwaway user unit): its run makes no scope (the unit holds the job), and at the cap
# its setsid child still ends, with the unit
LOGJ="$T/detach-j.log"
HEAVY_RUN_SCOPE_RUN="$T/bin/noscope" HEAVY_RUN_SMALL_CAP=2 bash "$S" --small --wait 10 --detach "$LOGJ" -- \
  bash -c 'setsid sleep 302 < /dev/null > /dev/null 2>&1 & echo $! > "$1"; sleep 30' x "$T/in-j" 2> "$T/e-j"; rc=$?
for i in $(seq 1 300); do grep -q '^heavy-run: exit' "$LOGJ" 2>/dev/null && break; sleep 0.1; done
in=$(rec "$T/in-j")
[ $rc -eq 0 ] && grep -q '^heavy-run: exit 76 ' "$LOGJ" && ok "j: a --detach --small run with no scope program is capped in its unit (76)" || bad "j: rc $rc $(cat "$T/e-j" "$LOGJ" 2>/dev/null)"
[ -n "$in" ] && waitfor "gone '$in'" && ok "j: its setsid child ends with the unit" || bad "j: setsid child [$in] runs on after the unit"

# k. a run that is sent TERM or HUP passes it to the job's scope: an escapee in its own group is ended too
for sig in TERM HUP; do
  rm -f "$T/in-k"
  HEAVY_RUN_MAX_HOLD=60 bash "$S" --wait 10 -- bash -c 'setsid sleep 303 < /dev/null > /dev/null 2>&1 & echo $! > "$1"; sleep 30' x "$T/in-k" 2> "$T/e-k-$sig" & hr=$!
  waitfor "[ -s '$T/in-k' ]"; in=$(rec "$T/in-k"); sleep 0.3
  kill -"$sig" "$hr" 2>/dev/null; wait "$hr"; rc=$?
  [ -n "$in" ] && waitfor "gone '$in'" && ok "k: $sig to the run ends its scope (the escapee too; rc $rc)" || bad "k $sig: escapee [$in] runs on (rc $rc) $(cat "$T/e-k-$sig")"
done

# l. a nested heavy-run in a capped job, SIGKILLed (its own trap never runs): the outer cap still ends what its job
# started, the nested run's scope included
cat > "$T/job-l.sh" <<'EOF'
HEAVY_RUN_LOCK="$1/lock-inner" HEAVY_RUN_MAX_HOLD=60 bash "$2" --wait 10 -- bash -c 'setsid sleep 304 < /dev/null > /dev/null 2>&1 & echo $! > "$1"; sleep 60' x "$1/in-l" &
echo $! > "$1/hr-l"
for i in $(seq 1 100); do [ -s "$1/in-l" ] && break; sleep 0.05; done; sleep 0.3
kill -KILL "$(cat "$1/hr-l")"
sleep 30
EOF
HEAVY_RUN_MAX_HOLD=3 HEAVY_RUN_CAP_GRACE=2 bash "$S" --wait 10 -- bash "$T/job-l.sh" "$T" "$S" 2> "$T/e-l"; rc=$?
in=$(rec "$T/in-l")
[ $rc -eq 124 ] && [ -n "$in" ] && waitfor "gone '$in'" && ok "l: a SIGKILLed nested run's escapee is ended by the outer cap" || bad "l: rc $rc, nested escapee [$in] runs on: $(cat "$T/e-l")"

echo "heavy-run cap tree: $pass passed, $fail failed"
[ $fail -eq 0 ]
