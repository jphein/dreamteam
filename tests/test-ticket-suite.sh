#!/usr/bin/env bash
# scripts/ticket-suite.sh (fleet row d313214f, 12-28): a positive control per file shape. A gate ticket that runs a
# Python test file as a plain script trusts the file to run its own tests: a pytest-style file only defines its
# functions and exits 0, and a main guard can run some of the tests or none. Every failing shape must read non-zero, or
# REFUSED on a host with no pytest (and then the loop exits 3, so two listings that both say REFUSED can never compare
# equal and pass). Both modes run here: the host's own (with pytest, when it has it) and TICKET_SUITE_NO_PYTEST=1.
set -uo pipefail
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
S="$ROOT/scripts/ticket-suite.sh"
t=$(mktemp -d "${TMPDIR:-/tmp}/tsuite.XXXXXX") || exit 1; trap 'chmod -R u+w -- "$t" 2>/dev/null; rm -rf -- "$t"' EXIT
fails=0; ok(){ echo "ok:   $1"; }; bad(){ echo "FAIL: $1"; fails=$((fails+1)); }
mkdir -p "$t/r/tests/sub" "$t/r/hooks/tests" "$t/tmp"
# shellcheck disable=SC2059  # the fixture text is the format on purpose: its \n escapes are the file's lines
w(){ printf "$2" > "$t/r/$1"; }
UT='import unittest\n'
G='if __name__ == "__main__":\n'
# --- pytest-style, no guard
w tests/test_pytest_fail.py 'def test_a():\n    assert False, "control"\n'
w hooks/tests/test_pytest_async_fail.py 'async def test_a():\n    assert False\n'
w tests/test_pytest_pass.py 'def test_a():\n    assert True\n'
w tests/test_camel_fail.py 'def testfails():\n    assert False\n'
w tests/test_spaces_fail.py 'def  test_a():\n    assert False\n'
w tests/test_tab_fail.py 'def\ttest_a():\n    assert False\n'
w tests/cases_star.py 'def test_a():\n    assert False\n'
w tests/test_star_fail.py 'from cases_star import *\n'
w tests/test_docguard_fail.py '"""\nif __name__ == "__main__": main()\n"""\ndef test_a():\n    assert False\n'
# --- a guard that is not proof that the tests run
w tests/test_guard_fail.py "def test_a():\n    assert False\n${G}    test_a()\n"
w tests/test_guard_pass.py "def test_a():\n    assert True\n${G}    test_a()\n"
w tests/test_passguard_fail.py "def test_a():\n    assert False\n${G}    pass\n"
w tests/test_onecall_fail.py "def test_a():\n    assert True\ndef test_b():\n    assert False\n${G}    test_a()\n"
w tests/test_pytestmain_fail.py "def test_a():\n    assert False\n${G}    import pytest\n    pytest.main([__file__])\n"
w tests/test_utexitfalse_fail.py "${UT}class T(unittest.TestCase):\n    def test_a(self):\n        self.fail()\n${G}    unittest.main(exit=False)\n"
w tests/test_utplusfunc_fail.py "${UT}class T(unittest.TestCase):\n    def test_a(self):\n        pass\ndef test_b():\n    assert False\n${G}    unittest.main()\n"
w tests/test_utnoguard_fail.py "${UT}class T(unittest.TestCase):\n    def testFails(self):\n        self.fail()\n"
# --- the trusted shape (claude-config's hooks/tests/test_*.py): TestCase tests and a guard that is only unittest.main()
w tests/test_ut_fail.py "${UT}class T(unittest.TestCase):\n    def testFails(self):\n        self.fail()\n${G}    unittest.main(verbosity=2)\n"
w tests/test_ut_pass.py "${UT}class T(unittest.TestCase):\n    def test_ok(self):\n        pass\n${G}    unittest.main()\n"
w tests/test_utfactory_fail.py "${UT}class T(unittest.TestCase):\n    pass\ndef _make():\n    def test(self):\n        self.fail()\n    test.__name__ = 'test_made'\n    return test\nsetattr(T, 'test_made', _make())\n${G}    unittest.main(verbosity=1)\n"
w tests/test_utinherit_pass.py "${UT}class Base(unittest.TestCase):\n    pass\nclass T(Base):\n    def test_ok(self):\n        pass\n${G}    unittest.main(verbosity=1)\n"
# --- no tests at all: a plain script, its exit is its verdict
w tests/test_plain_fail.py 'import sys\nsys.exit(3)\n'
w tests/test_plain_pass.py 'print("ok")\n'
w tests/test-sh-fail.sh 'echo FAIL; exit 1\n'
w hooks/tests/test-sh-pass.sh 'echo ok\n'
# --- never listed by the loop's patterns: named on stderr
w tests/sub/test_deep.py 'def test_a():\n    assert False\n'
w tests/x_test.py 'def test_a():\n    assert False\n'
# --- r2 review (blocker 1): tests that no `def test*` in the file shows, and no guard. Each read 0 as a plain script.
# The import probes put their own dir on sys.path first: python3 -I drops the script's dir (and PYTHONPATH), so a bare
# `from cases_imp import test_a` dies of ImportError and reads 1 for the wrong reason (second r2 read, note c).
w tests/cases_imp.py "${UT}def test_a():\n    assert False, 'imported'\nclass T(unittest.TestCase):\n    def test_a(self):\n        self.fail('imported')\nclass Base(unittest.TestCase):\n    def test_base(self):\n        self.fail('inherited')\nclass PlainBase:\n    def test_p(self):\n        assert False\n"
P='import os, sys\nsys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))\n'
MK='def _make():\n    def inner():\n        assert False\n    return inner\n'
w tests/test_impfunc_fail.py "${P}from cases_imp import test_a\n"
w tests/test_impcase_fail.py "${P}from cases_imp import T\n"
w tests/test_impsub_fail.py "${P}from cases_imp import Base\nclass U(Base):\n    pass\n"
w tests/test_typecase_fail.py "${UT}def boom(self):\n    raise AssertionError('boom')\nT = type('T', (unittest.TestCase,), {'test_a': boom})\n"
w tests/test_setattr_fail.py "${UT}class T(unittest.TestCase):\n    pass\ndef boom(self):\n    raise AssertionError('boom')\nsetattr(T, 'test_a', boom)\n"
w tests/test_assignmade_fail.py "${MK}test_a = _make()\n"
w tests/test_lambda_fail.py 'test_a = lambda: 1/0\n'
w tests/test_runtest_fail.py "${UT}class T(unittest.TestCase):\n    def runTest(self):\n        self.fail()\n"
# --- r2 review (blocker 2): one passing TestCase and an exact unittest.main() guard, yet a failing test it never runs
OKC="${UT}class Ok(unittest.TestCase):\n    def test_ok(self):\n        pass\n"
w tests/test_afterguard_fail.py "${OKC}${G}    unittest.main()\nclass Late(unittest.TestCase):\n    def test_late(self):\n        self.fail()\n"
w tests/test_gimpfunc_fail.py "${P}${OKC}from cases_imp import test_a\n${G}    unittest.main()\n"
w tests/test_gassign_fail.py "${OKC}${MK}test_a = _make()\n${G}    unittest.main()\n"
w tests/test_gfactory_fail.py "${OKC}def mk():\n    class C:\n        def test_a(self):\n            assert False\n    return C\nTestT = mk()\n${G}    unittest.main()\n"
w tests/test_loadtests_fail.py "${OKC}class Bad(unittest.TestCase):\n    def test_bad(self):\n        self.fail()\ndef load_tests(loader, tests, pattern):\n    s = unittest.TestSuite()\n    s.addTests(loader.loadTestsFromTestCase(Ok))\n    return s\n${G}    unittest.main()\n"
# a plain Test* class whose test comes from an imported plain base: pytest runs it, unittest never does
w tests/test_gplaincls_fail.py "${P}${OKC}from cases_imp import PlainBase\nclass TestP(PlainBase):\n    pass\n${G}    unittest.main()\n"
# a guarded runTest-only TestCase: unittest runs runTest, so it is red as the trusted shape too (control)
w tests/test_runtestguard_fail.py "${UT}class T(unittest.TestCase):\n    def runTest(self):\n        self.fail()\n${G}    unittest.main()\n"
# --- test-*.py (friction row dreamteam@1da3655, 12-29): three claude-config hook tests have a dash in the name and were
# never run. The same rules as test_*.py, plus the shape those three have: a script that shows no test and whose last
# statement is a module-level sys.exit(...). pytest cannot import such a file (the exit is raised while it collects, rc 3
# even when the script passes), so its own run is the verdict, on a host with no pytest too.
w hooks/tests/test-dashfn_fail.py 'def test_a():\n    assert False\n'
w tests/test-dashfn_pass.py 'def test_a():\n    assert True\n'
w tests/test-dashut_fail.py "${UT}class T(unittest.TestCase):\n    def test_a(self):\n        self.fail()\n${G}    unittest.main()\n"
w hooks/tests/test-dashexit_fail.py 'import sys\nf = 1\nprint("FAIL: x")\nsys.exit(1 if f else 0)\n'
w hooks/tests/test-dashexit_pass.py 'import sys\nf = 0\nprint("ok: x")\nsys.exit(1 if f else 0)\n'
w tests/test_exit_pass.py 'import sys\nprint("ok")\nsys.exit(0)\n'
# an exit at the end is no proof that nothing was left out: each of these holds a failing test its own run never calls
w tests/test-exitfn_fail.py 'import sys\ndef test_a():\n    assert False\nsys.exit(0)\n'
w tests/test-exitut_fail.py "import sys\n${UT}class T(unittest.TestCase):\n    def runTest(self):\n        self.fail()\nsys.exit(0)\n"
w tests/test-exitimp_fail.py "${P}from cases_imp import T\nsys.exit(0)\n"
w tests/test-exitstar_fail.py "${P}from cases_imp import *\nsys.exit(0)\n"
w tests/test-exitlambda_fail.py 'import sys\ntest_a = lambda: 1/0\nsys.exit(0)\n'
w tests/test-exitnotlast_fail.py 'import sys\nif 0:\n    sys.exit(0)\ndef check():\n    raise SystemExit(4)\ncheck()\n'
# an exit at the top level that is NOT the last statement: its own run stops there and reads 0, and what follows never runs
# (nebula's round 1 on #852: trusting the first top-level exit instead of the last left every row green)
w tests/test-exitearly_fail.py 'import sys\nsys.exit(0)\nassert False\n'
DASH_PYTEST_RED="hooks/tests/test-dashfn_fail.py tests/test-exitfn_fail.py tests/test-exitut_fail.py tests/test-exitimp_fail.py
  tests/test-exitstar_fail.py tests/test-exitlambda_fail.py tests/test-exitnotlast_fail.py tests/test-exitearly_fail.py"
R2_PROBES="tests/test_impfunc_fail.py tests/test_impcase_fail.py tests/test_impsub_fail.py tests/test_typecase_fail.py
  tests/test_setattr_fail.py tests/test_assignmade_fail.py tests/test_lambda_fail.py tests/test_runtest_fail.py
  tests/test_afterguard_fail.py tests/test_gimpfunc_fail.py tests/test_gassign_fail.py tests/test_gfactory_fail.py
  tests/test_loadtests_fail.py tests/test_gplaincls_fail.py"

RED_ANY="hooks/tests/test-dashexit_fail.py tests/test_plain_fail.py tests/test-dashut_fail.py tests/test-sh-fail.sh tests/test_ut_fail.py tests/test_utfactory_fail.py tests/test_runtestguard_fail.py"
ZERO_ANY="hooks/tests/test-dashexit_pass.py tests/test_exit_pass.py hooks/tests/test-sh-pass.sh tests/test_ut_pass.py tests/test_utinherit_pass.py"
NEEDS_PYTEST_RED="tests/test_pytest_fail.py hooks/tests/test_pytest_async_fail.py tests/test_camel_fail.py tests/test_spaces_fail.py
  tests/test_tab_fail.py tests/test_star_fail.py tests/test_docguard_fail.py tests/test_guard_fail.py tests/test_passguard_fail.py
  tests/test_onecall_fail.py tests/test_pytestmain_fail.py tests/test_utexitfalse_fail.py tests/test_utplusfunc_fail.py
  tests/test_utnoguard_fail.py $R2_PROBES $DASH_PYTEST_RED"
# r2 review cost, taken on the safe side: a plain script with no tests is not trusted either
# (unless it is the exit shape above); pytest says rc 5 (no
# tests collected) and only then does its run as a script decide, so with no pytest it reads REFUSED.
NEEDS_PYTEST_ZERO="tests/test-dashfn_pass.py tests/test_pytest_pass.py tests/test_guard_pass.py tests/test_plain_pass.py"

check_mode(){ # $1 label, $2 "pytest" or "none"
  local out err rc f g
  if [ "$2" = none ]; then out=$(TMPDIR="$t/tmp" TICKET_SUITE_NO_PYTEST=1 bash "$S" "$t/r" 2>"$t/err"); rc=$?
  else out=$(TMPDIR="$t/tmp" bash "$S" "$t/r" 2>"$t/err"); rc=$?; fi
  err=$(cat "$t/err"); printf '%s\n' "$out" | sed "s/^/  $1 | /"
  rcof(){ printf '%s\n' "$out" | awk -v f="$1" '$1==f{print $2}'; }
  for f in $RED_ANY; do g=$(rcof "$f"); [[ "$g" =~ ^[1-9][0-9]*$ ]] && ok "$1: $f reads $g (red)" || bad "$1: $f reads '$g', want a non-zero rc"; done
  for f in $ZERO_ANY; do g=$(rcof "$f"); [ "$g" = 0 ] && ok "$1: $f reads 0" || bad "$1: $f reads '$g', want 0"; done
  if [ "$2" = none ]; then
    for f in $NEEDS_PYTEST_RED $NEEDS_PYTEST_ZERO; do g=$(rcof "$f"); [ "$g" = REFUSED ] && ok "$1: $f reads REFUSED" || bad "$1: $f reads '$g', want REFUSED (no pytest here)"; done
    [ "$rc" = 3 ] && ok "$1: the loop exits 3 when any file was refused" || bad "$1: the loop exited $rc with refused files, want 3"
  else
    for f in $NEEDS_PYTEST_RED; do g=$(rcof "$f"); [[ "$g" =~ ^[1-9][0-9]*$ ]] && ok "$1: $f reads $g (red)" || bad "$1: $f reads '$g', want a non-zero rc"; done
    for f in $NEEDS_PYTEST_ZERO; do g=$(rcof "$f"); [ "$g" = 0 ] && ok "$1: $f reads 0" || bad "$1: $f reads '$g', want 0"; done
    [ "$rc" = 0 ] && ok "$1: the loop exits 0 once every file ran" || bad "$1: the loop exited $rc"
  fi
  for f in tests/sub/test_deep.py tests/x_test.py; do
    case "$err" in *"not run"*"$f"*) ok "$1: $f is named as not run" ;; *) bad "$1: $f is not named on stderr as not run" ;; esac
  done
  [ -z "$(rcof tests/cases_star.py)" ] && ok "$1: a helper module is not run as a test" || bad "$1: tests/cases_star.py was run"
}
# the probes are what they claim: an import probe really imports under python3 -I (not red by an ImportError), and
# every r2 probe is red under a direct pytest when this host has one
for f in tests/test_impfunc_fail.py tests/test_impcase_fail.py tests/test_impsub_fail.py tests/test_gimpfunc_fail.py tests/test_gplaincls_fail.py; do
  (cd "$t/r" && python3 -I "$f" >"$t/probe.log" 2>&1) && ok "probe: $f imports and exits 0 as a plain script" \
    || bad "probe: $f fails as a plain script ($(tail -1 "$t/probe.log")): it would read red for the wrong reason"
done
if python3 -c 'import pytest' 2>/dev/null; then
  for f in $R2_PROBES; do
    (cd "$t/r" && python3 -m pytest -q -p no:cacheprovider "$f" >"$t/probe.log" 2>&1); r=$?
    [ "$r" = 1 ] && ok "probe: $f is red (1) under a direct pytest" || bad "probe: $f gave $r under a direct pytest, want 1"
  done
fi
check_mode nopy none
if python3 -c 'import pytest' 2>/dev/null; then check_mode pytest pytest
else echo "note: this host has no pytest; the with-pytest mode was not run here"; fi

# an unwritable TMPDIR: refused before any file runs, never a listing of 1s that could match another one
mkdir -p "$t/ro"; chmod 0500 "$t/ro"
if [ -w "$t/ro" ]; then echo "note: $t/ro is writable for this user (root?): the unwritable-TMPDIR check was not run"
else out=$(TMPDIR="$t/ro" bash "$S" "$t/r" 2>/dev/null); r=$?
  [ "$r" = 3 ] && [ -z "$out" ] && ok "an unwritable TMPDIR is refused (3) before any file runs" || bad "an unwritable TMPDIR gave $r with $(printf '%s\n' "$out" | grep -c .) lines"; fi
# no tests dir at all
TMPDIR="$t/tmp" bash "$S" "$t/tmp" >/dev/null 2>&1; r=$?; [ "$r" = 22 ] && ok "a tree with no tests dir is refused (22)" || bad "a tree with no tests dir gave $r"
[ "$fails" = 0 ] && { echo "ticket-suite: all ok"; exit 0; }
echo "ticket-suite: $fails FAILED"; exit 1
