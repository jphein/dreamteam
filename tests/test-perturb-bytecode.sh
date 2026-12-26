#!/usr/bin/env bash
# dreamteam — tests/test-perturb-bytecode.sh: no suite and no perturbation runner can test stale Python bytecode.
#
# Friction row 537 (12-14 22:50, morpheus-palace): a perturbation harness can load a PREVIOUS break's .pyc (same size, same
# mtime second), so a .py mutant tests old bytecode and its red/green proves nothing. The rule: every runner that mutates
# or runs Python under test sets PYTHONDONTWRITEBYTECODE=1 and a PYTHONPYCACHEPREFIX no run can read a cache from
# (an unwritable path: reads find nothing, writes fail silently), so source is always what runs.
#   • tests/run.sh exports both for every suite it starts;
#   • every tests/perturb-*.sh that names a .py file exports both (or runs python with -B);
#   • THE LIVE CHECK: a .py mutated twice within one second, same size, runs the SECOND body with the rule set, and
#     (CONTROL) runs the FIRST body without it once a cache exists, so the check can see the problem it guards.
#   • python3 -I reads neither variable (row 736): the same live check shows that, and what does work for it.
#     Runners are NOT scanned for it: the exports above do not cover a -I import.
#
# Run standalone:  bash tests/test-perturb-bytecode.sh
set -uo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
# never bare /tmp (on a small host it is a few hundred MB of RAM): the runtime dir, else the user's cache
TMP="$(mktemp -d "${XDG_RUNTIME_DIR:-$HOME/.cache}/perturb-bytecode.XXXXXX")" || exit 2; trap 'rm -rf "$TMP"' EXIT
PASS=0; FAIL=0
pass() { echo "PASS: $1"; PASS=$((PASS + 1)); }
fail() { echo "FAIL: $1"; FAIL=$((FAIL + 1)); }

grep -q '^export PYTHONDONTWRITEBYTECODE=1 PYTHONPYCACHEPREFIX=/dev/null/pyc$' "$ROOT/tests/run.sh" && pass "run.sh exports the rule for every suite" || fail "run.sh does not export PYTHONDONTWRITEBYTECODE and PYTHONPYCACHEPREFIX"
for f in "$ROOT"/tests/perturb-*.sh; do
  b=$(basename "$f")
  grep -q '\.py' "$f" || continue
  if grep -q '^export PYTHONDONTWRITEBYTECODE=1 PYTHONPYCACHEPREFIX=/dev/null/pyc$' "$f" || ! grep -qE 'python3? ' "$f"; then pass "$b: bytecode rule set (or it runs no python itself)"; else fail "$b names a .py and sets no bytecode rule"; fi
done

# --- the live check ---------------------------------------------------------------------------------------------
mkdir -p "$TMP/m"
printf 'def f():\n    return "AAAA"\n' > "$TMP/m/mod.py"
run() { ( cd "$TMP/m" && env "$@" python3 -c 'import mod; print(mod.f())' ); }
touch -d '2026-01-01 00:00:00' "$TMP/m/mod.py"
out1=$(run PYTHONDONTWRITEBYTECODE=0 PYTHONPYCACHEPREFIX= )      # a normal run: writes a .pyc for AAAA
printf 'def f():\n    return "BBBB"\n' > "$TMP/m/mod.py"      # same size ...
touch -d '2026-01-01 00:00:00' "$TMP/m/mod.py"                # ... same mtime second
ctl=$(run PYTHONDONTWRITEBYTECODE=0 PYTHONPYCACHEPREFIX= )
[ "$out1" = AAAA ] && [ "$ctl" = AAAA ] && pass "CONTROL: without the rule a mutant of the same size and mtime second runs the OLD bytecode (got $ctl, wanted BBBB)" || fail "CONTROL: the stale-bytecode case did not reproduce (first $out1, second $ctl): this check cannot see the problem"
rm -rf "$TMP/m/__pycache__"
out2=$(run PYTHONDONTWRITEBYTECODE=1 PYTHONPYCACHEPREFIX=/dev/null/pyc)
[ "$out2" = BBBB ] && pass "with the rule the second mutant runs its own source (BBBB)" || fail "with the rule got $out2"
printf 'def f():\n    return "AAAA"\n' > "$TMP/m/mod.py"; touch -d '2026-01-01 00:00:00' "$TMP/m/mod.py"
run PYTHONDONTWRITEBYTECODE=0 PYTHONPYCACHEPREFIX= >/dev/null    # a stale AAAA cache exists again
printf 'def f():\n    return "CCCC"\n' > "$TMP/m/mod.py"; touch -d '2026-01-01 00:00:00' "$TMP/m/mod.py"
out3=$(run PYTHONDONTWRITEBYTECODE=1 PYTHONPYCACHEPREFIX=/dev/null/pyc)
[ "$out3" = CCCC ] && pass "with the rule, even a stale cache on disk (same size and mtime) is ignored (CCCC)" || fail "stale cache on disk won: $out3"
[ ! -e "$TMP/m/__pycache__/mod.cpython-"*.pyc ] 2>/dev/null; ls "$TMP/m/__pycache__" 2>/dev/null | grep -q 'mod' && pass "(the stale cache file really was there)" || fail "no stale cache file was ever written: the stale case was not set up"

# --- python3 -I (row 736): -I implies -E, so neither variable reaches it ---------------------------------------
irun() { ( cd "$TMP/m" && env PYTHONDONTWRITEBYTECODE=1 PYTHONPYCACHEPREFIX=/dev/null/pyc python3 "$@" -c 'import sys; sys.path.insert(0, "."); import mod; print(mod.f())' ); }
same() { printf 'def f():\n    return "%s"\n' "$1" > "$TMP/m/mod.py"; touch -d '2026-01-01 00:00:00' "$TMP/m/mod.py"; }
stale() { rm -rf "$TMP/m/__pycache__"; same AAAA; irun -I >/dev/null; same DDDD; }   # an AAAA cache, then the mutant
stale; got=$(irun -I)
[ "$got" = AAAA ] && pass "CONTROL: python3 -I ignores the exported rule and runs the OLD bytecode" || fail "-I with the rule exported got $got, wanted the stale AAAA: the gap this section states is gone, restate it"
stale; got=$(irun -I -B)
[ "$got" = AAAA ] && pass "CONTROL: -I -B still READS a stale cache (it only stops writing one)" || fail "-I -B got $got, wanted the stale AAAA"
stale; got=$(irun -I -X pycache_prefix=/dev/null/pyc)
[ "$got" = DDDD ] && pass "-I -X pycache_prefix=/dev/null/pyc runs the mutant's own source" || fail "-I -X pycache_prefix got $got"
stale; rm -rf "$TMP/m/__pycache__"; got=$(irun -I)
[ "$got" = DDDD ] && pass "-I after removing __pycache__ runs the mutant's own source" || fail "-I after the purge got $got"
grep -q '^# python3 -I .*-X pycache_prefix=/dev/null/pyc' "$ROOT/tests/run.sh" && pass "run.sh says what a python3 -I caller must do" || fail "run.sh does not say what a python3 -I caller must do: its export reaches no -I python"

echo "---"; echo "$PASS passed, $FAIL failed"; [ "$FAIL" -eq 0 ]
