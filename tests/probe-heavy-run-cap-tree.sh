#!/usr/bin/env bash
# tests/probe-heavy-run-cap-tree.sh: by hand, NOT under tests/run.sh (Flow row 4fc22976): heavy-run's caps against the
# REAL user manager (THE JOB'S SCOPE in its header). The scope-program checks that need no real manager stay in
# tests/test-heavy-run-cap-tree.sh. What this shows: at the hold cap a nested timeout and its child end, and the
# escapee is named; at the --small cap a setsid child ends (76); a TERM-ignoring escapee gets KILL after the grace;
# an orphaned grandchild is ended; a sibling OUTSIDE the scope with the job's environment and command line survives;
# a real --detach unit makes no scope and its child ends with it; TERM or HUP to the run ends its scope; a nested
# heavy-run SIGKILLed in a capped job is still ended by the outer cap (its scope is bound to the outer one).
# IT STARTS REAL USER SCOPES AND UNITS: run it only inside a throwaway unit (heavy-run --detach), never attached:
#   bash scripts/heavy-run.sh --small --detach LOG -- bash tests/probe-heavy-run-cap-tree.sh
# Where no user scope can be made it prints a SKIP line and exits 0.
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
systemd-run --user --scope --collect --quiet -- true 2>/dev/null || { echo "SKIP: no user scope can be made here (systemd-run --user --scope): nothing checked"; exit 0; }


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
grep -q "hold cap: .*outlived.*scope heavy-run-job-.*pid=$to timeout" "$T/e-a" && ! grep -q "pid=$to timeout 300" "$T/e-a" && ok "a: the escaped timeout is named (pid and command name, not its arguments)" || bad "a: escapee not named: $(cat "$T/e-a")"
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
grep -q -- "--small cap: .*outlived.*pid=$in sleep\b" "$T/e-b" && ok "b: the escapee is named under the small cap's name" || bad "b: escapee not named: $(cat "$T/e-b")"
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
HEAVY_RUN_LOCK="$1/lock-inner" HEAVY_RUN_MAX_HOLD=60 bash "$HR_SELF" --wait 10 -- bash -c 'setsid sleep 304 < /dev/null > /dev/null 2>&1 & echo $! > "$1"; sleep 60' x "$1/in-l" &
echo $! > "$1/hr-l"
for i in $(seq 1 100); do [ -s "$1/in-l" ] && break; sleep 0.05; done; sleep 0.3
kill -KILL "$(cat "$1/hr-l")"
sleep 30
EOF
# heavy-run.sh reaches the job through the environment, not as an argument: heavy-run reads every file a job names
# for the toolchain preflight, and its own text names cargo (a host with no cargo refused the case, 69)
HR_SELF="$S" HEAVY_RUN_MAX_HOLD=3 HEAVY_RUN_CAP_GRACE=2 bash "$S" --wait 10 -- bash "$T/job-l.sh" "$T" 2> "$T/e-l"; rc=$?
in=$(rec "$T/in-l")
[ $rc -eq 124 ] && [ -n "$in" ] && waitfor "gone '$in'" && ok "l: a SIGKILLed nested run's escapee is ended by the outer cap" || bad "l: rc $rc, nested escapee [$in] runs on: $(cat "$T/e-l")"

# ---- review round 1 (DO-NOT-MERGE) ----
# m. (finding 1, blocker) the job's argv reaches it as given in a real scope: systemd 258+ rewrites a scope's command
# line ($$ -> $, ${x} from the caller's environment) unless heavy-run passes --expand-environment=no
rm -f "$T/out-m"
HEAVY_RUN_MAX_HOLD=60 bash "$S" --wait 10 -- bash -c 'x=1; echo "[${x}] $$" > "$1"' x "$T/out-m" 2> "$T/e-m"; rc=$?
[ $rc -eq 0 ] && grep -qE '^\[1\] [0-9]+$' "$T/out-m" 2>/dev/null && ok "m: a real scope runs the job's argv as given ([1] <pid>)" || bad "m: rc $rc wrote [$(cat "$T/out-m" 2>/dev/null)] $(cat "$T/e-m")"

# k3. (finding 4) a TERM-ignoring escapee: TERM to the run ends it too, by KILL after the grace
rm -f "$T/in-k3"
HEAVY_RUN_MAX_HOLD=60 HEAVY_RUN_CAP_GRACE=2 bash "$S" --wait 10 -- bash -c 'setsid bash -c "trap \"\" TERM; echo \$\$ > \"\$0\"; while :; do sleep 1; done" "$1" < /dev/null > /dev/null 2>&1 & sleep 30' x "$T/in-k3" 2> "$T/e-k3" & hr=$!
waitfor "[ -s '$T/in-k3' ]"; in=$(rec "$T/in-k3"); sleep 0.3
kill -TERM "$hr" 2>/dev/null; wait "$hr"; rc=$?
[ -n "$in" ] && waitfor "gone '$in'" && grep -q 'signal: KILL to ' "$T/e-k3" && ok "k3: TERM to the run: a TERM-ignoring escapee gets KILL after the grace, said (rc $rc)" \
  || bad "k3: escapee [$in] alive=$(kill -0 "$in" 2>/dev/null && echo yes) $(cat "$T/e-k3")"

# n. (finding 3) the job's scope stays with its caller: run in a unit of this user manager (as this probe is, inside its
# throwaway unit), the scope is bound to that unit and sits in its slice; run from elsewhere, it is bound to nothing
selfcg=$(sed -n 's|^0::||p' /proc/self/cgroup); selfu=${selfcg##*/}
mine=no; [ "$(systemctl --user show -p ControlGroup --value -- "$selfu" 2>/dev/null)" = "$selfcg" ] && mine=yes
rm -f "$T/cg-n"
HEAVY_RUN_MAX_HOLD=60 bash "$S" --wait 10 -- bash -c 'sed -n "s|^0::||p" /proc/self/cgroup > "$1.tmp" && mv "$1.tmp" "$1"; sleep 3' x "$T/cg-n" 2> "$T/e-n" & hr=$!
waitfor "[ -s '$T/cg-n' ]"; jcg=$(cat "$T/cg-n" 2>/dev/null); ju=${jcg##*/}
bt=$(systemctl --user show -p BindsTo --value -- "$ju" 2>/dev/null); sl=$(systemctl --user show -p Slice --value -- "$ju" 2>/dev/null)
myslice=$(systemctl --user show -p Slice --value -- "$selfu" 2>/dev/null)
wait "$hr"
if [ "$mine" = yes ]; then
  [ "$bt" = "$selfu" ] && [ -n "$sl" ] && [ "$sl" = "$myslice" ] && ok "n: the job's scope ($ju) is bound to the caller's unit ($selfu) and in its slice ($sl)" \
    || bad "n: scope [$ju] BindsTo [$bt] Slice [$sl], caller [$selfu] in [$myslice]"
else
  [ -n "$ju" ] && [ -z "$bt" ] && ok "n: a caller outside this manager's units ($selfu): the job's scope ($ju) is bound to nothing" || bad "n: scope [$ju] BindsTo [$bt]"
fi

echo "heavy-run cap tree (real scopes): $pass passed, $fail failed"
[ $fail -eq 0 ]
