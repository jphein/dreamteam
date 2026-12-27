#!/usr/bin/env bash
# By hand, not under run.sh: one mutation per rule of the per-suite TMPDIR change, each applied to a COPY.
#   m: tests/run.sh, copied; tests/test-run-tmpdir.sh must go red on it (RTT_RUN points the test at the copy).
#   o: tests/oracle-stamp-guard.py in a copy of the tree; that copy's tests/test-oracle-stamp-guard.sh must go red.
# A mutation whose text is not found prints NOT APPLIED and fails the harness. ONLY=<regex> runs a few.
# No mutant for run.sh's per-suite `rm -rf -- "$st"`: its EXIT trap removes the whole private dir, so the only effect
# (a long run's leftovers freed suite by suite) is not something a test of the run's outcome can see.
set -uo pipefail
# a .py mutant must never run a previous break's bytecode (tests/test-perturb-bytecode.sh)
export PYTHONDONTWRITEBYTECODE=1 PYTHONPYCACHEPREFIX=/dev/null/pyc
R="$(cd "$(dirname "$0")/.." && pwd)"
T=$(mktemp -d "${XDG_RUNTIME_DIR:-$HOME/.cache}/perturb-run-tmpdir.XXXXXX") || exit 2
trap 'rm -rf -- "$T"' EXIT
red=0; notred=0; na=0
want() { [ -z "${ONLY:-}" ] || [[ $1 =~ $ONLY ]]; }
edit() {   # edit <file>: replace OLD (exactly once) with NEW in place
  python3 -I - "$1" <<'P'
import os, sys
p = sys.argv[1]; t = open(p, encoding="utf-8").read(); o = os.environ["OLD"]
if t.count(o) != 1: sys.exit(3)
open(p, "w", encoding="utf-8").write(t.replace(o, os.environ["NEW"]))
P
}
verdict() {   # verdict <name> <test rc>
  if [ "$2" -eq 0 ]; then echo "$1: STILL GREEN"; notred=$((notred+1)); else echo "$1: red"; red=$((red+1)); fi
}
m() {
  want "$1" || return 0
  cp "$R/tests/run.sh" "$T/run.sh"
  if ! OLD="$2" NEW="$3" edit "$T/run.sh"; then echo "$1: NOT APPLIED"; na=$((na+1)); return; fi
  mkdir -p "$T/x"
  TMPDIR="$T/x" RTT_RUN="$T/run.sh" timeout 120 bash "$R/tests/test-run-tmpdir.sh" > /dev/null 2>&1; verdict "$1" $?
  rm -rf -- "$T/x"
}
o() {
  want "$1" || return 0
  rm -rf -- "$T/tree"; mkdir -p "$T/tree"
  (cd "$R" && git ls-files -z | xargs -0 tar -cf - --) | tar -xf - -C "$T/tree"   # the working files, as they are
  if ! OLD="$2" NEW="$3" edit "$T/tree/tests/oracle-stamp-guard.py"; then echo "$1: NOT APPLIED"; na=$((na+1)); return; fi
  mkdir -p "$T/x"
  TMPDIR="$T/x" timeout 300 bash "$T/tree/tests/test-oracle-stamp-guard.sh" > /dev/null 2>&1; verdict "$1" $?
  rm -rf -- "$T/x" "$T/tree"
}
m "no TMPDIR of its own"           'TMPDIR="$st" TMP="$st" TEMP="$st" bash "$t"' 'bash "$t"'
m "TMP and TEMP not set"           'TMPDIR="$st" TMP="$st" TEMP="$st"' 'TMPDIR="$st"'
m "one TMPDIR for every suite"     'st="$PRIV/tmp${pad:-/p}/$name"' 'st="$PRIV/tmp${pad:-/p}/all"'
m "the suite's dirs take the caller's umask" '( umask 077 && mkdir -p "$st" )' 'mkdir -p "$st"'
m "no padding"                     'need=$(( RUN_TMPDIR_MIN - ${#PRIV} - ${#name} - 4 ))' 'need=0'
m "leftovers not looked at"        'if [ -n "$left" ]; then' 'if false; then'
m "a leftover is not a failure"    'if [ -z "$why" ]; then' 'if [ "$src" -eq 0 ]; then'
m "leftovers not named"            ': $(printf '"'"'%s\n'"'"' "$left" | head -3 | tr '"'"'\n'"'"' '"'"' '"'"' | sed '"'"'s/ $//'"'"')"' '"'
m "compile cache in a suite's TMPDIR" 'export NODE_COMPILE_CACHE="${NODE_COMPILE_CACHE:-$PRIV/node-compile-cache}"' ':'
m "leftovers miscounted"           'n=$(printf '"'"'%s\n'"'"' "$left" | wc -l)' 'n=1'
o "a case gets no TMPDIR"          ',
                TMPDIR=p["tmp"], TMP=p["tmp"], TEMP=p["tmp"])' ')'
o "the sandbox has no tmp dir"     '("home", "work", "bin", "posted", "state", "tmp")' '("home", "work", "bin", "posted", "state")'
echo "perturb-run-tmpdir: $red red, $notred still green, $na not applied"; [ "$notred" -eq 0 ] && [ "$na" -eq 0 ]
