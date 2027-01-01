#!/usr/bin/env bash
# scripts/heavy-run.sh --shard I/N (Flow a923bd22, Sen 2026-12-27 03:59 (c)): a perturbation set too long for one
# --small ticket (push-target-guard: about 301 mutants at about 64 s each on familiar, about 5.4 h) runs as N --small
# tickets under the 900 s cap, each taking every N-th mutant, inside the PERTURB BAR (a gate host still refuses it).
# heavy-run sets HEAVY_RUN_SHARD=I/N for the job; the job's mutant function takes its K-th mutant when (K-1) % N + 1 == I
# (scripts/lib/heavy-run-shard.sh). Shards 1/N .. N/N together run every mutant exactly once. A bad spec, a job that
# is no perturbation, or a job that never reads HEAVY_RUN_SHARD (each of its tickets would run every mutant) is 22.
set -uo pipefail
R="$(cd "$(dirname "$0")/.." && pwd)"
S="${SHARD_SCRIPT:-$R/scripts/heavy-run.sh}"; LIB="${SHARD_LIB:-$R/scripts/lib/heavy-run-shard.sh}"   # copies, for the perturb run
pass=0; fail=0
ok()  { echo "PASS: $*"; pass=$((pass + 1)); }
bad() { echo "FAIL: $*"; fail=$((fail + 1)); }
T=$(mktemp -d "${XDG_RUNTIME_DIR:-$HOME/.cache}/test-heavy-shard.XXXXXX") || { echo "FAIL: mktemp"; exit 1; }
# only the suite's own shell cleans up (test-heavy-run-cleanup.sh)
trap '[ "$BASHPID" != "$$" ] || rm -rf -- "$T"' EXIT
mkdir -p -- "$T/cwd" && cd -- "$T/cwd" || { echo "FAIL: cd"; exit 1; }
export HEAVY_RUN_LOCK="$T/lock" HEAVY_RUN_SMALL_LOCK="$T/small" HEAVY_RUN_POLL=1 HEAVY_RUN_QPOLL=1 HEAVY_RUN_JOBLOG="$T/jobs.log"
export HOME="$T/home"; mkdir -p "$HOME/.cache" "$T/dfshim"
printf '#!/bin/sh\nprintf "Type\\next4\\n"\n' > "$T/dfshim/df"; chmod +x "$T/dfshim/df"; export PATH="$T/dfshim:$PATH"
unset LANE LANE_TMP_BASE LANE_TMP_ALLOW_TMPFS AGENT_MAIL_FROM ASK_WHO CLAUDECODE HEAVY_RUN_HOST_SLOTS HEAVY_RUN_MAX_HOLD HEAVY_RUN_MIN_FREE_GB HEAVY_RUN_SHARD
export HEAVY_RUN_SLOTS=1 HEAVY_RUN_MEM_FLOOR_MB=0 HEAVY_RUN_HOSTS="gate-a gate-b" HEAVY_RUN_LANE_HOSTS="" HEAVY_RUN_MIN_FREE_GB=0
export HEAVY_RUN_CONFIG="$T/no-config.json"
export HEAVY_RUN_SMALL_SLOTS=1   # one small slot whatever this host's overlay says (test-heavy-run-small-slots.sh covers more)
export HEAVY_RUN_MAX_LOAD=0 HEAVY_RUN_MAX_PAYLOAD=0 HEAVY_RUN_QPOLL_MIN=1   # the admission cap and the 30 s look floor are test-heavy-run-admit.sh's
ME=$(hostname -s 2>/dev/null || hostname); ME=${ME%%.*}

# a perturbation job with 10 mutants, its mutant function sharded through the library
cat > "$T/perturb-fake.sh" <<EOF
. "$LIB"
m() { heavy_run_shard_take || return 0; echo "ran \$1"; }
for i in 01 02 03 04 05 06 07 08 09 10; do m "M\$i"; done
echo "shard: \${HEAVY_RUN_SHARD:-none}"
EOF
# the same job, but it never reads HEAVY_RUN_SHARD: every ticket would run all ten
cat > "$T/perturb-blind.sh" <<'EOF'
for i in 01 02 03 04 05 06 07 08 09 10; do echo "ran M$i"; done
EOF
printf 'echo "suite ran"\n' > "$T/suite.sh"
hr() { bash "$S" --wait 5 --who t-shard "$@"; }

# 1. three shards together run every mutant exactly once, each a share of its own
all=""
for i in 1 2 3; do
  out=$(hr --small --shard "$i/3" -- bash "$T/perturb-fake.sh" 2>"$T/err.$i"); rc=$?
  [ $rc = 0 ] || bad "shard $i/3 rc $rc [$(head -c 300 "$T/err.$i")]"
  printf '%s\n' "$out" | grep -qx "shard: $i/3" && ok "shard $i/3: the job sees HEAVY_RUN_SHARD=$i/3" || bad "shard $i/3 env [$out]"
  n=$(printf '%s\n' "$out" | grep -c '^ran ')
  [ "$n" -ge 3 ] && [ "$n" -le 4 ] && ok "shard $i/3 runs its share ($n of 10)" || bad "shard $i/3 ran $n"
  all="$all$(printf '%s\n' "$out" | grep '^ran ')"$'\n'
done
want=$(printf 'ran M%s\n' 01 02 03 04 05 06 07 08 09 10)
[ "$(printf '%s' "$all" | grep . | sort)" = "$want" ] && ok "1/3 + 2/3 + 3/3 run every mutant exactly once" \
  || bad "union [$(printf '%s' "$all" | grep . | sort | tr '\n' ' ')]"
[ -z "$(printf '%s' "$all" | grep . | sort | uniq -d)" ] && ok "no mutant runs in two shards" || bad "duplicates"
out=$(hr --small --shard 1/1 -- bash "$T/perturb-fake.sh" 2>/dev/null)
[ "$(printf '%s\n' "$out" | grep -c '^ran ')" = 10 ] && ok "1/1 runs all ten" || bad "1/1 [$out]"
out=$(hr --small --shard 7/7 -- bash "$T/perturb-fake.sh" 2>/dev/null)
[ "$(printf '%s\n' "$out" | grep '^ran ' | tr '\n' ' ')" = "ran M07 " ] && ok "7/7 takes the 7th only" || bad "7/7 [$out]"

# 2. a bad spec is 22, said as a --shard refusal (not the usage line), and the job never runs
for spec in 0/3 4/3 a/b 1/0 3 /3 1/ 1/3/2 -1/3 01/3 1/03 "" " 1/3" 1000/1000; do
  out=$(hr --small --shard "$spec" -- bash "$T/perturb-fake.sh" 2>"$T/err"); rc=$?
  if [ $rc = 22 ] && grep -q -- '--shard' "$T/err" && ! grep -q '^usage:' "$T/err" && [ -z "$out" ]; then
    ok "--shard '$spec' is 22, named, job not run"
  else
    bad "--shard '$spec' rc $rc out [$out] err [$(head -c 200 "$T/err")]"
  fi
done
out=$(hr --small --shard 1/3 --shard 2/3 -- bash "$T/perturb-fake.sh" 2>"$T/err"); rc=$?
[ $rc = 22 ] && grep -q -- '--shard' "$T/err" && [ -z "$out" ] && ok "two --shard flags are 22" || bad "two shards rc $rc [$(head -c 200 "$T/err")]"

for o in --probe --queue "--failed $T/none.log"; do
  out=$(hr --small --shard 1/3 $o 2>"$T/err"); rc=$?
  [ $rc = 22 ] && grep -q -- '--shard' "$T/err" && ok "--shard with ${o%% *} is 22, named" || bad "--shard with $o rc $rc [$(head -c 200 "$T/err")]"
done

# 3. only the mutant path: a job that is no perturbation, or one that never reads HEAVY_RUN_SHARD, is 22
out=$(hr --small --shard 1/3 -- bash "$T/suite.sh" 2>"$T/err"); rc=$?
[ $rc = 22 ] && grep -qi 'perturbation or mutant' "$T/err" && [ -z "$out" ] && ok "--shard on a job that is no perturbation is 22" \
  || bad "non-perturb rc $rc out [$out] err [$(head -c 200 "$T/err")]"
out=$(hr --small --shard 1/3 -- bash "$T/perturb-blind.sh" 2>"$T/err"); rc=$?
[ $rc = 22 ] && grep -q 'HEAVY_RUN_SHARD' "$T/err" && [ -z "$out" ] && ok "--shard on a job that never reads HEAVY_RUN_SHARD is 22" \
  || bad "blind rc $rc out [$out] err [$(head -c 200 "$T/err")]"

# 4. never from the caller's environment: no --shard, every mutant runs and the job sees no shard
out=$(HEAVY_RUN_SHARD=2/3 hr --small -- bash "$T/perturb-fake.sh" 2>/dev/null); rc=$?
[ $rc = 0 ] && [ "$(printf '%s\n' "$out" | grep -c '^ran ')" = 10 ] && printf '%s\n' "$out" | grep -qx 'shard: none' \
  && ok "an inherited HEAVY_RUN_SHARD without --shard is dropped (all ten run)" || bad "env leak rc $rc [$out]"

# 5. the PERTURB BAR still holds: a heavy (not --small) sharded perturbation on a gate host is refused
out=$(HEAVY_RUN_HOSTS="$ME gate-b" hr --shard 1/3 -- bash "$T/perturb-fake.sh" 2>"$T/err"); rc=$?
[ $rc = 22 ] && grep -q 'never runs on a gate host' "$T/err" && [ -z "$out" ] && ok "a sharded heavy perturbation on a gate host is still refused" \
  || bad "bar rc $rc [$(head -c 200 "$T/err")]"

# 6. --detach carries the shard to the unit's run (a stub systemd-run records the command it was given)
printf '#!/bin/sh\nprintf "%%s\\n" "$@" > "%s/unit-args"\n' "$T" > "$T/sdrun"; chmod +x "$T/sdrun"
out=$(HEAVY_RUN_SYSTEMD_RUN="$T/sdrun" hr --small --shard 2/5 --detach "$T/d.log" -- bash "$T/perturb-fake.sh" 2>&1); rc=$?
[ $rc = 0 ] && grep -qx -- '--shard' "$T/unit-args" && grep -qx '2/5' "$T/unit-args" && ok "--detach passes --shard 2/5 to the unit's run" \
  || bad "detach rc $rc [$out] [$(tr '\n' ' ' < "$T/unit-args" 2>/dev/null | head -c 300)]"

# 7. --host carries the shard over ssh as a flag: the stub ssh, like ssh, passes no HEAVY_RUN_SHARD in the environment
mkdir -p "$T/sb" "$T/hosts"
cat > "$T/sb/ssh" <<'EOF'
#!/usr/bin/env bash
while [ "${1:-}" = -o ]; do shift 2; done
h=$1; shift
printf '%s\n' "$*" >> "$STUB_LOG"
mkdir -p "$STUB_HOSTS/$h/.cache"
exec env -u HEAVY_RUN_SHARD -u HEAVY_RUN_LOCK -u HEAVY_RUN_SMALL_LOCK -u CLAUDECODE HOME="$STUB_HOSTS/$h" bash -c "$*"
EOF
chmod +x "$T/sb/ssh"
out=$(HEAVY_RUN_SSH="$T/sb/ssh" STUB_HOSTS="$T/hosts" STUB_LOG="$T/sshlog" hr --host farbox --shard 2/5 -- bash "$T/perturb-fake.sh" 2>"$T/err"); rc=$?
[ $rc = 0 ] && printf '%s\n' "$out" | grep -qx 'shard: 2/5' && [ "$(printf '%s\n' "$out" | grep '^ran ' | tr '\n' ' ')" = "ran M02 ran M07 " ] \
  && ok "--host passes --shard 2/5 over ssh; the far run takes M02 and M07" \
  || bad "host rc $rc out [$out] err [$(head -c 300 "$T/err")] ssh [$(tail -1 "$T/sshlog" 2>/dev/null | head -c 300)]"

# 8. every record names the shard (#793 Oracle r1, comment 8129669618): the set is green only when each of 1/N .. N/N
#    has its own exit 0, and a ticket that ended 75 or never ran must be visible in the records
for i in 1 2 3; do
  n=$(grep -c "^end=[^ ]* host=[^ ]* who=t-shard class=small shard=$i/3 queue=" "$T/jobs.log" 2>/dev/null)
  [ "${n:-0}" -ge 1 ] && ok "the job record of shard $i/3 says shard=$i/3" || bad "no record names shard $i/3 [$(grep -c . "$T/jobs.log" 2>/dev/null) lines]"
done
grep -E '^end=' "$T/jobs.log" | grep -v ' shard=' | grep -q ' exit=0 cmd=bash .*perturb-fake' \
  && ok "a run without --shard records no shard=" || bad "unsharded record [$(grep -v ' shard=' "$T/jobs.log" | tail -1 | head -c 200)]"
cat > "$T/perturb-holder.sh" <<EOF
. "$LIB"
heavy_run_shard_take || true
head -n 1 "\$HEAVY_RUN_SMALL_LOCK.holder"
EOF
out=$(hr --small --shard 2/3 -- bash "$T/perturb-holder.sh" 2>/dev/null)
printf '%s\n' "$out" | grep -q '^who=t-shard host=[^ ]* class=small shard=2/3 ' && ok "the holder line of shard 2/3 says shard=2/3" \
  || bad "holder [$(printf '%s' "$out" | head -c 300)]"
# a stub systemd-run that runs the unit's command with its output appended to the log, as the real one would
cat > "$T/sdrun-run" <<'EOF'
#!/usr/bin/env bash
log=""; while [ $# -gt 0 ] && [ "$1" != -- ]; do case $1 in StandardOutput=append:*) log=${1#StandardOutput=append:} ;; esac; shift; done
shift; "$@" >> "$log" 2>&1 < /dev/null
EOF
chmod +x "$T/sdrun-run"
for spec in 2/5 3/5; do
  rc_want=0; job="$T/perturb-fake.sh"
  if [ "$spec" = 3/5 ]; then printf '. "%s"\nm() { heavy_run_shard_take || return 0; exit 4; }\nfor i in 1 2 3; do m; done\n' "$LIB" > "$T/perturb-red.sh"; job="$T/perturb-red.sh"; rc_want=4; fi
  dl="$T/det-${spec%/*}.log"; : > "$dl"
  HEAVY_RUN_SYSTEMD_RUN="$T/sdrun-run" hr --small --shard "$spec" --detach "$dl" -- bash "$job" 2>"$T/err"; rc=$?
  if [ $rc = 0 ] && head -n 1 "$dl" | grep -q "^heavy-run: unit heavy-run-t-shard-[0-9]*-[0-9]*\.service, class small, shard $spec, started 20" \
     && [ "$(tail -n 2 "$dl" | sed -n 1p)" = "heavy-run: shard $spec exit $rc_want" ] && tail -n 1 "$dl" | grep -q "^heavy-run: exit $rc_want at 20" \
     && grep -q "class small shard=$spec;" "$T/err"; then
    ok "a detached shard $spec names itself on its start line, a shard exit line ($rc_want) and the detach line; the last line is still the exit"
  else
    bad "detached $spec rc $rc [$(head -n 1 "$dl" | head -c 160)] [$(tail -n 2 "$dl" | tr '\n' '|' | head -c 200)] [$(head -c 200 "$T/err")]"
  fi
done
out=$(HEAVY_RUN_SYSTEMD_RUN="$T/sdrun-run" hr --small --detach "$T/det-plain.log" -- bash "$T/perturb-fake.sh" 2>/dev/null)
head -n 1 "$T/det-plain.log" | grep -q '^heavy-run: unit heavy-run-t-shard-[0-9]*-[0-9]*\.service, class small, started 20' && ! grep -q 'shard ' "$T/det-plain.log" \
  && ok "a detached run without --shard keeps its old start line and no shard exit line" || bad "plain detach [$(head -c 300 "$T/det-plain.log")]"

# 9. heavy_run_shard_take in a subshell would lose its count (shard 1/3 then runs all, 2/3 and 3/3 none): the job stops
cat > "$T/perturb-sub.sh" <<EOF
. "$LIB"
m() { heavy_run_shard_take || return 0; echo "ran \$1"; }
for i in 1 2 3; do x=\$(m "M\$i"); echo "\$x"; done
echo "reached the end"
EOF
out=$(hr --small --shard 2/3 -- bash "$T/perturb-sub.sh" 2>"$T/err"); rc=$?
[ $rc != 0 ] && grep -q 'subshell' "$T/err" && ! printf '%s\n' "$out" | grep -q 'reached the end' \
  && ok "a take in a subshell stops the job, nonzero ($rc), named" || bad "subshell rc $rc out [$out] err [$(head -c 200 "$T/err")]"
# a harness that traps TERM (trap 'rm -rf "$TMP"' EXIT INT TERM, as 4 perturb scripts do) must still stop, not read green
cat > "$T/perturb-trap.sh" <<EOF
. "$LIB"
trap 'echo cleanup' TERM
m() { heavy_run_shard_take || return 0; echo "ran \$1"; }
for i in 1 2 3; do ( m "M\$i" ); done
echo "reached the end"
EOF
out=$(hr --small --shard 1/3 -- bash "$T/perturb-trap.sh" 2>"$T/err"); rc=$?
[ $rc != 0 ] && grep -q 'subshell' "$T/err" && ! printf '%s\n' "$out" | grep -q 'reached the end' \
  && ok "a TERM-trapping harness with a take in a subshell still stops, nonzero ($rc)" || bad "trapping harness rc $rc out [$out] err [$(head -c 200 "$T/err")]"
out=$(bash -c ". '$LIB'; x=\$(heavy_run_shard_take; echo k); echo \"\$x\"" 2>&1); rc=$?
[ $rc = 0 ] && [ "$out" = k ] && ok "without a shard, a take in a subshell is harmless (every mutant)" || bad "no-shard subshell rc $rc [$out]"

echo "heavy-run-shard: $pass passed, $fail failed"
[ "$fail" = 0 ]
