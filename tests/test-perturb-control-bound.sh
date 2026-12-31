#!/usr/bin/env bash
# dreamteam tests: the positive control of tests/perturb-heavy-run*.sh (Flow 31850fc4). The default mutant bound (150 s)
# was under the heavy-run suite's own time on a loaded host (194 s), so the control was killed at the bound and the run
# was void. Every runner with a bounded control is run here from a copy of the tree, with its suites replaced by a
# stub that passes at once and a `timeout` shim first on PATH that stands in for time:
#   it records every bound it is handed; it answers 124 at once when that bound is under FAKE_SECONDS (the suite's
#   pretend run time); and on the FIRST call (the control) it can really sleep FAKE_REAL seconds before running.
# Rows per runner:
#   a. a control that takes 194 s is green under the default, and the line names it;
#   b. a control past any bound says CONTROL TIMED OUT, exits 3 and runs no mutant (never "not green", never a result);
#   c. the mutants' bound is derived from the control's measured time (PERTURB_MUTANT_FACTOR/MIN), and printed;
#   d. guard: MUTANT_TIMEOUT still fixes every bound, the control's too.
# WO_ROOT-style: PCB_ROOT is the tree under test (default this repo).
set -uo pipefail
HERE="$(cd "$(dirname "$0")/.." && pwd)"
ROOT="${PCB_ROOT:-$HERE}"
T="$(mktemp -d)"
trap 'rm -rf "$T"' EXIT
PASS=0; FAIL=0
ok()  { PASS=$((PASS+1)); echo "PASS: $1"; }
bad() { FAIL=$((FAIL+1)); echo "FAIL: $1"; [ -n "${2:-}" ] && printf '      got: %s\n' "$2"; }

# runner -> the suites it runs (each replaced by the stub)
declare -A SUITES=(
  [perturb-heavy-run.sh]="test-heavy-run.sh"
  [perturb-heavy-run-admit.sh]="test-heavy-run-admit.sh test-heavy-run-meter.sh"
  [perturb-heavy-run-capacity.sh]="test-heavy-run-capacity.sh"
  [perturb-heavy-run-disk.sh]="test-heavy-run-disk.sh"
  [perturb-heavy-run-summary.sh]="test-heavy-run-summary.sh"
  [perturb-heavy-run-toolchain.sh]="test-heavy-run-toolchain.sh"
)

REAL_TIMEOUT="$(command -v timeout)" || { echo "no timeout"; exit 1; }
mkdir -p "$T/shim"
cat > "$T/shim/timeout" <<EOF
#!/usr/bin/env bash
# timeout shim: [-k N] BOUND CMD...
[ "\$1" = -k ] && shift 2
b=\$1; shift
echo "\$b" >> "\$PCB_LOG"
n=\$(wc -l < "\$PCB_LOG")
[ "\$b" -lt "\${FAKE_SECONDS:-0}" ] && exit 124
[ "\$n" = 1 ] && [ "\${FAKE_REAL:-0}" -gt 0 ] && sleep "\$FAKE_REAL"
exec "$REAL_TIMEOUT" "\$b" "\$@"
EOF
chmod +x "$T/shim/timeout"

# tree <runner>: a copy of what the runner reads, its suites stubbed green
tree() {
  local r=$1 F="$T/tree-${1%.sh}" s
  rm -rf "$F"; mkdir -p "$F/scripts" "$F/tests/lib"
  cp "$ROOT/tests/$r" "$F/tests/$r"
  cp "$ROOT/scripts/heavy-run.sh" "$ROOT/scripts/heavy-run-meter.sh" "$F/scripts/" 2>/dev/null
  [ -f "$ROOT/tests/lib/perturb-control.sh" ] && cp "$ROOT/tests/lib/perturb-control.sh" "$F/tests/lib/"
  for s in ${SUITES[$r]}; do printf '#!/usr/bin/env bash\nexit 0\n' > "$F/tests/$s"; done
  echo "$F"
}

# go <runner> <name> [VAR=value...]: run it from its copy; output $T/<name>.out, rc $T/<name>.rc, bounds $T/<name>.log
go() {
  local r=$1 name=$2 F; shift 2
  F=$(tree "$r"); : > "$T/$name.log"
  env -u MUTANT_TIMEOUT -u PERTURB_CONTROL_TIMEOUT -u PERTURB_MUTANT_FACTOR -u PERTURB_MUTANT_MIN \
    PATH="$T/shim:$PATH" PCB_LOG="$T/$name.log" MUTANT_LOGS="$T/$name.logs" XDG_STATE_HOME="$T/state" "$@" \
    bash "$F/tests/$r" > "$T/$name.out" 2>&1
  echo $? > "$T/$name.rc"
}
out() { cat "$T/$1.out"; }
rc()  { cat "$T/$1.rc"; }
bounds() { tr '\n' ' ' < "$T/$1.log"; }

for r in "${!SUITES[@]}"; do
  k=${r%.sh}; k=${k#perturb-}
  [ -f "$ROOT/tests/$r" ] || { bad "$k: runner present" "missing"; continue; }

  # a. a 194 s control is green under the default
  go "$r" "$k-a" FAKE_SECONDS=194
  grep -qE '^control: .*green in' "$T/$k-a.out" && ! grep -q 'TIMED OUT' "$T/$k-a.out" \
    && ok "$k a: a control that takes 194 s is green under the default bound" \
    || bad "$k a: a control that takes 194 s is green under the default bound" "$(grep -m1 -E 'CONTROL|control' "$T/$k-a.out") rc=$(rc "$k-a") bounds=$(bounds "$k-a")"

  # b. a control past any bound: TIMED OUT, exit 3, no mutant
  go "$r" "$k-b" FAKE_SECONDS=999999
  [ "$(rc "$k-b")" = 3 ] && grep -q '^CONTROL TIMED OUT' "$T/$k-b.out" && [ "$(wc -l < "$T/$k-b.log")" = 1 ] \
    && ok "$k b: a control past its bound says CONTROL TIMED OUT, exits 3 and runs no mutant" \
    || bad "$k b: a control past its bound says CONTROL TIMED OUT, exits 3 and runs no mutant" "$(grep -m1 -E 'CONTROL|control' "$T/$k-b.out") rc=$(rc "$k-b") runs=$(wc -l < "$T/$k-b.log")"

  # c. the mutants' bound comes from the control's measured time
  go "$r" "$k-c" FAKE_REAL=2 PERTURB_MUTANT_FACTOR=3 PERTURB_MUTANT_MIN=1
  secs=$(sed -nE 's/^control: .*green in ([0-9]+)s.*/\1/p' "$T/$k-c.out" | head -1)
  second=$(tail -n 1 "$T/$k-c.log"); [ "$(wc -l < "$T/$k-c.log")" -ge 2 ] || second=""   # the last run is a mutant's
  [ -n "$secs" ] && [ "$secs" -ge 2 ] && [ -n "$second" ] && [ "$second" = "$(( 3 * secs > 1 ? 3 * secs : 1 ))" ] \
    && grep -qE "^control: .*mutants bound ${second}s" "$T/$k-c.out" \
    && ok "$k c: the control is timed (${secs}s) and the mutants' bound is 3 x that (${second}s), printed" \
    || bad "$k c: the mutants' bound is derived from the timed control" "$(grep -m1 -E 'CONTROL|control' "$T/$k-c.out") bounds=$(bounds "$k-c")"

  # d. guard: MUTANT_TIMEOUT fixes every bound
  go "$r" "$k-d" MUTANT_TIMEOUT=77
  [ -n "$(bounds "$k-d")" ] && [ -z "$(grep -vx 77 "$T/$k-d.log")" ] && grep -qE '^control: .*green' "$T/$k-d.out" \
    && ok "$k d: MUTANT_TIMEOUT still fixes every bound (77 s)" \
    || bad "$k d: MUTANT_TIMEOUT still fixes every bound" "bounds=$(bounds "$k-d") $(grep -m1 -E 'CONTROL|control' "$T/$k-d.out")"
done

echo "perturb control bound: $PASS passed, $FAIL failed"
[ "$FAIL" = 0 ]
