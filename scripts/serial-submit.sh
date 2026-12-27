#!/usr/bin/env bash
# scripts/serial-submit.sh: submit a lane's gate jobs to a shared heavy-run host one at a time, yielding a slot to the
# other lanes between them (Flow e5a04ce3, the per-lane cap: at most one running slot and one queued ticket per lane
# per host). The lane hands it job dirs already staged on the host; it never stages, edits or removes one.
#
#   serial-submit.sh --host HOST --lane LANE [--prev UNIT --prev-log LOG | --prev none] [--meter FILE]
#                    [--hold SECS] [--wait SECS] [--class heavy|small|long] DIR [DIR ...]
#
# One step per DIR, in order; a step's prev is the unit the step before it submitted (the first step's is --prev).
#   1. prev wait: the prev unit has ended when (a) LOG holds a "heavy-run: exit" line after that unit's own start line
#      (a log appends, so an earlier run's exit line does not count), or (b) systemd calls the unit inactive or failed
#      with no exit line (withdrawn or killed: said so), or (c) LOG's directory, the prev job dir, is gone (withdrawn:
#      said so). An answer it cannot read (ssh down, empty state) is not an end; it asks again.
#   2. slot wait: go when the lane holds at most one slot and has nothing queued on the host, AND either a slot has gone
#      to ANOTHER lane's ticket since prev's exit, or a slot is free and no other lane is queued (nobody to yield to).
#      Read from `heavy-run.sh --queue --json` on the host, parsed here with jq.
#   3. meter: the meter's last line `payload=N ... load=L`: go when N < SERIAL_MAX_PAYLOAD (6) and L < SERIAL_MAX_LOAD
#      (24); L over SERIAL_STOP_LOAD (32) stops the step (exit 3); no reading is retried, never taken as quiet.
#      --meter FILE is a script run on the host with `bash -s`; without it, payload is the host's active heavy-run units.
#   4. submit on the host, in DIR: refused (exit 5) unless DIR is mode 700 (ssh multiplexing trusts no wider dir), holds
#      job.sh and has not been submitted (mkdir serial-submitted.lock). Then heavy-run.sh --who LANE --wait SECS
#      (28800) --detach DIR/run.log -- bash DIR/job.sh, with HEAVY_RUN_MAX_HOLD=SECS (7200) and --small or --long for --class small|long
#      (default heavy: no flag; a mutant or perturbation part needs small or long, as heavy-run refuses it in a gate host's
#      heavy class; friction 36e3a0c). The queue reads of step 2 name the same class; the hold is read back from
#      the unit's Environment and written with the unit to DIR/serial-submitted.
#   5. own wait: the same three ends as step 1, for the new unit; prints its GATE/RESULT/count lines and
#      "STEP-DONE HOST DIR UNIT exit N" (N "none (...)" when it ended without an exit line). A red job is a done step.
# Several DIRs make a chain: "CHAIN-DONE HOST N steps", or "CHAIN-STOP HOST at DIR" (exit 4) when a step ends without
# STEP-DONE. One step per lane and host at a time (a flock here; exit 7). Exits: 0 done, 2 no unit named, 3 load stop,
# 4 chain stopped, 5 refused, 7 another step holds the lock, 22 usage.
# HOST may be the host this runs on: its remote half then runs here with bash -c in the home directory, no ssh (a host has
# no host key for itself; friction c692f83). A queue read that gives no reading names the call's last stderr line.
# Seams: SERIAL_SSH (ssh; set, it is used even for this host), SERIAL_THIS_HOST (this host's name; default hostname),
# SERIAL_HEAVY_RUN (heavy-run.sh's path on the host; default the dreamteam checkout in the host's home), SERIAL_LOCK_DIR, SERIAL_POLL_EXIT/SLOT/METER (240/120/60 s), SERIAL_SSH_TIMEOUT (60 s).
set -u
usage() { echo "usage: serial-submit.sh --host HOST --lane LANE [--prev UNIT --prev-log LOG | --prev none] [--meter FILE] [--hold SECS] [--wait SECS] [--class heavy|small|long] DIR [DIR ...]" >&2; exit 22; }
HOST="" LANE="" PREV="" PLOG="" METER="" HOLD=7200 WAIT=28800 CLASS=heavy
while [ "$#" -gt 0 ]; do
  case $1 in
    --host) [ "$#" -ge 2 ] || usage; HOST=$2; shift 2 ;;
    --class) [ "$#" -ge 2 ] || usage; CLASS=$2; shift 2 ;;
    --lane) [ "$#" -ge 2 ] || usage; LANE=$2; shift 2 ;;
    --prev) [ "$#" -ge 2 ] || usage; PREV=$2; shift 2 ;;
    --prev-log) [ "$#" -ge 2 ] || usage; PLOG=$2; shift 2 ;;
    --meter) [ "$#" -ge 2 ] || usage; METER=$2; shift 2 ;;
    --hold) [ "$#" -ge 2 ] || usage; HOLD=$2; shift 2 ;;
    --wait) [ "$#" -ge 2 ] || usage; WAIT=$2; shift 2 ;;
    -h|--help) usage ;;
    --) shift; break ;;
    -*) echo "serial-submit: unknown option $1" >&2; usage ;;
    *) break ;;
  esac
done
[ "$#" -ge 1 ] || usage
[[ $HOST =~ ^[A-Za-z0-9][A-Za-z0-9.-]{0,62}$ ]] || { echo "serial-submit: --host is a host name" >&2; usage; }
[[ $LANE =~ ^[A-Za-z0-9_-]{1,40}$ ]] || { echo "serial-submit: --lane is 1-40 of [A-Za-z0-9_-] (heavy-run's unit name)" >&2; usage; }
[[ $HOLD =~ ^[0-9]{1,6}$ && $WAIT =~ ^[0-9]{1,6}$ ]] || { echo "serial-submit: --hold and --wait are whole seconds" >&2; usage; }
case $CLASS in heavy) CF="" ;; small|long) CF="--$CLASS" ;; *) echo "serial-submit: --class is heavy, small or long" >&2; usage ;; esac
PREV=${PREV%.service}; PREV=${PREV#heavy-run-"$LANE"-}
if [ -z "$PREV" ] || [ "$PREV" = none ]; then PREV=none
else
  [[ $PREV =~ ^[0-9]+-[0-9]+$ ]] || { echo "serial-submit: --prev is a unit (heavy-run-$LANE-EPOCH-PID or EPOCH-PID) or none" >&2; usage; }
  [ -n "$PLOG" ] || { echo "serial-submit: --prev needs --prev-log (the prev job's run.log on the host)" >&2; usage; }
fi
safe='^/[A-Za-z0-9._/-]+$'
[ -z "$PLOG" ] || [[ $PLOG =~ $safe ]] || { echo "serial-submit: --prev-log is an absolute path of [A-Za-z0-9._/-]" >&2; usage; }
for d in "$@"; do [[ $d =~ $safe ]] || { echo "serial-submit: a job dir is an absolute path of [A-Za-z0-9._/-]: $d" >&2; usage; }; done
[ -z "$METER" ] || [ -r "$METER" ] || { echo "serial-submit: --meter $METER is not readable" >&2; usage; }
SSH=${SERIAL_SSH:-ssh}; HR=${SERIAL_HEAVY_RUN:-}
# HOST is this host (short names compared): the remote half runs here, since a host cannot ssh to itself without its own
# host key (friction c692f83). An explicit SERIAL_SSH still wins.
THIS=${SERIAL_THIS_HOST:-$(hostname 2>/dev/null)}
LOCAL=0; [ -z "${SERIAL_SSH:-}" ] && [ -n "$THIS" ] && [ "${HOST%%.*}" = "${THIS%%.*}" ] && LOCAL=1
# heavy-run's path as the host's shell reads it: the given one quoted, or the dreamteam checkout in the host's home
# shellcheck disable=SC2016  # $HOME is the host's, expanded there
if [ -n "$HR" ]; then HRQ=$(printf %q "$HR"); else HRQ='"$HOME/Projects/dreamteam/scripts/heavy-run.sh"'; fi
MAXP=${SERIAL_MAX_PAYLOAD:-6} MAXL=${SERIAL_MAX_LOAD:-24} STOPL=${SERIAL_STOP_LOAD:-32}
PE=${SERIAL_POLL_EXIT:-240} PS=${SERIAL_POLL_SLOT:-120} PM=${SERIAL_POLL_METER:-60}
LOCKDIR=${SERIAL_LOCK_DIR:-${XDG_RUNTIME_DIR:-$HOME/.cache}}
ERRF="$LOCKDIR/serial-submit.$LANE.$HOST.err"   # the last remote call's stderr, named on a no-reading retry
now() { date +%T; }
say() { echo "$(now) $*"; }

exec 9>"$LOCKDIR/serial-submit.$LANE.$HOST.lock" || { echo "serial-submit: cannot open the lock in $LOCKDIR" >&2; exit 22; }
flock -n 9 || { say "another step holds $LOCKDIR/serial-submit.$LANE.$HOST.lock: refusing"; exit 7; }

# r CMD: run CMD on the host (stdin closed); rin CMD: the same with this script's stdin
# (on this host: bash -c in the home directory, as ssh would run it)
# (every child runs with the lock's fd 9 closed: a child left behind by a killed step must not hold the lane's lock)
r()   { if [ "$LOCAL" = 1 ]; then (cd ~ && timeout -k 5 "${SERIAL_SSH_TIMEOUT:-60}" bash -c "$1") < /dev/null 9>&-
        else timeout -k 5 "${SERIAL_SSH_TIMEOUT:-60}" "$SSH" -o BatchMode=yes "$HOST" "$1" < /dev/null 9>&-; fi; }
rin() { if [ "$LOCAL" = 1 ]; then (cd ~ && timeout -k 5 "${SERIAL_SSH_TIMEOUT:-60}" bash -c "$1") 9>&-
        else timeout -k 5 "${SERIAL_SSH_TIMEOUT:-60}" "$SSH" -o BatchMode=yes "$HOST" "$1" 9>&-; fi; }

# ended ID LOG: 0 when the unit has ended (rule a, b or c), printing why; ENDLINE holds its exit line or ""
ENDLINE="" ENDWHY=""
ended() {
  local id=$1 log=$2 dir a st
  dir=$(dirname -- "$log")
  a=$(r "if [ ! -d $(printf %q "$dir") ]; then echo GONE; else sed -n '/heavy-run-$LANE-$id\\.service/,\$p' $(printf %q "$log") 2>/dev/null | grep '^heavy-run: exit' | tail -1; echo OK; fi") || return 1
  case $a in
    GONE) ENDLINE=""; ENDWHY="job dir gone: withdrawn"; say "prev $id: its job dir $dir is gone (withdrawn)"; return 0 ;;
    *"heavy-run: exit"*) ENDLINE=$(grep -m1 '^heavy-run: exit' <<<"$a"); ENDWHY=""; say "prev $id exit line: $ENDLINE"; return 0 ;;
    OK) ;;
    *) return 1 ;;
  esac
  st=$(r "systemctl --user show -p ActiveState --value heavy-run-$LANE-$id.service") || return 1
  case $st in
    inactive|failed) ENDLINE=""; ENDWHY="$st with no exit line: withdrawn or killed"; say "prev $id is $st with no exit line (withdrawn or killed)"; return 0 ;;
  esac
  return 1
}
wait_end() { until ended "$1" "$2"; do sleep "$PE" 9>&-; done; }

# slot_wait SINCE_EPOCH: until the lane cap holds and (another lane took a slot since then, or a free slot, none queued)
slot_wait() {
  local te=$1 q held mq oq free since t took
  while :; do
    q=$(r "env -u CLAUDECODE bash $HRQ --queue --json${CF:+ $CF}" 2>"$ERRF")
    if held=$(jq -er --arg w "$LANE" '[.holders[] | select(.who == $w)] | length' <<<"$q" 2>/dev/null) \
       && mq=$(jq -er --arg w "$LANE" '[.queue[] | select(.who == $w)] | length' <<<"$q") \
       && oq=$(jq -er --arg w "$LANE" '[.queue[] | select(.who != $w)] | length' <<<"$q") \
       && free=$(jq -er '.free_slots' <<<"$q"); then
      if [ "$held" -le 1 ] && [ "$mq" = 0 ]; then
        took=""
        while IFS= read -r since; do
          t=$(date -d "$since" +%s 2>/dev/null) || continue
          [ "$t" -ge "$te" ] && { took=$since; break; }
        done < <(jq -r --arg w "$LANE" '.holders[] | select(.who != $w) | .since // empty' <<<"$q")
        [ -n "$took" ] && { say "another lane took a slot (since $took; this lane holds $held, queued 0)"; return 0; }
        [ "$free" -ge 1 ] && [ "$oq" = 0 ] && { say "no other lane queued and a slot free ($free free; this lane holds $held)"; return 0; }
      fi
    else say "queue gave no reading${q:+ ($(tail -n 1 <<<"$q" | cut -c1-200))}$( [ -s "$ERRF" ] && printf ' (%s)' "$(tail -n 1 "$ERRF" | cut -c1-200)"); retry"
    fi
    sleep "$PS" 9>&-
  done
}

meter_wait() {
  local m n l
  while :; do
    if [ -n "$METER" ]; then m=$(rin "bash -s" < "$METER" 2>/dev/null)
    else m=$(r "echo payload=\$(systemctl --user list-units --type=service --state=active --no-legend --plain 'heavy-run-*' | wc -l) load=\$(cut -d' ' -f1 /proc/loadavg)" 2>/dev/null)
    fi
    m=$(grep -E '^payload=[0-9]+ .*load=[0-9.]+$' <<<"$m" | tail -1)
    n=$(sed -n 's/^payload=\([0-9]*\) .*/\1/p' <<<"$m"); l=$(sed -n 's/.*load=\([0-9.]*\)$/\1/p' <<<"$m")
    if [ -z "$n" ] || [ -z "$l" ]; then say "meter gave no reading; retry"; sleep "$PM" 9>&-; continue; fi
    awk -v l="$l" -v s="$STOPL" 'BEGIN { exit !(l > s) }' && { say "$HOST load $l over $STOPL: stop"; return 3; }
    if [ "$n" -lt "$MAXP" ] && awk -v l="$l" -v m="$MAXL" 'BEGIN { exit !(l < m) }'; then say "meter $HOST payload=$n load=$l"; return 0; fi
    sleep "$PM" 9>&-
  done
}

# the submit, run on the host as bash -s with DIR LANE HOLD WAIT HR CF (the class flag: empty, --small or --long)
# shellcheck disable=SC2016  # expanded on the host
SUBMIT='set -u; D=$1 LANE=$2 HOLD=$3 WAIT=$4 HR=${5:-$HOME/Projects/dreamteam/scripts/heavy-run.sh} CF=${6:-}
cd "$D" 2>/dev/null || { echo "REFUSED: no job dir $D"; exit 5; }
[ "$(stat -c %a .)" = 700 ] || { echo "REFUSED: $D is mode $(stat -c %a .), not 700"; exit 5; }
[ -f job.sh ] || { echo "REFUSED: no job.sh in $D"; exit 5; }
mkdir serial-submitted.lock 2>/dev/null || { echo "REFUSED: already submitted: $(cat serial-submitted 2>/dev/null)"; exit 5; }
o=$(env -u CLAUDECODE HEAVY_RUN_MAX_HOLD="$HOLD" bash "$HR" ${CF:+"$CF"} --who "$LANE" --wait "$WAIT" --detach "$D/run.log" -- bash "$D/job.sh" 2>&1)
u=$(grep -oE "heavy-run-$LANE-[0-9]+-[0-9]+" <<<"$o" | sed -n 1p)
[ -n "$u" ] || { echo "heavy-run named no unit: $(tail -1 <<<"$o")"; exit 2; }
e=$(systemctl --user show "$u.service" -p Environment --value | grep -oE "HEAVY_RUN_MAX_HOLD=[0-9]+")
echo "$u at $(date +%T) ${e:-HEAVY_RUN_MAX_HOLD NOT in Environment}" | tee serial-submitted'

# step PREV PLOG DIR: prints SUBMITTED and STEP-DONE lines; sets UNIT
UNIT=""
step() {
  local prev=$1 plog=$2 d=$3 te out rc id t
  UNIT=""
  if [ "$prev" != none ]; then
    wait_end "$prev" "$plog"
    t=$(sed -n 's/^heavy-run: exit [0-9]* at \([0-9T:+-]*\)$/\1/p' <<<"$ENDLINE")
    te=$(date -d "$t" +%s 2>/dev/null || date +%s)
  else te=$(date +%s); say "no prev unit"
  fi
  slot_wait "$te"
  meter_wait || return $?
  out=$(rin "bash -s -- $(printf '%q ' "$d" "$LANE" "$HOLD" "$WAIT" "$HR" "$CF")" <<<"$SUBMIT" 2>&1); rc=$?
  printf '%s\n' "$out" | tail -3
  [ "$rc" = 0 ] || return "$rc"
  id=$(grep -oE "heavy-run-$LANE-[0-9]+-[0-9]+" <<<"$out" | tail -1); id=${id#heavy-run-"$LANE"-}
  [ -n "$id" ] || { say "no unit named"; return 2; }
  grep -q "HEAVY_RUN_MAX_HOLD=$HOLD\$" <<<"$out" || say "WARN: the hold $HOLD is not in the unit's Environment"
  echo "SUBMITTED $HOST $d unit $id at $(now)"
  wait_end "$id" "$d/run.log"
  r "sed -n '/heavy-run-$LANE-$id\\.service/,\$p' $(printf %q "$d/run.log") 2>/dev/null | grep -hE '^GATE|^RESULT|^not ok|^# (pass|fail)|^FAILED|^ALL SUITES' | tail -14"
  if [ -n "$ENDLINE" ]; then echo "STEP-DONE $HOST $d $id exit $(sed -n 's/^heavy-run: exit \([0-9]*\).*/\1/p' <<<"$ENDLINE")"
  else echo "STEP-DONE $HOST $d $id exit none ($ENDWHY)"; fi
  UNIT=$id
}

prev=$PREV plog=$PLOG n=0
for d in "$@"; do
  d=${d%/}
  [ "$#" -gt 1 ] && echo "##### $(now) $HOST step: prev $prev -> $d"
  step "$prev" "$plog" "$d"; rc=$?
  if [ "$rc" != 0 ] || [ -z "$UNIT" ]; then
    [ "$#" -gt 1 ] && { echo "CHAIN-STOP $HOST at $d (step exit $rc)"; exit 4; }
    exit "$rc"
  fi
  n=$((n + 1)); prev=$UNIT plog="$d/run.log"
done
[ "$#" -gt 1 ] && echo "CHAIN-DONE $HOST $n steps"
exit 0
