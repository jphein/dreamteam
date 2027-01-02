#!/usr/bin/env bash
# scripts/heavy-run.sh gate slots and the load-aware host pick (12-26: gate capacity is the fleet's bottleneck; gpu1 sat
# at load 1.9 behind a 2-slot cap while tickets queued).
# Covers: the default slot table gives gpu0 and gpu1 4 slots and serialhub 2 (read from the holder line, slot=1/N, with a
# stub hostname); HEAVY_RUN_HOST_SLOTS overrides it; 0 and 9 are 22 with CMD not run. --host auto and --hosts LIST read
# load1 and the core count of each candidate (a stub ssh answers canned values per host): a host over 2x its cores is
# skipped, the least loaded per core of the rest is picked, the first given on a tie, and every host's load and the pick
# are said on stderr; every host over is 75 with nothing submitted; an unreachable host is skipped and named; --host
# NAME reads no load and runs where it is told; a bad --hosts entry is 22. With --host, a set HEAVY_RUN_SLOTS or
# HEAVY_RUN_HOST_SLOTS never travels: the far host counts its own table, so no caller raises (or lowers) it.
set -uo pipefail
R="$(cd "$(dirname "$0")/.." && pwd)"; S="$R/scripts/heavy-run.sh"
pass=0; fail=0
ok()  { echo "PASS: $*"; pass=$((pass + 1)); }
bad() { echo "FAIL: $*"; fail=$((fail + 1)); }
T=$(mktemp -d "${XDG_RUNTIME_DIR:-$HOME/.cache}/test-heavy-pick.XXXXXX") || { echo "FAIL: mktemp"; exit 1; }
trap '[ "$BASHPID" != "$$" ] || rm -rf -- "$T"' EXIT
mkdir -p -- "$T/cwd" "$T/hn" "$T/stub" "$T/hosts" "$T/dfshim" && cd -- "$T/cwd" || { echo "FAIL: cd"; exit 1; }
export HEAVY_RUN_LOCK="$T/lock" HEAVY_RUN_POLL=1 HEAVY_RUN_QPOLL=1
export HOME="$T/home"; mkdir -p "$HOME/.cache"
printf '#!/bin/sh\nprintf "Type\\next4\\n"\n' > "$T/dfshim/df"; chmod +x "$T/dfshim/df"; export PATH="$T/dfshim:$PATH"
unset LANE LANE_TMP_BASE LANE_TMP_ALLOW_TMPFS AGENT_MAIL_FROM ASK_WHO CLAUDECODE HEAVY_RUN_SLOTS HEAVY_RUN_HOST_SLOTS HEAVY_RUN_MAX_HOLD HEAVY_RUN_LANE_CAP HEAVY_RUN_MEMINFO HEAVY_RUN_LOAD_FILE
export HEAVY_RUN_MAX_LOAD=0 HEAVY_RUN_MAX_PAYLOAD=0 HEAVY_RUN_QPOLL_MIN=1   # the admission cap and the 30 s look floor are test-heavy-run-admit.sh's (main 434ce87c merge)
export HEAVY_RUN_MEM_FLOOR_MB=0 HEAVY_RUN_MIN_FREE_GB=0 HEAVY_RUN_CONFIG=/nonexistent/config.json
export HEAVY_RUN_HOSTS="gate-x"   # this host is no gate host here; the pick cases name their own list

# 1. slots: the default table, an override, and the 1-8 bound. A stub hostname names the host; the job copies its own
#    holder line, whose slot=1/N says how many slots the run counted.
printf '#!/bin/sh\n[ -z "${STUB_FAR:-}" ] || { echo "$STUB_FAR"; exit 0; }\ncat "%s/name"\n' "$T" > "$T/hn/hostname"; chmod +x "$T/hn/hostname"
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
#    Every call is logged with its host, so a case can tell load reads from submissions. The hosts are made up (ga gb
#    gs) and this host's name is the stub's "tb" from here on (on the far side of the stub ssh, the name ssh was given), so no candidate is ever this host, whichever host runs
#    the suite (r1 B2: on a gate host its own name read the real load and ran the job there).
printf 'tb\n' > "$T/name"; export PATH="$T/hn:$PATH"
cat > "$T/stub/ssh" <<'EOF'
#!/usr/bin/env bash
while [ $# -gt 0 ]; do case $1 in -o) shift 2 ;; -n|-T) shift ;; *) break ;; esac; done
h=$1; shift
echo "$h $*" >> "$STUB_LOG"
case " ${STUB_DOWN:-} " in *" $h "*) exit 255 ;; esac
case "$*" in *loadavg*) v="STUB_LOAD_${h//-/_}"; [ -n "${!v:-}" ] || exit 1; printf '%s\n' "${!v}"; exit 0 ;; esac
mkdir -p "$STUB_HOSTS/$h"
# ssh carries no environment: the far side never inherits this side's slot or hold settings
exec env -u HEAVY_RUN_LOCK -u CLAUDECODE -u HEAVY_RUN_SLOTS -u HEAVY_RUN_HOST_SLOTS -u HEAVY_RUN_MAX_HOLD STUB_FAR="$h" HOME="$STUB_HOSTS/$h" bash -c "$*"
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

export STUB_LOAD_gs="40.00 8" STUB_LOAD_ga="9.00 8" STUB_LOAD_gb="1.00 8"
pick a --hosts gs,ga,gb
[ "$(cat "$T/rca")" = 0 ] && [ "$(ran_on a)" = "$T/hosts/gb" ] && ok "--hosts: gs 40/8 over, ga 9/8, gb 1/8: gb" \
  || bad "pick a: rc $(cat "$T/rca") on $(ran_on a): $(tr '\n' ' ' < "$T/ea")"
grep -q 'gs 40.00/8 over 2x cores' "$T/ea" && grep -q 'ga 9.00/8' "$T/ea" && grep -q 'gb 1.00/8' "$T/ea" \
  && grep -q '^heavy-run: on gb ' "$T/ea" && ok "each host's load1/cores and the pick are said" || bad "pick a said: $(tr '\n' ' ' < "$T/ea")"
HEAVY_RUN_HOSTS="gs ga gb" pick b --host auto
[ "$(ran_on b)" = "$T/hosts/gb" ] && ok "--host auto reads HEAVY_RUN_HOSTS the same way: gb" || bad "pick b on $(ran_on b): $(tr '\n' ' ' < "$T/eb")"

STUB_LOAD_ga="17.00 8" STUB_LOAD_gb="20.00 8" pick c --hosts gs,ga,gb
[ "$(cat "$T/rcc")" = 75 ] && [ ! -e "$T/wc" ] && [ "$(submits)" = 0 ] && ok "every host over 2x its cores: 75, nothing submitted" \
  || bad "all over: rc $(cat "$T/rcc"), ran $(ran_on c), $(submits) submission(s)"
grep -q 'no host can run it (.*gs over 2x cores (40.00/8).*gb over 2x cores (20.00/8)); CMD not run' "$T/ec" \
  && ok "all over: each host said" || bad "all over said: $(tr '\n' ' ' < "$T/ec")"

STUB_DOWN=gb pick d --hosts gs,gb,ga
[ "$(ran_on d)" = "$T/hosts/ga" ] && grep -q 'gb unreachable' "$T/ed" && ok "an unreachable host is skipped and named (ga picked)" \
  || bad "unreachable: on $(ran_on d): $(tr '\n' ' ' < "$T/ed")"

STUB_LOAD_ga="1.00 8" STUB_LOAD_gb="1.00 8" pick e --hosts gb,ga
[ "$(ran_on e)" = "$T/hosts/gb" ] && ok "a tie: the first given (gb of gb,ga)" || bad "tie gb,ga on $(ran_on e)"
STUB_LOAD_ga="1.00 8" STUB_LOAD_gb="1.00 8" pick e --hosts ga,gb
[ "$(ran_on e)" = "$T/hosts/ga" ] && ok "a tie: the first given (ga of ga,gb)" || bad "tie ga,gb on $(ran_on e)"

STUB_LOAD_ga="6.00 4" STUB_LOAD_gb="8.00 16" pick f --hosts ga,gb
[ "$(ran_on f)" = "$T/hosts/gb" ] && ok "least loaded per core: gb 8/16 before ga 6/4" || bad "per core on $(ran_on f)"

STUB_LOAD_ga="16.00 8" pick x --hosts ga
[ "$(cat "$T/rcx")" = 0 ] && [ "$(ran_on x)" = "$T/hosts/ga" ] && ok "exactly 2x its cores (16.00/8) is not over: runs" || bad "2x: rc $(cat "$T/rcx") $(tr '\n' ' ' < "$T/ex")"
STUB_LOAD_ga="16.01 8" pick y --hosts ga
[ "$(cat "$T/rcy")" = 75 ] && [ ! -e "$T/wy" ] && ok "just over 2x (16.01/8): 75, CMD not run" || bad "over 2x: rc $(cat "$T/rcy")"

STUB_LOAD_ga="40.00 8" pick g --host ga
[ "$(ran_on g)" = "$T/hosts/ga" ] && ! grep -q loadavg "$STUB_LOG" && ok "--host NAME: no load read, runs there even when loaded" \
  || bad "--host NAME: on $(ran_on g), log $(tr '\n' ';' < "$STUB_LOG")"

# 3. the slot settings never cross ssh (Oracle r1 F1 on #746): a forwarded HEAVY_RUN_SLOTS=8 beat the far host's own table, so
#    one caller could take LOCK.5 to LOCK.8 on a host whose count is 4. The stub drops the environment as ssh does and
#    answers hostname with the host's name; the job reads its own holder line on the far side.
held='cat "$HOME/.cache/heavy-job.lock.holder" > "$0"'
far() {   # $1 tag, $2 WANT slots, $3 what it shows, $4 --host or --hosts, $5 its value, then env assignments
  local tag=$1 want=$2 say=$3 opt=$4 h=$5 got rc; shift 5; rm -f -- "$T/f$tag"; : > "$STUB_LOG"
  env "$@" bash "$S" "$opt" "$h" --wait 20 -- bash -c "$held" "$T/f$tag" 2> "$T/fe$tag"; rc=$?
  got=$(sed -n 's/.* slot=1\/\([0-9]*\) .*/\1/p' "$T/f$tag" 2>/dev/null)
  if [ "$rc" = 0 ] && [ "$got" = "$want" ] && ! grep -q 'HEAVY_RUN_SLOTS\|HEAVY_RUN_HOST_SLOTS' "$STUB_LOG"; then ok "$say"
  else bad "$say: rc $rc, far count '$got' (want $want), log $(tr '\n' ';' < "$STUB_LOG")"; fi
}
far u 4 "--host gpu0, nothing set here: gpu0's own 4" --host gpu0
far s 4 "--host gpu0 with HEAVY_RUN_SLOTS=8: gpu0's own 4, nothing sent" --host gpu0 HEAVY_RUN_SLOTS=8
far t 4 "--host gpu0 with a table entry gpu0=8: gpu0's own 4, nothing sent" --host gpu0 HEAVY_RUN_HOST_SLOTS="serialhub=2 gpu0=8"
far h 2 "--host serialhub with HEAVY_RUN_SLOTS=8: serialhub's own 2" --host serialhub HEAVY_RUN_SLOTS=8
far p 4 "a partial table here (serialhub=2) does not lower gpu1: its own 4" --host gpu1 HEAVY_RUN_HOST_SLOTS="serialhub=2"
far a 4 "--hosts gpu0 (the load pick) with HEAVY_RUN_SLOTS=8: gpu0's own 4" --hosts gpu0 HEAVY_RUN_SLOTS=8 STUB_LOAD_gpu0="1.00 8"
far n 1 "--host gb, a host in no table, with HEAVY_RUN_SLOTS=8: its own 1" --host gb HEAVY_RUN_SLOTS=8

for hs in "ga;-x" "ga,a_b"; do
  bash "$S" --hosts "$hs" --wait 5 -- touch "$T/ranh" 2>/dev/null; rc=$?
  [ $rc -eq 22 ] && [ ! -e "$T/ranh" ] && ok "--hosts '$hs': 22, CMD not run" || bad "--hosts '$hs': rc $rc"
done

echo "test-heavy-run-host-pick: $pass passed, $fail failed"
[ "$fail" -eq 0 ]
