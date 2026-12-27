#!/usr/bin/env bash
# heavy-run.sh: a cap ends the job's whole tree through the job's own systemd scope (THE JOB'S SCOPE in its header;
# friction 2026-12-25 21:17; the rule: exact membership, never a process group, session or pattern). This suite runs
# under tests/run.sh and so reaches NO real user manager (Flow row 4fc22976): the scope program and systemctl are
# stubs (tests/lib/heavy-run-scope-stub.sh, and seams for a cgroup's list). It checks how heavy-run asks for the
# scope, what it sends to it at a cap and on a signal, the fail-closed refusal (75) where no scope can be made, the
# in-unit marker, and that a job ending under its cap is left alone. What only a real scope can show (the nested
# timeout, setsid child and orphan ended, a sibling outside spared, KILL after the grace, the --detach unit, the
# trap, a nested run bound) is tests/probe-heavy-run-cap-tree.sh, by hand inside a throwaway unit.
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
. "$R/tests/lib/heavy-run-scope-stub.sh" && hr_scope_stub "$T" || { echo "FAIL: scope stub"; exit 1; }
C="$T/scope-stub/calls"
printf '#!/bin/sh\nexit 1\n' > "$T/bin/noscope"; chmod +x "$T/bin/noscope"   # a systemd-run that can make no scope


# s. how the scope is asked for: a capped heavy run calls the scope program with --user --scope, a unit of its own
# (heavy-run-job-<who>-...scope) and the job after `--`, and the job runs; an uncapped run makes no scope
rm -f "$C"
HEAVY_RUN_MAX_HOLD=30 bash "$S" --who t-s --wait 10 -- touch "$T/ran-s" 2> "$T/e-s"; rc=$?
[ $rc -eq 0 ] && [ -e "$T/ran-s" ] && grep -qE '^scope --user --scope --collect --quiet (--[a-z-]+(=[^ ]+)? )*--unit=heavy-run-job-t-s-[0-9]+-[0-9]+\.scope -- .*touch '"$T/ran-s"'$' "$C" \
  && ok "s: a capped run asks for its own user scope (heavy-run-job-<who>-...) and the job runs in it (0)" || bad "s: rc $rc calls: $(cat "$C" 2>/dev/null) $(cat "$T/e-s")"
grep -q '^scope .* -- true$' "$C" && ok "s: the scope probe (-- true) runs first" || bad "s: no probe call: $(cat "$C" 2>/dev/null)"
rm -f "$C"
HEAVY_RUN_MAX_HOLD=0 bash "$S" --wait 10 -- true 2>/dev/null
[ ! -s "$C" ] && ok "s: an uncapped run (HEAVY_RUN_MAX_HOLD=0) makes no scope" || bad "s: uncapped scope calls: $(cat "$C")"

# t. a run that is sent TERM passes it to its scope by name (the stub records it)
rm -f "$C"
HEAVY_RUN_MAX_HOLD=60 bash "$S" --who t-t --wait 10 -- sleep 30 2> "$T/e-t" & hr=$!
waitfor "grep -q -- '--unit=heavy-run-job-t-t-' '$C' 2>/dev/null"; sleep 0.3
kill -TERM "$hr" 2>/dev/null; wait "$hr"
u=$(sed -n 's/.*--unit=\(heavy-run-job-t-t-[^ ]*\.scope\) .*/\1/p' "$C" | sed -n 1p)
[ -n "$u" ] && grep -qx "ctl --user kill --signal=TERM -- $u" "$C" && ok "t: TERM to the run is sent to its own scope ($u)" || bad "t: no TERM to the scope: $(cat "$C" 2>/dev/null)"

# c0. the default grace is 30 s (timeout's own -k 30): read from the script
gg=$(sed -n 's/.*HEAVY_RUN_CAP_GRACE:-\([0-9]*\)}.*/\1/p' "$S" | sed -n 1p)
[ "$gg" = 30 ] && ok "c: the default grace is 30 s (timeout's own -k 30)" || bad "c: default grace [$gg]"


# d. one still in the scope after KILL is named as outside any slot (seams: a systemctl that names a fake cgroup and
# signals nothing, HEAVY_RUN_CGROUP_ROOT holding that cgroup's list: a pid above pid_max never goes)
mkdir -p "$T/cg/fake"; echo 4194999 > "$T/cg/fake/cgroup.procs"
printf '#!/bin/sh\nprintf "%%s\\n" "$*" >> "$0.calls"\n[ "$2" = show ] && echo /fake\nexit 0\n' > "$T/bin/fakectl"; chmod +x "$T/bin/fakectl"
HEAVY_RUN_SYSTEMCTL="$T/bin/fakectl" HEAVY_RUN_CGROUP_ROOT="$T/cg" HEAVY_RUN_MAX_HOLD=1 HEAVY_RUN_CAP_GRACE=1 \
  bash "$S" --wait 10 -- sleep 30 2> "$T/e-d"; rc=$?
[ $rc -eq 124 ] && grep -q 'hold cap: still running after KILL, outside any slot: pid=4194999 ' "$T/e-d" \
  && ok "d: a process still in the scope after KILL is named as outside any slot" || bad "d: rc $rc $(cat "$T/e-d")"

grep -q 'kill --signal=TERM -- heavy-run-job-' "$T/bin/fakectl.calls" && grep -q 'kill --signal=KILL -- heavy-run-job-' "$T/bin/fakectl.calls" \
  && [ "$(grep -n 'signal=TERM' "$T/bin/fakectl.calls" | cut -d: -f1 | sed -n 1p)" -lt "$(grep -n 'signal=KILL' "$T/bin/fakectl.calls" | cut -d: -f1 | sed -n 1p)" ] \
  && ok "d: at the cap the scope gets TERM, then KILL" || bad "d: stop sequence: $(cat "$T/bin/fakectl.calls" 2>/dev/null)"
grep -q 'hold cap: .*outlived.*pid=4194999 ' "$T/e-d" && ok "d: what is left in the scope at the cap is named" || bad "d: not named: $(cat "$T/e-d")"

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

# ---- review round 1 (DO-NOT-MERGE) ----
# fakectl2: a systemctl that answers `show … -- UNIT` from $FCD/UNIT when that file exists (KEY=VALUE lines), names
# the cgroup /fake for any other --value query, and records every call; FAILSHOW=1: every show fails (exit 1)
printf '#!/bin/sh\nprintf "%%s\\n" "$*" >> "$0.calls"\n[ "$2" = show ] || exit 0\n[ -z "$FAILSHOW" ] || exit 1\neval "u=\\${$#}"\nif [ -n "$FCD" ] && [ -f "$FCD/$u" ]; then cat "$FCD/$u"; exit 0; fi\ncase "$*" in *--value*) echo /fake ;; esac\nexit 0\n' > "$T/bin/fakectl2"
chmod +x "$T/bin/fakectl2"
fc() { rm -f "$T/bin/fakectl2.calls"; }

# x. (finding 1, blocker) the job's argv reaches it as given: systemd 258+ rewrites a scope's command line ($$, ${x},
# $VAR) unless --expand-environment=no; the stand-in does the same, so a launch without the flag goes red here
rm -f "$C" "$T/out-x"
HEAVY_RUN_MAX_HOLD=30 bash "$S" --who t-x --wait 10 -- bash -c 'x=1; echo "[${x}] $$" > "$1"' x "$T/out-x" 2> "$T/e-x"; rc=$?
[ $rc -eq 0 ] && grep -qE '^\[1\] [0-9]+$' "$T/out-x" 2>/dev/null && ok "x: the job's argv is not rewritten (\${x} and \$\$ as given)" || bad "x: rc $rc out [$(cat "$T/out-x" 2>/dev/null)] $(cat "$T/e-x")"
[ "$(grep -c '^scope .*--expand-environment=no.* -- ' "$C")" = 2 ] && ok "x: the probe and the launch both pass --expand-environment=no" || bad "x: calls: $(cat "$C")"

# d2. (finding 2) a scope whose list cannot be read is still stopped: TERM, then KILL after the grace, and said
fc; FAILSHOW=1 HEAVY_RUN_SYSTEMCTL="$T/bin/fakectl2" HEAVY_RUN_MAX_HOLD=1 HEAVY_RUN_CAP_GRACE=1 bash "$S" --wait 10 -- sleep 30 2> "$T/e-d2"; rc=$?
grep -q 'kill --signal=TERM -- heavy-run-job-' "$T/bin/fakectl2.calls" 2>/dev/null && grep -q 'kill --signal=KILL -- heavy-run-job-' "$T/bin/fakectl2.calls" \
  && grep -q 'hold cap: cannot read what is left in its scope' "$T/e-d2" \
  && ok "d2: an unreadable scope list still gets TERM then KILL, and the run says it could not read it" || bad "d2: rc $rc calls [$(tr '\n' ';' < "$T/bin/fakectl2.calls" 2>/dev/null)] $(cat "$T/e-d2")"
# d3. (finding 2) a process the job moved into a child cgroup of its scope is seen and named
mkdir -p "$T/cg3/fake/sub"; : > "$T/cg3/fake/cgroup.procs"; echo 4194998 > "$T/cg3/fake/sub/cgroup.procs"
fc; HEAVY_RUN_SYSTEMCTL="$T/bin/fakectl2" HEAVY_RUN_CGROUP_ROOT="$T/cg3" HEAVY_RUN_MAX_HOLD=1 HEAVY_RUN_CAP_GRACE=1 bash "$S" --wait 10 -- sleep 30 2> "$T/e-d3"; rc=$?
grep -q 'hold cap: .*outlived.*pid=4194998' "$T/e-d3" && ok "d3: a process in a child cgroup of the scope is named" || bad "d3: rc $rc $(cat "$T/e-d3")"
# dn. (low) a name is the process's command name, never its arguments (they may hold anything)
bash -c 'sleep 300; :' x sk-FAKE-secret-arg & sp=$!; PIDS+=("$sp"); mkdir -p "$T/cgn/fake"; echo "$sp" > "$T/cgn/fake/cgroup.procs"
waitfor "tr '\0' ' ' < /proc/$sp/cmdline 2>/dev/null | grep -q sk-FAKE"   # the control: the argument IS in its command line
fc; HEAVY_RUN_SYSTEMCTL="$T/bin/fakectl2" HEAVY_RUN_CGROUP_ROOT="$T/cgn" HEAVY_RUN_MAX_HOLD=1 HEAVY_RUN_CAP_GRACE=1 bash "$S" --wait 10 -- sleep 30 2> "$T/e-dn"
argseen=$(tr '\0' ' ' < "/proc/$sp/cmdline" 2>/dev/null | grep -c sk-FAKE); kill -KILL "$sp" 2>/dev/null
if [ "$argseen" != 1 ]; then bad "dn: control: the argument is not in the process's command line (instrument blind)"
elif grep -q "outlived.*pid=$sp bash" "$T/e-dn" && ! grep -q 'sk-FAKE' "$T/e-dn"; then ok "dn: named by command name (bash), its arguments never printed"
else bad "dn: $(cat "$T/e-dn")"; fi

# ds. a small job at its cap: the same stop, said as the small cap (two mutants were caught only by the probe)
fc; HEAVY_RUN_SYSTEMCTL="$T/bin/fakectl2" HEAVY_RUN_CGROUP_ROOT="$T/cg" HEAVY_RUN_SMALL_CAP=1 HEAVY_RUN_CAP_GRACE=1 bash "$S" --small --wait 10 -- sleep 30 2> "$T/e-ds"; rc=$?
[ $rc -eq 76 ] && grep -q -- '--small cap: KILL to 1 still running' "$T/e-ds" && grep -q -- '--small cap: still running after KILL, outside any slot: pid=4194999' "$T/e-ds" \
  && grep -q 'kill --signal=KILL -- heavy-run-job-' "$T/bin/fakectl2.calls" && ok "ds: a small job at its cap: TERM, KILL, named as the small cap (76)" || bad "ds: rc $rc $(cat "$T/e-ds")"
# dk. the KILL is said (a mutant was caught only by the probe)
grep -q 'hold cap: KILL to 1 still running 1s after TERM' "$T/e-d" && ok "dk: the KILL is said, with its count and grace" || bad "dk: $(cat "$T/e-d")"
# e2. a capped job that ends under its cap, with a process left in its scope: nothing is stopped
fc; HEAVY_RUN_SYSTEMCTL="$T/bin/fakectl2" HEAVY_RUN_CGROUP_ROOT="$T/cg" HEAVY_RUN_MAX_HOLD=30 HEAVY_RUN_CAP_GRACE=1 bash "$S" --wait 10 -- true 2> "$T/e-e2"; rc=$?
[ $rc -eq 0 ] && ! grep -q 'kill --signal' "$T/bin/fakectl2.calls" 2>/dev/null && ! grep -q 'cap:' "$T/e-e2" \
  && ok "e2: a job that ended under its cap: its scope is not signalled" || bad "e2: rc $rc calls [$(tr '\n' ';' < "$T/bin/fakectl2.calls" 2>/dev/null)]"

# k2. (finding 4) a run sent TERM ends its scope as a cap does: TERM, KILL after the grace, what is left named
fc; HEAVY_RUN_SYSTEMCTL="$T/bin/fakectl2" HEAVY_RUN_CGROUP_ROOT="$T/cg" HEAVY_RUN_MAX_HOLD=60 HEAVY_RUN_CAP_GRACE=1 bash "$S" --who t-k2 --wait 10 -- sleep 30 2> "$T/e-k2" & hr=$!
waitfor "grep -q 'show -p ControlGroup --value -- heavy-run-job-t-k2' '$T/bin/fakectl2.calls' 2>/dev/null || grep -q -- '--unit=heavy-run-job-t-k2' '$C' 2>/dev/null"; sleep 0.5
kill -TERM "$hr" 2>/dev/null; wait "$hr"
grep -q 'kill --signal=KILL -- heavy-run-job-t-k2-' "$T/bin/fakectl2.calls" 2>/dev/null && grep -q 'signal: KILL to 1 still running' "$T/e-k2" \
  && ok "k2: TERM to the run: its scope gets TERM, then KILL after the grace, and what is left is named" || bad "k2: calls [$(tr '\n' ';' < "$T/bin/fakectl2.calls" 2>/dev/null)] $(cat "$T/e-k2")"

# r. (finding 3) the job's scope stays with its caller: when the caller runs in a unit of this user manager (its
# cgroup is that unit's), the scope is bound to it (BindsTo, After), joins its slice (--slice-inherit), and carries its
# memory caps; a caller in a unit that is not this manager's (another cgroup) gets none of that
mkdir -p "$T/fcd"; selfcg=/user.slice/user-1000.slice/user@1000.service/app.slice/lane-x.scope
echo "0::$selfcg" > "$T/selfcg"
printf 'ControlGroup=%s\nMemoryHigh=21474836480\nMemoryMax=infinity\n' "$selfcg" > "$T/fcd/lane-x.scope"
rm -f "$C"; fc; FCD="$T/fcd" HEAVY_RUN_SYSTEMCTL="$T/bin/fakectl2" HEAVY_RUN_SELF_CGROUP="$T/selfcg" HEAVY_RUN_MAX_HOLD=30 bash "$S" --who t-r --wait 10 -- true 2> "$T/e-r"; rc=$?
l=$(grep -- '--unit=heavy-run-job-t-r-' "$C")
[ $rc -eq 0 ] && [[ "$l" == *" --slice-inherit "* ]] && [[ "$l" == *" --property=BindsTo=lane-x.scope "* ]] && [[ "$l" == *" --property=After=lane-x.scope "* ]] \
  && [[ "$l" == *" --property=MemoryHigh=21474836480 "* ]] && [[ "$l" != *MemoryMax* ]] \
  && ok "r: the caller's own unit: bound, its slice, its finite memory caps (MemoryHigh; MemoryMax infinity left out)" || bad "r: rc $rc launch [$l] $(cat "$T/e-r")"
printf 'ControlGroup=/some/other.scope\nMemoryHigh=1\nMemoryMax=2\n' > "$T/fcd/lane-x.scope"
rm -f "$C"; FCD="$T/fcd" HEAVY_RUN_SYSTEMCTL="$T/bin/fakectl2" HEAVY_RUN_SELF_CGROUP="$T/selfcg" HEAVY_RUN_MAX_HOLD=30 bash "$S" --who t-r2 --wait 10 -- true 2> "$T/e-r2"; rc=$?
l=$(grep -- '--unit=heavy-run-job-t-r2-' "$C")
[ $rc -eq 0 ] && [ -n "$l" ] && [[ "$l" != *BindsTo* ]] && [[ "$l" != *slice-inherit* ]] && [[ "$l" != *Memory* ]] \
  && ok "r: a unit name this manager holds for another cgroup: no bind, no slice, no caps" || bad "r2: rc $rc launch [$l]"
echo "0::/user.slice/user-1000.slice/user@1000.service/app.slice/heavy-run-job-outer-1-2.scope" > "$T/selfcg"
printf 'ControlGroup=/user.slice/user-1000.slice/user@1000.service/app.slice/heavy-run-job-outer-1-2.scope\nMemoryHigh=infinity\nMemoryMax=infinity\n' > "$T/fcd/heavy-run-job-outer-1-2.scope"
rm -f "$C"; FCD="$T/fcd" HEAVY_RUN_SYSTEMCTL="$T/bin/fakectl2" HEAVY_RUN_SELF_CGROUP="$T/selfcg" HEAVY_RUN_MAX_HOLD=30 bash "$S" --who t-r3 --wait 10 -- true 2> /dev/null
grep -- '--unit=heavy-run-job-t-r3-' "$C" | grep -q -- '--property=BindsTo=heavy-run-job-outer-1-2.scope' \
  && ok "r: a run nested in another run's job scope is bound to it" || bad "r3: $(cat "$C")"

# b. (finding 5) a caller with no XDG_RUNTIME_DIR (cron, a system unit, env -i) still reaches its user manager when
# /run/user/<uid> exists (HEAVY_RUN_RUNTIME_ROOT is the seam), and the job does not get the variable from it
mkdir -p -m 700 "$T/run/$(id -u)"; rm -f "$T/scope-stub/xrd"
env -u XDG_RUNTIME_DIR -u DBUS_SESSION_BUS_ADDRESS HEAVY_RUN_RUNTIME_ROOT="$T/run" HEAVY_RUN_MAX_HOLD=30 \
  bash "$S" --wait 10 -- bash -c 'printf %s "${XDG_RUNTIME_DIR-unset}" > "$1"' x "$T/xrd-job" 2> "$T/e-b"; rc=$?
[ $rc -eq 0 ] && [ "$(sort -u "$T/scope-stub/xrd" 2>/dev/null)" = "$T/run/$(id -u)" ] && [ "$(cat "$T/xrd-job" 2>/dev/null)" = unset ] \
  && ok "b: no XDG_RUNTIME_DIR: the scope program gets /run/user/<uid>, the job does not" || bad "b: rc $rc xrd [$(tr '\n' ' ' < "$T/scope-stub/xrd" 2>/dev/null)] job [$(cat "$T/xrd-job" 2>/dev/null)] $(cat "$T/e-b")"
# h2. (finding 5) the refusal names the probe's own error
printf '#!/bin/sh\necho "Failed to connect to user scope bus via local transport: No medium found" >&2\nexit 1\n' > "$T/bin/noscope2"; chmod +x "$T/bin/noscope2"
HEAVY_RUN_SCOPE_RUN="$T/bin/noscope2" HEAVY_RUN_MAX_HOLD=5 bash "$S" --wait 10 -- true 2> "$T/e-h2"; rc=$?
[ $rc -eq 75 ] && grep -q 'none can be made here.*Failed to connect to user scope bus' "$T/e-h2" && ok "h2: the refusal (75) says why: the probe's own error" || bad "h2: rc $rc $(cat "$T/e-h2")"

# dm. --detach marks its unit for the run inside it (a mutant was caught only by the probe): the unit program is a stub
printf '#!/bin/sh\nprintf "%%s\\n" "$*" > "$0.args"\nexit 0\n' > "$T/bin/fakesrun"; chmod +x "$T/bin/fakesrun"
HEAVY_RUN_SYSTEMD_RUN="$T/bin/fakesrun" bash "$S" --who t-dm --wait 10 --detach "$T/dm.log" -- true 2> /dev/null
grep -qE -- '-E HEAVY_RUN_IN_UNIT=heavy-run-t-dm-[0-9]+-[0-9]+\.service ' "$T/bin/fakesrun.args" 2>/dev/null \
  && ok "dm: --detach passes its unit's name as the in-unit marker" || bad "dm: args [$(cat "$T/bin/fakesrun.args" 2>/dev/null)]"

echo "heavy-run cap tree (stubs): $pass passed, $fail failed"
[ $fail -eq 0 ]
