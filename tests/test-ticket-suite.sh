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

RED_ANY="tests/test_plain_fail.py tests/test-sh-fail.sh tests/test_ut_fail.py tests/test_utfactory_fail.py"
ZERO_ANY="tests/test_plain_pass.py hooks/tests/test-sh-pass.sh tests/test_ut_pass.py tests/test_utinherit_pass.py"
NEEDS_PYTEST_RED="tests/test_pytest_fail.py hooks/tests/test_pytest_async_fail.py tests/test_camel_fail.py tests/test_spaces_fail.py
  tests/test_tab_fail.py tests/test_star_fail.py tests/test_docguard_fail.py tests/test_guard_fail.py tests/test_passguard_fail.py
  tests/test_onecall_fail.py tests/test_pytestmain_fail.py tests/test_utexitfalse_fail.py tests/test_utplusfunc_fail.py
  tests/test_utnoguard_fail.py"
NEEDS_PYTEST_ZERO="tests/test_pytest_pass.py tests/test_guard_pass.py"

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
