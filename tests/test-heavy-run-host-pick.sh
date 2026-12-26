#!/usr/bin/env bash
# scripts/heavy-run.sh gate slots and the load-aware host pick (12-26: gate capacity is the fleet's bottleneck; gpu1 sat
# at load 1.9 behind a 2-slot cap while tickets queued).
# Covers: the default slot table gives gpu0 and gpu1 4 slots and serialhub 2 (read from the holder line, slot=1/N, with a
# stub hostname); HEAVY_RUN_HOST_SLOTS overrides it; 0 and 9 are 22 with CMD not run. --host auto and --hosts LIST read
# load1 and the core count of each candidate (a stub ssh answers canned values per host): a host over 2x its cores is
# skipped, the least loaded per core of the rest is picked, the first given on a tie, and every host's load and the pick
# are said on stderr; every host over is 75 with nothing submitted; an unreachable host is skipped and named; --host
# NAME reads no load and runs where it is told; a bad --hosts entry is 22.
set -uo pipefail
R="$(cd "$(dirname "$0")/.." && pwd)"; S="$R/scripts/heavy-run.sh"
pass=0; fail=0
ok()  { echo "PASS: $*"; pass=$((pass + 1)); }
bad() { echo "FAIL: $*"; fail=$((fail + 1)); }
T=$(mktemp -d "${XDG_RUNTIME_DIR:-$HOME/.cache}/test-heavy-pick.XXXXXX") || { echo "FAIL: mktemp"; exit 1; }
trap 'rm -rf -- "$T"' EXIT
mkdir -p -- "$T/cwd" "$T/hn" "$T/stub" "$T/hosts" "$T/dfshim" && cd -- "$T/cwd" || { echo "FAIL: cd"; exit 1; }
export HEAVY_RUN_LOCK="$T/lock" HEAVY_RUN_POLL=1 HEAVY_RUN_QPOLL=1
export HOME="$T/home"; mkdir -p "$HOME/.cache"
printf '#!/bin/sh\nprintf "Type\\next4\\n"\n' > "$T/dfshim/df"; chmod +x "$T/dfshim/df"; export PATH="$T/dfshim:$PATH"
unset LANE LANE_TMP_BASE LANE_TMP_ALLOW_TMPFS AGENT_MAIL_FROM ASK_WHO CLAUDECODE HEAVY_RUN_SLOTS HEAVY_RUN_HOST_SLOTS HEAVY_RUN_MAX_HOLD HEAVY_RUN_MEMINFO HEAVY_RUN_LOAD_FILE
export HEAVY_RUN_MEM_FLOOR_MB=0 HEAVY_RUN_MIN_FREE_GB=0 HEAVY_RUN_CONFIG=/nonexistent/config.json
export HEAVY_RUN_HOSTS="gate-x"   # this host is no gate host here; the pick cases name their own list

# 1. slots: the default table, an override, and the 1-8 bound. A stub hostname names the host; the job copies its own
#    holder line, whose slot=1/N says how many slots the run counted.
printf '#!/bin/sh\ncat "%s/name"\n' "$T" > "$T/hn/hostname"; chmod +x "$T/hn/hostname"
slots_of() {   # $1 the host name, then env assignments -> N from the holder's slot=1/N
  printf '%s\n' "$1" > "$T/name"; shift; rm -f -- "$T/h1"
  env PATH="$T/hn:$PATH" "$@" bash "$S" --wait 10 --who sl -- bash -c 'cat "$0" > "$1"' "$T/lock.holder" "$T/h1" 2>/dev/null
  sed -n 's/.* slot=1\/\([0-9]*\) .*/\1/p' "$T/h1" 2>/dev/null
}
[ "$(slots_of gpu0)" = 4 ] && ok "default table: gpu0 has 4 slots" || bad "default gpu0: $(slots_of gpu0)"
[ "$(slots_of gpu1)" = 4 ] && ok "default table: gpu1 has 4 slots" || bad "default gpu1: $(slots_of gpu1)"
[ "$(slots_of serialhub)" = 2 ] && ok "default table: serialhub keeps 2 slots" || bad "default serialhub: $(slots_of serialhub)"
[ "$(slots_of gpu0 HEAVY_RUN_HOST_SLOTS="serialhub=2 gpu0=3")" = 3 ] && ok "HEAVY_RUN_HOST_SLOTS overrides the default (gpu0=3)" || bad "override not read"
for v in 0 9; do
  printf 'gpu0\n' > "$T/name"; rm -f -- "$T/ran1"
  env PATH="$T/hn:$PATH" HEAVY_RUN_HOST_SLOTS="gpu0=$v" bash "$S" --wait 5 -- touch "$T/ran1" 2>/dev/null; rc=$?
  [ $rc -eq 22 ] && [ ! -e "$T/ran1" ] && ok "gpu0=$v: 22, CMD not run" || bad "gpu0=$v: rc $rc"
done

# 2. the load pick. The stub ssh plays the hosts: a call whose command reads the load answers STUB_LOAD_<host> ("load1
#    cores"); a host in STUB_DOWN answers 255; any other call runs locally with that host's own HOME (so its own lock).
#    Every call is logged with its host, so a case can tell load reads from submissions.
cat > "$T/stub/ssh" <<'EOF'
#!/usr/bin/env bash
while [ $# -gt 0 ]; do case $1 in -o) shift 2 ;; -n|-T) shift ;; *) break ;; esac; done
h=$1; shift
echo "$h $*" >> "$STUB_LOG"
case " ${STUB_DOWN:-} " in *" $h "*) exit 255 ;; esac
case "$*" in *loadavg*) v="STUB_LOAD_${h//-/_}"; [ -n "${!v:-}" ] || exit 1; printf '%s\n' "${!v}"; exit 0 ;; esac
mkdir -p "$STUB_HOSTS/$h"
exec env -u HEAVY_RUN_LOCK -u CLAUDECODE HOME="$STUB_HOSTS/$h" bash -c "$*"
EOF
chmod +x "$T/stub/ssh"
export HEAVY_RUN_SSH="$T/stub/ssh" STUB_HOSTS="$T/hosts" STUB_LOG="$T/sshlog"
where='echo "$HOME" > "$0"'
pick() {   # $1 output tag, then heavy-run's own arguments; CMD writes the HOME it ran under to $T/w<tag>
  local tag=$1; shift; rm -f -- "$T/w$tag"; : > "$STUB_LOG"
  bash "$S" "$@" --wait 20 -- bash -c "$where" "$T/w$tag" 2> "$T/e$tag"; echo $? > "$T/rc$tag"
}
ran_on() { cat "$T/w$1" 2>/dev/null; }
submits() { grep -vc 'loadavg' "$STUB_LOG"; }

export STUB_LOAD_serialhub="40.00 8" STUB_LOAD_gpu0="9.00 8" STUB_LOAD_gpu1="1.00 8"
pick a --hosts serialhub,gpu0,gpu1
[ "$(cat "$T/rca")" = 0 ] && [ "$(ran_on a)" = "$T/hosts/gpu1" ] && ok "--hosts: serialhub 40/8 over, gpu0 9/8, gpu1 1/8: gpu1" \
  || bad "pick a: rc $(cat "$T/rca") on $(ran_on a): $(tr '\n' ' ' < "$T/ea")"
grep -q 'serialhub 40.00/8 over 2x cores' "$T/ea" && grep -q 'gpu0 9.00/8' "$T/ea" && grep -q 'gpu1 1.00/8' "$T/ea" \
  && grep -q '^heavy-run: on gpu1 ' "$T/ea" && ok "each host's load1/cores and the pick are said" || bad "pick a said: $(tr '\n' ' ' < "$T/ea")"
HEAVY_RUN_HOSTS="serialhub gpu0 gpu1" pick b --host auto
[ "$(ran_on b)" = "$T/hosts/gpu1" ] && ok "--host auto reads HEAVY_RUN_HOSTS the same way: gpu1" || bad "pick b on $(ran_on b): $(tr '\n' ' ' < "$T/eb")"

STUB_LOAD_gpu0="17.00 8" STUB_LOAD_gpu1="20.00 8" pick c --hosts serialhub,gpu0,gpu1
[ "$(cat "$T/rcc")" = 75 ] && [ ! -e "$T/wc" ] && [ "$(submits)" = 0 ] && ok "every host over 2x its cores: 75, nothing submitted" \
  || bad "all over: rc $(cat "$T/rcc"), ran $(ran_on c), $(submits) submission(s)"
grep -q 'no host can run it (.*serialhub over 2x cores (40.00/8).*gpu1 over 2x cores (20.00/8)); CMD not run' "$T/ec" \
  && ok "all over: each host said" || bad "all over said: $(tr '\n' ' ' < "$T/ec")"

STUB_DOWN=gpu1 pick d --hosts serialhub,gpu1,gpu0
[ "$(ran_on d)" = "$T/hosts/gpu0" ] && grep -q 'gpu1 unreachable' "$T/ed" && ok "an unreachable host is skipped and named (gpu0 picked)" \
  || bad "unreachable: on $(ran_on d): $(tr '\n' ' ' < "$T/ed")"

STUB_LOAD_gpu0="1.00 8" STUB_LOAD_gpu1="1.00 8" pick e --hosts gpu1,gpu0
[ "$(ran_on e)" = "$T/hosts/gpu1" ] && ok "a tie: the first given (gpu1 of gpu1,gpu0)" || bad "tie gpu1,gpu0 on $(ran_on e)"
STUB_LOAD_gpu0="1.00 8" STUB_LOAD_gpu1="1.00 8" pick e --hosts gpu0,gpu1
[ "$(ran_on e)" = "$T/hosts/gpu0" ] && ok "a tie: the first given (gpu0 of gpu0,gpu1)" || bad "tie gpu0,gpu1 on $(ran_on e)"

STUB_LOAD_gpu0="6.00 4" STUB_LOAD_gpu1="8.00 16" pick f --hosts gpu0,gpu1
[ "$(ran_on f)" = "$T/hosts/gpu1" ] && ok "least loaded per core: gpu1 8/16 before gpu0 6/4" || bad "per core on $(ran_on f)"

STUB_LOAD_gpu0="40.00 8" pick g --host gpu0
[ "$(ran_on g)" = "$T/hosts/gpu0" ] && ! grep -q loadavg "$STUB_LOG" && ok "--host NAME: no load read, runs there even when loaded" \
  || bad "--host NAME: on $(ran_on g), log $(tr '\n' ';' < "$STUB_LOG")"

for hs in "gpu0;-x" "gpu0,a_b"; do
  bash "$S" --hosts "$hs" --wait 5 -- touch "$T/ranh" 2>/dev/null; rc=$?
  [ $rc -eq 22 ] && [ ! -e "$T/ranh" ] && ok "--hosts '$hs': 22, CMD not run" || bad "--hosts '$hs': rc $rc"
done

echo "test-heavy-run-host-pick: $pass passed, $fail failed"
[ "$fail" -eq 0 ]
