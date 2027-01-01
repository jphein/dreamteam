#!/usr/bin/env bash
# scripts/heavy-run.sh, NO-MUTANT HOSTS (Flow 8c7cfe5b): a host in HEAVY_RUN_NO_MUTANT_HOSTS (default familiar) runs no
# perturbation or mutant run in any class; a single suite runs there as before; every other host is unchanged.
# The host name is a stub's, never this machine's. Job files are relative, so no path of $T decides a case.
set -uo pipefail
R="$(cd "$(dirname "$0")/.." && pwd)"; S="${NOMUT_SCRIPT:-$R/scripts/heavy-run.sh}"
pass=0; fail=0
ok()  { echo "PASS: $*"; pass=$((pass + 1)); }
bad() { echo "FAIL: $*"; fail=$((fail + 1)); }
T=$(mktemp -d "${XDG_RUNTIME_DIR:-$HOME/.cache}/test-heavy-nomut.XXXXXX") || { echo "FAIL: mktemp"; exit 1; }
trap '[ "$BASHPID" != "$$" ] || rm -rf -- "$T"' EXIT
mkdir -p -- "$T/cwd/j" "$T/home/.cache" "$T/shim" && cd -- "$T/cwd" || { echo "FAIL: cd"; exit 1; }
printf '#!/bin/sh\nprintf "Type\\next4\\n"\n' > "$T/shim/df"
printf '#!/bin/sh\necho "$STUB_HOSTNAME"\n' > "$T/shim/hostname"
printf '#!/bin/sh\necho "$*" >> "$SSH_LOG"\nexit 0\n' > "$T/shim/ssh-stub"
chmod +x "$T/shim/"*
unset LANE LANE_TMP_BASE LANE_TMP_ALLOW_TMPFS AGENT_MAIL_FROM ASK_WHO CLAUDECODE HEAVY_RUN_SHARD
for v in $(compgen -v HEAVY_RUN_); do unset "$v"; done   # the default lists are what is tested
export HOME="$T/home" PATH="$T/shim:$PATH" SSH_LOG="$T/ssh.log" HEAVY_RUN_SSH="$T/shim/ssh-stub"
export HEAVY_RUN_LOCK="$T/lock" HEAVY_RUN_SMALL_LOCK="$T/small" HEAVY_RUN_LONG_LOCK="$T/long" HEAVY_RUN_JOBLOG="$T/jobs.log"
export HEAVY_RUN_SLOTS=1 HEAVY_RUN_MEM_FLOOR_MB=0 HEAVY_RUN_MIN_FREE_GB=0 HEAVY_RUN_CONFIG="$T/none.json"
export HEAVY_RUN_MAX_LOAD=0 HEAVY_RUN_MAX_PAYLOAD=0 HEAVY_RUN_POLL=1 HEAVY_RUN_QPOLL=1 HEAVY_RUN_QPOLL_MIN=1
printf 'touch j/ran\n' > j/perturb-y.sh
printf 'touch j/ran\n' > j/mutants-z.sh
printf 'touch j/ran\nexit 0\nbash tests/perturb-deep.sh\n' > j/batch.sh
printf 'touch j/ran\necho "$HEAVY_RUN_SHARD"\n' > j/perturb-shard.sh
printf '# the mutant list is elsewhere: this runs one suite\ntouch j/ran\n' > j/suite.sh
at() { local h=$1; shift; rm -f j/ran; : > "$SSH_LOG"; STUB_HOSTNAME=$h env "$@" 2> "$T/err"; rc=$?; }   # as host h
refused() { [ "$rc" -eq 22 ] && [ ! -e j/ran ] && grep -q 'HEAVY_RUN_NO_MUTANT_HOSTS), in any class' "$T/err"; }
ran() { [ "$rc" -eq 0 ] && [ -e j/ran ]; }
say() { echo "rc $rc $(head -c 300 "$T/err")"; }

# 1. the default list, every class and every way a job is recognised
for c in --small --long ""; do
  for j in perturb-y mutants-z batch; do
    # shellcheck disable=SC2086
    at familiar bash "$S" $c --wait 5 -- bash "j/$j.sh"
    refused && ok "familiar, ${c:-heavy}: $j.sh is refused (22), not run" || bad "1 ${c:-heavy} $j: $(say)"
  done
done
at familiar bash "$S" --small --wait 5 -- ionice -c3 nice -n 15 timeout 60 bash j/batch.sh
refused && ok "familiar: a batch behind ionice, nice and timeout is refused" || bad "1 wrapped: $(say)"
at familiar bash "$S" --small --shard 1/3 --wait 5 -- bash j/perturb-shard.sh
refused && ok "familiar: one shard of a set is refused" || bad "1 shard: $(say)"
at familiar bash "$S" --small --detach "$T/d.log" -- bash j/perturb-y.sh
refused && [ ! -e "$T/d.log" ] && ok "familiar: --detach is refused before a unit starts" || bad "1 detach: $(say)"
grep -q 'on a lane host (serialhub)' "$T/err" && ok "the refusal names where to run it" || bad "1 text: $(say)"
[ ! -s "$T/jobs.log" ] && ok "a refusal takes no ticket and leaves no job record" || bad "1 record: $(cat "$T/jobs.log")"

# 2. the host name is matched as the other lists are: case and domain
for h in FAMILIAR familiar.example.lan; do
  at "$h" bash "$S" --small --wait 5 -- bash j/perturb-y.sh
  refused && ok "host name $h: refused" || bad "2 $h: $(say)"
done

# 3. sent there from another host by --host: refused at the caller, no ssh
at elsewhere bash "$S" --host familiar --wait 5 -- bash j/batch.sh
refused && [ ! -s "$SSH_LOG" ] && ok "--host familiar from another host: refused, no ssh" || bad "3 --host: $(say) ssh [$(cat "$SSH_LOG")]"

# 4. single suites run as before, in each class; a word in a comment is not a mutant run
for c in --small --long ""; do
  # shellcheck disable=SC2086
  at familiar bash "$S" $c --wait 5 -- bash j/suite.sh
  ran && ok "familiar, ${c:-heavy}: a single suite runs" || bad "4 ${c:-heavy} suite: $(say)"
done
# a suite is a suite by its name (test-*, test_*), whatever its text or name says of mutants; a mutant word beside it counts
printf 'touch j/ran\n: bash tests/perturb-x.sh\n' > j/test-about-perturb.sh
cp j/test-about-perturb.sh j/test_mutant_table.sh; echo 'mutant records, data only' > j/notes.txt
for j in test-about-perturb test_mutant_table; do
  at familiar bash "$S" --small --wait 5 -- ionice -c3 nice -n 15 bash "j/$j.sh" j/notes.txt
  ran && ok "familiar: the suite $j.sh runs" || bad "4 $j: $(say)"
done
at familiar bash "$S" --small --wait 5 -- bash j/test-about-perturb.sh perturb
refused && ok "familiar: a suite told to perturb is refused" || bad "4 suite perturb word: $(say)"
at familiar bash "$S" --probe --small
[ $rc -eq 0 ] && ok "familiar: --probe --small still answers" || bad "4 probe: $(say)"

# 4b. THE NAMES: a case per name, as the CMD word and as a line of a plainly named job script; the names are real ones
n=0
for j in perturb-x.sh x-perturb.sh perturb_x.py MUTANTS-x.py s15_r3_mutants.py breaks.py dtbreaks.sh zcbreaks2.sh mutate.sh mutate-bug2.sh sconce-160-mut.sh mut2.sh mut850.sh mutjob.sh mutp-1.sh jdmut2.sh green-pert.sh; do
  n=$((n + 1)); printf 'touch j/ran\n' > "j/$j"; printf 'touch j/ran\n: python3 -I tools/%s a b\n' "$j" > j/plain.sh
  at familiar bash "$S" --small --wait 5 -- bash "j/$j"
  refused && ok "name $j: refused as the job" || bad "4b $j: $(say)"
  at familiar bash "$S" --small --wait 5 -- bash j/plain.sh
  refused && ok "name $j: refused inside a job script" || bad "4b $j in a script: $(say)"
  at familiar bash "$S" --small --wait 5 -- bash j/suite.sh "tools/$j" x
  refused && ok "name $j: refused as an argument" || bad "4b $j argument: $(say)"
done
[ "$n" = 17 ] && ok "17 names tried" || bad "4b count: $n"
# words that only look like one
printf 'touch j/ran\necho "two line breaks, a mutable list, commute.sh, expert.sh, mutex.py, repro_call_mute.py"\n' > j/words.sh
at familiar bash "$S" --small --wait 5 -- bash j/words.sh
ran && ok "words and files that only look like a name: runs" || bad "4b plain words: $(say)"
printf 'touch j/ran\n: bash tests/test-mutants-table.sh > out\n' > j/two-suites.sh
at familiar bash "$S" --small --wait 5 -- bash j/two-suites.sh
ran && ok "a job script that runs a suite named for mutants: runs" || bad "4b suite in script: $(say)"
printf 'touch j/ran\nmut() { :; }\nmut one\n' > j/helper.sh
at familiar bash "$S" --small --wait 5 -- bash j/helper.sh
refused && ok "a plainly named script with a mut() helper: refused" || bad "4b mut(): $(say)"
# a wrapper that runs the suite behind it: the suite is judged, not the wrapper's own text
printf '#!/bin/sh\n: "no live host for a perturbation run"\nexec "$@"\n' > j/no_live_hosts.sh; chmod +x j/no_live_hosts.sh
at familiar bash "$S" --small --wait 5 -- j/no_live_hosts.sh bash j/suite.sh
ran && ok "a suite behind no_live_hosts.sh: runs" || bad "4b wrapper suite: $(say)"
at familiar bash "$S" --small --wait 5 -- j/no_live_hosts.sh bash j/batch.sh
refused && ok "a batch behind no_live_hosts.sh: refused" || bad "4b wrapper batch: $(say)"
# 4c. a shape it cannot open, and --who
at familiar bash "$S" --small --wait 5 -- bash -c 'touch j/ran; : bash tests/perturb-x.sh > /dev/null'
refused && ok "inline code that runs a perturb: refused" || bad "4c inline: $(say)"
at familiar bash "$S" --small --wait 5 -- bash -c 'touch j/ran; : bash tests/test-mutants-table.sh > /dev/null'
ran && ok "inline code that runs a suite: runs" || bad "4c inline suite: $(say)"
for w in tests/perturb-x.sh /x/y/s15_r3_mutants.py breaks.py; do
  at familiar bash "$S" --small --who "$w" --wait 5 -- bash j/suite.sh
  refused && ok "--who $w: refused whatever the job" || bad "4c who $w: $(say)"
done
at familiar bash "$S" --queue --small --who w1-mutants
[ "$rc" -eq 0 ] && ok "--queue only reads: any --who" || bad "4c queue: $(say)"
at familiar bash "$S" --next nobody --reason why --small --who w1-mutants
! grep -q 'HEAVY_RUN_NO_MUTANT_HOSTS), in any class' "$T/err" && ok "--next starts no job: not this refusal" || bad "4c next: $(say)"
at familiar bash "$S" --small --who plan-62 --wait 5 -- bash j/suite.sh
ran && ok "--who a lane: runs" || bad "4c who lane: $(say)"

# 5. other hosts are as before
at serialhub bash "$S" --small --wait 5 -- bash j/batch.sh
ran && ok "serialhub: --small runs a batch" || bad "5 serialhub: $(say)"
at elsewhere bash "$S" --small --wait 5 -- bash j/batch.sh
ran && ok "a host on no list: --small runs a batch" || bad "5 elsewhere: $(say)"
at serialhub bash "$S" --wait 5 -- bash j/batch.sh
[ $rc -eq 22 ] && [ ! -e j/ran ] && grep -q 'never runs on a gate host' "$T/err" \
  && ok "serialhub, heavy: still the gate-host refusal" || bad "5 heavy: $(say)"

# 6. the list is the caller's: another host, none, and an entry that is not a host name (22, never dropped)
at hx HEAVY_RUN_NO_MUTANT_HOSTS="hw,HX" bash "$S" --small --wait 5 -- bash j/perturb-y.sh
refused && ok "a list of two: its second host refuses" || bad "6 list: $(say)"
at familiar HEAVY_RUN_NO_MUTANT_HOSTS="" bash "$S" --small --wait 5 -- bash j/perturb-y.sh
ran && ok "an empty list is empty, not the default" || bad "6 empty: $(say)"
at elsewhere HEAVY_RUN_NO_MUTANT_HOSTS="familiar bad/name" bash "$S" --small --wait 5 -- bash j/suite.sh
[ $rc -eq 22 ] && [ ! -e j/ran ] && grep -q 'HEAVY_RUN_NO_MUTANT_HOSTS holds an entry that is not a host name: bad/name' "$T/err" \
  && ok "an entry that is not a host name: 22, said" || bad "6 bad entry: $(say)"

echo "$pass passed, $fail failed"
[ "$fail" -eq 0 ]
