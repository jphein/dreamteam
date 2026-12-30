#!/usr/bin/env bash
# heavy-run.sh: the default hold cap of a full run (Flow 767715af). A heavy job whose CMD, or the job script CMD runs,
# names tests/run.sh is held 7200 s by default, not 3600; a HEAVY_RUN_MAX_HOLD that is set is kept. What is checked is
# the limit actually wired: a `timeout` shim records every call.
set -u
R="$(cd "$(dirname "$0")/.." && pwd)"; S="$R/scripts/heavy-run.sh"
pass=0; fail=0
ok()  { echo "PASS: $*"; pass=$((pass + 1)); }
bad() { echo "FAIL: $*"; fail=$((fail + 1)); }
T=$(mktemp -d "${XDG_RUNTIME_DIR:-$HOME/.cache}/test-heavy-hold.XXXXXX") || { echo "FAIL: mktemp"; exit 1; }
trap '[ "$BASHPID" != "$$" ] || rm -rf -- "$T"' EXIT
mkdir -p "$T/cwd/tests" "$T/cwd/mytests" "$T/home/.cache" "$T/shim" && cd -- "$T/cwd" || { echo "FAIL: cd"; exit 1; }
export HOME="$T/home" HEAVY_RUN_LOCK="$T/lock" HEAVY_RUN_SMALL_LOCK="$T/small" HEAVY_RUN_POLL=1 HEAVY_RUN_QPOLL=1
unset LANE LANE_TMP_BASE LANE_TMP_ALLOW_TMPFS AGENT_MAIL_FROM ASK_WHO CLAUDECODE HEAVY_RUN_SLOTS HEAVY_RUN_HOST_SLOTS HEAVY_RUN_MAX_HOLD HEAVY_RUN_LANE_CAP HEAVY_RUN_MEMINFO HEAVY_RUN_ADMIT_SETTLE HEAVY_RUN_ADMIT_POLL
export HEAVY_RUN_MEM_FLOOR_MB=0 HEAVY_RUN_MIN_FREE_GB=0 HEAVY_RUN_CONFIG=/nonexistent/config.json HEAVY_RUN_HOSTS="gate-a"
export HEAVY_RUN_QPOLL_MIN=1 HEAVY_RUN_MAX_LOAD=0 HEAVY_RUN_MAX_PAYLOAD=0   # the admission cap is test-heavy-run-admit.sh's; here the host's load and units never decide (#681)
RT=$(command -v timeout)
printf '#!/bin/sh\nprintf "%%s\\n" "$*" >> "%s/timeout.log"\nexec %s "$@"\n' "$T" "$RT" > "$T/shim/timeout"
printf '#!/bin/sh\nprintf "Type\\next4\\n"\n' > "$T/shim/df"
chmod +x "$T/shim/timeout" "$T/shim/df"; export PATH="$T/shim:$PATH"
printf '#!/usr/bin/env bash\nexit 0\n' > tests/run.sh; chmod +x tests/run.sh
cp tests/run.sh mytests/run.sh
printf '#!/usr/bin/env bash\n(cd . && timeout 60 bash tests/run.sh > out 2>&1)\n' > "$T/job.sh"
printf '#!/usr/bin/env bash\n# the gate runs tests/run.sh\ntrue\n' > "$T/comment.sh"

# $1: the hold wanted (none = no hold wrapper at all); $2: what the case is; then heavy-run's CMD
holds() {
  local want=$1 what=$2 got rc; shift 2
  : > "$T/timeout.log"
  bash "$S" --wait 10 -- "$@" > /dev/null 2> "$T/err"; rc=$?
  got=$(sed -n 's/^-k 30 \([0-9]*\) .*/\1/p' "$T/timeout.log" | head -n 1)
  [ "$rc" = 0 ] && [ "${got:-none}" = "$want" ] && ok "$what: $want" || bad "$what: want $want, got ${got:-none}, rc $rc $(cut -c1-200 "$T/err")"
}

holds 7200 "bash tests/run.sh" bash tests/run.sh
holds 7200 "tests/run.sh run directly" ./tests/run.sh
holds 7200 "the absolute path" bash "$T/cwd/tests/run.sh"
holds 7200 "a job script that runs it" bash "$T/job.sh"
holds 7200 "a job script behind env and nice" env X=1 nice -n 1 bash "$T/job.sh"
holds 7200 "inline shell code that runs it" bash -c 'bash tests/run.sh'
holds 3600 "another command" true
holds 3600 "a job script that names it only in a comment" bash "$T/comment.sh"
holds 3600 "mytests/run.sh" bash mytests/run.sh
holds 3600 "tests/run.sh.bak as a word" true tests/run.sh.bak
HEAVY_RUN_MAX_HOLD=100 holds 100 "a set hold wins over a full run" bash tests/run.sh
HEAVY_RUN_MAX_HOLD=9000 holds 9000 "a set hold above 7200 is kept" bash "$T/job.sh"
HEAVY_RUN_MAX_HOLD=3600 holds 3600 "a set 3600 is kept for a full run" bash tests/run.sh
HEAVY_RUN_MAX_HOLD=0 holds none "a set 0 lifts the cap" bash tests/run.sh
# #681: a HEAVY_RUN_MAX_HOLD that is not whole seconds is refused (22, said, CMD not run), like every other knob;
# before #681 it fell back to a default unsaid
refused() {
  local what=$1 rc; shift
  : > "$T/timeout.log"
  bash "$S" --wait 10 -- "$@" > /dev/null 2> "$T/err"; rc=$?
  [ "$rc" = 22 ] && grep -q 'HEAVY_RUN_MAX_HOLD must be whole seconds' "$T/err" && [ ! -s "$T/timeout.log" ] \
    && ok "$what: refused (22)" || bad "$what: want rc 22 and no run, got rc $rc $(cut -c1-200 "$T/err")"
}
HEAVY_RUN_MAX_HOLD=x refused "an unreadable value for a full run" bash tests/run.sh
HEAVY_RUN_MAX_HOLD=x refused "an unreadable value for a plain job" true
HEAVY_RUN_MAX_HOLD='' holds 7200 "an empty value is unset" bash tests/run.sh

: > "$T/timeout.log"
bash "$S" --small --wait 10 -- bash tests/run.sh > /dev/null 2>&1; rc=$?
[ "$rc" = 0 ] && ! grep -qE '^-k 30 (3600|7200) ' "$T/timeout.log" && ok "a --small run takes no heavy hold" || bad "small: rc $rc $(tr '\n' '|' < "$T/timeout.log" | cut -c1-200)"

# HOLD CEILING (Flow 70ed62bb, from 47e8dd32: a gpu1 job set HEAVY_RUN_MAX_HOLD=6000 and held a gate host 90 min). On a
# gate host (this host's short name in HEAVY_RUN_HOSTS) a hold above the host's ceiling, or 0 (no cap), is clamped to the
# ceiling and said; the ceiling is the host overlay's .heavyRun.maxHoldCeil (1-999999), else 7200. The job record
# carries hold= and hold_src=. A host that is not a gate host keeps a set hold, as above.
ME=$(hostname -s 2>/dev/null || hostname); ME=${ME,,}; ME=${ME%%.*}
said() { grep -q "hold ceiling: .*$1" "$T/err" && ok "$2: said" || bad "$2: no hold-ceiling line naming '$1': $(cut -c1-200 "$T/err")"; }
quiet() { ! grep -q 'hold ceiling' "$T/err" && ok "$1: nothing said" || bad "$1: said a hold-ceiling line: $(cut -c1-200 "$T/err")"; }
HEAVY_RUN_HOSTS="gate-a $ME" HEAVY_RUN_MAX_HOLD=9000 holds 7200 "gate host: a set 9000 is held to the 7200 ceiling" bash "$T/job.sh"
said '7200' "gate host 9000"
HEAVY_RUN_HOSTS="gate-a $ME" HEAVY_RUN_MAX_HOLD=0 holds 7200 "gate host: a set 0 (no cap) is held to the 7200 ceiling" true
said '0 (no cap)' "gate host 0"
HEAVY_RUN_HOSTS="gate-a $ME" HEAVY_RUN_MAX_HOLD=7200 holds 7200 "gate host: a set hold at the ceiling is kept" true
quiet "gate host 7200"
HEAVY_RUN_HOSTS="gate-a $ME" HEAVY_RUN_MAX_HOLD=6000 holds 6000 "gate host: a set hold under the ceiling is kept" true
quiet "gate host 6000"
HEAVY_RUN_HOSTS="gate-a $ME" holds 7200 "gate host: a full run's default 7200 is kept" bash tests/run.sh
quiet "gate host default"
HEAVY_RUN_HOSTS="gate-a" HEAVY_RUN_MAX_HOLD=0 holds none "not a gate host: a set 0 still lifts the cap" true
quiet "not a gate host 0"
printf '{"heavyRun": {"maxHoldCeil": 4000}}\n' > "$T/ceil.json"
HEAVY_RUN_CONFIG="$T/ceil.json" HEAVY_RUN_HOSTS="$ME" HEAVY_RUN_MAX_HOLD=6000 holds 4000 "gate host, overlay ceiling 4000: a set 6000 is held to 4000" true
said '4000' "overlay 4000"
HEAVY_RUN_CONFIG="$T/ceil.json" HEAVY_RUN_HOSTS="$ME" holds 4000 "gate host, overlay ceiling 4000: a full run's default 7200 is held to 4000" bash tests/run.sh
HEAVY_RUN_CONFIG="$T/ceil.json" HEAVY_RUN_HOSTS="$ME" holds 3600 "gate host, overlay ceiling 4000: the plain default 3600 is kept" true
for c in '"x"' 0 -5 1000000 '7.5'; do
  printf '{"heavyRun": {"maxHoldCeil": %s}}\n' "$c" > "$T/ceil.json"
  HEAVY_RUN_CONFIG="$T/ceil.json" HEAVY_RUN_HOSTS="$ME" HEAVY_RUN_MAX_HOLD=9000 holds 7200 "gate host, an overlay ceiling of $c is not read: 7200" true
done
# the job record says the hold and where it came from
rec() { tail -n 1 "$HOME/.local/state/heavy-run/jobs.log" 2>/dev/null; }
recis() { local r; r=$(rec); case " $r " in *" hold=$1 hold_src=$2 "*) ok "job record: hold=$1 hold_src=$2 ($3)" ;; *) bad "job record for $3: want hold=$1 hold_src=$2, got: $(printf '%s' "$r" | cut -c1-200)" ;; esac; }
HEAVY_RUN_HOSTS="$ME" HEAVY_RUN_MAX_HOLD=9000 holds 7200 "record case: ceiling" true; recis 7200 ceil "a clamped hold"
HEAVY_RUN_HOSTS="$ME" HEAVY_RUN_MAX_HOLD=100 holds 100 "record case: set" true; recis 100 env "a set hold"
holds 3600 "record case: default" true; recis 3600 default "the plain default"
holds 7200 "record case: full run" bash tests/run.sh; recis 7200 fullrun "a full run's default"
HEAVY_RUN_MAX_HOLD=0 holds none "record case: no cap" true; recis 0 env "a set 0 off a gate host"
bash "$S" --small --wait 10 -- true > /dev/null 2>&1; recis 0 none "a --small run"
# the ceiling really stops the job (a stand-in sleep): ceiling 1, a set 0, CMD sleeps 20
printf '{"heavyRun": {"maxHoldCeil": 1}}\n' > "$T/ceil.json"
t0=$SECONDS
HEAVY_RUN_CONFIG="$T/ceil.json" HEAVY_RUN_HOSTS="$ME" HEAVY_RUN_MAX_HOLD=0 bash "$S" --wait 10 -- sleep 20 > /dev/null 2> "$T/err"; rc=$?
el=$((SECONDS - t0))
[ "$rc" = 124 ] && [ "$el" -lt 15 ] && grep -q 'stopped at the hold cap (1s' "$T/err" \
  && ok "the 1 s ceiling stops a 20 s sleep that set no cap (rc 124 in ${el}s)" || bad "ceiling 1: want rc 124 under 15 s, got rc $rc in ${el}s $(cut -c1-200 "$T/err")"

echo "heavy-run-hold: $pass passed, $fail failed"
[ "$fail" -eq 0 ]
