#!/usr/bin/env bash
# tests/mutant-preamble.sh: what a mutant runner here takes as "inside a heavy-run ticket". Covers: on a gate host a bare run
# is refused (2, said); a run under a heavy-run.sh that holds the small lock, a small slot K (LOCK.K, the small class has slots)
# or the long lock goes on; one under a long LOCK.2 (the long class has no slots, so no ticket holds it) or under the heavy lock
# is refused; an argument is refused (2, said) before anything else.
set -uo pipefail
R="$(cd "$(dirname "$0")/.." && pwd)"
pass=0; fail=0
ok()  { echo "PASS: $*"; pass=$((pass + 1)); }
bad() { echo "FAIL: $*"; fail=$((fail + 1)); }
T=$(mktemp -d "${XDG_RUNTIME_DIR:-$HOME/.cache}/test-mutant-preamble.XXXXXX") || { echo "FAIL: mktemp"; exit 1; }
trap 'rm -rf -- "$T"' EXIT
export HOME="$T/home"; mkdir -p "$HOME/.cache" "$T/bin"
ME=$(hostname -s 2>/dev/null || hostname); ME=${ME%%.*}
export HEAVY_RUN_HOSTS="$ME" HEAVY_RUN_MIN_FREE_GB=0 HEAVY_RUN_CONFIG=/nonexistent/config.json   # this host is a gate host here
unset HEAVY_RUN_LOCK HEAVY_RUN_SMALL_LOCK HEAVY_RUN_LONG_LOCK CLAUDECODE
# a runner that starts with the preamble, as every perturb-* here does
printf '#!/usr/bin/env bash\n. "%s/tests/mutant-preamble.sh" "$@" || exit 2\necho RAN\n' "$R" > "$T/bin/perturb-x.sh"
# a stand-in heavy-run.sh: holds LOCK (flock, write) and runs the rest under it, as a ticket does
printf '#!/usr/bin/env bash\nexec 9>>"$1" || exit 1; flock 9 || exit 1; shift; "$@"\n' > "$T/bin/heavy-run.sh"
under() { bash "$T/bin/heavy-run.sh" "$1" bash "$T/bin/perturb-x.sh" > "$T/out" 2> "$T/err"; echo $?; }

rc=$(bash "$T/bin/perturb-x.sh" > "$T/out" 2> "$T/err"; echo $?)
[ "$rc" = 2 ] && ! grep -q RAN "$T/out" && grep -q 'no mutant runs here outside a heavy-run --small or --long ticket' "$T/err" \
  && ok "a bare run on a gate host: refused (2), said" || bad "bare run: rc $rc $(head -c 200 "$T/err")"
rc=$(bash "$T/bin/perturb-x.sh" extra > "$T/out" 2> "$T/err"; echo $?)
[ "$rc" = 2 ] && grep -q 'does not take' "$T/err" && ok "an argument: refused (2), said" || bad "argument: rc $rc $(head -c 200 "$T/err")"
for l in heavy-small.lock heavy-small.lock.2 heavy-small.lock.8 heavy-long.lock; do
  rc=$(under "$HOME/.cache/$l")
  [ "$rc" = 0 ] && grep -q RAN "$T/out" && ok "under a heavy-run holding $l: a ticket, the runner goes on" || bad "$l: rc $rc $(head -c 200 "$T/err")"
done
for l in heavy-long.lock.2 heavy-job.lock heavy-job.lock.2 heavy-small.lock.9; do
  rc=$(under "$HOME/.cache/$l")
  [ "$rc" = 2 ] && ! grep -q RAN "$T/out" && ok "under a heavy-run holding $l: not a ticket, refused" || bad "$l counted as a ticket: rc $rc"
done
echo "mutant-preamble: $pass passed, $fail failed"
[ $fail -eq 0 ]
