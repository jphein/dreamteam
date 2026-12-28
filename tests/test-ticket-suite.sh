#!/usr/bin/env bash
# scripts/ticket-suite.sh (fleet row d313214f, 12-28): a positive control per file shape. A gate ticket that runs a
# pytest-style test file (def test_ and no `if __name__ == "__main__"` guard) as a plain script only defines the
# functions and exits 0: the file reads green whatever its tests say. Every failing shape must read non-zero; a passing
# one reads 0, or 5 (refused) for a pytest-style file on a host with no pytest.
set -uo pipefail
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
S="$ROOT/scripts/ticket-suite.sh"
t=$(mktemp -d "${TMPDIR:-/tmp}/tsuite.XXXXXX") || exit 1; trap 'rm -rf -- "$t"' EXIT
fails=0; ok(){ echo "ok:   $1"; }; bad(){ echo "FAIL: $1"; fails=$((fails+1)); }
mkdir -p "$t/r/tests" "$t/r/hooks/tests" "$t/tmp"
printf 'def test_a():\n    assert False, "control"\n' > "$t/r/tests/test_pytest_fail.py"
printf 'async def test_a():\n    assert False\n' > "$t/r/hooks/tests/test_pytest_async_fail.py"
printf 'def test_a():\n    assert True\n' > "$t/r/tests/test_pytest_pass.py"
printf 'def test_a():\n    assert False\nif __name__ == "__main__":\n    test_a()\n' > "$t/r/tests/test_guard_fail.py"
printf 'def test_a():\n    assert True\nif __name__ == "__main__":\n    test_a()\n' > "$t/r/tests/test_guard_pass.py"
printf 'import sys\nsys.exit(3)\n' > "$t/r/tests/test_plain_fail.py"
printf 'echo FAIL; exit 1\n' > "$t/r/tests/test-sh-fail.sh"
printf 'echo ok\n' > "$t/r/hooks/tests/test-sh-pass.sh"
out=$(TMPDIR="$t/tmp" bash "$S" "$t/r" 2>&1); rc=$?
printf '%s\n' "$out" | sed 's/^/  | /'
[ "$rc" = 0 ] && ok "the loop exits 0 once every file ran" || bad "the loop exited $rc"
rcof(){ printf '%s\n' "$out" | awk -v f="$1" '$1==f{print $2}'; }
nz(){ local g; g=$(rcof "$1"); if [ -n "$g" ] && [ "$g" != 0 ]; then ok "$1 reads $g (red)"; else bad "$1 reads '${g}', a failing file must be red"; fi; }
zero(){ local g; g=$(rcof "$1"); [ "$g" = 0 ] && ok "$1 reads 0" || bad "$1 reads '$g', want 0"; }
nz tests/test_pytest_fail.py
nz hooks/tests/test_pytest_async_fail.py
nz tests/test_guard_fail.py
nz tests/test_plain_fail.py
nz tests/test-sh-fail.sh
zero tests/test_guard_pass.py
zero hooks/tests/test-sh-pass.sh
if python3 -c 'import pytest' 2>/dev/null; then zero tests/test_pytest_pass.py
else g=$(rcof tests/test_pytest_pass.py); [ "$g" = 5 ] && ok "no pytest here: a passing pytest-style file reads 5 (refused, never green)" || bad "no pytest here: test_pytest_pass.py reads '$g', want 5"; fi
# no tests dir at all
TMPDIR="$t/tmp" bash "$S" "$t/tmp" >/dev/null 2>&1; r=$?; [ "$r" = 22 ] && ok "a tree with no tests dir is refused (22)" || bad "a tree with no tests dir gave $r"
[ "$fails" = 0 ] && { echo "ticket-suite: all ok"; exit 0; }
echo "ticket-suite: $fails FAILED"; exit 1
