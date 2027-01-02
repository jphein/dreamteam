#!/usr/bin/env bash
# scripts/heavy-run.sh free-space preflight (Sen 2026-12-22 11:4x: a GPU gate host reached 51 MB free at 11:36 and a gate died mid-rsync).
# Covers: before a job takes a ticket or a slot, the free space of the filesystem of its working directory must be at
# least the floor: --min-free-gb N, else HEAVY_RUN_MIN_FREE_GB, else 10; the host overlay's .heavyRun.minFreeGB can only
# RAISE it. Under the floor (or when df cannot say) the run is 75 with one line naming the host, the free GB and the
# floor, CMD never runs, no ticket and no holder file are left; at or over it CMD runs. 0 turns it off (df not called).
# Both classes; df is asked about the job's working directory; --probe answers 5 ("low on disk") so --host auto skips
# the host; a bad value is 22. df is a stub (HEAVY_RUN_DF) printing `df -Pk` output.
set -uo pipefail
R="$(cd "$(dirname "$0")/.." && pwd)"; S="$R/scripts/heavy-run.sh"
pass=0; fail=0
ok()  { echo "PASS: $*"; pass=$((pass + 1)); }
bad() { echo "FAIL: $*"; fail=$((fail + 1)); }
T=$(mktemp -d "${XDG_RUNTIME_DIR:-$HOME/.cache}/test-heavy-disk.XXXXXX") || { echo "FAIL: mktemp"; exit 1; }
trap '[ "$BASHPID" != "$$" ] || rm -rf -- "$T"' EXIT
mkdir -p -- "$T/cwd" && cd -- "$T/cwd" || { echo "FAIL: cd"; exit 1; }
export HEAVY_RUN_LOCK="$T/lock" HEAVY_RUN_SMALL_LOCK="$T/small" HEAVY_RUN_POLL=1 HEAVY_RUN_QPOLL=1
export HEAVY_RUN_QPOLL_MIN=1   # a test seam: the 30 s floor between queue looks is test-heavy-run-admit.sh's; here looks stay quick
export HOME="$T/home"; mkdir -p "$HOME/.cache" "$T/dfshim"
printf '0.10 0.10 0.10 1/100 1\n' > "$T/loadavg"; export HEAVY_RUN_LOAD_FILE="$T/loadavg"   # --host auto's load pick reads this, not the host's real load (test-heavy-run-host-pick.sh tests the pick)
# lane-tmp-run.sh asks df for the fstype: that shim stays; the preflight has its own seam (HEAVY_RUN_DF)
printf '#!/bin/sh\nprintf "Type\\next4\\n"\n' > "$T/dfshim/df"; chmod +x "$T/dfshim/df"; export PATH="$T/dfshim:$PATH"
unset LANE LANE_TMP_BASE LANE_TMP_ALLOW_TMPFS AGENT_MAIL_FROM ASK_WHO CLAUDECODE HEAVY_RUN_HOST_SLOTS HEAVY_RUN_MAX_HOLD HEAVY_RUN_LANE_CAP HEAVY_RUN_MIN_FREE_GB
export HEAVY_RUN_SLOTS=1 HEAVY_RUN_MEM_FLOOR_MB=0 HEAVY_RUN_HOSTS="gate-a gate-b" HEAVY_RUN_LANE_HOSTS=""
export HEAVY_RUN_MAX_LOAD=0 HEAVY_RUN_MAX_PAYLOAD=0   # the admission cap is test-heavy-run-admit.sh's; here the host's load and units never decide
export HEAVY_RUN_CONFIG="$T/no-config.json"   # no overlay unless a case writes one
export HEAVY_RUN_SMALL_SLOTS=1   # one small slot whatever this host's overlay says (test-heavy-run-small-slots.sh covers more)
ME=$(hostname -s 2>/dev/null || hostname); ME=${ME%%.*}
# the df stub: `df -Pk -- DIR`; avail from $T/avail (KB), "fail" there = df fails; every call's last argument logged
cat > "$T/df" <<EOF
#!/bin/sh
for a in "\$@"; do last=\$a; done
echo "\$last" >> "$T/dflog"
v=\$(cat "$T/avail" 2>/dev/null)
[ "\$v" = fail ] && { echo "df: cannot read" >&2; exit 1; }
echo "Filesystem 1024-blocks Used Available Capacity Mounted on"
echo "/dev/sdx1 100000000 90000000 \$v 90% /"
EOF
chmod +x "$T/df"; export HEAVY_RUN_DF="$T/df"
gb() { echo $(( $1 * 1048576 )) > "$T/avail"; }   # set the stub's free space in GB
runit() { : > "$T/dflog"; rm -f "$T/ran"; OUT=$(bash "$S" --wait 5 "$@" -- touch "$T/ran" 2>&1); RC=$?; }
noleft() { [ -z "$(ls -A "$T/lock.queue" 2>/dev/null)" ] && [ ! -s "$T/lock.holder" ]; }

# 1. under the default floor (10 GB): 75, one line, CMD not run, nothing left in the queue
gb 5; runit
if [ "$RC" = 75 ] && [ ! -e "$T/ran" ] && grep -q "$ME" <<<"$OUT" && grep -q '5.0 GB free' <<<"$OUT" && grep -q '10 GB' <<<"$OUT" \
   && noleft; then ok "under the 10 GB default: 75, host + free + floor named, CMD not run, no ticket or holder left"
else bad "default floor (rc=$RC) [$OUT]"; fi
# 2. over it: CMD runs
gb 20; runit
[ "$RC" = 0 ] && [ -e "$T/ran" ] && ok "over the floor: CMD runs" || bad "over (rc=$RC) [$OUT]"
# 2b. exactly at the floor runs
gb 10; runit
[ "$RC" = 0 ] && [ -e "$T/ran" ] && ok "exactly at the floor: CMD runs" || bad "at floor (rc=$RC) [$OUT]"
# 3. --min-free-gb lowers it; 0 turns it off without asking df
gb 5; runit --min-free-gb 3
[ "$RC" = 0 ] && [ -e "$T/ran" ] && ok "--min-free-gb 3 with 5 GB free: runs" || bad "flag lower (rc=$RC) [$OUT]"
echo fail > "$T/avail"; runit --min-free-gb 0
[ "$RC" = 0 ] && [ -e "$T/ran" ] && [ ! -s "$T/dflog" ] && ok "--min-free-gb 0: no preflight, df never asked" || bad "flag 0 (rc=$RC) [$OUT] df=[$(cat "$T/dflog")]"
# 4. the environment sets it
gb 20; HEAVY_RUN_MIN_FREE_GB=30 runit
[ "$RC" = 75 ] && [ ! -e "$T/ran" ] && grep -q '30 GB' <<<"$OUT" && ok "HEAVY_RUN_MIN_FREE_GB=30 with 20 free: 75" || bad "env (rc=$RC) [$OUT]"
# 4b. the flag wins over the environment
gb 20; HEAVY_RUN_MIN_FREE_GB=30 runit --min-free-gb 15
[ "$RC" = 0 ] && [ -e "$T/ran" ] && ok "--min-free-gb beats HEAVY_RUN_MIN_FREE_GB" || bad "flag over env (rc=$RC) [$OUT]"
# 5. the overlay raises, never lowers
printf '{"heavyRun":{"minFreeGB":25}}' > "$T/cfg.json"
gb 20; HEAVY_RUN_CONFIG="$T/cfg.json" runit --min-free-gb 3
[ "$RC" = 75 ] && grep -q '25 GB' <<<"$OUT" && [ ! -e "$T/ran" ] && ok "the overlay raises the floor over a lower --min-free-gb" || bad "overlay raise (rc=$RC) [$OUT]"
printf '{"heavyRun":{"minFreeGB":2}}' > "$T/cfg.json"
gb 5; HEAVY_RUN_CONFIG="$T/cfg.json" runit
[ "$RC" = 75 ] && grep -q '10 GB' <<<"$OUT" && ok "an overlay below the floor does not lower it" || bad "overlay lower (rc=$RC) [$OUT]"
printf '{"heavyRun":{"minFreeGB":"lots"}}' > "$T/cfg.json"
gb 20; HEAVY_RUN_CONFIG="$T/cfg.json" runit
[ "$RC" = 0 ] && ok "an overlay value that is not a whole number is ignored (the floor stands)" || bad "overlay junk (rc=$RC) [$OUT]"
# 6. df cannot say: 75, CMD not run
echo fail > "$T/avail"; runit
[ "$RC" = 75 ] && [ ! -e "$T/ran" ] && grep -qi 'unknown' <<<"$OUT" && noleft && ok "free space unknown: 75, CMD not run (unknown is never plenty)" || bad "df fail (rc=$RC) [$OUT]"
printf 'garbage\n' > "$T/avail"; runit
[ "$RC" = 75 ] && [ ! -e "$T/ran" ] && ok "a df answer that is not a number: 75" || bad "df junk (rc=$RC) [$OUT]"
# 7. df is asked about the job's working directory
gb 20; runit
[ "$(tail -n 1 "$T/dflog")" = "$PWD" ] && ok "df is asked about the job's working directory" || bad "df arg: [$(cat "$T/dflog")]"
# 8. --probe: 5 when low on disk, 0 when not
gb 5; : > "$T/dflog"; out=$(bash "$S" --probe 2>&1); rc=$?
[ "$rc" = 5 ] && grep -q 'low on disk' <<<"$out" && ok "--probe under the floor: 5, low on disk" || bad "probe low (rc=$rc) [$out]"
gb 20; out=$(bash "$S" --probe 2>&1); rc=$?
[ "$rc" = 0 ] && ok "--probe over the floor: 0" || bad "probe ok (rc=$rc) [$out]"
# 9. the small class too
gb 5; runit --small
[ "$RC" = 75 ] && [ ! -e "$T/ran" ] && [ -z "$(ls -A "$T/small.queue" 2>/dev/null)" ] && ok "--small under the floor: 75, no ticket" || bad "small (rc=$RC) [$OUT]"
# 9b. and the long class (its own lock); over the floor it runs, so the refusal is the floor's
export HEAVY_RUN_LONG_LOCK="$T/long"
gb 5; runit --long
[ "$RC" = 75 ] && [ ! -e "$T/ran" ] && [ -z "$(ls -A "$T/long.queue" 2>/dev/null)" ] && [ ! -s "$T/long.holder" ] && ok "--long under the floor: 75, no ticket" || bad "long (rc=$RC) [$OUT]"
gb 50; runit --long
[ "$RC" = 0 ] && [ -e "$T/ran" ] && ok "--long over the floor: runs" || bad "long ok (rc=$RC) [$OUT]"
# 10. a bad value is 22
runit --min-free-gb lots
[ "$RC" = 22 ] && [ ! -e "$T/ran" ] && ok "--min-free-gb lots: 22" || bad "bad flag (rc=$RC) [$OUT]"
HEAVY_RUN_MIN_FREE_GB=-1 runit
[ "$RC" = 22 ] && ok "HEAVY_RUN_MIN_FREE_GB=-1: 22" || bad "bad env (rc=$RC) [$OUT]"
# 11. --host auto skips a host that is low on disk (this host, by its own --probe)
gb 5; OUT=$(HEAVY_RUN_HOSTS="$ME" bash "$S" --host auto --wait 5 -- touch "$T/ran" 2>&1); RC=$?
[ "$RC" = 75 ] && [ ! -e "$T/ran" ] && grep -q "no host can run it ($ME low on disk)" <<<"$OUT" && ! grep -q 'not started' <<<"$OUT" && ok "--host auto: a host low on disk is named and not picked" || bad "auto (rc=$RC) [$OUT]"

echo "heavy-run disk: $pass passed, $fail failed"
[ "$fail" -eq 0 ]
