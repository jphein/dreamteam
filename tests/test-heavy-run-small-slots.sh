#!/usr/bin/env bash
# scripts/heavy-run.sh small-class slots (2027-01-01: a lane host's small queue ran 31 deep behind one slot).
# Covers: the small class takes N slots from the host overlay's .heavyRun.smallSlots (config.json merged with
# config.<host>.json by scripts/lib/config_merge.py, read from heavy-run's OWN tree), slot 1 the small lock, slot K
# LOCK.K; with the key absent it is one at a time; a value that is not 1-8 (9, 0, "x", "2") is 22 with CMD not run;
# no caller variable raises it (HEAVY_RUN_CONFIG, DREAMTEAM_HOST, HEAVY_RUN_SMALL_SLOTS); HEAVY_RUN_SMALL_SLOTS only
# lowers; --probe --small and --queue --small --json count the small slots; the heavy class keeps its own slots; a
# gate-only host still refuses --small with the key set.
# The suite runs heavy-run from a COPY of scripts/ under its own root, so the overlay it writes is that copy's.
set -uo pipefail
R="$(cd "$(dirname "$0")/.." && pwd)"
pass=0; fail=0
ok()  { echo "PASS: $*"; pass=$((pass + 1)); }
bad() { echo "FAIL: $*"; fail=$((fail + 1)); }
T=$(mktemp -d "${XDG_RUNTIME_DIR:-$HOME/.cache}/test-heavy-small-slots.XXXXXX") || { echo "FAIL: mktemp"; exit 1; }
BGS=()
cleanup() { [ "$BASHPID" = "$$" ] || return 0; local p; for p in "${BGS[@]}"; do kill "$p" 2>/dev/null; done; wait 2>/dev/null; rm -rf -- "$T"; }
trap cleanup EXIT
mkdir -p -- "$T/cwd" "$T/root" && cd -- "$T/cwd" || { echo "FAIL: cd"; exit 1; }
cp -r -- "$R/scripts" "$T/root/scripts" || { echo "FAIL: copy scripts"; exit 1; }
S="$T/root/scripts/heavy-run.sh"
printf '{}\n' > "$T/root/config.json"
ME=$(hostname -s 2>/dev/null || hostname); ME=${ME%%.*}
MEL=$(printf '%s' "$ME" | tr 'A-Z' 'a-z')   # config_merge.py's host: the short name, lower-cased
OV="$T/root/config.$MEL.json"
export HEAVY_RUN_LOCK="$T/lock" HEAVY_RUN_SMALL_LOCK="$T/small" HEAVY_RUN_LONG_LOCK="$T/long" HEAVY_RUN_POLL=1 HEAVY_RUN_QPOLL=1
export HEAVY_RUN_QPOLL_MIN=1
export HOME="$T/home"; mkdir -p "$HOME/.cache" "$T/dfshim"
printf '#!/bin/sh\nprintf "Type\\next4\\n"\n' > "$T/dfshim/df"; chmod +x "$T/dfshim/df"; export PATH="$T/dfshim:$PATH"
unset LANE LANE_TMP_BASE LANE_TMP_ALLOW_TMPFS AGENT_MAIL_FROM ASK_WHO CLAUDECODE HEAVY_RUN_SLOTS HEAVY_RUN_HOST_SLOTS HEAVY_RUN_MAX_HOLD
unset HEAVY_RUN_LANE_CAP HEAVY_RUN_MEMINFO DREAMTEAM_HOST HEAVY_RUN_SMALL_SLOTS HEAVY_RUN_SMALL_WARN HEAVY_RUN_SMALL_CAP
export HEAVY_RUN_MEM_FLOOR_MB=0 HEAVY_RUN_MAX_LOAD=0 HEAVY_RUN_MAX_PAYLOAD=0
export HEAVY_RUN_MIN_FREE_GB=0 HEAVY_RUN_CONFIG=/nonexistent/config.json   # minFreeGB's own read; never the slots
export HEAVY_RUN_HOSTS="gate-a"   # this host is no gate host unless a case says so
waitfor() { local _i; for _i in $(seq 1 200); do eval "$1" && return 0; sleep 0.05; done; return 1; }
bg() { "$@" & BGS+=($!); }
# pair <tag> [env...]: a first small job holds for 3 s; a second starts once the first runs. side = the second ran while the
# first still held (two slots), serial = it ran only after the first ended (one slot)
pair() {
  local tag=$1; shift
  rm -f "$T/$tag".*
  bg env "$@" bash "$S" --small --wait 30 --who "$tag-1" -- bash -c "touch '$T/$tag.a'; sleep 3; touch '$T/$tag.ae'"
  waitfor "[ -e '$T/$tag.a' ]" || { echo none; return; }
  env "$@" bash "$S" --small --wait 30 --who "$tag-2" -- bash -c "if [ -e '$T/$tag.ae' ]; then touch '$T/$tag.serial'; else touch '$T/$tag.side'; fi" 2>/dev/null
  wait "${BGS[-1]}" 2>/dev/null
  if [ -e "$T/$tag.side" ]; then echo side; elif [ -e "$T/$tag.serial" ]; then echo serial; else echo none; fi
}

# 1. the key absent: one small job at a time (as before)
rm -f "$OV"
[ "$(pair k0)" = serial ] && ok "no .heavyRun.smallSlots: small jobs one at a time" || bad "key absent: not serial"

# 2. smallSlots 2: two small jobs side by side
printf '{"heavyRun":{"smallSlots":2}}\n' > "$OV"
[ "$(pair k2)" = side ] && ok "smallSlots 2: two small jobs run side by side" || bad "smallSlots 2: not side by side"

# 3. the second job holds slot 2 of 2: LOCK.2, its own holder file
rm -f "$T/h3" "$T/h3b"
bg bash "$S" --small --wait 30 --who h3a -- bash -c "touch '$T/h3'; sleep 3"
waitfor "[ -e '$T/h3' ]"
bash "$S" --small --wait 30 --who h3b -- bash -c "cat '$T/small.2.holder' > '$T/h3b'" 2>/dev/null
wait "${BGS[-1]}" 2>/dev/null
grep -q 'who=h3b .*class=small .*slot=2/2 ' "$T/h3b" && ok "smallSlots 2: the second job holds slot 2/2 (small.2, its own holder file)" \
  || bad "slot 2 holder: $(cat "$T/h3b" 2>/dev/null)"

# 4. --probe --small and --queue --small --json count the small slots
rm -f "$T/p4"
bg bash "$S" --small --wait 30 --who p4 -- bash -c "touch '$T/p4'; sleep 3"
waitfor "[ -e '$T/p4' ]"
out=$(bash "$S" --probe --small 2>&1); rc=$?
[ $rc -eq 0 ] && grep -q 'free (1 of 2 slots)' <<<"$out" && ok "--probe --small: free (1 of 2 slots) while one runs" || bad "probe: rc $rc $out"
js=$(bash "$S" --queue --small --json 2>/dev/null)
[ "$(jq -r '.slots' <<<"$js" 2>/dev/null)" = 2 ] && [ "$(jq -r '.free_slots' <<<"$js" 2>/dev/null)" = 1 ] \
  && ok "--queue --small --json: slots 2, free_slots 1" || bad "queue json: $js"
wait "${BGS[-1]}" 2>/dev/null

# 5. a value that is not 1-8 is 22, CMD not run, said
for v in 9 0 '"x"' '"2"' 2.5 null; do
  printf '{"heavyRun":{"smallSlots":%s}}\n' "$v" > "$OV"; rm -f "$T/ran5"
  bash "$S" --small --wait 5 -- touch "$T/ran5" 2> "$T/e5"; rc=$?
  [ $rc -eq 22 ] && [ ! -e "$T/ran5" ] && grep -q 'smallSlots must be 1-8' "$T/e5" && ok "smallSlots $v: 22, CMD not run, said" \
    || bad "smallSlots $v: rc $rc $(head -c 200 "$T/e5")"
done

# 6. no caller variable raises it
rm -f "$OV"
printf '{"heavyRun":{"smallSlots":2,"minFreeGB":0}}\n' > "$T/raise.json"
[ "$(pair r1 HEAVY_RUN_CONFIG="$T/raise.json")" = serial ] && ok "HEAVY_RUN_CONFIG with smallSlots 2: still one at a time" || bad "HEAVY_RUN_CONFIG raised the small slots"
printf '{"heavyRun":{"smallSlots":2}}\n' > "$T/root/config.other-host.json"
[ "$(pair r2 DREAMTEAM_HOST=other-host)" = serial ] && ok "DREAMTEAM_HOST naming a host with smallSlots 2: still one at a time" || bad "DREAMTEAM_HOST raised the small slots"
rm -f "$T/root/config.other-host.json"
[ "$(pair r3 HEAVY_RUN_SMALL_SLOTS=3)" = serial ] && ok "HEAVY_RUN_SMALL_SLOTS=3 with the key absent: still one at a time" || bad "HEAVY_RUN_SMALL_SLOTS raised the small slots"
printf '{"heavyRun":{"smallSlots":2}}\n' > "$OV"
rm -f "$T/h6"
bg env HEAVY_RUN_SMALL_SLOTS=3 bash "$S" --small --wait 30 --who h6a -- bash -c "touch '$T/h6'; sleep 3"
waitfor "[ -e '$T/h6' ]"
HEAVY_RUN_SMALL_SLOTS=3 bash "$S" --small --wait 30 --who h6b -- bash -c "cat '$T/small.2.holder' > '$T/h6b'" 2>/dev/null
wait "${BGS[-1]}" 2>/dev/null
grep -q 'slot=2/2 ' "$T/h6b" && ok "HEAVY_RUN_SMALL_SLOTS=3 over smallSlots 2: still 2 slots" || bad "raised over 2: $(cat "$T/h6b" 2>/dev/null)"

# 7. HEAVY_RUN_SMALL_SLOTS lowers: 1 under smallSlots 2 is one at a time; a junk value changes nothing
[ "$(pair l1 HEAVY_RUN_SMALL_SLOTS=1)" = serial ] && ok "HEAVY_RUN_SMALL_SLOTS=1 under smallSlots 2: one at a time" || bad "HEAVY_RUN_SMALL_SLOTS=1 did not lower"
[ "$(pair l2 HEAVY_RUN_SMALL_SLOTS=x)" = side ] && ok "HEAVY_RUN_SMALL_SLOTS=x: ignored, 2 slots" || bad "a junk lowering value changed the slots"

# 8. the heavy class keeps its own slots; a gate-only host still refuses --small
rm -f "$T/o8" "$T/o8e" "$T/o8x"
bg env HEAVY_RUN_HOST_SLOTS="" bash "$S" --wait 30 --who h8a -- bash -c "touch '$T/o8'; sleep 3; touch '$T/o8e'"
waitfor "[ -e '$T/o8' ]"
HEAVY_RUN_HOST_SLOTS="" bash "$S" --wait 30 --who h8b -- bash -c "[ -e '$T/o8e' ] || touch '$T/o8x'" 2>/dev/null
wait "${BGS[-1]}" 2>/dev/null
[ ! -e "$T/o8x" ] && ok "smallSlots 2 leaves the heavy class at one slot" || bad "heavy jobs overlapped under smallSlots 2"
rm -f "$T/ran8"
HEAVY_RUN_HOSTS="gate-a $ME" HEAVY_RUN_LANE_HOSTS="" bash "$S" --small --wait 5 -- touch "$T/ran8" 2>/dev/null; rc=$?
[ $rc -eq 22 ] && [ ! -e "$T/ran8" ] && ok "--small on a gate-only host: still 22 with smallSlots 2" || bad "gate-only --small: rc $rc"

echo "test-heavy-run-small-slots: $pass passed, $fail failed"
[ $fail -eq 0 ]
