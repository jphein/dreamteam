#!/usr/bin/env bash
# dreamteam — tests for the ROOT helper io-shield and its acceptance script (PR B of the #282 split; lead ruling
# 7128796049 on #282, Flow row f72945bc):
#   • scripts/host/io-shield         io.cost latency targets per device, IOWeight on named units and containers,
#                                    and the OOM score of the lead's own unit, kept in a ledger
#   • scripts/host/io-shield-accept  the supervised acceptance run: fails on an absent named service, a restart,
#                                    any changed score or cgroup, or zero protected leads
#   • the two system unit files and the user@ drop-in
#
# Hermetic: io.cost.qos, /sys/block, /proc, the cgroup tree and the ledger are fixture dirs through the scripts'
# seams; systemctl and docker are PATH stubs that LOG what they were asked to do. Nothing here touches a real unit,
# cgroup, score or process, and nothing here runs as root.
set -uo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
SH="$ROOT/scripts/host/io-shield"
PASS=0; FAIL=0
pass() { echo "PASS: $1"; PASS=$((PASS+1)); }
fail() { echo "FAIL: $1"; FAIL=$((FAIL+1)); }
ok() { if eval "$2"; then pass "$1"; else fail "$1"; fi; }
T="$(mktemp -d)"; trap 'rm -rf "$T"' EXIT
B="$T/bin"; LOG="$T/calls.log"; mkdir -p "$B" "$T/sys/nvme0n1" "$T/sys/sda"; : > "$LOG"
echo "259:0" > "$T/sys/nvme0n1/dev"; echo "8:0" > "$T/sys/sda/dev"
stub() { printf '#!/usr/bin/env bash\n%s\n' "$2" > "$B/$1"; chmod +x "$B/$1"; }
ID=7d65ba827db467c06a6c9432b76d9bef1b9aa4255035aee5a0e7d593d1d399a4
stub docker 'echo "docker $*" >> "'"$LOG"'"; [ "$1" = inspect ] && [ "${4:-}" = mempalace-db ] && { echo '"$ID"'; exit 0; }; exit 1'
stub systemctl 'echo "systemctl $*" >> "'"$LOG"'"
case "$*" in
  *"show failing.service -p LoadState"*) exit 1 ;;
  *"show nosuch.service -p LoadState"*) printf "LoadState=not-found\nIOWeight=[not set]\n" ;;
  *"-p LoadState"*) printf "LoadState=loaded\nIOWeight=%s\n" "$(cat "'"$T"'/wnow/$2" 2>/dev/null || echo "[not set]")" ;;
  *"set-property --runtime broken.service"*) exit 1 ;;
  *"-p IOWeight"*) echo 20 ;;
  *"--user is-active --quiet"*) [ -e "'"$T"'/scope-up" ] ;;
  *"--user list-units lane-"*) cat "'"$T"'/lane-units" 2>/dev/null ;;
  *"--user list-units dreamteam-"*) cat "'"$T"'/fleet-units" 2>/dev/null ;;
  *"--user --machine="*"@.host show -p ControlGroup --value "*) u="${@: -1}"; [ ! -e "'"$T"'/cgof/$u.fail" ] || exit 1; cat "'"$T"'/cgof/$u" 2>/dev/null ;;
  *"-p ControlGroup"*) cat "'"$T"'/controlgroup" 2>/dev/null ;;
  *"-p TasksCurrent"*) cat "'"$T"'/tasks" 2>/dev/null || echo 1 ;;
  *"--user daemon-reload"*) [ ! -e "'"$T"'/reload-fails" ] ;;
esac'
mkdir -p "$T/run0"; chmod 700 "$T/run0"      # the one writable directory must be ours alone (the unit makes it 0700; a group-writable one is refused)
run_sh() { rm -f "$T/run0/off"; IO_SHIELD_CONF="$T/conf" IO_SHIELD_QOS_FILE="$T/qos" IO_SHIELD_SYSBLOCK="$T/sys" IO_SHIELD_RUN_DIR="$T/run0" IO_SHIELD_ASSUME_ROOT=1 PATH="$B:$PATH" python3 -I "$SH" "$@" > "$T/out" 2> "$T/err"; }

echo "── io-shield ────────────────────────────────────────────────────"
# production apply needs the acceptance flag for THIS helper (its sha256); the tests hold one, and test its absence below
export IO_SHIELD_ACCEPTED="$T/accepted"
accept_flag() { printf 'sha256=%s\n' "$(sha256sum "$SH" | cut -d' ' -f1)" > "$T/accepted"; chmod 600 "$T/accepted"; }
accept_flag
ok "the helper compiles (python3 -I), and is no shell script any more" 'python3 -I -c "import ast,sys; ast.parse(open(sys.argv[1]).read())" "$SH" && head -n 1 "$SH" | grep -qx "#!/usr/bin/python3 -I"'
printf '# familiar\ndevice nvme0n1 rlat=2000 wlat=5000 min=25 max=100\n\nunit syncthing@jp.service 20\ndocker mempalace-db 20\nunit nosuch.service 30\ndocker gone 30\n' > "$T/conf"
: > "$T/qos"; : > "$LOG"; run_sh apply; rc=$?
ok "apply: exit 0" '[ "$rc" -eq 0 ]'
ok "apply: io.cost.qos gets the device by MAJ:MIN with the latency targets" 'grep -qxF "259:0 enable=1 ctrl=user rpct=95.00 rlat=2000 wpct=95.00 wlat=5000 min=25.00 max=100.00" "$T/qos"'
ok "apply: IOWeight set on the named unit, at runtime only" 'grep -qxF "systemctl set-property --runtime syncthing@jp.service IOWeight=20" "$LOG"'
ok "apply: the container is resolved to docker-<full id>.scope" 'grep -qxF "systemctl set-property --runtime docker-$ID.scope IOWeight=20" "$LOG"'
ok "apply: a unit or container that is not there is a note, not an error, and nothing is set for it" 'grep -q "nosuch.service is not loaded now" "$T/out" && grep -q "container gone is not there now" "$T/out" && ! grep -q "set-property.*nosuch" "$LOG"'
ok "apply: never a persistent set-property" '! grep "set-property" "$LOG" | grep -qv -- "--runtime"'
printf 'device nvme0n1\n' > "$T/conf"; run_sh apply
ok "device defaults are rlat 2000, wlat 5000, 25-100 %" 'grep -qF "rlat=2000 wpct=95.00 wlat=5000 min=25.00 max=100.00" "$T/qos"'
printf 'device nvme0n1\ndevice sdz\n' > "$T/conf"; : > "$T/qos"; run_sh apply; rc=$?
ok "a device this host does not have: exit 1, the others still applied" '[ "$rc" -eq 1 ] && grep -q "^259:0 enable=1" "$T/qos"'
printf 'unit broken.service 20\n' > "$T/conf"; run_sh apply; rc=$?
ok "a failing set-property is exit 1" '[ "$rc" -eq 1 ]'
printf 'device nvme0n1\n' > "$T/conf"; run_sh off; rc=$?
ok "off: writes enable=0 for the device" '[ "$rc" -eq 0 ] && grep -qxF "259:0 enable=0" "$T/qos"'
printf 'device nvme0n1\nunit syncthing@jp.service 20\ndocker mempalace-db 20\n' > "$T/conf"; echo "259:0 enable=1 x" > "$T/qos"; : > "$LOG"; cp "$T/qos" "$T/qos.before"; run_sh status; rc=$?
ok "status: prints, writes nothing, sets nothing" '[ "$rc" -eq 0 ] && cmp -s "$T/qos" "$T/qos.before" && ! grep -q "set-property" "$LOG" && grep -q "syncthing@jp.service: want 20" "$T/out"'
# bad configs: exit 22 and NOTHING written or set, even when an earlier line was fine
for bad in 'device nvme0n1 rlat=abc' 'device nvme0n1 speed=9' 'device ../nvme0n1' 'device nvme0n1 min=50 max=10' 'device nvme0n1 max=20000' \
           'unit syncthing@jp.service' 'unit syncthing@jp.service 0' 'unit syncthing@jp.service 20000' 'unit a;b.service 20' 'docker $(id) 20' 'weight everything 1'; do
  printf 'device nvme0n1\n%s\n' "$bad" > "$T/conf"; : > "$T/qos"; : > "$LOG"; run_sh apply; rc=$?
  if [ "$rc" -eq 22 ] && [ ! -s "$T/qos" ] && ! grep -q "set-property" "$LOG"; then pass "bad line refused before anything is written: $bad"
  else fail "bad line '$bad': rc $rc, qos $(cat "$T/qos"), log $(cat "$LOG")"; fi
done
printf 'device nvme0n1\n' > "$T/conf"
IO_SHIELD_CONF="$T/conf" IO_SHIELD_QOS_FILE="$T/qos" IO_SHIELD_SYSBLOCK="$T/sys" PATH="$B:$PATH" python3 -I "$SH" apply > /dev/null 2>&1; rc=$?
if [ "$(id -u)" -ne 0 ]; then ok "apply without root is exit 2" '[ "$rc" -eq 2 ]'; fi
IO_SHIELD_CONF="$T/absent" IO_SHIELD_ASSUME_ROOT=1 python3 -I "$SH" apply > /dev/null 2>&1; ok "no config is exit 2" '[ "$?" -eq 2 ]'
python3 -I "$SH" > /dev/null 2>&1; ok "no argument is exit 22" '[ "$?" -eq 22 ]'
python3 -I "$SH" bogus > /dev/null 2>&1; ok "an unknown verb is exit 22" '[ "$?" -eq 22 ]'

UM="user.slice/user-$(id -u).slice/user@$(id -u).service"

echo "── oomprotect: scores only the lead unit, records first, writes back ONLY while still in that unit (PR B) ──"
# THE RULES under test (lead ruling on #282, 2026-11-24):
#   • a negative score this helper did not write is NEVER written to, anywhere;
#   • a process it DID score is written back only by `off`, and only while its cgroup STILL IS the lead unit of its
#     record. A recorded process found anywhere else, /system.slice first of all, is never written: its record is
#     retired to <ledger>/left/;
#   • apply, off and on share one lock.
# "Untouched" is observed, not inferred from the final value: each such fixture file's content, mtime and inode
# are compared before and after (sig), so a write of the very same value would be seen.
LD="$T/cg/$UM/app.slice/lead-spire.scope"; XD="$T/cg/$UM/app.slice/tmux-spawn-x.scope"
mkdir -p "$LD/sub" "$XD" "$T/cg/$UM/app.slice/lead-spire.scope-x" "$T/cg/$UM/lanes.slice/lead-spire.scope" "$T/cg/system.slice/adopted.service" "$T/run"; chmod 700 "$T/run"
PR="$T/fproc"; LG="$T/run/ledger"
fp() {  # fp <pid> <cgroup path as in /proc> <score> [starttime]
  mkdir -p "$PR/$1"; echo "${3:-0}" > "$PR/$1/oom_score_adj"; echo "0::$2" > "$PR/$1/cgroup"
  echo "$1 (fix ture) S 1 $1 $1 0 -1 4194304 0 0 0 0 0 0 0 0 20 0 1 0 ${4:-5000$1} 0 0" > "$PR/$1/stat"
}
# a stand-in score file is read like the kernel's one-line file: its FIRST line is the value (the helper writes a plain
# value with nothing after it, so a shorter value over a longer one leaves a tail on a regular file; procfs has none)
scores() { local p o=""; for p in "$@"; do o="$o$(head -n 1 "$PR/$p/oom_score_adj") "; done; printf '%s' "$o"; }
sig() { local p; for p in "$@"; do printf '%s:%s:%s ' "$p" "$(head -n 1 "$PR/$p/oom_score_adj")" "$(stat -c '%y %i' "$PR/$p/oom_score_adj")"; done; }
# never to be written: a lane's, lookalike units, a login session with its own negative score, an unrelated
# user-slice process with one, five system services running as the user with their units' own scores (familiar's
# four and serialhub's octoprint), and two INSIDE the lead unit that already had one
STAY="100 101 200 201 202 301 302 310 311 312 313 314 903 904"
fixture() {
  rm -rf "$PR" "$LG"; rm -f "$T/run/off"
  fp 900 "/$UM/app.slice/lead-spire.scope" 0; fp 901 "/$UM/app.slice/lead-spire.scope" 200; fp 902 "/$UM/app.slice/lead-spire.scope/sub" 0
  fp 903 "/$UM/app.slice/lead-spire.scope" -900; fp 904 "/$UM/app.slice/lead-spire.scope" -500
  fp 100 "/$UM/app.slice/tmux-spawn-x.scope" 0; fp 101 "/$UM/app.slice/tmux-spawn-x.scope" 0
  fp 200 "/$UM/app.slice/lead-spire.scope-x" 0; fp 201 "/$UM/lanes.slice/lead-spire.scope" 0; fp 202 "/$UM/app.slice" 0
  fp 301 "/user.slice/user-$(id -u).slice/session-4.scope" -700; fp 302 "/$UM/app.slice/tmux-spawn-x.scope" -500
  fp 310 /system.slice/palace-daemon.service -500; fp 311 /system.slice/qwen3-coder.service -500
  fp 312 /system.slice/familiar-loadguard.service -800; fp 313 /system.slice/donkey-llm.service -100; fp 314 /system.slice/octoprint.service -900
  printf '900\n901\n903\n904\n' > "$LD/cgroup.procs"; echo 902 > "$LD/sub/cgroup.procs"; printf '100\n101\n302\n' > "$XD/cgroup.procs"
  # what the stub systemctl answers for `--user --machine=<user>@.host show -p ControlGroup --value <unit>`: the
  # unit's cgroup AS SYSTEMD REPORTS IT (xreview #291 r2 finding 2); a <unit>.fail file makes the lookup fail
  rm -rf "$T/cgof"; mkdir -p "$T/cgof"; echo "/$UM/app.slice/lead-spire.scope" > "$T/cgof/lead-spire.scope"; echo "/$UM/app.slice/lead-throwaway-a1.scope" > "$T/cgof/lead-throwaway-a1.scope"
  sleep 0.02   # so that a later write has a later mtime
}
run_op() { IO_SHIELD_THROWAWAY_CONF="$T/tconf" IO_SHIELD_CONF="$T/conf" IO_SHIELD_QOS_FILE="$T/qos" IO_SHIELD_SYSBLOCK="$T/sys" IO_SHIELD_CGROUP_ROOT="$T/cg" IO_SHIELD_PROC="$PR" IO_SHIELD_RUN_DIR="${RUNDIR:-$T/run}" IO_SHIELD_ASSUME_ROOT=1 PATH="$B:$PATH" python3 -I ${SEQ_READER:+"$T/seqread.py"} "$SH" "$@" > "$T/out" 2> "$T/err"; }
moved() { echo "0::$2" > "$PR/$1/cgroup"; }   # the process now sits in another cgroup (its score file is not touched)
printf 'oomprotect %s lead-spire.scope -500\n' "$(id -u)" > "$T/conf"

fixture; before=$(sig $STAY); run_op apply; rc=$?
ok "apply: the unit's processes with a non-negative score get it (sub-cgroup too)" '[ "$rc" -eq 0 ] && [ "$(scores 900 901 902)" = "-500 -500 -500 " ] && grep -q "3 process(es) scored -500 and recorded" "$T/out"'
ok "apply: a record per scored process: pid, start time, unit, score, the score it had before" 'grep -qx "start=5000900 unit=lead-spire.scope score=-500 prev=0 uid=$(id -u)" "$LG/900" && grep -q "prev=200 " "$LG/901" && [ "$(ls "$LG" | tr "\n" " ")" = "900 901 902 " ]'
ok "apply: NOTHING else is written to: lane, lookalike units, the login session's -700, an unrelated -500 in the user slice, palace-daemon, qwen3-coder, familiar-loadguard, donkey-llm, octoprint (content, mtime, inode)" '[ "$(sig $STAY)" = "$before" ]'
ok "apply: inside the unit, a process that already had a negative score is left as found, unrecorded" '[ "$(scores 903 904)" = "-900 -500 " ] && [ ! -e "$LG/903" ] && [ ! -e "$LG/904" ] && grep -q "2 in the unit left as found" "$T/out"'
ok "…and the run's line NAMES that case, so a reader of the journal is not alarmed (the first timer run on familiar, 2026-11-28 20:19: a child started after the apply had inherited -500)" 'grep -q "2 in the unit left as found (a negative score we did not write: inherited from a scored parent or set by someone else; not recorded, not undone)" "$T/out"'
all=$(sig 900 901 902 $STAY); run_op apply
ok "a second apply writes to nobody at all" '[ "$(sig 900 901 902 $STAY)" = "$all" ] && grep -q "0 process(es) scored" "$T/out"'

# THE RULING'S TEST: a process WE scored and recorded now sits under /system.slice. It is left alone by apply AND off.
moved 901 /system.slice/adopted.service; printf '900\n903\n904\n' > "$LD/cgroup.procs"; all=$(sig 900 901 902 $STAY); run_op apply; rc=$?
ok "a RECORDED process that now sits in /system.slice: apply does NOT write it (content, mtime, inode), nor anyone else" '[ "$rc" -eq 0 ] && [ "$(sig 900 901 902 $STAY)" = "$all" ] && [ "$(scores 901)" = "-500 " ]'
ok "…its record is RETIRED to left/ (kept for a person, never acted on), and the run says so" '[ ! -e "$LG/901" ] && [ -f "$LG/left/901.5000901" ] && grep -q "1 of ours have LEFT the unit holding our score and were NOT written" "$T/out"'
run_op status
ok "…status names it: the pid, the score it still holds, and where it is" 'grep -q "left the unit holding our score, NOT written:901=-500(adopted.service)" "$T/out"'
all=$(sig 900 901 902 $STAY); cp -r "$LG" "$T/lg.b"; run_op status
ok "…and status itself wrote nothing, not even the ledger" '[ "$(sig 900 901 902 $STAY)" = "$all" ] && diff -r "$LG" "$T/lg.b" > /dev/null'
rm -rf "$T/lg.b"
s901=$(sig 901 $STAY); run_op off; rc=$?
ok "…OFF does not write it either: under /system.slice a score is never written back, recorded or not" '[ "$rc" -eq 0 ] && [ "$(sig 901 $STAY)" = "$s901" ]'
ok "…while off DID put back the two recorded processes still in the unit (0 and 0)" '[ "$(scores 900 902)" = "0 0 " ] && grep -q "2 of OUR recorded score(s), each still in its lead unit, put back" "$T/out"'
# the same for every OTHER place a recorded process can be found: none is written, by apply or by off
for where in "/$UM/app.slice/tmux-spawn-x.scope" "/$UM/app.slice/lead-spire.scope-x" "/$UM/lanes.slice/lead-spire.scope" "/user.slice/user-$(id -u).slice/session-4.scope" "/$UM/app.slice" "/system.slice/lead-spire.scope" "/system.slice"; do
  fixture; run_op apply; moved 900 "$where"; printf '901\n903\n904\n' > "$LD/cgroup.procs"; s=$(sig 900 $STAY)
  run_op apply; a=$(sig 900 $STAY); run_op off
  if [ "$a" = "$s" ] && [ "$(sig 900 $STAY)" = "$s" ] && [ "$(scores 900)" = "-500 " ] && [ ! -e "$LG/900" ]; then pass "a recorded process found in $where: never written, by apply or by off; its record retired"
  else fail "recorded process in $where was written: $(scores 900)"; fi
done
fixture; run_op apply; moved 900 /system.slice/adopted.service; printf '901\n903\n904\n' > "$LD/cgroup.procs"; run_op apply; rm -rf "$PR/900"; run_op apply
ok "a retired record is forgotten once its process has exited" '[ -z "$(ls "$LG/left" 2>/dev/null)" ]'
fixture; run_op apply; moved 900 /system.slice/adopted.service; run_op apply; moved 900 "/$UM/app.slice/lead-spire.scope"; printf '900\n901\n903\n904\n' > "$LD/cgroup.procs"; s=$(sig 900); run_op apply; run_op off
ok "a retired process that comes BACK into the unit is not written either (it holds a negative score we have no live record of)" '[ "$(sig 900)" = "$s" ]'

# records that are no longer about the same thing are dropped without a write
fixture; run_op apply
echo "900 (other) S 1 900 900 0 -1 4194304 0 0 0 0 0 0 0 0 20 0 1 0 7777777 0 0" > "$PR/900/stat"; s900=$(sig 900); run_op off
ok "a record whose pid now is ANOTHER process (start time differs): off does not write it, the record goes" '[ "$(sig 900)" = "$s900" ] && [ ! -e "$LG/900" ]'
fixture; run_op apply; echo -300 > "$PR/902/oom_score_adj"; sleep 0.02; s902=$(sig 902); run_op off
ok "a recorded process whose score someone has CHANGED since is not ours any more: off does not write it" '[ "$(sig 902)" = "$s902" ] && [ ! -e "$LG/902" ]'
fixture; run_op apply; rm -rf "$PR/901"; run_op apply; rc=$?
ok "a recorded process that has exited: record dropped, no error" '[ "$rc" -eq 0 ] && [ ! -e "$LG/901" ]'

# off: every record still in its unit is undone, and STILL nothing unrecorded is touched
printf 'device nvme0n1\nunit syncthing@jp.service 20\ndocker mempalace-db 20\noomprotect %s lead-spire.scope -500\n' "$(id -u)" > "$T/conf"
fixture; run_op apply; before=$(sig $STAY); : > "$LOG"; run_op off; rc=$?
ok "off: each score WE recorded, still in the unit, goes back to what it was (0, 200, 0); the ledger is empty; a stamp is written" '[ "$rc" -eq 0 ] && [ "$(scores 900 901 902)" = "0 200 0 " ] && [ -z "$(ls "$LG" | grep -v "^left$")" ] && [ -e "$T/run/off" ]'
ok "off: the login session's -700, the user-slice -500, the five system services and the two unrecorded in-unit scores are NOT written" '[ "$(sig $STAY)" = "$before" ]'
ok "off: io.cost disabled, unit and container weights reset" 'grep -qxF "259:0 enable=0" "$T/qos" && grep -qxF "systemctl set-property --runtime syncthing@jp.service IOWeight=" "$LOG" && grep -qxF "systemctl set-property --runtime docker-'"$ID"'.scope IOWeight=" "$LOG"'
all=$(sig 900 901 902 $STAY); : > "$LOG"; run_op apply; rc=$?
ok "after off, the timer's apply does NOTHING" '[ "$rc" -eq 0 ] && grep -q "nothing applied" "$T/out" && [ "$(sig 900 901 902 $STAY)" = "$all" ] && [ ! -s "$LOG" ]'
run_op status; ok "status says it is off" 'grep -q "^OFF: " "$T/out"'
run_op on; run_op apply
ok "on, then apply: applied again" '[ ! -e "$T/run/off" ] && grep -q "^259:0 enable=1" "$T/qos" && [ "$(scores 900)" = "-500 " ]'
printf 'oomprotect %s lead-spire.scope -500\n' "$(id -u)" > "$T/conf"

echo "── one lock for apply, off and on ───────────────────────────────"
LK="$T/run/lock"
# LOAD-PROOF LOCK HOLDER (row 08e941f): the holder used to be `flock 7; sleep N` with N a guess at how long the calls
# below would take (3 s over two 1 s waits, 8 s over four): on a loaded host the helper's python start-up plus its 1 s
# wait outlasted the hold, the lock was free for the second call, and "exit 75" read 0. Now the holder keeps the lock
# until the test releases it ($T/release), bounded at 60 s so a test that dies cannot leave it forever; lockhold
# returns only when the lock is really held ($T/held), so no sleep is needed to let it get there either.
lockhold() { rm -f "$T/held" "$T/release"; ( exec 7>"$LK"; flock 7; : > "$T/held"; n=0; while [ ! -e "$T/release" ] && [ "$n" -lt 1200 ]; do sleep 0.05; n=$((n + 1)); done ) & lh=$!
  n=0; while [ ! -e "$T/held" ] && [ "$n" -lt 1200 ]; do sleep 0.05; n=$((n + 1)); done; }
lockrelease() { : > "$T/release"; wait "$lh" 2>/dev/null; }
fixture; lockhold; all=$(sig 900 901 902 $STAY)      # held through the four calls below (each waits 1 s at most)
IO_SHIELD_LOCK_WAIT=1 run_op apply; rc=$?
ok "apply while another run holds the lock past its wait: exit 75, NOTHING written, no ledger" '[ "$rc" -eq 75 ] && [ "$(sig 900 901 902 $STAY)" = "$all" ] && [ ! -e "$LG" ] && grep -q "another io-shield run holds" "$T/err"'
IO_SHIELD_LOCK_WAIT=1 run_op off; rc=$?
ok "off while the lock is held: exit 75, and NO stamp was written (the stamp is inside the lock)" '[ "$rc" -eq 75 ] && [ ! -e "$T/run/off" ]'
touch "$T/run/off"; IO_SHIELD_LOCK_WAIT=1 run_op on; rc=$?
ok "on while the lock is held: exit 75, the stamp still there" '[ "$rc" -eq 75 ] && [ -e "$T/run/off" ]'
rm -f "$T/run/off"
IO_SHIELD_LOCK_WAIT=1 run_op status; rc=$?
ok "status takes no lock: it answers while the lock is held" '[ "$rc" -eq 0 ] && grep -q "oomprotect uid" "$T/out"'
lockrelease
# a run that WAITS: nothing is written while the lock is held, everything after
fixture; lockhold
( IO_SHIELD_LOCK_WAIT=20 IO_SHIELD_CONF="$T/conf" IO_SHIELD_QOS_FILE="$T/qos" IO_SHIELD_SYSBLOCK="$T/sys" IO_SHIELD_CGROUP_ROOT="$T/cg" IO_SHIELD_PROC="$PR" IO_SHIELD_RUN_DIR="$T/run" IO_SHIELD_ASSUME_ROOT=1 PATH="$B:$PATH" python3 -I "$SH" apply > "$T/out.w" 2>&1 ) & ap=$!
sleep 0.8; mid=$(scores 900 901 902); lockrelease; wait "$ap"; rc=$?
ok "a run that waits for the lock has written NOTHING while it is held, and applies once it is free" '[ "$mid" = "0 200 0 " ] && [ "$rc" -eq 0 ] && [ "$(scores 900 901 902)" = "-500 -500 -500 " ]'
# two applies and an off at the same moment: whatever the order, the end state is one of the two serial ones, and
# no score is left behind without a record (the failure the lock exists for)
for round in 1 2 3; do
  fixture; pids=()
  for v in apply apply off; do ( IO_SHIELD_CONF="$T/conf" IO_SHIELD_QOS_FILE="$T/qos" IO_SHIELD_SYSBLOCK="$T/sys" IO_SHIELD_CGROUP_ROOT="$T/cg" IO_SHIELD_PROC="$PR" IO_SHIELD_RUN_DIR="$T/run" IO_SHIELD_ASSUME_ROOT=1 PATH="$B:$PATH" python3 -I "$SH" "$v" > /dev/null 2>&1 ) & pids+=($!); done
  rcs=""; for p in "${pids[@]}"; do wait "$p"; rcs="$rcs$? "; done      # each run's own exit status (xreview #291 r2 finding 7): the lock serialises them, so each is 0, never 75 or 1
  orphan=0; for p in 900 901 902; do if [ "$(head -n 1 "$PR/$p/oom_score_adj")" = -500 ] && [ ! -e "$LG/$p" ]; then orphan=$((orphan + 1)); fi; done
  st="$(scores 900 901 902)"
  if [ "$rcs" = "0 0 0 " ] && [ "$orphan" -eq 0 ] && { [ "$st" = "0 200 0 " ] || [ "$st" = "-500 -500 -500 " ]; }; then pass "overlapping apply, apply and off (round $round): each exits 0, a serial end state ($st), and no score without its record"
  else fail "overlap round $round: exits '$rcs', scores '$st', $orphan score(s) without a record"; fi
done
ok "the lock's descriptor is close-on-exec: nothing the helper starts holds it" 'grep -q "os.open(LOCKF, os.O_WRONLY | os.O_CREAT | os.O_CLOEXEC" "$SH"'

echo "── the ledger is not something a user can plant ─────────────────"
fixture; mkdir -p -m 700 "$T/elsewhere"; chmod 700 "$T/elsewhere"; rm -rf "$T/elsewhere"/*; ln -s "$T/elsewhere" "$LG"; before=$(sig 900 901 902 $STAY); run_op apply
rc=$?; ok "a ledger path that is a SYMLINK is not trusted: exit 1, nothing is scored, nothing undone" '[ "$rc" -eq 1 ] && [ "$(sig 900 901 902 $STAY)" = "$before" ] && [ -z "$(ls "$T/elsewhere")" ]'
rm -f "$LG"
fixture; mkdir -p "$LG"; chmod 777 "$LG"; before=$(sig 900 901 902 $STAY); run_op apply
rc=$?; ok "a ledger directory that others can write is not trusted: exit 1, nothing is scored, nothing recorded" '[ "$rc" -eq 1 ] && [ "$(sig 900 901 902 $STAY)" = "$before" ] && [ -z "$(ls "$LG")" ]'
fixture; run_op apply; printf 'start=5000100 unit=lead-spire.scope score=0 prev=-999 uid=%s\n' "$(id -u)" > "$T/planted"; ln -s "$T/planted" "$LG/100"; echo garbage > "$LG/101"
printf 'start=5000302 unit=lead-spire.scope score=-500 prev=77 uid=%s\n' "$(( $(id -u) + 1 ))" > "$LG/302"; before=$(sig $STAY); run_op apply; run_op off
ok "a record that is a symlink, one that is garbage, and one for another uid are ignored: those processes are not written" '[ "$(sig $STAY)" = "$before" ]'
# the same two, aimed where a write COULD follow: at processes inside the lead unit holding their own negative score
fixture; run_op apply; printf 'start=5000903 unit=lead-spire.scope score=-900 prev=0 uid=%s\n' "$(id -u)" > "$T/planted"; ln -s "$T/planted" "$LG/903"; before=$(sig $STAY); run_op off
ok "a SYMLINKED record matching a process INSIDE the lead unit (903, its own -900): not read, the process not written" '[ "$(sig $STAY)" = "$before" ]'
fixture; run_op apply; printf 'start=5000904 unit=lead-spire.scope score=-500 prev=77 uid=%s\n' "$(( $(id -u) + 1 ))" > "$LG/904"; before=$(sig $STAY); run_op off
ok "a record carrying ANOTHER uid matching a process inside the lead unit (904, its own -500): not acted on" '[ "$(sig $STAY)" = "$before" ]'
if [ "$(id -u)" -ne 0 ]; then
  fixture; chmod 444 "$PR/901/oom_score_adj"; run_op apply; rc=$?
  ok "a score that cannot be written: exit 1, NO record is left for it (a record without its score is a later false undo), and the run STOPS there (the next process is not scored)" '[ "$rc" -eq 1 ] && [ ! -e "$LG/901" ] && [ "$(scores 900 901 902)" = "-500 200 0 " ] && [ ! -e "$LG/902" ]'
fi
# a PLANTED record that looks right, for a process in a unit that is not a lead unit: off must not write it
fixture; mkdir -p -m 700 "$LG"; printf 'start=5000302 unit=tmux-spawn-x.scope score=-500 prev=0 uid=%s\n' "$(id -u)" > "$LG/302"; before=$(sig $STAY); run_op off
ok "a record naming a unit that is not a lead unit (tmux-spawn-x.scope) writes nobody, though pid, start and score match" '[ "$(sig $STAY)" = "$before" ]'
fixture; mkdir -p -m 700 "$LG"; printf 'start=5000310 unit=lead-spire.scope score=-500 prev=0 uid=%s\n' "$(id -u)" > "$LG/310"; before=$(sig $STAY); run_op off; run_op apply
ok "a record that matches palace-daemon's pid, start and score (-500): NOT written, by off or apply (it is under /system.slice)" '[ "$(sig $STAY)" = "$before" ]'

echo "── who can be scored at all ─────────────────────────────────────"
fixture; run_op apply
ok "a lane's scope, a unit whose name only STARTS like it, the same name under another slice, and the parent slice earn nothing" '[ "$(scores 100 101 200 201 202)" = "0 0 0 0 0 " ]'
if python3 -I -c 'import os, sys; os.setxattr(sys.argv[1], "user.oomd_avoid", b"1")' "$XD" 2>/dev/null; then
  run_op apply; ok "a lane that MARKS its own scope (user.oomd_avoid) earns nothing" '[ "$(scores 100 101)" = "0 0 " ]'
fi
ok "no attribute is read anywhere in the tool, and no blanket reset is left in it" '! grep -q "getxattr\|oomd_avoid" "$SH" && ! grep -q "startswith(mine)\|wr_score(fd, \"0\")" "$SH"'
ok "the helper has exactly ONE place that writes a score back: behind still_in() on a fresh read, through a descriptor opened BEFORE that read" '[ "$(grep -c "wr(sf, r\[\"prev\"\])" "$SH")" = 1 ] && grep -B10 "wr(sf, r\[\"prev\"\])" "$SH" | grep -q "if not still_in(place(fd), want):" && grep -B10 "wr(sf, r\[\"prev\"\])" "$SH" | grep -q "sf = open_score(fd)"'
fixture; mv "$LD" "$LD.away"; ln -s "$LD.away" "$LD"; before=$(sig 900 901 902 $STAY); run_op apply; rm -f "$LD"; mv "$LD.away" "$LD"
ok "the unit path being a symlink (to a directory listing processes whose own cgroup IS the unit): nobody is scored" '[ "$(sig 900 901 902 $STAY)" = "$before" ] && [ ! -e "$LG/900" ]'
fixture; run_op apply; mv "$LD" "$LD.away"; ln -s "$LD.away" "$LD"; s=$(sig 900 901 902 $STAY); run_op off; rm -f "$LD"; mv "$LD.away" "$LD"
ok "off while the unit path is a symlink: no recorded score is written back (the unit cannot be placed), the records retired" '[ "$(sig 900 901 902 $STAY)" = "$s" ] && [ ! -e "$LG/900" ]' 
fixture; printf '900\n901\n903\n904\n200\n201\n' > "$LD/cgroup.procs"; before=$(sig $STAY); run_op apply
ok "listed in the unit but its own cgroup is lead-spire.scope-x, or lanes.slice/lead-spire.scope: not scored, not recorded" '[ "$(sig $STAY)" = "$before" ] && [ ! -e "$LG/200" ] && [ ! -e "$LG/201" ] && [ "$(scores 900)" = "-500 " ]'
fixture; mv "$LD" "$LD.away"; before=$(sig 900 901 902 $STAY); run_op apply; mv "$LD.away" "$LD"
ok "the unit not existing (the lead is down): nobody is scored" '[ "$(sig 900 901 902 $STAY)" = "$before" ]'
fixture; printf 'oomprotect %s lead-spire.scope -500\n' "$(( $(id -u) + 1 ))" > "$T/conf"; before=$(sig 900 901 902 $STAY); run_op apply; run_op off
ok "a line for another uid writes to none of this user's processes (apply and off)" '[ "$(sig 900 901 902 $STAY)" = "$before" ]'
O=$(getent passwd | awk -F: -v me="$(id -u)" '$3 != me {print $3; exit}'); OD="$T/cg/user.slice/user-$O.slice/user@$O.service/app.slice/lead-spire.scope"; mkdir -p "$OD"   # a uid WITH an account (its manager can be asked), so only the owner check can refuse below
fixture; fp 950 "/user.slice/user-$O.slice/user@$O.service/app.slice/lead-spire.scope" 0; echo 950 > "$OD/cgroup.procs"; printf 'oomprotect %s lead-spire.scope -500\n' "$O" > "$T/conf"; printf '/user.slice/user-%s.slice/user@%s.service/app.slice/lead-spire.scope\n' "$O" "$O" > "$T/cgof/lead-spire.scope"; run_op apply
ok "a process sitting in that uid's lead unit but OWNED by another user is not scored (the owner is read from /proc/<pid> itself)" '[ "$(scores 950)" = "0 " ] && [ ! -e "$LG/950" ]'
rm -rf "$T/cg/user.slice/user-$O.slice"
printf 'oomprotect %s lead-spire.scope -500\n' "$(id -u)" > "$T/conf"; fixture; run_op apply; run_op status
ok "status: who is in the unit (and which are not ours), the ledger, the left ones" 'grep -q "in:900=-500 901=-500 903=-900(not ours) 904=-500(not ours) 902=-500; recorded:900(lead-spire.scope) 901(lead-spire.scope) 902(lead-spire.scope); left the unit holding our score, NOT written:none" "$T/out"'
ok "owner, start time, cgroup and the write all go through one /proc/<pid> directory descriptor" 'grep -q "os.O_DIRECTORY" "$SH" && grep -q "dir_fd=fd" "$SH" && ! grep -q "stat -c %u" "$SH"'
for bad in "oomprotect $(id -u) -500" "oomprotect $(id -u) tmux-spawn-x.scope -500" "oomprotect $(id -u) app.slice -500" "oomprotect $(id -u) lead-spire.service -500" \
           "oomprotect $(id -u) ../lead-spire.scope -500" "oomprotect $(id -u) lead-spire.scope 100" "oomprotect $(id -u) lead-spire.scope -2000" "oomprotect jp lead-spire.scope -500" "oomprotect $(id -u) lead-spire.scope -500 extra"; do
  fixture; printf '%s\n' "$bad" > "$T/conf"; before=$(sig 900 $STAY); run_op apply; rc=$?
  if [ "$rc" -eq 22 ] && [ "$(sig 900 $STAY)" = "$before" ]; then pass "bad oomprotect line refused: $bad"; else fail "bad oomprotect '$bad': rc $rc"; fi
done

echo "── io-shield-accept: fails on an absent service, a restart, a change, or zero leads ──"
AC="$ROOT/scripts/host/io-shield-accept"
printf 'oomprotect %s lead-spire.scope -500\n' "$(id -u)" > "$T/conf"
run_ac() { local host=$1; shift; IO_SHIELD_ACCEPT_HOST="$host" IO_SHIELD_THROWAWAY_CONF="$T/tconf" IO_SHIELD_CONF="$T/conf" IO_SHIELD_QOS_FILE="$T/qos" IO_SHIELD_SYSBLOCK="$T/sys" IO_SHIELD_CGROUP_ROOT="$T/cg" IO_SHIELD_PROC="$PR" IO_SHIELD_RUN_DIR="$T/run" IO_SHIELD_ASSUME_ROOT=1 IO_SHIELD_BIN="${ACBIN:-$SH}" PATH="$B:$PATH" bash "$AC" "$@" > "$T/out" 2> "$T/err"; }
ok "the list in the script's table is the list in its header (familiar's four and serialhub's three, with their scores)" '[ "$(sed -n "/^  familiar)/s/.*MUST=\"\(.*\)\" ;;/\1/p" "$AC")" = "palace-daemon.service=-500 qwen3-coder.service=-500 familiar-loadguard.service=-800 donkey-llm.service=-100" ] && [ "$(sed -n "/^  serialhub)/s/.*MUST=\"\(.*\)\" ;;/\1/p" "$AC")" = "octoprint.service=-900 ustreamer.service=-900 ustreamer-builtin.service=-900" ] && for u in "palace-daemon.service        -500" "qwen3-coder.service          -500" "familiar-loadguard.service   -800" "donkey-llm.service           -100"; do grep -q "^#  *\(familiar  *\)\?$u" "$AC" || exit 1; done'
fixture; run_ac familiar "$(id -u)" apply; rc=$?
ok "familiar, apply: exit 0, each of its four services reported the same process, cgroup and score" '[ "$rc" -eq 0 ] && for u in "palace-daemon.service pid 310 -500" "qwen3-coder.service pid 311 -500" "familiar-loadguard.service pid 312 -800" "donkey-llm.service pid 313 -100"; do grep -q "^untouched  $u (same process, same cgroup)" "$T/out" || exit 1; done'
ok "…and it counted the leads: 3 processes scored and recorded in lead-spire.scope" 'grep -q "^lead unit  lead-spire.scope: 3 process(es) in it hold -500 with a ledger record of ours" "$T/out" && grep -q "^ACCEPT (apply on familiar): 4 named process(es) of 4 listed unit(s)" "$T/out"'
run_ac familiar "$(id -u)" off; rc=$?
ok "familiar, off: exit 0, the four the same, no recorded score left in the lead unit" '[ "$rc" -eq 0 ] && grep -q "^lead unit  lead-spire.scope: 0 process(es)" "$T/out" && grep -q "^ACCEPT (off on familiar)" "$T/out"'
fixture; rm -rf "$PR/312"; all=$(sig 900 901 902 $STAY 2>/dev/null); run_ac familiar "$(id -u)" apply; rc=$?
ok "a NAMED service is ABSENT (familiar-loadguard): exit 1, REJECT by name, and the helper was NOT run" '[ "$rc" -eq 1 ] && grep -q "^REJECT: familiar-loadguard.service is on this host.s list and has no process" "$T/out" && ! grep -q "== RUN" "$T/out" && [ "$(scores 900)" = "0 " ]'
fixture; echo -100 > "$PR/310/oom_score_adj"; run_ac familiar "$(id -u)" apply; rc=$?
ok "a named service at ANOTHER score before the run (palace-daemon -100, listed -500): exit 1, the helper not run" '[ "$rc" -eq 1 ] && grep -q "^REJECT: palace-daemon.service should hold -500 before the run and holds: 310=-100" "$T/out" && ! grep -q "== RUN" "$T/out"'
fixture; run_ac serialhub "$(id -u)" apply; rc=$?
ok "on serialhub the list is ITS three: ustreamer is absent in this fixture → exit 1 (never an ACCEPT with a named unit missing)" '[ "$rc" -eq 1 ] && grep -q "^REJECT: ustreamer.service is on this host.s list" "$T/out"'
fixture; run_ac katana "$(id -u)" apply; rc=$?
ok "a host with no list: refused (exit 2), nothing run" '[ "$rc" -eq 2 ] && grep -q "has no acceptance list" "$T/err" && [ "$(scores 900)" = "0 " ]'
fixture; IO_SHIELD_MUST_STAY="octoprint.service=-900" run_ac katana "$(id -u)" apply; rc=$?
ok "…with IO_SHIELD_MUST_STAY naming one: accepted against that list" '[ "$rc" -eq 0 ] && grep -q "^untouched  octoprint.service pid 314 -900" "$T/out"'
mkevil() { printf '#!/usr/bin/env bash\n%s\n' "$1" > "$T/evil-shield"; chmod +x "$T/evil-shield"; }
mkevil "echo 0 > \"$PR/310/oom_score_adj\""; fixture; ACBIN="$T/evil-shield" run_ac familiar "$(id -u)" apply; rc=$?
ok "not vacuous: a helper that RESETS palace-daemon is exit 1 and named" '[ "$rc" -eq 1 ] && grep -q "^REJECT: palace-daemon.service pid 310: score CHANGED -500 → 0" "$T/out"'
mkevil "echo \"310 (new one) S 1 310 310 0 -1 4194304 0 0 0 0 0 0 0 0 20 0 1 0 8888888 0 0\" > \"$PR/310/stat\""; fixture; ACBIN="$T/evil-shield" run_ac familiar "$(id -u)" apply; rc=$?
ok "a named service RESTARTED during the run (same pid number, another start time): exit 1, not 'untouched'" '[ "$rc" -eq 1 ] && grep -q "^REJECT: palace-daemon.service pid 310 is GONE or REPLACED after the run" "$T/out"'
mkevil "echo \"0::/user.slice/moved.scope\" > \"$PR/311/cgroup\""; fixture; ACBIN="$T/evil-shield" run_ac familiar "$(id -u)" apply; rc=$?
ok "a named service MOVED to another cgroup during the run: exit 1" '[ "$rc" -eq 1 ] && grep -q "^REJECT: qwen3-coder.service pid 311: cgroup CHANGED" "$T/out"'
mkevil "echo 0 > \"$PR/301/oom_score_adj\""; fixture; ACBIN="$T/evil-shield" run_ac familiar "$(id -u)" apply; rc=$?
ok "a score that is NOT a named unit's (the login session's -700) changed by the helper: exit 1 too" '[ "$rc" -eq 1 ] && grep -q "^REJECT: session-4.scope pid 301 (not a named unit" "$T/out"'
mkevil "true"; fixture; ACBIN="$T/evil-shield" run_ac familiar "$(id -u)" apply; rc=$?
ok "ZERO protected leads after apply (a helper that scored nobody): exit 1, though every service is untouched" '[ "$rc" -eq 1 ] && grep -q "^REJECT: ZERO protected processes in lead-spire.scope after apply" "$T/out" && grep -q "^untouched  palace-daemon.service" "$T/out"'
mkevil "mkdir -p -m 700 \"$LG\"; echo \"start=5000900 unit=lead-spire.scope score=-500 prev=0 uid=$(id -u)\" > \"$LG/900\""; fixture; ACBIN="$T/evil-shield" run_ac familiar "$(id -u)" apply; rc=$?
ok "a RECORD without its score (the lead's process still at 0) is not a protected lead: exit 1" '[ "$rc" -eq 1 ] && grep -q "^REJECT: ZERO protected processes" "$T/out"'
mkevil "mkdir -p -m 700 \"$LG\"; echo \"start=5000100 unit=lead-spire.scope score=-500 prev=0 uid=$(id -u)\" > \"$LG/100\"; echo -500 > \"$PR/100/oom_score_adj\""; fixture; ACBIN="$T/evil-shield" run_ac familiar "$(id -u)" apply; rc=$?
ok "a scored and recorded process OUTSIDE the lead unit (a lane's scope) is not a protected lead: exit 1" '[ "$rc" -eq 1 ] && grep -q "^REJECT: ZERO protected processes" "$T/out"' 
fixture; mv "$LD" "$LD.away"; run_ac familiar "$(id -u)" apply; rc=$?; mv "$LD.away" "$LD"
ok "the lead is DOWN (its unit does not exist): the real helper scores nobody → exit 1, zero leads" '[ "$rc" -eq 1 ] && grep -q "ZERO protected processes" "$T/out"'
fixture; printf 'device nvme0n1\n' > "$T/conf"; run_ac familiar "$(id -u)" apply; rc=$?; printf 'oomprotect %s lead-spire.scope -500\n' "$(id -u)" > "$T/conf"
ok "a config with NO oomprotect line for the uid: exit 1 (there is no lead to protect)" '[ "$rc" -eq 1 ] && grep -q "names no oomprotect unit" "$T/out"'
mkevil "exit 0"; fixture; run_op apply; ACBIN="$T/evil-shield" run_ac familiar "$(id -u)" off; rc=$?
ok "off that undid nothing (records still live in the unit): exit 1" '[ "$rc" -eq 1 ] && grep -q "still hold our score with a record after off" "$T/out"'
mkevil "exit 3"; fixture; ACBIN="$T/evil-shield" run_ac familiar "$(id -u)" apply; rc=$?
ok "a helper that fails: exit 2, no ACCEPT" '[ "$rc" -eq 2 ] && ! grep -q "^ACCEPT" "$T/out"'
bash "$AC" > /dev/null 2>&1; ok "io-shield-accept without arguments: exit 22" '[ "$?" -eq 22 ]'
bash "$AC" "$(id -u)" status > /dev/null 2>&1; ok "io-shield-accept with another verb: exit 22" '[ "$?" -eq 22 ]'


echo "── xreview #291 r1, finding by finding ──────────────────────────"
ME=$(id -u); OP="oomprotect $ME lead-spire.scope -500"
setconf() { printf '%s\n' "$@" > "$T/conf"; }
mkdir -p "$T/wnow"
# 1. unit weights and io.cost are in the ledger, record first; off undoes ONLY what is recorded
fixture; setconf "device nvme0n1" "unit foreign.service 20" "docker mempalace-db 20" "$OP"; echo "259:0 enable=1 ctrl=user rpct=50.00 rlat=9000 wpct=50.00 wlat=9000 min=10.00 max=100.00" > "$T/qos"; cp "$T/qos" "$T/qos.b"; : > "$LOG"; run_op off; rc=$?
ok "off WITHOUT a prior apply: a configured unit, container and device are NOT written (no set-property, io.cost.qos byte-identical), and it says so" '[ "$rc" -eq 0 ] && ! grep -q "set-property" "$LOG" && cmp -s "$T/qos" "$T/qos.b" && grep -q "foreign.service has no record of ours: not written" "$T/out" && grep -q "was not enabled by this tool (no record): not written" "$T/out"'
run_op on; echo 55 > "$T/wnow/foreign.service"; : > "$LOG"; run_op apply; rc=$?
ok "apply: a record for the unit, the container and the device BEFORE each is set: our weight, what it had before" '[ "$rc" -eq 0 ] && grep -qx "ours=20 prev=55" "$LG/unit.foreign.service" && grep -qx "ours=20 prev=unset" "$LG/unit.docker-$ID.scope" && grep -qx "prev=259:0 enable=1 ctrl=user rpct=50.00 rlat=9000 wpct=50.00 wlat=9000 min=10.00 max=100.00" "$LG/dev.259_0"'
echo "[not set]" > "$T/wnow/foreign.service"; : > "$LOG"; run_op off; rc=$?
ok "off: the recorded unit gets its PREVIOUS weight back (55), not just the default; the records are gone" '[ "$rc" -eq 0 ] && grep -qxF "systemctl set-property --runtime foreign.service IOWeight=" "$LOG" && grep -qxF "systemctl set-property --runtime foreign.service IOWeight=55" "$LOG" && [ ! -e "$LG/unit.foreign.service" ] && [ ! -e "$LG/dev.259_0" ]'
ok "off: the device gets the io.cost.qos line it had BEFORE us, not a blanket enable=0" 'cmp -s "$T/qos" "$T/qos.b"'
rm -f "$T/wnow/foreign.service"; run_op on; : > "$T/qos"; run_op apply; setconf "$OP"; : > "$LOG"; run_op off
ok "off undoes what is RECORDED even when the config no longer names it" 'grep -qxF "systemctl set-property --runtime foreign.service IOWeight=" "$LOG" && grep -qxF "259:0 enable=0" "$T/qos"'
fixture; run_op on; setconf "unit broken.service 20" "unit foreign.service 20"; : > "$LOG"; run_op apply; rc=$?
ok "a set-property that fails: exit 1, NO record of a setting that was not made, and the run stops (the next unit is not set)" '[ "$rc" -eq 1 ] && [ ! -e "$LG/unit.broken.service" ] && ! grep -q "foreign.service" "$LOG"'
# 2. the unit validator refuses the forbidden targets by the shape of the name, before ANY action
for badu in system.slice user.slice lead-spire.scope lane-alpha-12345678.scope dreamteam-proj.scope "user@$ME.service" systemd-journald.service lanes.slice; do
  fixture; run_op on; setconf "device nvme0n1" "unit $badu 20" "$OP"; : > "$T/qos"; : > "$LOG"; before=$(sig 900 901 902 $STAY); run_op apply; a=$?; run_op off; b=$?
  if [ "$a" -eq 22 ] && [ "$b" -eq 22 ] && [ ! -s "$T/qos" ] && ! grep -q "set-property" "$LOG" && [ "$(sig 900 901 902 $STAY)" = "$before" ] && [ ! -e "$LG" ]; then pass "unit $badu: refused (22) by apply AND off, before anything: the earlier device line is not applied, no score, no ledger"
  else fail "unit $badu: apply $a off $b qos [$(cat "$T/qos")] log [$(cat "$LOG")]"; fi
done
# 3. root runs are not steerable; the sudoers grant is in the diff and narrow
ok "as root the helper drops the environment and fixes PATH; the IO_SHIELD_* seams exist only in the not-root branch" 'grep -q "^    os.environ.clear()$" "$SH" && grep -q "/usr/sbin:/usr/bin:/sbin:/bin" "$SH" && [ "$(grep -c "os.environ" "$SH")" -eq 3 ] && grep -A3 "^if ROOT:$" "$SH" | grep -q "E = {}"'
SU="$ROOT/systemd/system/sudoers.d/dreamteam-io-shield.in"; sed 's/@USER@/someone/g' "$SU" > "$T/sudoers"
if command -v visudo > /dev/null 2>&1; then
  if visudo -cf "$T/sudoers" > /dev/null 2>&1; then pass "the sudoers file parses (visudo -cf)"; else fail "visudo rejects the sudoers file"; fi
  printf 'someone ALL=(root) NOPASSWD /bin/true\n' > "$T/sudoers.bad"; if visudo -cf "$T/sudoers.bad" > /dev/null 2>&1; then fail "visudo accepted a broken file: the check is vacuous"; else pass "…and visudo rejects a broken one (the check is not vacuous)"; fi
fi
ok "the grant is exactly the two read-only verbs of this one helper, to one user; apply, off and on are not in it" '[ "$(grep -v "^#" "$T/sudoers" | grep -c "NOPASSWD")" -eq 1 ] && grep -qx "someone ALL=(root) NOPASSWD: DT_IO_SHIELD" "$T/sudoers" && grep -qx "Cmnd_Alias DT_IO_SHIELD = /usr/local/sbin/dreamteam-io-shield status, /usr/local/sbin/dreamteam-io-shield --throwaway status" "$T/sudoers" && ! grep -v "^#" "$T/sudoers" | grep -qw "apply\|off\|on\|ALL$"'
ok "…with the environment reset, no setenv, and a fixed path" 'grep -qx "Defaults!DT_IO_SHIELD env_reset, !setenv, secure_path=\"/usr/sbin:/usr/bin:/sbin:/bin\"" "$T/sudoers"'
# 4. the ledger: durable publication, and a damaged ledger stops the run before anything
setconf "$OP"
damaged() { # damaged <label> <command that damages the ledger after an apply>
  fixture; run_op on; run_op apply; eval "$2"; all=$(sig 900 901 902 $STAY); snap=$(ls -la "$LG" | md5sum); run_op off; a=$?
  if [ "$a" -eq 1 ] && [ "$(sig 900 901 902 $STAY)" = "$all" ] && [ ! -e "$T/run/off" ] && [ "$(ls -la "$LG" | md5sum)" = "$snap" ] && grep -q "ledger" "$T/err"; then pass "damaged ledger ($1): off exits 1, writes NO score back (not even the intact records'), no stamp, the ledger untouched"
  else fail "damaged ledger ($1): rc $a scores $(scores 900 901 902) stamp $(ls "$T/run" | tr '\n' ' ') err [$(head -c 150 "$T/err")]"; fi
  run_op apply; a=$?
  if [ "$a" -eq 1 ] && [ "$(sig 900 901 902 $STAY)" = "$all" ]; then pass "damaged ledger ($1): apply exits 1 too, nobody scored"; else fail "damaged ledger ($1): apply rc $a"; fi
}
damaged "a HALF-WRITTEN record" 'printf "start=5000900 unit=lead-spi" > "$LG/900"'
damaged "a record without its newline" 'printf "start=5000900 unit=lead-spire.scope score=-500 prev=0 uid=%s" "$ME" > "$LG/900"'
damaged "a record with a field too many" 'printf "start=5000900 unit=lead-spire.scope score=-500 prev=0 uid=%s extra=1\n" "$ME" > "$LG/900"'
damaged "an empty record" ': > "$LG/901"'
damaged "an entry of an unknown name" 'echo hello > "$LG/notes"'
damaged "a record that is a symlink" 'printf "start=5000903 unit=lead-spire.scope score=-900 prev=0 uid=%s\n" "$ME" > "$T/planted"; ln -s "$T/planted" "$LG/903"'
damaged "a directory where a record should be" 'mkdir "$LG/905"'
damaged "left/ replaced by a file" ': > "$LG/left"'
damaged "a half-written unit record" 'printf "ours=20 pre" > "$LG/unit.foreign.service"'
fixture; run_op on; run_op apply; echo junk > "$LG/.900.tmp"; run_op off; rc=$?
ok "a leftover temp file of an interrupted publish is no record and no damage: off runs" '[ "$rc" -eq 0 ] && [ "$(scores 900 901 902)" = "0 200 0 " ]'
if command -v strace > /dev/null 2>&1 && strace -o /dev/null true 2> /dev/null; then
  fixture; run_op on
  IO_SHIELD_CONF="$T/conf" IO_SHIELD_QOS_FILE="$T/qos" IO_SHIELD_SYSBLOCK="$T/sys" IO_SHIELD_CGROUP_ROOT="$T/cg" IO_SHIELD_PROC="$PR" IO_SHIELD_RUN_DIR="$T/run" IO_SHIELD_ASSUME_ROOT=1 PATH="$B:$PATH" strace -f -o "$T/strace" -e trace=fsync,renameat,rename,renameat2,write python3 -I "$SH" apply > /dev/null 2>&1
  # for each of the three records: the record's bytes written, fsync of the file, the rename, fsync of the directory, and only THEN the score
  seq=$(grep -E 'fsync\(|rename|write\([0-9]+, "(start=|-500)' "$T/strace" | sed -E 's/^[0-9]+ +//; s/\(.*//' | tr '\n' ' ')
  ok "publication is durable, in this order for every record: write, fsync(file), rename, fsync(directory), and only then the score ($(grep -c 'fsync(' "$T/strace") fsyncs for 3 records)" '[ "$(grep -c "fsync(" "$T/strace")" -eq 6 ] && [ "$seq" = "write fsync rename fsync write write fsync rename fsync write write fsync rename fsync write " ]'
fi
# 5. EACCES / EIO are not absence: the record is kept and the run stops before the next change
if [ "$ME" -ne 0 ]; then
  fixture; run_op on; run_op apply; chmod 000 "$PR/901"; run_op off; rc=$?; chmod 755 "$PR/901"
  ok "a recorded process that cannot be LOOKED AT (EACCES): exit 1, its record KEPT (it is not 'gone'), and the run stops: the next record is not undone" '[ "$rc" -eq 1 ] && [ -e "$LG/901" ] && [ "$(scores 900 901 902)" = "0 -500 -500 " ] && [ -e "$LG/902" ] && grep -q "not known to be gone" "$T/err"'
  fixture; run_op on; run_op apply; chmod 000 "$PR/901/oom_score_adj"; run_op off; rc=$?; chmod 644 "$PR/901/oom_score_adj"
  ok "a recorded process whose score cannot be READ: exit 1, record kept, run stopped" '[ "$rc" -eq 1 ] && [ -e "$LG/901" ] && [ -e "$LG/902" ]'
  fixture; run_op on; run_op apply; chmod 500 "$LG"; run_op off; rc=$?; chmod 700 "$LG"
  ok "a record that cannot be DELETED: exit 1 and the run stops at once (no further score is written back)" '[ "$rc" -eq 1 ] && [ "$(scores 901 902)" = "-500 -500 " ] && grep -q "cannot remove the record" "$T/err"'
  fixture; run_op on; chmod 000 "$PR/901"; run_op apply; rc=$?; chmod 755 "$PR/901"
  ok "apply: a process in the unit that cannot be looked at stops the run (exit 1); it is not skipped as absent" '[ "$rc" -eq 1 ] && [ ! -e "$LG/902" ]'
fi
fixture; run_op on; setconf "unit failing.service 20" "unit foreign.service 20"; : > "$LOG"; run_op apply; rc=$?
ok "a systemctl show that FAILS is not 'not loaded': exit 1, nothing set on that unit or on the next" '[ "$rc" -eq 1 ] && ! grep -q "set-property" "$LOG" && ! grep -q "is not loaded now" "$T/out" && grep -q "its state is unknown" "$T/err"'
setconf "$OP"
# 6. the placement is read again immediately before the write (and once after a new score)
# A NEW PIPE FOR EVERY ANSWER, so no answer can reach a reader that already has another one. The writer's open returns
# only when the helper has opened this FIFO for reading (the condition it waits on); while that reader is still waiting
# for its bytes, the next look's pipe is renamed over the path, and only then is the answer written. However long the
# reader holds its end, its next open is the new pipe (the fixed 0.1 s pause this replaces lost or merged answers on a
# loaded host: audit 2026-12-27). After the last answer the path is an empty regular file, so a look too many reads
# nothing and fails the case instead of blocking. A helper that looks too FEW times leaves the writer blocked in open:
# the kill after run_op ends it.
seqcg() { local f="$PR/$1/cgroup"; shift; rm -f "$f" "$f.next"; mkfifo "$f"
  ( while [ "$#" -gt 0 ]; do c=$1; shift; { if [ "$#" -gt 0 ]; then mkfifo "$f.next"; else : > "$f.next"; fi; mv -f "$f.next" "$f"; echo "0::$c"; } > "$f"; done ) & SEQ=$!; }
IN="/$UM/app.slice/lead-spire.scope"
# SEQ_READER=1 runs the helper through this mock reader: the SAME helper (run_path), with two things added to its reads
# from outside. READER_DELAY holds every FIFO read end open that many seconds after its answer was read (what a loaded
# host does to a reader). The alarm is the case's deadline: a helper left waiting for an answer that never comes dies
# (exit 142) and the case FAILS; it does not hang the suite.
cat > "$T/seqread.py" <<'PY'
import os, runpy, signal, stat, sys, time
delay, real = float(os.environ.get("READER_DELAY", "0")), os.read
def read(fd, n):
    data = real(fd, n)
    if stat.S_ISFIFO(os.fstat(fd).st_mode):
        time.sleep(delay)
    return data
os.read = read
signal.alarm(60)
sys.argv = sys.argv[1:]
runpy.run_path(sys.argv[0], run_name="__main__")
PY
fixture; run_op on; run_op apply; seqcg 901 "$IN" "/system.slice/adopted.service"; s=$(sig 901); run_op off; rc=$?; kill "$SEQ" 2>/dev/null; wait "$SEQ" 2>/dev/null
ok "off: a process that is in its lead unit at the first look and under /system.slice at the look just before the write is NOT written; its record is retired" '[ "$rc" -eq 0 ] && [ "$(sig 901)" = "$s" ] && [ -f "$LG/left/901.5000901" ] && [ "$(scores 900 902)" = "0 0 " ]'
fixture; run_op on; seqcg 901 "$IN" "/$UM/app.slice/tmux-spawn-x.scope"; s=$(sig 901); run_op apply; rc=$?; kill "$SEQ" 2>/dev/null; wait "$SEQ" 2>/dev/null
ok "apply: a process that leaves between the first look and the look just before the write is NOT scored, and no record of it remains" '[ "$rc" -eq 0 ] && [ "$(sig 901)" = "$s" ] && [ ! -e "$LG/901" ] && [ "$(scores 900 902)" = "-500 -500 " ]'
fixture; run_op on; seqcg 901 "$IN" "$IN" "/system.slice/adopted.service"; run_op apply; rc=$?; kill "$SEQ" 2>/dev/null; wait "$SEQ" 2>/dev/null
ok "apply: a process that leaves DURING the write is found at the look after it: its record is retired at once and the run says so (2 scored, 1 left)" '[ "$rc" -eq 0 ] && [ ! -e "$LG/901" ] && [ -f "$LG/left/901.5000901" ] && grep -q "2 process(es) scored -500 and recorded; 2 in the unit left as found (a negative score we did not write: inherited from a scored parent or set by someone else; not recorded, not undone); 1 of ours have LEFT" "$T/out"'
fixture; run_op on; seqcg 901 "$IN" "$IN" "/system.slice/adopted.service"; SEQ_READER=1 READER_DELAY=1 run_op apply; rc=$?; kill "$SEQ" 2>/dev/null; wait "$SEQ" 2>/dev/null
ok "apply: …and the same with a SLOW reader (each read end held open 1 s after its answer): every look still gets its own answer, in order" '[ "$rc" -eq 0 ] && [ ! -e "$LG/901" ] && [ -f "$LG/left/901.5000901" ] && grep -q "2 process(es) scored -500 and recorded" "$T/out" && grep -q "1 of ours have LEFT" "$T/out"'
ok "the header states the boundary of a write (the descriptor opened before the check, systemd's cgroup, the look after) and no longer claims the window cannot be fenced" 'grep -q "THE BOUNDARY OF A WRITE" "$SH" && grep -q "OPENED through that descriptor BEFORE the check" "$SH" && grep -q "AS SYSTEMD REPORTS IT" "$SH" && ! grep -q "WHAT THAT IS NOT" "$SH"'
# 7. first use is a throwaway unit, by construction
fixture; run_op on; rm -f "$T/accepted"; : > "$LOG"; before=$(sig 900 901 902 $STAY); run_op apply; rc=$?
ok "production apply WITHOUT the acceptance flag: exit 3, nothing scored, no ledger, nothing set" '[ "$rc" -eq 3 ] && [ "$(sig 900 901 902 $STAY)" = "$before" ] && [ ! -e "$LG" ] && [ ! -s "$LOG" ] && grep -q "NOT ACCEPTED on this host" "$T/err"'
printf 'sha256=%s\n' "$(printf x | sha256sum | cut -d" " -f1)" > "$T/accepted"; chmod 600 "$T/accepted"; run_op apply; rc=$?
ok "…with a flag for ANOTHER helper (another sha256): exit 3" '[ "$rc" -eq 3 ] && [ ! -e "$LG" ]'
accept_flag; chmod 666 "$T/accepted"; run_op apply; rc=$?; ok "…with a flag others can write: exit 3" '[ "$rc" -eq 3 ] && [ ! -e "$LG" ]'
accept_flag; mv "$T/accepted" "$T/accepted.real"; ln -s "$T/accepted.real" "$T/accepted"; run_op apply; rc=$?; rm -f "$T/accepted" "$T/accepted.real"
ok "…with a flag that is a symlink: exit 3" '[ "$rc" -eq 3 ] && [ ! -e "$LG" ]'
run_op status; rc=$?; ok "status says the host is not accepted; off and on need no flag" '[ "$rc" -eq 0 ] && grep -q "^NOT ACCEPTED on this host" "$T/out"'
TD="$T/cg/$UM/app.slice/lead-throwaway-a1.scope"; mkdir -p "$TD"; TLG="$T/run/ledger-throwaway"
tfix() { fixture; rm -rf "$TLG" "$T/run/off-throwaway"; fp 950 "/$UM/app.slice/lead-throwaway-a1.scope" 0; fp 951 "/$UM/app.slice/lead-throwaway-a1.scope" 0; printf '950\n951\n' > "$TD/cgroup.procs"; printf 'oomprotect %s lead-throwaway-a1.scope -500\n' "$ME" > "$T/tconf"; }
tfix; before=$(sig 900 901 902 $STAY); run_op --throwaway apply; rc=$?
ok "--throwaway apply needs NO flag: it scores the throwaway unit only, in its OWN ledger; the production unit and ledger are untouched" '[ "$rc" -eq 0 ] && [ "$(scores 950 951)" = "-500 -500 " ] && [ -e "$TLG/950" ] && [ ! -e "$LG" ] && [ "$(sig 900 901 902 $STAY)" = "$before" ]'
run_op --throwaway off; rc=$?
ok "--throwaway off undoes it, with its own stamp" '[ "$rc" -eq 0 ] && [ "$(scores 950 951)" = "0 0 " ] && [ -e "$T/run/off-throwaway" ] && [ ! -e "$T/run/off" ]'
for badt in "oomprotect $ME lead-spire.scope -500" "device nvme0n1" "unit foreign.service 20" "docker mempalace-db 20" "oomprotect $ME lead-throwaway-.scope -500" "oomprotect $ME lead-throwaway-A.scope -500"; do
  tfix; printf '%s\n' "$badt" > "$T/tconf"; : > "$T/qos"; : > "$LOG"; before=$(sig 900 901 902 950 951 $STAY); run_op --throwaway apply; rc=$?
  if [ "$rc" -eq 22 ] && [ "$(sig 900 901 902 950 951 $STAY)" = "$before" ] && [ ! -s "$T/qos" ] && [ ! -s "$LOG" ]; then pass "a throwaway config may hold nothing but lead-throwaway-<name>.scope lines: refused: $badt"; else fail "throwaway config '$badt': rc $rc"; fi
done
tfix; setconf "oomprotect $ME lead-throwaway-a1.scope -500"; accept_flag; run_op apply; rc=$?; setconf "$OP"
ok "a PRODUCTION config may not name a throwaway unit: refused (22)" '[ "$rc" -eq 22 ] && [ "$(scores 950)" = "0 " ]'
# io-shield-accept throwaway: the only writer of the flag
tfix; rm -f "$T/accepted"; run_ac familiar "$ME" throwaway; rc=$?
ok "io-shield-accept throwaway: a whole apply and a whole off on the throwaway unit, the four services untouched in both, exit 0" '[ "$rc" -eq 0 ] && [ "$(grep -c "^untouched  palace-daemon.service pid 310 -500" "$T/out")" -eq 2 ] && grep -q "^lead unit  lead-throwaway-a1.scope: 2 process(es) in it hold -500" "$T/out" && grep -q "^ACCEPT (throwaway on familiar)" "$T/out" && [ "$(scores 950 951)" = "0 0 " ]'
ok "…and ONLY THEN the flag: the sha256 of the helper that was run, 0600" 'grep -qx "sha256=$(sha256sum "$SH" | cut -d" " -f1)" "$T/accepted" && [ "$(stat -c %a "$T/accepted")" = 600 ]'
run_op on; run_op apply; rc=$?; ok "…after which production apply is allowed" '[ "$rc" -eq 0 ] && [ "$(scores 900)" = "-500 " ]'
# #307: a throwaway acceptance ends with its off, whose stamp made the NEXT throwaway apply a no-op (familiar 2026-11-29
# 01:01: the second acceptance on the host REJECTed "ZERO protected processes"). Twice in a row, no fixture reset between:
# the second run clears the stamp itself and ACCEPTs; the flag is written again.
tfix; rm -f "$T/accepted"; run_ac familiar "$ME" throwaway; rc1=$?; [ -e "$T/run/off-throwaway" ] && st=stamp || st=nostamp; run_ac familiar "$ME" throwaway; rc2=$?
ok "io-shield-accept throwaway TWICE IN A ROW on one host (the first one's off-stamp still there: $st): the second ACCEPTs too, scores the throwaway unit again, writes the flag again" '[ "$rc1" -eq 0 ] && [ "$st" = stamp ] && [ "$rc2" -eq 0 ] && grep -q "^== ON: .* --throwaway on (on: the stamp is gone" "$T/out" && grep -q "^lead unit  lead-throwaway-a1.scope: 2 process(es) in it hold -500" "$T/out" && grep -q "^ACCEPT (throwaway on familiar)" "$T/out" && grep -qx "sha256=$(sha256sum "$SH" | cut -d" " -f1)" "$T/accepted" && [ "$(scores 950 951)" = "0 0 " ]'
ok "…and the throwaway path clears ONLY its own stamp: a production off-stamp survives a throwaway acceptance" ': > "$T/run/off"; run_ac familiar "$ME" throwaway; [ "$?" -eq 0 ] && [ -e "$T/run/off" ] && [ -e "$T/run/off-throwaway" ]'
rm -f "$T/run/off"
# the production acceptance after a production off: apply does nothing under the stamp; that is named, with the step that ends it, not reported as "the lead was not scored"
fixture; run_op on; run_op apply; run_op off; [ -e "$T/run/off" ] || fail "fixture: no production off-stamp"; run_ac familiar "$ME" apply; rc=$?
ok "io-shield-accept apply while the production off-stamp is present: REJECT naming the stamp and 'on', not 'ZERO protected processes'" '[ "$rc" -eq 1 ] && grep -q "^REJECT: the helper.s off-stamp is present (an earlier .off.), so apply did nothing: when the rollback is over, run .* on. first" "$T/out" && ! grep -q "ZERO protected" "$T/out"'
rm -f "$T/run/off"
tfix; rm -rf "$PR/312"; run_ac familiar "$ME" throwaway; rc=$?
ok "accept throwaway with a named service ABSENT: exit 1, the helper not run, NO flag (the earlier flag is removed too)" '[ "$rc" -eq 1 ] && ! grep -q "== RUN" "$T/out" && [ ! -e "$T/accepted" ]'
mkevil 'case "$*" in *apply*) exec python3 -I "'"$SH"'" "$@" ;; *) exit 0 ;; esac'; tfix; ACBIN="$T/evil-shield" run_ac familiar "$ME" throwaway; rc=$?
ok "accept throwaway where the off undoes nothing: exit 1, NO flag" '[ "$rc" -eq 1 ] && grep -q "still hold our score with a record after off" "$T/out" && [ ! -e "$T/accepted" ]'
mkevil 'case "$*" in *apply*) exec python3 -I "'"$SH"'" "$@" ;; *) echo 0 > "'"$PR"'/950/oom_score_adj"; echo 0 > "'"$PR"'/951/oom_score_adj"; exit 0 ;; esac'; tfix; ACBIN="$T/evil-shield" run_ac familiar "$ME" throwaway; rc=$?
ok "accept throwaway where the off resets the scores but leaves its records in the ledger: exit 1, NO flag" '[ "$rc" -eq 1 ] && grep -q "after the throwaway off the ledger still holds" "$T/out" && [ -e "$TLG/950" ] && [ ! -e "$T/accepted" ]'
mkevil 'exit 0'; tfix; ACBIN="$T/evil-shield" run_ac familiar "$ME" throwaway; rc=$?
ok "accept throwaway where nobody was scored: exit 1 (zero leads), NO flag" '[ "$rc" -eq 1 ] && grep -q "ZERO protected processes" "$T/out" && [ ! -e "$T/accepted" ]'
ok "as root the acceptance script drops IO_SHIELD_* and fixes PATH (it then runs the INSTALLED helper only)" 'grep -q "for v in \$(compgen -v | grep .^IO_SHIELD_. || true); do unset \"\$v\"; done" "$AC" && grep -q "PATH=/usr/sbin:/usr/bin:/sbin:/bin; export PATH" "$AC"'
accept_flag; setconf "$OP"
# the installer: the one way onto a host, and the gate on the timer
IN_="$ROOT/scripts/host/io-shield-install"; IR="$T/iroot"
run_in() { IO_SHIELD_ASSUME_ROOT=1 IO_SHIELD_INSTALL_ROOT="$IR" PATH="${INPATH:+$INPATH:}$B:$PATH" bash "$IN_" "$@" > "$T/out" 2> "$T/err"; }
iflag() { mkdir -p "$IR/var/lib/dreamteam"; printf 'sha256=%s\nhost=x\n' "$(sha256sum "${1:-$IR/usr/local/sbin/dreamteam-io-shield}" | cut -d" " -f1)" > "$IR/var/lib/dreamteam/io-shield.accepted"; chmod 600 "$IR/var/lib/dreamteam/io-shield.accepted"; }
if command -v visudo > /dev/null 2>&1; then
  rm -rf "$IR"; : > "$LOG"; run_in someone; rc=$?
  ok "install: the helper, the acceptance script (0755), the two units (0644) and the sudoers file (0440, the user's name in it)" '[ "$rc" -eq 0 ] && cmp -s "$SH" "$IR/usr/local/sbin/dreamteam-io-shield" && [ "$(stat -c %a "$IR/usr/local/sbin/dreamteam-io-shield")" = 755 ] && cmp -s "$AC" "$IR/usr/local/sbin/dreamteam-io-shield-accept" && [ -f "$IR/etc/systemd/system/dreamteam-io-shield.timer" ] && [ "$(stat -c %a "$IR/etc/sudoers.d/dreamteam-io-shield")" = 440 ] && grep -qx "someone ALL=(root) NOPASSWD: DT_IO_SHIELD" "$IR/etc/sudoers.d/dreamteam-io-shield"'
  ok "install WITHOUT an acceptance: the timer is not enabled; it is DISABLED, and the next step is named" '! grep -q "systemctl enable" "$LOG" && grep -qxF "systemctl disable --now dreamteam-io-shield.timer" "$LOG" && grep -q "dreamteam-io-shield-accept <uid> throwaway" "$T/out"'
  : > "$LOG"; run_in someone --enable; rc=$?
  ok "install --enable without the flag: REFUSED (exit 3), no enable" '[ "$rc" -eq 3 ] && ! grep -q "systemctl enable" "$LOG"'
  iflag "$AC"; : > "$LOG"; run_in someone --enable; rc=$?
  ok "install --enable with a flag for ANOTHER helper: refused (3), the timer disabled" '[ "$rc" -eq 3 ] && ! grep -q "systemctl enable" "$LOG" && grep -qxF "systemctl disable --now dreamteam-io-shield.timer" "$LOG"'
  iflag; chmod 666 "$IR/var/lib/dreamteam/io-shield.accepted"; : > "$LOG"; run_in someone --enable; rc=$?
  ok "install --enable with a flag others can write: refused (3)" '[ "$rc" -eq 3 ] && ! grep -q "systemctl enable" "$LOG"'
  iflag; mv "$IR/var/lib/dreamteam/io-shield.accepted" "$T/fl"; ln -s "$T/fl" "$IR/var/lib/dreamteam/io-shield.accepted"; : > "$LOG"; run_in someone --enable; rc=$?; rm -f "$IR/var/lib/dreamteam/io-shield.accepted"
  ok "install --enable with a flag that is a symlink: refused (3)" '[ "$rc" -eq 3 ] && ! grep -q "systemctl enable" "$LOG"'
  iflag; : > "$LOG"; run_in someone; rc=$?
  ok "install with a valid flag but no --enable: the timer is left as it is" '[ "$rc" -eq 0 ] && ! grep -q "systemctl enable\|systemctl disable" "$LOG"'
  : > "$LOG"; run_in someone --enable; rc=$?
  ok "install --enable with the flag for the installed helper: the timer is enabled" '[ "$rc" -eq 0 ] && grep -qxF "systemctl enable --now dreamteam-io-shield.timer" "$LOG"'
  mkdir -p "$T/novisudo"; printf '#!/bin/sh\nexit 1\n' > "$T/novisudo/visudo"; chmod +x "$T/novisudo/visudo"; rm -rf "$IR"; INPATH="$T/novisudo" run_in someone; rc=$?
  ok "a sudoers file visudo does not accept: exit 2 and NOTHING is installed" '[ "$rc" -eq 2 ] && [ ! -e "$IR/usr/local/sbin/dreamteam-io-shield" ] && [ ! -e "$IR/etc/sudoers.d/dreamteam-io-shield" ]'
fi
for badw in "" "Some One" "root;id" "../x"; do IO_SHIELD_ASSUME_ROOT=1 IO_SHIELD_INSTALL_ROOT="$IR" bash "$IN_" $badw > /dev/null 2>&1; [ "$?" -eq 22 ] && pass "installer: bad user name refused: '${badw}'" || fail "installer accepted user '$badw'"; done
if [ "$ME" -ne 0 ]; then bash "$IN_" someone > /dev/null 2>&1; ok "installer without root: exit 2" '[ "$?" -eq 2 ]'; fi
ok "the timer's service needs BOTH the config and the acceptance flag" 'grep -qx "ConditionPathExists=/etc/dreamteam/io-shield.conf" "$ROOT/systemd/system/dreamteam-io-shield.service" && grep -qx "ConditionPathExists=/var/lib/dreamteam/io-shield.accepted" "$ROOT/systemd/system/dreamteam-io-shield.service"'
ok "the installer parses" 'bash -n "$IN_"'

echo "── xreview #291 r2, finding by finding ──────────────────────────"
setconf "$OP"
# 1 + 7. THE BOUNDARY: the write descriptor is opened before the check, and the process ending at the check or at the
# write is seen through it: nothing is counted, no record stays.
# fence <pid> <current score> <cgroup|stat> <answer 1> <answer 2> <answer 3 or ""> [-- <command run between the looks>]
# A DETERMINISTIC answering server for ONE process's cgroup or stat file (the other stays a regular file). The helper's
# reads come in a fixed order: the first look (stat, cgroup, then the score), the open of the write descriptor, the
# look before the write, the write, the look after the write. The score file is a FIFO too, so every step is a
# barrier: the score answer pairs only once the first look's read has been CLOSED; the write descriptor pairs with
# the server's reader; answer 2 is handed over on the open of the look before the write, after <command> has run;
# the write lands in the server's reader and is saved in $T/wrote (empty when nothing was written); answer 3 on the
# look after it. No sleep anywhere, so no load can reorder it (the seqcg servers above answer through one new pipe per
# look; their round-2 form paced itself with sleeps, and the round-3 suite saw it flake under six parallel runs). An answer that is never asked for leaves the
# server waiting; seqend ends it once the helper has returned.
# Round 6 (xreview r5, two fixture findings):
#   • every blocking step of the server (each FIFO open, the read of the write) runs under a WATCHDOG (fence_arm /
#     fence_disarm, $FT seconds each). On expiry the step's name goes to $T/fence.expired, the server is killed, and
#     the helper is RELEASED: each FIFO is held open read-write for a moment (an open the helper is blocked in
#     returns at once: an O_RDWR open of a FIFO never blocks and pairs with any waiting opener), replaced at its path
#     by an empty regular file (no later look of the helper can block), then let go (a pending read ends, a pending
#     write fails). The helper returns on its own, the assertion fails on what it did, and seqend names the expired
#     step. A server and a helper waiting on each other (the shape of this PR's 22-minute hang) end within $FT.
#   • a write the helper's os.write returned from is QUEUED in the FIFO, not yet saved: the server ACKS on $T/ack
#     once $T/wrote is written, and fenceend reads that ack with a bounded read -t BEFORE seqend kills the server.
#     This shell holds the ack FIFO open read-write for the whole exchange, so the ack cannot be lost. Controls for
#     both are in the round-6 section below.
FT=${IO_SHIELD_FENCE_TIMEOUT:-20}
#   * LOAD-PROOF WATCHDOG (row 08e941f): the watchdog only has to tell a DEADLOCK (forever) from a slow helper, so its
#     bound grows with the host's load: on a loaded serialhub (load 7 to 9, other lanes running pytest) the helper did
#     not reach its first FIFO open within the fixed 20 s, the watchdog expired at "open cgroup for the first look",
#     and three assertions failed with it (the LANDS case, its fence line, and the off case). fence_ft is the base
#     (IO_SHIELD_FENCE_TIMEOUT, default 20 s) + 10 s per unit of the 1-minute load average (/proc/loadavg), read at
#     each fence. A real deadlock still ends, a little later. The controls that PIN the watchdog set FT_NOPAD=1 and
#     their own FT (2 s): they test expiry itself and must not scale.
fence_ft() { local l; l=$(cut -d. -f1 /proc/loadavg 2>/dev/null); case "$l" in ''|*[!0-9]*) l=0 ;; esac; echo $(( ${IO_SHIELD_FENCE_TIMEOUT:-20} + 10 * l )); }
fence_arm() {   # fence_arm <server pid> <step>: run in the server, right before one blocking step; fence_disarm right after it
  ( trap 'kill "$s" 2>/dev/null; exit 0' TERM; sleep "$FT" & s=$!; wait "$s" 2>/dev/null; kill -0 "$1" 2>/dev/null || exit 0
    echo "$2" > "$T/fence.expired"; kill "$1" 2>/dev/null; local x
    for x in "$FF" "$FS"; do { rm -f "$x"; : > "$x"; sleep 1; } 8<> "$x" 2>/dev/null || { rm -f "$x"; : > "$x"; } 2>/dev/null; done ) & echo $! > "$T/fence.wd"; }
fence_disarm() { local w; w=$(cat "$T/fence.wd" 2>/dev/null) || return 0; kill "$w" 2>/dev/null; wait "$w" 2>/dev/null; rm -f "$T/fence.wd"; }
stl() { echo "$1 (fixture) S 1 $1 $1 0 -1 4194304 0 0 0 0 0 0 0 0 20 0 1 0 $2 0 0"; }
fence() { local p=$1 cur=$2 fname=$3 a1=$4 a2=$5 a3=$6; [ -n "${FT_NOPAD:-}" ] || FT=$(fence_ft); local d="$PR/$p" f="$PR/$p/$fname"; shift 6; [ "${1:-}" = -- ] && shift; : > "$T/wrote"
  FF="$f"; FS="$d/oom_score_adj"; rm -f "$f" "$d/oom_score_adj" "$T/fence.expired" "$T/fence.wd" "$T/ack" "$T/hold" "$T/hold3"; mkfifo "$f" "$d/oom_score_adj" "$T/ack" "$T/hold" "$T/hold3"; exec 5>&- 2>/dev/null; exec 5<> "$T/ack"
  ( S=$BASHPID
    fence_arm "$S" "open $fname for the first look"; printf '%s\n' "$a1" > "$f"; fence_disarm
    fence_arm "$S" "open oom_score_adj for the first look's score read"; echo "$cur" > "$d/oom_score_adj"; fence_disarm
    fence_arm "$S" "open oom_score_adj as the reader of the write descriptor"; exec 4< "$d/oom_score_adj"; fence_disarm
    fence_arm "$S" "open $fname for the look before the write"; exec 3> "$f"; fence_disarm; "$@"; printf '%s\n' "$a2" >&3
    # HAND-OFF (row fb143f9): when a third answer follows, the writer on <f> STAYS OPEN from the look before the write until
    # the look after it, and the server opens its own read end beside it (fd 6, never read). Closing the writer here let the
    # helper's NEXT open of <f> (the look after the write, which follows the write at once) pair with this stale writer
    # while it was still open, return at once, and read EOF (an empty stat or cgroup) when the server's close landed first:
    # an empty read at the look after the write (measured under load 7 to 14: the helper's open took 0.000 s and the read
    # came back empty, 7 tracebacks in 5 runs). With the writer held, that open pairs with it, the read blocks until the
    # third answer is written (a held writer is never EOF), and fd 6 keeps the pipe alive so the write cannot hit EPIPE
    # when it comes before the helper's open.
    if [ -n "$a3" ]; then exec 6< "$f"; else exec 3>&-; fi
    fence_arm "$S" "read the write"; IFS= read -r -t "$((FT * 2))" v <&4 || true; fence_disarm
    [ -z "${FENCE_HOLD:-}" ] || { fence_arm "$S" "the control's barrier before the save (FENCE_HOLD)"; IFS= read -r -t "$((FT * 2))" go < "$T/hold" || true; fence_disarm; }
    printf '%s' "$v" > "$T/wrote"; echo saved >&5
    [ -z "$a3" ] || { printf '%s\n' "$a3" >&3; exec 7<> "$T/hold3"; IFS= read -r -t "$((FT * 2))" _ <&7 || true; }; exec 4<&- ) & SEQ=$!; }
seqend() { kill "$SEQ" 2>/dev/null; wait "$SEQ" 2>/dev/null; fence_disarm
  [ ! -e "$T/fence.expired" ] || { fail "fence: the server's watchdog expired after ${FT}s at: $(cat "$T/fence.expired") (the server was killed, the helper released; the suite went on)"; rm -f "$T/fence.expired"; }; }
fenceend() {   # after a fence's helper run: wait, bounded, for the server's word that $T/wrote is saved, THEN end the server
  local a=""; [ -e "$T/fence.expired" ] || IFS= read -r -t "$FT" -u 5 a || true
  [ "$a" = saved ] || [ -e "$T/fence.expired" ] || fail "fence: no ack within ${FT}s that the write (or its absence) was saved in \$T/wrote"
  exec 5>&-; seqend; }
gone901() { rm -rf "$PR/901"; }                                                   # the process ENDS (its /proc entry is removed under the open descriptor)
fixture; run_op on; run_op apply; fence 901 -500 cgroup "0::$IN" "0::$IN" "" -- gone901; run_op off; rc=$?; fenceend
ok "off: a recorded process that ENDS between the look before the write and the write: exit 0, nothing written, its record is gone (not retired), the two others put back, and the undo of all three counts as done (nobody holds our score)" '[ "$rc" -eq 0 ] && [ ! -e "$PR/901" ] && [ ! -s "$T/wrote" ] && [ ! -e "$LG/901" ] && [ ! -e "$LG/left/901.5000901" ] && [ "$(scores 900 902)" = "0 0 " ] && grep -q "3 of OUR recorded score(s), each still in its lead unit, put back to what they were (1 of them ended at the write" "$T/out"'
fixture; run_op on; fence 901 200 cgroup "0::$IN" "0::$IN" "" -- gone901; run_op apply; rc=$?; fenceend
ok "apply: a process that ENDS between the look before the write and the write: nothing written, not counted as scored, no record of it, the two others scored (2 scored, 0 left)" '[ "$rc" -eq 0 ] && [ ! -s "$T/wrote" ] && [ ! -e "$LG/901" ] && [ ! -e "$LG/left/901.5000901" ] && [ "$(scores 900 902)" = "-500 -500 " ] && grep -q "2 process(es) scored -500 and recorded; 2 in the unit left as found (a negative score we did not write: inherited from a scored parent or set by someone else; not recorded, not undone); 0 of ours have LEFT" "$T/out"'
# (the round-3 "another start time at the look after the write" case lived here; its injection was mistimed (xreview r3
# finding 7) and the round-4 cases below inject before and after the write exactly)
ok "the write descriptor is opened BEFORE the look before the write, in apply as in off; the start time is read after the write in both" '[ "$(grep -c "sf = open_score(fd)" "$SH")" -eq 2 ] && grep -A6 "sf = open_score(fd)" "$SH" | grep -c "place(fd)" | grep -qx 2 && ! grep -B8 "sf = open_score(fd)" "$SH" | grep -q "place(fd)" && [ "$(grep -c "starttime(fd, pid)" "$SH")" -ge 3 ]'
# 2. the unit's cgroup is what SYSTEMD reports, never a path the tool builds
fixture; before=$(sig 900 901 902 $STAY); : > "$LOG"; run_op apply; rc=$?
ok "apply asks the uid's own manager for the unit's cgroup (systemctl --user --machine=<user>@.host show -p ControlGroup --value <unit>)" '[ "$rc" -eq 0 ] && grep -qxF "systemctl --user --machine=$(id -un)@.host show -p ControlGroup --value lead-spire.scope" "$LOG"'
ok "no constructed unit path remains in the helper" '! grep -q "app.slice/%s" "$SH" && ! grep -q "def unit_path" "$SH" && grep -q "\"--machine=%s@.host\" % name" "$SH"'
fixture; echo "/system.slice/lead-spire.scope" > "$T/cgof/lead-spire.scope"; before=$(sig 900 901 902 $STAY); run_op apply; rc=$?
ok "systemd reporting the unit under /system.slice: exit 1, nobody scored, no ledger record, the answer named" '[ "$rc" -eq 1 ] && [ "$(sig 900 901 902 $STAY)" = "$before" ] && [ ! -e "$LG/900" ] && grep -q "not a cgroup under that user.s manager" "$T/err"'
fixture; echo "/$UM/app.slice/tmux-spawn-x.scope" > "$T/cgof/lead-spire.scope"; before=$(sig 900 901 902 100 101 $STAY); run_op apply; rc=$?
ok "systemd reporting a cgroup that ends in ANOTHER unit's name (a lane's scope, whose directory exists and lists processes): exit 1, nobody scored" '[ "$rc" -eq 1 ] && [ "$(sig 900 901 902 100 101 $STAY)" = "$before" ] && [ ! -e "$LG/100" ]'
fixture; printf '/user.slice/user-%s.slice/user@%s.service/app.slice/lead-spire.scope\n' "$(( ME + 1 ))" "$(( ME + 1 ))" > "$T/cgof/lead-spire.scope"; before=$(sig 900 901 902 $STAY); run_op apply; rc=$?
ok "systemd reporting a path under ANOTHER uid's manager: exit 1, nobody scored" '[ "$rc" -eq 1 ] && [ "$(sig 900 901 902 $STAY)" = "$before" ]'
fixture; : > "$T/cgof/lead-spire.scope"; before=$(sig 900 901 902 $STAY); run_op apply; rc=$?
ok "systemd reporting NO cgroup (the unit is not running): exit 0, nobody scored, nothing recorded (the directory being there is not enough)" '[ "$rc" -eq 0 ] && [ "$(sig 900 901 902 $STAY)" = "$before" ] && [ ! -e "$LG/900" ] && grep -q "0 process(es) scored" "$T/out"'
fixture; run_op apply; : > "$T/cgof/lead-spire.scope"; before=$(sig 900 901 902 $STAY); run_op off; rc=$?
ok "off while systemd reports no cgroup for the unit: no recorded score is written back (it cannot be placed), the three records retired" '[ "$rc" -eq 0 ] && [ "$(sig 900 901 902 $STAY)" = "$before" ] && [ -f "$LG/left/900.5000900" ] && [ -f "$LG/left/902.5000902" ] && [ ! -e "$LG/900" ]'
fixture; run_op on; touch "$T/cgof/lead-spire.scope.fail"; before=$(sig 900 901 902 $STAY); run_op apply; rc=$?
ok "the lookup FAILING is not 'no cgroup': exit 1, nobody scored, the failure named" '[ "$rc" -eq 1 ] && [ "$(sig 900 901 902 $STAY)" = "$before" ] && [ ! -e "$LG/900" ] && grep -q "ControlGroup --value lead-spire.scope\|show lead-spire.scope failed" "$T/err"'
fixture; run_op apply; touch "$T/cgof/lead-spire.scope.fail"; before=$(sig 900 901 902 $STAY); run_op off; rc=$?
ok "off with the lookup failing: exit 1, nothing written back, the records KEPT (not retired: nothing is known)" '[ "$rc" -eq 1 ] && [ "$(sig 900 901 902 $STAY)" = "$before" ] && [ -e "$LG/900" ] && [ ! -e "$LG/left/900.5000900" ]'
fixture; : > "$T/cgof/lead-spire.scope"; run_op status; rc=$?
ok "status with no cgroup reported: the unit shows nobody in it, exit 0" '[ "$rc" -eq 0 ] && grep -q "want -500; in:none;" "$T/out"'
ok "the helper reads the unit's cgroup through a command with a timeout, so a manager that does not answer cannot hang the timer's run" 'grep -q "timeout=20" "$SH" && grep -q "subprocess.TimeoutExpired" "$SH"'
# 4. ONE lock, production and --throwaway alike
fixture; tfix; lockhold; before=$(sig 950 951 900 901 902 $STAY); IO_SHIELD_LOCK_WAIT=1 run_op --throwaway apply; rc=$?
ok "--throwaway apply while a PRODUCTION run holds the lock: exit 75, nothing written, no throwaway ledger" '[ "$rc" -eq 75 ] && [ "$(sig 950 951 900 901 902 $STAY)" = "$before" ] && [ ! -e "$TLG" ]'
IO_SHIELD_LOCK_WAIT=1 run_op apply; rc=$?
ok "…and a production apply at the same moment: exit 75 too (the same file)" '[ "$rc" -eq 75 ] && [ "$(sig 950 951 900 901 902 $STAY)" = "$before" ]'
lockrelease
ok "the lock path carries no mode suffix" 'grep -qx "LOCKF = RUN + \"/lock\" *#.*" "$SH" && ! grep -q "lock%s\|lock\" + SUF\|lock\" % SUF" "$SH"'
# 5. rollback values are validated with the whole ledger, before any change
setconf "$OP"
damaged "a record whose prev is above the kernel's range (9999)" 'printf "start=5000900 unit=lead-spire.scope score=-500 prev=9999 uid=%s\n" "$ME" > "$LG/900"'
damaged "a record whose prev is below it (-9999)" 'printf "start=5000900 unit=lead-spire.scope score=-500 prev=-9999 uid=%s\n" "$ME" > "$LG/900"'
damaged "a record whose score is below -1000" 'printf "start=5000900 unit=lead-spire.scope score=-9999 prev=0 uid=%s\n" "$ME" > "$LG/900"'
fixture; run_op on; run_op apply; printf "start=5000900 unit=lead-spire.scope score=-1000 prev=1000 uid=%s\n" "$ME" > "$LG/900"; echo -1000 > "$PR/900/oom_score_adj"; run_op off; rc=$?
ok "the ends of the range (score -1000, prev 1000) are valid: off writes 1000 back" '[ "$rc" -eq 0 ] && [ "$(scores 900)" = "1000 " ]'
# the one writable directory
fixture; ln -s "$T/elsewhere2" "$T/runlink"; mkdir -p "$T/elsewhere2"; chmod 700 "$T/elsewhere2"; before=$(sig 900 901 902 $STAY); RUNDIR="$T/runlink" run_op apply; rc=$?; rm -f "$T/runlink"
ok "a run directory that is a symlink: exit 1, nothing scored, nothing written behind it" '[ "$rc" -eq 1 ] && [ "$(sig 900 901 902 $STAY)" = "$before" ] && [ -z "$(ls "$T/elsewhere2")" ]'
fixture; mkdir -p "$T/runw"; chmod 777 "$T/runw"; before=$(sig 900 901 902 $STAY); RUNDIR="$T/runw" run_op apply; rc=$?
ok "a run directory others can write: exit 1, nothing scored, no lock or ledger made in it" '[ "$rc" -eq 1 ] && [ "$(sig 900 901 902 $STAY)" = "$before" ] && [ -z "$(ls "$T/runw")" ]'
fixture; rm -rf "$T/runnew"; before=$(sig 900 901 902 $STAY); RUNDIR="$T/runnew" run_op apply; rc=$?
ok "an absent run directory is made (0700) by a changing verb, with the lock and the ledger inside it and nothing beside them" '[ "$rc" -eq 0 ] && [ "$(stat -c %a "$T/runnew")" = 700 ] && [ "$(ls "$T/runnew" | tr "\n" " ")" = "ledger lock " ]'
# 3. the unit runs as root with the least of it
SV="$ROOT/systemd/system/dreamteam-io-shield.service"
for want in "NoNewPrivileges=yes" "CapabilityBoundingSet=CAP_DAC_OVERRIDE CAP_SYS_RESOURCE" "ProtectSystem=strict" "ReadWritePaths=/run/dreamteam-io-shield" "RuntimeDirectory=dreamteam-io-shield" "RuntimeDirectoryMode=0700" "RuntimeDirectoryPreserve=yes" "PrivateTmp=yes" "ProtectHome=read-only" "RestrictAddressFamilies=AF_UNIX"; do
  ok "the service unit carries $want" 'grep -qxF "$want" "$SV"'
done
ok "…one ReadWritePaths, and it is the helper's one writable directory; no other write path, no capability beyond the two" '[ "$(grep -c "^ReadWritePaths=" "$SV")" -eq 1 ] && ! grep -q "^ReadWriteDirectories\|^ProtectProc\|^ProtectControlGroups\|^ProtectKernelTunables" "$SV" && [ "$(grep -c "^CapabilityBoundingSet=" "$SV")" -eq 1 ]'
ok "the helper's default paths are all inside that directory" 'grep -q "RUN = E.get(\"IO_SHIELD_RUN_DIR\", \"/run/dreamteam-io-shield\")" "$SH" && grep -q "LEDGER = E.get(\"IO_SHIELD_LEDGER\", RUN + \"/ledger\") + SUF" "$SH" && grep -q "STAMP = RUN + \"/off\" + SUF" "$SH" && grep -q "^LOCKF = RUN + \"/lock\"" "$SH"'
ok "the acceptance script looks for the ledger where the helper keeps it" 'grep -q "IO_SHIELD_RUN_DIR:-/run/dreamteam-io-shield}/ledger}\$SUF" "$AC"'

echo "── xreview #291 r3, finding by finding (round 4) ────────────────"
setconf "$OP"
# 1. the stale-record path: the process VANISHES during the fresh cgroup read after its record was published. The first
# look's cgroup answer goes through a FIFO; once it is taken, the server puts a DANGLING SYMLINK at the cgroup name
# (the look immediately before the write then fails with ENOENT, whatever the timing) and only then answers the
# first look's score read; oom_score_adj is a FIFO too, so the write descriptor (step 1) finds its partner and the
# helper reaches step 2. No record may remain.
seqvan() { local d="$PR/$1"; rm -f "$d/cgroup" "$d/oom_score_adj"; mkfifo "$d/cgroup" "$d/oom_score_adj"; ( echo "0::$IN" > "$d/cgroup"; rm -f "$d/cgroup"; ln -s "$d/vanished" "$d/cgroup"; echo 200 > "$d/oom_score_adj"; exec 4< "$d/oom_score_adj"; exec 4<&- ) & SEQ=$!; }
fixture; run_op on; seqvan 901; run_op apply; rc=$?; seqend
ok "apply: a process that VANISHES during the fresh cgroup read after its record was published: exit 0, NO record remains for it, nothing retired, the two others scored" '[ "$rc" -eq 0 ] && [ ! -e "$LG/901" ] && [ ! -e "$LG/left/901.5000901" ] && grep -q "2 process(es) scored -500 and recorded" "$T/out" && [ "$(scores 900 902)" = "-500 -500 " ]'
# the start time, read again immediately before the write, and after it: stat answered by the fence, one answer per look
fixture; run_op on; fence 901 200 stat "$(stl 901 5000901)" "$(stl 901 7777777)" ""; run_op apply; rc=$?; fenceend
ok "apply: another start time at the look immediately BEFORE the write: NOT written, no record, the two others scored" '[ "$rc" -eq 0 ] && [ ! -s "$T/wrote" ] && [ ! -e "$LG/901" ] && grep -q "2 process(es) scored -500 and recorded" "$T/out"'
fixture; run_op on; fence 901 200 stat "$(stl 901 5000901)" "$(stl 901 5000901)" "$(stl 901 7777777)"; run_op apply; rc=$?; fenceend
ok "apply: a start time that changes AFTER the score write (injected at the look after it, not before): the write landed (-500 read), but it is not counted and its record is dropped" '[ "$rc" -eq 0 ] && [ "$(cat "$T/wrote")" = "-500" ] && [ ! -e "$LG/901" ] && [ ! -e "$LG/left/901.5000901" ] && grep -q "2 process(es) scored -500 and recorded" "$T/out"'
fixture; run_op on; run_op apply; fence 901 -500 stat "$(stl 901 5000901)" "$(stl 901 7777777)" ""; run_op off; rc=$?; fenceend
ok "off: another start time at the look immediately before the write: NOT written back, the record dropped, counted as ended at the write" '[ "$rc" -eq 0 ] && [ ! -s "$T/wrote" ] && [ ! -e "$LG/901" ] && [ ! -e "$LG/left/901.5000901" ] && grep -q "3 of OUR recorded score(s), each still in its lead unit, put back to what they were (1 of them ended at the write" "$T/out"'
fixture; run_op on; run_op apply; fence 901 -500 stat "$(stl 901 5000901)" "$(stl 901 5000901)" "$(stl 901 7777777)"; run_op off; rc=$?; fenceend
ok "off: a start time that changes AFTER the write back: the old score landed (200 read), the record dropped, counted as ended at the write" '[ "$rc" -eq 0 ] && [ "$(cat "$T/wrote")" = "200" ] && [ ! -e "$LG/901" ] && grep -q "(1 of them ended at the write" "$T/out"'
fixture; run_op on; run_op apply; fence 901 -500 cgroup "0::$IN" "0::$IN" "0::/system.slice/adopted.service"; run_op off; rc=$?; fenceend
ok "off: the cgroup is read again AFTER the write back, like apply: a process found outside as its old score landed is counted (1 left the unit), its record dropped, nothing retired" '[ "$rc" -eq 0 ] && [ "$(cat "$T/wrote")" = "200" ] && [ ! -e "$LG/901" ] && [ ! -e "$LG/left/901.5000901" ] && grep -q "; 1 left the unit as the write landed)" "$T/out"'
# an unparsable stat line at ANY start-time read is a Stop (exit 1, one line, NO traceback), never an uncaught ValueError / IndexError.
# Per site, the ledger is left as it is (nothing is cleaned up on a Stop): apply before the write: record kept, nothing written; apply
# after the write: record kept, the score landed (off can undo it); off before the write-back: record kept, nothing written; off after
# it: record kept, the old score landed. Answers: "" (empty read), a line with no ")", a line with too few fields. The after-the-write
# answer is a lone space where "" would be skipped by the fence (a3 "" means no look), which is just as unparsable.
BADMSG="process 901: its stat line could not be parsed, stopping"
stopok() {   # stopok <label> <wrote-expected> ; reads rc, $T/err, $LG/901
  ok "$1" '[ "$rc" -eq 1 ] && ! grep -q Traceback "$T/err" && grep -q "$BADMSG" "$T/err" && [ -e "$LG/901" ] && [ "$(cat "$T/wrote" 2>/dev/null)" = "'"$2"'" ]'; }
for bad in "" "901 no paren here 1 2 3" "901 (fixture) S 1 2 3"; do
  case "$bad" in "") nm="empty";; "901 no"*) nm="no paren";; *) nm="too few fields";; esac
  fixture; run_op on; fence 901 200 stat "$(stl 901 5000901)" "$bad" ""; run_op apply; rc=$?; fenceend
  stopok "apply: a $nm stat line at the look BEFORE the write: exit 1, a Stop message, no traceback, nothing written, the record kept" ""
  after=${bad:-" "}
  fixture; run_op on; fence 901 200 stat "$(stl 901 5000901)" "$(stl 901 5000901)" "$after"; run_op apply; rc=$?; fenceend
  stopok "apply: a $nm stat line at the look AFTER the write: exit 1, a Stop message, no traceback, the score landed, the record kept" "-500"
  fixture; run_op on; run_op apply; fence 901 -500 stat "$(stl 901 5000901)" "$bad" ""; run_op off; rc=$?; fenceend
  stopok "off: a $nm stat line at the look BEFORE the write-back: exit 1, a Stop message, no traceback, nothing written, the record kept" ""
  fixture; run_op on; run_op apply; fence 901 -500 stat "$(stl 901 5000901)" "$(stl 901 5000901)" "$after"; run_op off; rc=$?; fenceend
  stopok "off: a $nm stat line at the look AFTER the write-back: exit 1, a Stop message, no traceback, the old score landed, the record kept" "200"
done
ok "the start time is read immediately before the write in BOTH branches, and after it in both" 'grep -q "if not inside(place(fd)) or starttime(fd, pid) != start:" "$SH" && grep -q "if starttime(fd, pid) != start:       # 2. the start time, read again immediately before the write" "$SH" && [ "$(grep -c "starttime(fd, pid) != start:   # 4\.\|starttime(fd, pid) != start:           # 4\." "$SH")" -eq 2 ]'
ok "the header no longer documents a constructed unit path" '! grep -q "app.slice/lead-<name>.scope" "$SH" && ! grep -q "app.slice/%s" "$SH"'
# 2. the lookups come BEFORE any change: a failing one is exit 1 with nothing written, in apply and in off
fixture; run_op on; setconf "device nvme0n1" "unit foreign.service 20" "$OP"; touch "$T/cgof/lead-spire.scope.fail"; : > "$T/qos"; : > "$LOG"; run_op apply; rc=$?
ok "apply with a mixed config and the lead unit's lookup FAILING: exit 1 and NOTHING written: io.cost.qos empty, no set-property, no record of any kind" '[ "$rc" -eq 1 ] && [ ! -s "$T/qos" ] && ! grep -q "set-property" "$LOG" && [ -z "$(ls "$LG" 2>/dev/null)" ] && grep -q "show lead-spire.scope failed" "$T/err"'
fixture; run_op on; : > "$T/qos"; : > "$LOG"; run_op apply; touch "$T/cgof/lead-spire.scope.fail"; cp "$T/qos" "$T/qos.b"; : > "$LOG"; run_op off; rc=$?
ok "off with the lookup FAILING: exit 1, NO stamp, the device's io.cost and the unit's weight NOT restored, every record kept" '[ "$rc" -eq 1 ] && [ ! -e "$T/run/off" ] && cmp -s "$T/qos" "$T/qos.b" && grep -q "enable=1" "$T/qos" && ! grep -q "set-property" "$LOG" && [ -e "$LG/dev.259_0" ] && [ -e "$LG/unit.foreign.service" ] && [ -e "$LG/900" ]'
setconf "$OP"
# io-shield-accept counts the leads in the cgroup systemd reports, never in a guessed app.slice path
LSD="$T/cg/$UM/lanes.slice/lead-spire.scope"; fixture; echo "/$UM/lanes.slice/lead-spire.scope" > "$T/cgof/lead-spire.scope"; echo 201 > "$LSD/cgroup.procs"; run_ac familiar "$ME" apply; rc=$?; rm -f "$LSD/cgroup.procs"
ok "io-shield-accept: the lead unit reported by systemd under lanes.slice (not app.slice): the helper scores the process there and the acceptance COUNTS it (exit 0, 1 lead)" '[ "$rc" -eq 0 ] && [ "$(scores 201)" = "-500 " ] && grep -q "^lead unit  lead-spire.scope: 1 process(es) in it hold -500" "$T/out"'
fixture; echo "/system.slice/lead-spire.scope" > "$T/cgof/lead-spire.scope"; run_ac familiar "$ME" apply; rc=$?
ok "io-shield-accept with systemd reporting the unit under /system.slice: REJECT (the helper refused too), exit 1" '[ "$rc" -ne 0 ] && ! grep -q "^ACCEPT" "$T/out"'
for odd in "/$UM/app.slice/../app.slice/lead-spire.scope" "/$UM//app.slice/lead-spire.scope" "/$UM/app.slice/lead-spire.scope
/system.slice/lead-spire.scope"; do
  mkevil "true"; fixture; printf '%s\n' "$odd" > "$T/cgof/lead-spire.scope"; ACBIN="$T/evil-shield" run_ac familiar "$ME" apply; rc=$?     # a helper that passes, so the acceptance's OWN check is what answers
  if [ "$rc" -eq 1 ] && grep -q "^REJECT: systemd's answer for lead-spire.scope of uid $ME is not a plain cgroup path" "$T/out"; then pass "io-shield-accept ITSELF refuses an answer with a '..' component, an empty component or a newline (the helper's own refusals, not only the helper's exit): $(printf '%s' "$odd" | tr '\n' '|' | cut -c1-60)"; else fail "io-shield-accept did not refuse the odd answer '$odd' by its own check (rc $rc): $(grep -m1 "REJECT\|accept:" "$T/out" "$T/err" | cut -c1-120)"; fi
done
ok "no constructed unit path remains in the acceptance script: it asks the uid's manager the same question as the helper" '! grep -q "app.slice/%s" "$AC" && grep -q "systemctl --user --machine=\"\$uname@.host\" show -p ControlGroup --value \"\$lunit\"" "$AC"'
# 5. a record is the WHOLE text: an extra newline after a valid line is not a record
damaged "a record followed by an extra newline" 'printf "start=5000900 unit=lead-spire.scope score=-500 prev=0 uid=%s\n\n" "$ME" > "$LG/900"'
damaged "a unit record followed by an extra newline" 'printf "ours=20 prev=unset\n\n" > "$LG/unit.foreign.service"'
damaged "a device record followed by an extra newline" 'printf "prev=none\n\n" > "$LG/dev.259_0"'
ok "the three record shapes are matched whole (fullmatch), never up to a line end" '[ "$(grep -c "LINE.fullmatch(text)" "$SH")" -eq 3 ] && ! grep -q "LINE.match(text)" "$SH"'
echo "── xreview #291 r4, finding 1 (round 5): nothing can fail after the score has landed ──"
# the fence's score file is a FIFO with a reader: a write lands and is read by the server (what the kernel would hold);
# any operation on the descriptor after it (a truncate: EINVAL on a FIFO) would fail. The score must land, be
# recorded, and be restored by off through the same kind of descriptor.
fixture; run_op on; fence 901 200 cgroup "0::$IN" "0::$IN" "0::$IN"; run_op apply; rc=$?; fenceend
ok "apply through a descriptor on which nothing but the write can succeed: the score LANDS (the reader got -500), the process is counted and its record KEPT (exit 0)" '[ "$rc" -eq 0 ] && [ "$(cat "$T/wrote")" = "-500" ] && grep -qx "start=5000901 unit=lead-spire.scope score=-500 prev=200 uid=$ME" "$LG/901" && grep -q "3 process(es) scored -500 and recorded" "$T/out"'
fence 901 -500 cgroup "0::$IN" "0::$IN" "0::$IN"; run_op off; rc=$?; fenceend
ok "…and off restores it through the same kind of descriptor: the reader got 200, the record gone" '[ "$rc" -eq 0 ] && [ "$(cat "$T/wrote")" = "200" ] && [ ! -e "$LG/901" ] && grep -q "3 of OUR recorded score(s)" "$T/out"'
# a process that ENDS right after the write landed: the look AFTER the write fails, nothing counts, no record stays (the
# vanish during the look BEFORE the write is seqvan above). The fence swaps a dangling symlink in at the cgroup name
# before it hands over the answer for the look before the write, so the look after the write finds ENOENT.
swapcg901() { rm -f "$PR/901/cgroup"; ln -s "$PR/901/vanished" "$PR/901/cgroup"; }
fixture; run_op on; fence 901 200 cgroup "0::$IN" "0::$IN" "" -- swapcg901; run_op apply; rc=$?; fenceend
ok "apply: a process that ends right AFTER the write landed: the write reached it (-500 read), it is not counted, no record and nothing retired, the run goes on (2 scored, exit 0)" '[ "$rc" -eq 0 ] && [ "$(cat "$T/wrote")" = "-500" ] && [ ! -e "$LG/901" ] && [ ! -e "$LG/left/901.5000901" ] && grep -q "2 process(es) scored -500 and recorded" "$T/out"'
fixture; run_op on; run_op apply; fence 901 -500 cgroup "0::$IN" "0::$IN" "" -- swapcg901; run_op off; rc=$?; fenceend
ok "off: a process that ends right AFTER its old score landed (200 read): counted as ended at the write, record gone, exit 0" '[ "$rc" -eq 0 ] && [ "$(cat "$T/wrote")" = "200" ] && [ ! -e "$LG/901" ] && grep -q "3 of OUR recorded score(s), each still in its lead unit, put back to what they were (1 of them ended at the write" "$T/out"'
ok "the write is ONE write and nothing after it: no ftruncate in the helper; readers take the value's first line" '! grep -q "ftruncate" "$SH" && grep -q "rd(fd, \"oom_score_adj\").split(\"\\\\n\", 1)\[0\].strip()" "$SH" && [ "$(grep -c "oom_score_adj\").readline().strip()" "$AC")" -eq 3 ]'
echo "── xreview #291 r5, the two fixture findings (round 6): every fence step is bounded; the save is acked ──"
# 1. a server and a helper waiting on each other: this server waits for the reader of the write descriptor BEFORE it
# has answered the first look, while the helper waits for that answer (the open of the cgroup FIFO). Without the
# watchdog neither returns, ever (the shape of this PR's 22-minute hang in round 4). With it: the step is named, the
# server killed, the helper released and back within FT, both FIFOs are plain files, the suite goes on.
jam() { local d="$PR/$1"; FF="$d/cgroup"; FS="$d/oom_score_adj"; rm -f "$FF" "$FS" "$T/fence.expired" "$T/fence.wd"; mkfifo "$FF" "$FS"
  ( S=$BASHPID; fence_arm "$S" "open oom_score_adj as the reader of the write descriptor (before the first look was answered)"; exec 4< "$FS"; fence_disarm ) & SEQ=$!; }
fixture; run_op on; FT_NOPAD=1 FT=2 jam 901; t0=$SECONDS; run_op apply; rc=$?; el=$((SECONDS - t0)); kill "$SEQ" 2>/dev/null; wait "$SEQ" 2>/dev/null; fence_disarm
ok "control: a server and a helper waiting on each other (the round-4 hang) END: the watchdog expires at the named step, the server is killed, the released helper returns within FT + the release (FT 2 s here; took ${el}s), both FIFOs are plain files afterwards" '[ -e "$T/fence.expired" ] && grep -q "^open oom_score_adj as the reader of the write descriptor (before" "$T/fence.expired" && [ "$el" -le 6 ] && [ -f "$PR/901/cgroup" ] && [ ! -p "$PR/901/cgroup" ] && [ -f "$PR/901/oom_score_adj" ] && [ ! -p "$PR/901/oom_score_adj" ]'
rm -f "$T/fence.expired"
ok "every blocking step of the fence server is armed, and disarmed right after it: six FIFO opens and reads, the read with a bound of its own too" '[ "$(grep -c "fence_arm \"\$S\"" "$0")" -ge 7 ] && [ "$(grep -o "fence_disarm" "$0" | wc -l)" -ge 9 ] && grep -q "read -r -t \"\$((FT \* 2))\" v <&4" "$0"'
# 2. a write the helper's os.write returned from is QUEUED in the FIFO, not saved. The control holds the server at a
# BARRIER before its save (FENCE_HOLD: a read on the hold FIFO, under the watchdog like every other step, so a
# control that never releases it is a named FAIL within FT, never a hang): the helper returns (its look after the
# write finds ENOENT, the swapcg901 shape) while the server has not saved, and the control OBSERVES that state:
# $T/wrote is empty although the write landed, which is what the round-5 shape (the server ended as soon as the
# helper is back) would have asserted on. Only then does it release the barrier and wait for the ack, and the value
# is there. No sleep: nothing here depends on what the helper or the shell took to get there (xreview r6).
fixture; run_op on; FENCE_HOLD=1 fence 901 200 cgroup "0::$IN" "0::$IN" "" -- swapcg901; run_op apply; rc=$?
ok "control (the race is real): the helper is back (2 scored, exit 0, no record for 901) while the server is held before its save: \$T/wrote is EMPTY although the write landed" '[ "$rc" -eq 0 ] && [ ! -s "$T/wrote" ] && [ ! -e "$LG/901" ] && grep -q "2 process(es) scored -500 and recorded" "$T/out"'
# the release: a read-write open (never blocks; the server's open pairs with it whether the server is already at
# the barrier or not yet there), the word queued, and the descriptor HELD OPEN through fenceend: a FIFO discards
# what is queued when its last descriptor closes before a reader has opened it (xreview r7), so closing here would
# lose the release whenever the helper returned before the server reached the barrier.
exec 6<> "$T/hold"; echo go >&6
fenceend; exec 6>&-
ok "…released, and the ack waited for (fenceend): \$T/wrote reads -500" '[ "$(cat "$T/wrote")" = "-500" ]'
# the barrier is bounded like every other step: a control that never releases it is a named FAIL within FT, not a hang
fixture; run_op on; FT_NOPAD=1 FT=2 FENCE_HOLD=1 fence 901 200 cgroup "0::$IN" "0::$IN" "" -- swapcg901; run_op apply; rc=$?; t0=$(date +%s); IFS= read -r -t 5 -u 5 a || true; exec 5>&-; kill "$SEQ" 2>/dev/null; wait "$SEQ" 2>/dev/null; fence_disarm; el=$(( $(stat -c %Y "$T/fence.expired" 2>/dev/null || echo 9999) - t0 ))
ok "control: the barrier never released (FT 2 s): the watchdog expires AT THE BARRIER within FT of the helper's return (expired after ${el}s), no ack, the server is gone; the suite goes on" '[ "$rc" -eq 0 ] && [ "$a" != saved ] && [ "$el" -le 4 ] && grep -q "^the control.s barrier before the save (FENCE_HOLD)" "$T/fence.expired" && ! kill -0 "$SEQ" 2>/dev/null'
rm -f "$T/fence.expired"
ok "every fence run ends through fenceend (the ack, bounded, then the server); the servers that save nothing end through seqend; no sleep paces any fence step or control" '[ "$(grep -c "; rc=\$?; fenceend$" "$0")" -eq 15 ] && [ "$(grep -c "^fenceend; exec 6>&-$" "$0")" -eq 1 ] && grep -q "read -r -t \"\$FT\" -u 5 a" "$0" && [ "$(grep -c "FENCE_SL[O]W\|sleep \"\$FENCE" "$0")" -eq 0 ] && grep -q "fence_arm \"\$S\" \"the control.s barrier before the save (FENCE_HOLD)\"" "$0"'

echo "── units ────────────────────────────────────────────────────────"
DD="$ROOT/systemd/system/user@.service.d/20-delegate-io.conf"
ok "the user@ drop-in adds io and keeps the vendor's three controllers" 'grep -qx "Delegate=pids memory cpu io" "$DD" && grep -qx "\[Service\]" "$DD"'
ok "io-shield's service runs apply from /usr/local/sbin and waits for its config" 'grep -qx "ExecStart=/usr/local/sbin/dreamteam-io-shield apply" "$ROOT/systemd/system/dreamteam-io-shield.service" && grep -qx "ConditionPathExists=/etc/dreamteam/io-shield.conf" "$ROOT/systemd/system/dreamteam-io-shield.service"'
ok "the timer has its service and a CHECKS.md row" '[ -f "$ROOT/systemd/system/dreamteam-io-shield.timer" ] && grep -q "dreamteam-io-shield.timer" "$ROOT/docs/CHECKS.md"'
if command -v systemd-analyze > /dev/null 2>&1; then
  V="$T/v"; mkdir -p "$V"
  for f in "$ROOT"/systemd/system/dreamteam-io-shield.*; do sed -E 's|^ExecStart=.*|ExecStart=/bin/true|' "$f" > "$V/$(basename "$f")"; done
  if systemd-analyze verify "$V"/dreamteam-io-shield.timer > "$T/v.out" 2>&1; then pass "systemd-analyze accepts the two system unit files"
  else fail "unit files rejected: $(grep -v '^$' "$T/v.out" | head -3)"; fi
fi
for f in "$AC"; do
  body=$(awk "/python3 -I -c '/{on=1; next} on && /^[^#]*' \"\\$/{on=0} on" "$f")
  if [ -n "$body" ] && ! grep -q "'" <<<"$body"; then pass "no apostrophe inside the python embedded in $(basename "$f") (it would end the shell's quoted block)"; else fail "an apostrophe (or no body found) in the embedded python of $(basename "$f")"; fi
done

echo ""
echo "io-shield: $PASS passed, $FAIL failed"
[ "$FAIL" -eq 0 ]
