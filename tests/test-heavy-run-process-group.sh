#!/usr/bin/env bash
# scripts/heavy-run.sh --side: side processes (load generators, helpers) started beside a job in ONE process group of
# their own (setsid), stopped with kill -- -PGID, a watchdog inside the group, and a count that 0 of the group survive.
# Source: friction 2026-12-16 08:28 (TOOLING-FRICTION row 633): 8 CPU hogs run as `timeout 900 sh -c 'busy loop'`
# were stopped with SIGKILL to the timeout pids; SIGKILL never reaches what timeout started, so the loops ran orphaned
# for 100 min. Case 1 shows that failure (the negative control: the old way leaves children); the rest pin the helper.
# Real processes (sleep), each found by its process group; every group this suite starts is killed on the way out, and
# carries --max 120 so a run killed before its EXIT trap (a mutant at its bound) leaves nothing past two minutes.
set -uo pipefail
R="$(cd "$(dirname "$0")/.." && pwd)"; S="$R/scripts/heavy-run.sh"
pass=0; fail=0
ok()  { echo "PASS: $*"; pass=$((pass + 1)); }
bad() { echo "FAIL: $*"; fail=$((fail + 1)); }
T=$(mktemp -d "${XDG_RUNTIME_DIR:-$HOME/.cache}/test-heavy-pgrp.XXXXXX") || { echo "FAIL: mktemp"; exit 1; }
GROUPS_SEEN=()
# only in the suite's own shell, on one line: test-heavy-run-cleanup.sh runs it in a child and holds both
cleanup() { [ "$BASHPID" = "$$" ] || return 0; local g; for g in ${GROUPS_SEEN[@]+"${GROUPS_SEEN[@]}"}; do kill -KILL -- "-$g" 2>/dev/null; done; [ -z "${OLDPG:-}" ] || pkill -KILL -s "$OLDPG" -f "sleep 7$$" 2>/dev/null; rm -rf -- "$T"; }
trap cleanup EXIT
unset CLAUDECODE

# alive members of process group $1 (zombies are not running, so not counted)
# no group (empty, 0, 1) is "none", never 0: a run that started nothing must not pass a "0 survive" check
members_of() { local g=$1 f s r n=0; [[ "$g" =~ ^[1-9][0-9]*$ ]] && [ "$g" != 1 ] || { echo none; return; }; for f in /proc/[0-9]*/stat; do { read -r s < "$f"; } 2>/dev/null || continue; r=${s##*) }
  read -r st _ pg _ <<< "$r"; [ "$pg" = "$g" ] && [ "$st" != Z ] && n=$((n + 1)); done; echo "$n"; }
pgid_in() { local s r; { read -r s < "$1"; } 2>/dev/null || return 1; r=${s##*) }; read -r _ _ pg _ <<< "$r"; echo "$pg"; }
wait_gone() { local g=$1 i; for i in $(seq 1 "${2:-50}"); do [ "$(members_of "$g")" = 0 ] && return 0; sleep 0.1; done; return 1; }
rec_pgid() { sed -n -E 's/^pgid=([0-9]+) .*/\1/p' "$1" 2>/dev/null; }
HOG='sleep 3600 & sleep 3600 & sleep 3600 & wait'

# 1. the old way (negative control): SIGKILL to a timeout pid leaves what timeout started running
# (a grandchild, as in the friction's `sh -c 'busy loop'`: some timeouts take their DIRECT child down with them, never
# what that child started)
timeout 900 sh -c "sleep 7$$; true" & tp=$!
sleep 0.3
OLDPG=$(pgid_in "/proc/$tp/stat")   # timeout makes its own process group
kill -KILL "$tp"; wait "$tp" 2>/dev/null; sleep 0.2
if pgrep -f "^sleep 7$$\$" > /dev/null; then ok "old way: SIGKILL to the timeout pid leaves what it started running (the friction, reproduced)"
else bad "old way: the child died with timeout; the control does not show the friction"; fi
pkill -KILL -f "^sleep 7$$\$" 2>/dev/null

# 2. start: one group of its own, the record written, the pgid printed; stop: TERM then KILL to the group, 0 survive
OUT=$(bash "$S" --side start "$T/g1" --owner 0 --max 120 -- sh -c "$HOG" 2>&1 < /dev/null); RC=$?
G=$(rec_pgid "$T/g1" 2>/dev/null); [ -n "$G" ] && GROUPS_SEEN+=("$G")
[ "$RC" = 0 ] && [ -n "$G" ] && ok "start: exit 0 and a record with the pgid" || bad "start: rc $RC, record '$(cat "$T/g1" 2>/dev/null)': $OUT"
[ -n "$G" ] && [ "$G" != "$(pgid_in /proc/$$/stat)" ] && ok "start: the group is not the caller's" || bad "start: group '$G' is the caller's"
sleep 0.3
n=$(members_of "${G:-0}")
[ "$n" != none ] && [ "$n" -ge 4 ] && ok "start: the command and its children are in the group ($n members)" || bad "start: only $n members in group ${G:-?}"
grep -q "pgid $G" <<< "$OUT" && ok "start: says the pgid" || bad "start: no pgid in: $OUT"
t0=$SECONDS
OUT=$(bash "$S" --side stop "$T/g1" 2>&1); RC=$?
dt=$((SECONDS - t0))
[ "$RC" = 0 ] && ok "stop: exit 0" || bad "stop: rc $RC: $OUT"
# the TERM reaches every member, so no wait for the 5-s grace and its KILL
[ "$dt" -le 3 ] && ok "stop: TERM ends the whole group at once (${dt}s, grace 5)" || bad "stop: took ${dt}s: TERM did not reach the group"
[ "$(members_of "${G:-0}")" = 0 ] && ok "stop: 0 of the group survive (children included)" || bad "stop: $(members_of "$G") survive"
grep -q "0 survive" <<< "$OUT" && ok "stop: says 0 survive" || bad "stop: no count in: $OUT"
[ -n "$G" ] && [ ! -e "$T/g1" ] && ok "stop: the record is removed once 0 survive" || bad "stop: the record stays"

# 3. a member that ignores TERM is ended by the KILL after the grace
bash "$S" --side start "$T/g2" --owner 0 --max 120 -- sh -c "trap '' TERM; sleep 3600 & trap '' TERM; wait; sleep 3600" > /dev/null 2>&1 < /dev/null
G=$(rec_pgid "$T/g2"); GROUPS_SEEN+=("$G"); sleep 0.3
OUT=$(bash "$S" --side stop "$T/g2" --grace 1 2>&1); RC=$?
[ "$RC" = 0 ] && [ "$(members_of "$G")" = 0 ] && ok "stop: a TERM-proof member is killed after the grace" || bad "stop TERM-proof: rc $RC, $(members_of "$G") survive: $OUT"

# 4. watchdog: the owner killed with SIGKILL (no stop ever called) takes the group down
sleep 3600 & own=$!
bash "$S" --side start "$T/g3" --owner "$own" --max 120 -- sh -c "$HOG" > /dev/null 2>&1 < /dev/null
G=$(rec_pgid "$T/g3"); GROUPS_SEEN+=("$G"); sleep 0.3
n=$(members_of "$G"); [ "$n" != none ] && [ "$n" -ge 4 ] && ok "watchdog: the group runs while its owner lives" || bad "watchdog: group ended early"
kill -KILL "$own"; wait "$own" 2>/dev/null
wait_gone "$G" 80 && ok "watchdog: owner SIGKILLed, 0 of the group survive" || bad "watchdog: $(members_of "$G") survive their owner"

# 5. watchdog: --max ends the group at its age cap
bash "$S" --side start "$T/g4" --owner 0 --max 2 -- sh -c "$HOG" > /dev/null 2>&1 < /dev/null
G=$(rec_pgid "$T/g4"); GROUPS_SEEN+=("$G"); sleep 0.5
n=$(members_of "$G"); [ "$n" != none ] && [ "$n" -ge 4 ] && ok "max: runs before the cap" || bad "max: ended before the cap"
wait_gone "$G" 80 && ok "max: 0 survive the cap" || bad "max: $(members_of "$G") survive --max 2"

# 6. a record whose leader pid now belongs to another process is refused, nothing signalled
sleep 3600 & other=$!
st=$(r=$(cat /proc/$other/stat); r=${r##*) }; set -- $r; echo "${20}")
printf 'pgid=%s start=%s owner=0 max=0\n' "$other" "$((st + 1))" > "$T/g5"
OUT=$(bash "$S" --side stop "$T/g5" 2>&1); RC=$?
kill -0 "$other" 2>/dev/null && [ "$RC" = 3 ] && ok "stop: a reused leader pid is refused (3), its process untouched" || bad "stop reused pid: rc $RC: $OUT"
kill -KILL "$other" 2>/dev/null; wait "$other" 2>/dev/null

# 6b. the leader is gone and the number is another group's by now: a record whose times do not fit is refused, one that fits is ours
setsid bash -c 'sleep 3600 & exec sleep 0.2' & lead=$!
sleep 0.6; wait "$lead" 2>/dev/null; GROUPS_SEEN+=("$lead")
member=$(for f in /proc/[0-9]*; do [ "$(pgid_in "$f/stat")" = "$lead" ] && echo "${f#/proc/}"; done | head -n 1)
mt=$(r=$(cat "/proc/$member/stat"); r=${r##*) }; set -- $r; echo "${20}")
[ -n "$mt" ] && [ ! -e "/proc/$lead" ] && ok "leaderless: a group whose leader is gone is there to be mistaken" || bad "leaderless: no such group (member '$member')"
for c in "a record younger than the member|$((mt + 5000))|120" "a record whose --max was long over|$((mt > 60000 ? mt - 60000 : 0))|2"; do
  IFS='|' read -r what at mx <<< "$c"
  printf 'pgid=%s start=%s owner=0 max=%s\n' "$lead" "$at" "$mx" > "$T/g5b"
  OUT=$(bash "$S" --side stop "$T/g5b" 2>&1); RC=$?
  kill -0 "$member" 2>/dev/null && [ "$RC" = 3 ] && ok "stop: $what is refused (3), the group untouched" || bad "stop: $what: rc $RC: $OUT"
done
printf 'pgid=%s start=%s owner=0 max=120\n' "$lead" "$((mt - 1))" > "$T/g5c"
OUT=$(bash "$S" --side stop "$T/g5c" 2>&1); RC=$?
[ "$RC" = 0 ] && [ "$(members_of "$lead")" = 0 ] && ok "stop: our own group with its leader gone is still ended" || bad "stop, leader gone: rc $RC: $OUT"

# 6c. a zombie at the leader's pid with another start time is another process
python3 -c '
import os, time
p = os.fork()
if p == 0: os.setsid(); os._exit(0)
print(p, flush=True); time.sleep(60)' > "$T/z" & zp=$!
sleep 0.5; z=$(cat "$T/z"); printf 'pgid=%s start=1 owner=0 max=0\n' "$z" > "$T/g5d"
OUT=$(bash "$S" --side stop "$T/g5d" 2>&1); RC=$?
[ "$RC" = 3 ] && ok "stop: a zombie that is not our leader is refused (3)" || bad "stop zombie: rc $RC: $OUT"
kill -KILL "$zp" 2>/dev/null; wait "$zp" 2>/dev/null

# 6d. a CMD that ends at once: recorded, or said and nothing left running
for i in 1 2 3 4 5; do
  rm -f -- "$T/g5e"; OUT=$(bash "$S" --side start "$T/g5e" --owner 0 --max 120 -- true 2>&1 < /dev/null); RC=$?
  if [ "$RC" = 0 ]; then bash "$S" --side stop "$T/g5e" > /dev/null 2>&1 || { bad "ends at once: stop after a recorded start failed"; continue; }; g=ok
  else g=$(sed -n -E 's/.*\(pid ([0-9]+)[,)].*/\1/p' <<< "$OUT"); [ "$RC" = 75 ] && [ -n "$g" ] && wait_gone "$g" 20 && g=ok; fi
  [ "$g" = ok ] && ok "ends at once ($i): nothing is left running (rc $RC)" || bad "ends at once ($i): rc $RC, left in ${g:-?}: $OUT"
done

# 6e. the same between two looks: the first look is before setsid runs, the next after CMD ended (a loaded host did this;
# here a slow setsid and a longer pause force it). The watchdog must not be left behind.
mkdir -p "$T/slow"; RS=$(command -v setsid); RSL=$(command -v sleep)
printf '#!/bin/sh\n%s 0.5\nexec %s "$@"\n' "$RSL" "$RS" > "$T/slow/setsid"
printf '#!/bin/sh\n[ "$1" != 0.1 ] || set -- 3\nexec %s "$@"\n' "$RSL" > "$T/slow/sleep"
chmod +x "$T/slow/setsid" "$T/slow/sleep"
OUT=$(PATH="$T/slow:$PATH" bash "$S" --side start "$T/g5f" --owner 0 --max 120 -- true 2>&1 < /dev/null); RC=$?
g=$(sed -n -E 's/.*\(pid ([0-9]+)[,)].*/\1/p' <<< "$OUT"); [ -z "$g" ] || GROUPS_SEEN+=("$g")
[ "$RC" = 75 ] && [ -n "$g" ] && wait_gone "$g" 20 && [[ "$OUT" == *"CMD ended at once"* ]] && [ ! -e "$T/g5f" ] \
  && ok "ends between two looks: said, and nothing is left running" || bad "ends between two looks: rc $RC, left in ${g:-?}: $OUT"

# 7. usage: an existing record is never overwritten; no record to stop is 22; no CMD is 22
: > "$T/g6"
bash "$S" --side start "$T/g6" --owner 0 --max 120 -- sleep 3600 > /dev/null 2>&1 < /dev/null; RC=$?
[ "$RC" = 22 ] && [ ! -s "$T/g6" ] && ok "start: an existing record is refused (22)" || { bad "start over a record: rc $RC"; G=$(rec_pgid "$T/g6"); [ -z "$G" ] || kill -KILL -- "-$G"; }
bash "$S" --side stop "$T/none" > /dev/null 2>&1; RC=$?
[ "$RC" = 22 ] && ok "stop: no record is 22" || bad "stop without a record: rc $RC"
bash "$S" --side start "$T/g7" > /dev/null 2>&1; RC=$?
[ "$RC" = 22 ] && [ ! -e "$T/g7" ] && ok "start: no CMD is 22" || bad "start without CMD: rc $RC"

# 8. status: the count of live members
bash "$S" --side start "$T/g8" --owner 0 --max 120 -- sh -c "$HOG" > /dev/null 2>&1 < /dev/null
G=$(rec_pgid "$T/g8"); GROUPS_SEEN+=("$G"); sleep 0.3
OUT=$(bash "$S" --side status "$T/g8" 2>&1)
grep -qE "[4-9] alive" <<< "$OUT" && ok "status: counts the live members" || bad "status: $OUT"
bash "$S" --side stop "$T/g8" > /dev/null 2>&1
OUT=$(bash "$S" --side status "$T/g8" 2>&1); RC=$?
[ "$RC" = 22 ] && ok "status: no record after a clean stop" || bad "status after stop: rc $RC: $OUT"

echo "test-heavy-run-process-group: $pass passed, $fail failed"
[ "$fail" = 0 ]
