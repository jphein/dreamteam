#!/usr/bin/env bash
# scripts/heavy-run.sh PARALLEL CAP (2026-12-30: one lane host stood at load 25-30 on 8 cores, over its admission limit of 12, so its
# only small slot was held by a job that could not start; the largest share was one unit running four mutants at once). On a lane host the
# job sees HEAVY_RUN_PARALLEL=2, and the three names the mutant runners read (JOBS, MUTANT_JOBS, PERTURB_JOBS) set to it when they are
# unset, unreadable or above it; a lower number stays. Every class; on another host the job's environment is left as it was.
# PARALLEL_SCRIPT runs these cases against another copy of the script (tests/perturb-heavy-run-parallel.sh).
set -uo pipefail
R="$(cd "$(dirname "$0")/.." && pwd)"; S="${PARALLEL_SCRIPT:-$R/scripts/heavy-run.sh}"
pass=0; fail=0
ok()  { echo "PASS: $*"; pass=$((pass + 1)); }
bad() { echo "FAIL: $*"; fail=$((fail + 1)); }
T=$(mktemp -d "${XDG_RUNTIME_DIR:-$HOME/.cache}/test-heavy-par.XXXXXX") || { echo "FAIL: mktemp"; exit 1; }
trap '[ "$BASHPID" != "$$" ] || rm -rf -- "${T:?}"' EXIT
mkdir -p "$T/cwd" "$T/home/.cache" "$T/shim" && cd "$T/cwd" || { echo "FAIL: cd"; exit 1; }
printf '#!/bin/sh\nprintf "Type\\next4\\n"\n' > "$T/shim/df"; chmod +x "$T/shim/df"; export PATH="$T/shim:$PATH" HOME="$T/home"
ME=$(hostname -s 2>/dev/null || hostname); ME=${ME%%.*}
export HEAVY_RUN_LOCK="$T/lock" HEAVY_RUN_SMALL_LOCK="$T/small.lock" HEAVY_RUN_LONG_LOCK="$T/long.lock" HEAVY_RUN_JOBLOG="$T/jobs.log"
export HEAVY_RUN_MEM_FLOOR_MB=0 HEAVY_RUN_MIN_FREE_GB=0 HEAVY_RUN_CONFIG=/nonexistent/config.json HEAVY_RUN_MAX_LOAD=0 HEAVY_RUN_MAX_PAYLOAD=0
export HEAVY_RUN_SMALL_SLOTS=1   # one small slot whatever this host's overlay says (test-heavy-run-small-slots.sh covers more)
export HEAVY_RUN_HOSTS="$ME"
unset LANE LANE_TMP_BASE AGENT_MAIL_FROM ASK_WHO CLAUDECODE HEAVY_RUN_HOST_SLOTS HEAVY_RUN_MAX_HOLD HEAVY_RUN_LANE_CAP HEAVY_RUN_PARALLEL JOBS MUTANT_JOBS PERTURB_JOBS
# the last two names are put together in the job: written out, the perturb bar would take this print for a mutant run and refuse it
SEE='m=MUT p=PERT; set -- HEAVY_RUN_PARALLEL JOBS "${m}ANT_JOBS" "${p}URB_JOBS"; echo "${!1-unset} ${!2-unset} ${!3-unset} ${!4-unset}"'
# see LANE_HOSTS [VAR=val ...] [--class]: what the job reads
see() { local lanes=$1 cls=(); shift; [ "$#" = 0 ] || case "${!#}" in --*) cls=("${!#}"); set -- "${@:1:$#-1}" ;; esac
  got=$(env HEAVY_RUN_LANE_HOSTS="$lanes" "$@" bash "$S" --wait 5 --who lane1 "${cls[@]}" -- bash -c "$SEE" 2> "$T/err"); rc=$?; }
is() { [ "$rc" = 0 ] && [ "$got" = "$2" ] && ok "$1" || bad "$1: rc $rc, got [$got], want [$2] $(tail -n 2 "$T/err" | tr '\n' '|')"; }

see "$ME";                                    is "a lane host, nothing set: every name is 2" "2 2 2 2"
see "$ME" --small;                            is "...in the small class" "2 2 2 2"
see "$ME" --long;                             is "...in the long class" "2 2 2 2"
see "$ME" JOBS=6 MUTANT_JOBS=3 PERTURB_JOBS=10; is "a higher number comes down to 2" "2 2 2 2"
see "$ME" JOBS=1 MUTANT_JOBS=2 PERTURB_JOBS=1;  is "a lower one stays" "2 1 2 1"
see "$ME" JOBS=0 MUTANT_JOBS=x PERTURB_JOBS=;   is "0 (xargs: no limit), a word and an empty value become 2" "2 2 2 2"
see "$ME" JOBS=-4 MUTANT_JOBS=1.5 PERTURB_JOBS=99999999999999999999; is "a sign, a fraction and a huge number become 2" "2 2 2 2"
see "$ME" JOBS=08 MUTANT_JOBS=01;             is "a leading zero is not a number we pass on" "2 2 2 2"
see "$ME" HEAVY_RUN_PARALLEL=1 JOBS=2;        is "HEAVY_RUN_PARALLEL=1 lowers the cap" "1 1 1 1"
see "some-other-host";                        is "not a lane host: nothing is set" "unset unset unset unset"
see "some-other-host" JOBS=6 HEAVY_RUN_PARALLEL=1; is "...and what the caller set stays" "1 6 unset unset"
for v in 0 3 8 -1 x "" 1.5; do
  see "$ME" HEAVY_RUN_PARALLEL="$v"
  [ "$rc" = 22 ] && [ -z "$got" ] && grep -q 'HEAVY_RUN_PARALLEL must be 1 or 2' "$T/err" && ok "HEAVY_RUN_PARALLEL='$v' on a lane host is 22: it only goes down" || bad "HEAVY_RUN_PARALLEL='$v': rc $rc [$got]"
done
# a real runner's own line (perturb-*.sh: JOBS=${JOBS:-4}, then one wait per JOBS jobs): never more than two at once
cat > "$T/runner.sh" <<'RUN'
JOBS=${JOBS:-4}; k=0; D=$1
one() { : > "$D/on.$1"; ls "$D" | grep -c '^on\.' > "$D/peak.$1"; sleep 0.3; rm -f "$D/on.$1"; }
for i in 1 2 3 4 5 6; do k=$((k + 1)); one "$i" & [ $((k % JOBS)) = 0 ] && wait; done; wait
RUN
peak() { mkdir -p "$T/$1"; HEAVY_RUN_LANE_HOSTS=$2 bash "$S" --wait 5 --who lane1 -- bash "$T/runner.sh" "$T/$1" 2>/dev/null; sort -n "$T/$1"/peak.* | tail -n 1; }
p=$(peak a "$ME");             [ "$p" = 2 ] && ok "a runner that starts four at once runs two on a lane host" || bad "runner peak on a lane host: $p"
p=$(peak b "some-other-host"); [ "$p" -gt 2 ] && ok "control: the same runner elsewhere runs more than two" || bad "control peak: $p"

echo "test-heavy-run-parallel: $pass passed, $fail failed"
[ "$fail" = 0 ]
