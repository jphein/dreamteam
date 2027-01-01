#!/usr/bin/env bash
# dreamteam — tests/test-perturb-bytecode.sh: no suite and no perturbation runner can test stale Python bytecode.
#
# Friction row 537 (12-14 22:50, morpheus-palace): a perturbation harness can load a PREVIOUS break's .pyc (same size, same
# mtime second), so a .py mutant tests old bytecode and its red/green proves nothing. The rule: every runner that mutates
# or runs Python under test sets PYTHONDONTWRITEBYTECODE=1 and a PYTHONPYCACHEPREFIX no run can read a cache from
# (an unwritable path: reads find nothing, writes fail silently), so source is always what runs.
#   • tests/run.sh gives every suite a FRESH, WRITABLE PYTHONPYCACHEPREFIX inside its own per-run temp dir (rows 736/743,
#     12-19): the unwritable /dev/null/pyc it used to export also hid the standard library's installed .pyc, so every
#     python3 a suite started recompiled what it imported (27 ms -> 135 ms per start). A per-run prefix is new on every
#     run, so no run reads another run's cache, and the standard library is compiled once per run;
#   • every tests/perturb-*.sh that names a .py file exports both (or runs python with -B);
#   • python3 -I ignores every PYTHON* variable (it implies -E), so neither export reaches the many calls that run -I
#     (row 736). Bytecode is written only for IMPORTED modules, never for the script run, so the rule there is in the
#     code: EVERY line that loads a module from a tree path (sys.path insert/append/extend or assignment,
#     spec_from_file_location, SourceFileLoader) sets sys.dont_write_bytecode = True on that line before the load or on
#     one of the 3 lines above it. Strict, no allowlist: a new file that loads a tree module without it fails here;
#   • THE LIVE CHECK: a .py mutated twice within one second, same size, runs the SECOND body with the rule set, and
#     (CONTROL) runs the FIRST body without it once a cache exists, so the check can see the problem it guards; the same
#     under -I with the in-code flag, with a CONTROL that -I really drops both exports.
#
# Run standalone:  bash tests/test-perturb-bytecode.sh
set -uo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
# never bare /tmp (on a small host it is a few hundred MB of RAM): the runtime dir, else the user's cache
TMP="$(mktemp -d "${XDG_RUNTIME_DIR:-$HOME/.cache}/perturb-bytecode.XXXXXX")" || exit 2; trap 'rm -rf "$TMP"' EXIT
PASS=0; FAIL=0
pass() { echo "PASS: $1"; PASS=$((PASS + 1)); }
fail() { echo "FAIL: $1"; FAIL=$((FAIL + 1)); }

# run.sh: the per-run prefix, set after the private dir exists, and no PYTHONDONTWRITEBYTECODE (it would stop the
# standard library's cache from being written to the prefix, and each start would compile it again)
pl=$(grep -n '^export PYTHONPYCACHEPREFIX="\$PRIV/pyc"$' "$ROOT/tests/run.sh" | head -1 | cut -d: -f1)
dl=$(grep -n '^PRIV="\$(mktemp -d' "$ROOT/tests/run.sh" | head -1 | cut -d: -f1)
[ -n "$pl" ] && [ -n "$dl" ] && [ "$pl" -gt "$dl" ] && pass "run.sh exports a fresh per-run PYTHONPYCACHEPREFIX inside its private dir" || fail "run.sh does not export PYTHONPYCACHEPREFIX=\"\$PRIV/pyc\" after making \$PRIV (prefix line '${pl:-none}', PRIV line '${dl:-none}')"
grep -q '^unset PYTHONDONTWRITEBYTECODE$' "$ROOT/tests/run.sh" && ! grep -qE '^export .*PYTHONDONTWRITEBYTECODE' "$ROOT/tests/run.sh" \
  && pass "run.sh unsets PYTHONDONTWRITEBYTECODE (the standard library is cached once per run)" || fail "run.sh still sets PYTHONDONTWRITEBYTECODE, or does not unset an inherited one"

# the static rule (row 736): every tree-module load sets sys.dont_write_bytecode first. The pattern below is split with a
# [x] class so this file's own text never matches it.
IFS= read -r -d '' SCAN <<'PY' || true
import os, re, sys
root = sys.argv[1]
LOAD = re.compile(r"sys\.path\.(insert|append|extend)\(|sys\.path\[[^\]]*\]\s*[+]?=|sys\.path\s*[+]?=|spec_from_file_locatio[n]\(|SourceFileLoade[r]\(")
FLAG = "dont_write_bytecod" "e = True"
bad = n = 0
for top in ("scripts", "tests", "hooks", "bin", "lib"):
    for d, dirs, files in os.walk(os.path.join(root, top)):
        dirs[:] = [x for x in dirs if x not in ("__pycache__", "node_modules", ".git")]
        for f in files:
            p = os.path.join(d, f)
            try:
                lines = open(p, encoding="utf-8").read().split("\n")
            except (UnicodeDecodeError, OSError):
                continue
            for i, ln in enumerate(lines):
                m = LOAD.search(ln)
                if not m:
                    continue
                n += 1
                if FLAG not in "\n".join(lines[max(0, i - 3):i]) + "\n" + ln[:m.start()]:
                    bad += 1
                    print("MISS %s:%d" % (os.path.relpath(p, root), i + 1))
print("LOADS %d MISSING %d" % (n, bad))
PY
# the scanner can see: one fixture line per load form and per top dir, none with the flag, must ALL be missing; a line
# with the flag 3 lines above, and one with it earlier on the same line, must not be
mkdir -p "$TMP/fx/scripts/lib" "$TMP/fx/tests" "$TMP/fx/hooks" "$TMP/fx/bin" "$TMP/fx/lib"
SP="sys.pa""th"                       # split so this file's own text is never a load the scan reports
{ echo "$SP"'.insert(0, "x")'; echo "$SP"'.append("x")'; echo "$SP"'.extend(["x"])'; } > "$TMP/fx/scripts/lib/a.py"
{ echo "$SP"'[:0] = ["x"]'; echo "$SP"' += ["x"]'; } > "$TMP/fx/tests/b.sh"
echo 's = importlib.util.spec_from_file_''location("m", p)' > "$TMP/fx/hooks/c.py"
echo 'l = importlib.machinery.SourceFile''Loader("m", p)' > "$TMP/fx/bin/d"
echo "$SP"' = ["x"]' > "$TMP/fx/lib/e.py"
{ echo 'import sys; sys.dont_write_bytecode = True'; echo '#'; echo '#'; echo "$SP"'.insert(0, "ok")'; echo 'import sys as _nobc; _nobc.dont_write_bytecode = True; '"$SP"'.insert(0, "ok")'; } > "$TMP/fx/scripts/f.py"
python3 -I -c "$SCAN" "$TMP/fx" > "$TMP/fx.out"
grep -q '^LOADS 10 MISSING 8$' "$TMP/fx.out" && pass "the static scan sees every load form in every top dir (8 of 8 fixtures missing, the 2 flagged ones not)" \
  || fail "the static scan misread its fixtures: $(tail -1 "$TMP/fx.out") (want LOADS 10 MISSING 8)"
python3 -I -c "$SCAN" "$ROOT" > "$TMP/static.out"
loads=$(sed -n 's/^LOADS \([0-9]*\) MISSING \([0-9]*\)$/\1/p' "$TMP/static.out"); miss=$(sed -n 's/^LOADS \([0-9]*\) MISSING \([0-9]*\)$/\2/p' "$TMP/static.out")
[ "${loads:-0}" -gt 0 ] && pass "(the static scan sees tree-module loads: ${loads})" || fail "the static scan found no tree-module load at all: it cannot see"
[ "${miss:-x}" = 0 ] && pass "every tree-module load sets sys.dont_write_bytecode first (${loads} loads)" || fail "${miss:-?} tree-module loads without sys.dont_write_bytecode first: $(grep '^MISS' "$TMP/static.out" | head -5 | tr '\n' ' ')"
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

# --- the live check under -I (row 736) ----------------------------------------------------------------------------
# a tree module loaded through sys.path by `python3 -I`, with BOTH exports set as a runner sets them
mkdir -p "$TMP/i/lib"
irun() {   # $1: "flag" sets sys.dont_write_bytecode first, as the static rule requires; anything else does not
  local pre=""; [ "$1" = flag ] && pre="import sys as _nobc; _nobc.dont_write_bytecode = True; "
  env PYTHONDONTWRITEBYTECODE=1 PYTHONPYCACHEPREFIX=/dev/null/pyc python3 -I -c "${pre}import sys; sys.path.insert(0, sys.argv[1]); import imod; print(imod.f())" "$TMP/i/lib"
}
printf 'def f():\n    return "AAAA"\n' > "$TMP/i/lib/imod.py"; touch -d '2026-01-01 00:00:00' "$TMP/i/lib/imod.py"
i1=$(irun none)
printf 'def f():\n    return "BBBB"\n' > "$TMP/i/lib/imod.py"; touch -d '2026-01-01 00:00:00' "$TMP/i/lib/imod.py"
i2=$(irun none)
[ "$i1" = AAAA ] && [ "$i2" = AAAA ] && ls "$TMP/i/lib/__pycache__" 2>/dev/null | grep -q imod \
  && pass "CONTROL: -I drops both exports: it wrote $TMP/i/lib/__pycache__ and the same-second mutant ran the OLD body (got $i2)" \
  || fail "CONTROL: -I did not reproduce the stale case (first $i1, second $i2, cache: $(ls "$TMP/i/lib/__pycache__" 2>/dev/null | tr '\n' ' ')): this check cannot see row 736"
rm -rf "$TMP/i/lib/__pycache__"
printf 'def f():\n    return "AAAA"\n' > "$TMP/i/lib/imod.py"; touch -d '2026-01-01 00:00:00' "$TMP/i/lib/imod.py"
j1=$(irun flag)
printf 'def f():\n    return "CCCC"\n' > "$TMP/i/lib/imod.py"; touch -d '2026-01-01 00:00:00' "$TMP/i/lib/imod.py"
j2=$(irun flag)
[ "$j1" = AAAA ] && [ "$j2" = CCCC ] && [ ! -e "$TMP/i/lib/__pycache__" ] \
  && pass "under -I with sys.dont_write_bytecode first: no cache is written and the same-second mutant runs its own source (CCCC)" \
  || fail "under -I with the flag: first $j1, second $j2 (want AAAA, CCCC), cache dir: $([ -e "$TMP/i/lib/__pycache__" ] && echo present || echo absent)"

# --- run.sh's per-run prefix (row 743): the standard library is cached once, then read ----------------------------
P="$TMP/runpfx"; mkdir -p "$P"
env -u PYTHONDONTWRITEBYTECODE PYTHONPYCACHEPREFIX="$P" python3 -c 'import json, csv, argparse' 2>/dev/null
np=$(find "$P" -name '*.pyc' 2>/dev/null | wc -l)
env -u PYTHONDONTWRITEBYTECODE PYTHONPYCACHEPREFIX=/dev/null/pyc python3 -c 'import json, csv, argparse' 2>/dev/null
[ "$np" -gt 0 ] && pass "a writable per-run prefix keeps the standard library's bytecode for the next start ($np .pyc)" || fail "a writable prefix kept no bytecode ($np .pyc): every start would recompile"

echo "---"; echo "$PASS passed, $FAIL failed"; [ "$FAIL" -eq 0 ]
