#!/usr/bin/env bash
# heavy-run.sh --host: a set HEAVY_RUN_MAX_HOLD reaches the host that runs the job and enforces the hold (Flow
# 22592918, friction 9b5feaa). The stub ssh drops the variable, as ssh does; what is checked is the limit wired on the
# far side: a `timeout` shim records every call.
set -u
R="$(cd "$(dirname "$0")/.." && pwd)"; S="$R/scripts/heavy-run.sh"
pass=0; fail=0
ok()  { echo "PASS: $*"; pass=$((pass + 1)); }
bad() { echo "FAIL: $*"; fail=$((fail + 1)); }
T=$(mktemp -d "${XDG_RUNTIME_DIR:-$HOME/.cache}/test-heavy-hosthold.XXXXXX") || { echo "FAIL: mktemp"; exit 1; }
trap 'rm -rf -- "$T"' EXIT
mkdir -p "$T/cwd" "$T/home/.cache" "$T/far/.cache" "$T/shim" && cd -- "$T/cwd" || { echo "FAIL: cd"; exit 1; }
export HOME="$T/home" HEAVY_RUN_LOCK="$T/lock" HEAVY_RUN_POLL=1 HEAVY_RUN_QPOLL=1
printf '0.10 0.10 0.10 1/100 1\n' > "$T/loadavg"; export HEAVY_RUN_LOAD_FILE="$T/loadavg"   # --host auto's load pick reads this, not the host's real load (test-heavy-run-host-pick.sh tests the pick)
unset LANE LANE_TMP_BASE LANE_TMP_ALLOW_TMPFS AGENT_MAIL_FROM ASK_WHO CLAUDECODE HEAVY_RUN_SLOTS HEAVY_RUN_HOST_SLOTS HEAVY_RUN_MAX_HOLD HEAVY_RUN_MEMINFO
export HEAVY_RUN_MEM_FLOOR_MB=0 HEAVY_RUN_MIN_FREE_GB=0 HEAVY_RUN_CONFIG=/nonexistent/config.json HEAVY_RUN_HOSTS="far-a"
RT=$(command -v timeout)
printf '#!/bin/sh\nprintf "%%s\\n" "$*" >> "%s/timeout.log"\nexec %s "$@"\n' "$T" "$RT" > "$T/shim/timeout"
printf '#!/bin/sh\nprintf "Type\\next4\\n"\n' > "$T/shim/df"
cat > "$T/shim/ssh" <<EOF
#!/usr/bin/env bash
while [ "\${1:-}" = -o ]; do shift 2; done
shift
printf '%s\n' "\$*" >> "$T/sshcmd"
exec env -u HEAVY_RUN_MAX_HOLD HOME="$T/far" PATH="$T/shim:\$PATH" bash -c "\$*"
EOF
chmod +x "$T/shim/timeout" "$T/shim/df" "$T/shim/ssh"
export HEAVY_RUN_SSH="$T/shim/ssh" PATH="$T/shim:$PATH"

# $1: the hold wanted on the far side (none = no hold wrapper); $2: what the case is; then heavy-run's CMD
far() {
  local want=$1 what=$2 got rc; shift 2
  : > "$T/timeout.log"; : > "$T/sshcmd"
  bash "$S" --host auto --wait 10 -- "$@" > /dev/null 2> "$T/err"; rc=$?
  got=$(sed -n 's/^-k 30 \([0-9]*\) .*/\1/p' "$T/timeout.log" | head -n 1)
  [ "$rc" = 0 ] && [ "${got:-none}" = "$want" ] && ok "$what: $want" || bad "$what: want $want, got ${got:-none}, rc $rc $(cut -c1-200 "$T/err" | tr '\n' '|')"
}

HEAVY_RUN_MAX_HOLD=100 far 100 "a set hold crosses --host" true
HEAVY_RUN_MAX_HOLD=7200 far 7200 "a granted longer hold crosses --host" true
HEAVY_RUN_MAX_HOLD=0 far none "a set 0 crosses --host" true
far 3600 "unset: the far host's own default" true
grep -q HEAVY_RUN_MAX_HOLD "$T/sshcmd" && bad "unset: the command still names the variable" || ok "unset: nothing is sent"
HEAVY_RUN_MAX_HOLD='' far 3600 "empty is unset" true
HEAVY_RUN_MAX_HOLD="1; touch $T/pwned" far 3600 "a value with shell syntax is data" true
[ ! -e "$T/pwned" ] && ok "a value with shell syntax runs nothing" || bad "the value was run by the far shell"
HEAVY_RUN_MAX_HOLD=100 far 100 "CMD words arrive unchanged beside it" bash -c 'test "$1" = "a b; c"' x 'a b; c'

echo "heavy-run-host-hold: $pass passed, $fail failed"
[ "$fail" -eq 0 ]
