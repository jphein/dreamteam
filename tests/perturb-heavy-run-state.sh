#!/usr/bin/env bash
# One mutant per rule of THE UNIT SAYS ITS STATE and SUPERSEDED in scripts/heavy-run.sh, against
# tests/test-heavy-run-state.sh. By hand, not under run.sh. Every mutant gets its own fresh copy of scripts/ and the suite, so
# the tree is never changed and JOBS of them (default 3) run side by side; only the half of the suite that holds the intended
# check runs. RED counts only when that check fails (an ERE over the "FAIL: " lines). A mutant must apply exactly once.
# ONLY=<regex> runs a few; MUTANT_TIMEOUT (default 240 s) bounds each; MUTANT_LOGS=<dir> keeps the output.
set -uo pipefail
export PYTHONDONTWRITEBYTECODE=1
R="$(cd "$(dirname "$0")/.." && pwd)"; S="$R/scripts/heavy-run.sh"
PT=$(mktemp -d "${XDG_RUNTIME_DIR:-$HOME/.cache}/perturb-hr-state.XXXXXX") || exit 1
trap 'wait; rm -rf -- "$PT"' EXIT
LOGS=${MUTANT_LOGS:-${XDG_STATE_HOME:-$HOME/.local/state}/dreamteam/perturb-heavy-run-state/$(date +%Y%m%d-%H%M%S)}
mkdir -p -- "$LOGS" || exit 1; echo "logs: $LOGS"
TMO=${MUTANT_TIMEOUT:-240}; n=0
fresh() { mkdir -p "$1/tests" "$1/x" && cp -r -- "$R/scripts" "$1/scripts" && cp -- "$R/tests/test-heavy-run-state.sh" "$1/tests/"; }
fresh "$PT/c" || exit 1
XDG_RUNTIME_DIR="$PT/c/x" timeout -k 5 "$TMO" env -u CLAUDECODE bash "$PT/c/tests/test-heavy-run-state.sh" > "$LOGS/control.log" 2>&1 \
  || { echo "CONTROL: the unmutated suite is not green ($LOGS/control.log)"; exit 1; }
echo "control: $(tail -n 1 "$LOGS/control.log")"
mutant() {   # name, old text, new text (exactly one place), intended check (ERE; its first digit is the suite's half)
  local name=$1 d log
  [ -z "${ONLY:-}" ] || [[ "$name" =~ $ONLY ]] || return 0
  n=$((n + 1)); d="$PT/$n"; log="$LOGS/$(printf '%03d' "$n")-${name//[^A-Za-z0-9._-]/_}.log"
  while [ "$(jobs -rp | wc -l)" -ge "${JOBS:-3}" ]; do wait -n; done
  (
    trap - EXIT; fresh "$d" || { echo "$name: NO COPY"; exit; }
    OLD=$2 NEW=$3 python3 -I -c '
import os, sys
p = sys.argv[1]; s = open(p).read(); o = os.environ["OLD"]
if s.count(o) != 1: sys.exit(3)
open(p, "w").write(s.replace(o, os.environ["NEW"]))' "$d/scripts/heavy-run.sh" || { echo "$name: NOT APPLIED"; exit; }
    PART=${4:0:1} XDG_RUNTIME_DIR="$d/x" timeout -k 5 "$TMO" env -u CLAUDECODE bash "$d/tests/test-heavy-run-state.sh" > "$log" 2>&1; rc=$?
    hit=$(grep -E -m 1 -e "^FAIL: ($4):" "$log")
    if [ "$rc" = 0 ]; then echo "$name: NOT RED ($log)"
    elif [ -n "$hit" ]; then echo "$name: RED (intended: ${hit:0:120})"
    else echo "$name: RED BUT NOT AS INTENDED (rc $rc, wanted $4: $(grep -m 1 '^FAIL' "$log" | cut -c1-120)) ($log)"; fi
    rm -rf -- "$d"
  ) >> "$LOGS/results" &
}
mutant "unit starts without a state" '--description="$(unittext "WAITING (no slot)" "$@")" ' '' '1a'
mutant "unit starts as RUNNING" 'unittext "WAITING (no slot)"' 'unittext "RUNNING"' '1a'
mutant "shard left out" '${SHARD:+ shard=$SHARD}' '' '1a'
mutant "job left out" '${JOBN:+ job=$JOBN} submitted' ' submitted' '1a'
mutant "never says RUNNING" 'unitsay "RUNNING (slot $SLOT/$SLOTS since $(date +%H:%M))" "$@"; unset' 'unset' '1c'
mutant "RUNNING said without its slot" 'RUNNING (slot $SLOT/$SLOTS since' 'RUNNING (since' '1c|1h'
mutant "never says ADMITTING" 'unitsay "ADMITTING (holds slot $SLOT/$SLOTS, not started: load)" "$@"' ':' '1f'
mutant "the job gets the unit's name" '"$@"; unset HEAVY_RUN_UNIT   # the job' '"$@"   # the job' '1i'
mutant "the unit does not get its name" '  envs+=(-E "HEAVY_RUN_UNIT=$unit.service")' '  :' '1c'
mutant "a failure is not said" '|| echo "heavy-run: cannot say so' '|| : "heavy-run: cannot say so' '1j'
mutant "a failure ends the run" '(systemctl set-property failed): ${1%% (*}" >&2' '(systemctl set-property failed): ${1%% (*}" >&2 && exit 9' '1j'
mutant "a percent sign goes through" '${t//%/?}' '$t' '1l'
mutant "a relay is not said" 'unitsay "RELAY (runs on $pick; ask its own list)" "$@"' ':' '1m'
mutant "nothing is superseded" '[ -n "$r" ] && [ "$r" != "$ME" ]' 'false' '2b'
mutant "the lane is not in the key" '"$WHO" "$JOBN" "$SHARD" | sha256sum' '"$JOBN" "$SHARD" | sha256sum' '2f|2g'
mutant "the job is not in the key" '"$WHO" "$JOBN" "$SHARD" | sha256sum' '"$WHO" "$SHARD" | sha256sum' '2f|2g'
mutant "the shard is not in the key" '"$WHO" "$JOBN" "$SHARD" | sha256sum' '"$WHO" "$JOBN" | sha256sum' '2f|2g'
mutant "no --job is a job too" 'if [ "$JOBSET" = 1 ]; then   # under the queue lock' 'if true; then   # under the queue lock' '2f|2g'
mutant "the wait loop does not look" '  ! superseded || giveway
  if underfloor' '  if underfloor' '2j|2k'
mutant "a won slot is kept" ' ! superseded || giveway   # a newer one came' ' :   # a newer one came' '2u'
mutant "admission does not look" '      ! superseded || giveway   # not' '      :   # not' '2l'
mutant "73 is 75" 'jobrec 73 $((SECONDS - t_in)) 0 "${CMD0[@]}"; exit 73' 'jobrec 75 $((SECONDS - t_in)) 0 "${CMD0[@]}"; exit 75' '2b'
mutant "no line says why" 'echo "heavy-run: superseded: a newer' ': "heavy-run: superseded: a newer' '2c'
mutant "not in the job log" 'jobrec 73 $((SECONDS - t_in)) 0 "${CMD0[@]}"; exit 73' 'exit 73' '2d'
mutant "any name is taken" '^[A-Za-z0-9][A-Za-z0-9._-]{0,63}$ ]] || { echo "heavy-run: --job takes' '.* ]] || { echo "heavy-run: --job takes' '2n'
mutant "--job goes with --queue" 'if [ "$PROBE" = 1 ] || [ "$QUEUE" = 1 ] || [ -n "$FAILED" ]; then echo "heavy-run: --job names' 'if false; then echo "heavy-run: --job names' '2o'
mutant "again drops --job" '[ "$JOBSET" = 0 ] || AGAIN+=(--job "$JOBN")' ':' '2p|2r'
mutant "--host drops --job" '[ "$JOBSET" = 0 ] || run="$run --job $(q "$JOBN")"' ':' '2q'
mutant "a linked record directory is used" 'if [ -L "$JOBDIR" ] || ! mkdir' 'if ! mkdir' '2v'
mutant "old records stay" '-mtime +6 -delete' '-mtime +60 -delete' '2t'
mutant "any old file goes" "-regex '.*/[0-9a-f]{64}(\\.[0-9]+)?' -mtime" '-mtime' '2t'
mutant "no look after the lane lock" '[ "$have" != 1 ] || ! superseded || giveway' ':' '2w'
mutant "a replaced run ends 75" '[ "$1" != 75 ] || [ "$started" = 1 ] || ! superseded || giveway' ':' '2x'
mutant "a job's own 75 becomes 73" '[ "$1" != 75 ] || [ "$started" = 1 ] ||' '[ "$1" != 75 ] ||' '2y'
mutant "the lane-lock wait is not said" 'unitsay "ADMITTING (holds slot $SLOT/$SLOTS, not started: lane lock)" "$@"' ':' '1o'
mutant "the lane-lock state is always said" '&& ! flock -n "$LANELOCK" true 9>&- 2>/dev/null; then' '; then' '1e'
mutant "WAITING is not said again" '{ unitsay "WAITING (no slot)" "$@"; slotsaid=0; }' ':' '1p'
wait; cat "$LOGS/results"; red=$(grep -c ': RED (intended' "$LOGS/results")
echo "perturb-heavy-run-state: $red of $n red as intended"; [ "$n" -gt 0 ] && [ "$red" = "$n" ]
