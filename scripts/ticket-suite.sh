#!/usr/bin/env bash
# ticket-suite.sh [TREE] — the per-file suite loop of a merge-result gate ticket (job.sh), one place instead of a copy
# per ticket (fleet row d313214f, 12-28). Runs every TREE/hooks/tests and TREE/tests test file and prints one line per
# file: "<path relative to TREE> <rc>", or "<path> REFUSED". A ticket compares two such listings (base and head) for newly
# failing files, and must treat a non-zero exit of this script as "the listing cannot be compared" (setup failed).
#   test-*.sh   bash FILE
#   test_*.py   read with Python's ast (never grep), then:
#     - no tests in it (no function or method named test*, no star import): python3 -I FILE, its exit is its verdict;
#     - tests that only unittest can see run themselves (the trusted shape): every test* is a method of a TestCase
#       class defined in the file, there is no module-level test* and no star import, and the file's one main guard is
#       exactly `unittest.main(...)` with no positional argument and no argv/module/exit=False/testRunner keyword:
#       python3 -I FILE (unittest.main finds every TestCase test and exits non-zero on a failure);
#     - any other file with tests: python3 -m pytest -q on it, and when it also has a main guard, python3 -I FILE as
#       well (the first non-zero rc is the file's). A guard is not taken as proof that the tests run: it can be `pass`,
#       call one test of two, or call pytest.main without sys.exit (r1 review). On a host with no pytest such a file
#       reads REFUSED and the script exits 3 after the loop: two listings that both say REFUSED must never compare
#       equal and pass (a bare rc 5 did, and 5 is also pytest's own "no tests collected").
#   Test-like files the loop does not list (tests/sub/..., x_test.py, test-x.py, a broken link, a file in a linked dir)
#   are named on stderr as "not run", so a ticket reader can see them; they do not change the exit.
# Each file runs with a timeout of TICKET_SUITE_TIMEOUT seconds (default 900); its output goes to TMPDIR/one.log,
# overwritten per file; an unwritable TMPDIR is refused (3) before any file runs. Exit 0 once every file has run with
# none refused; 3 when a file was refused or TMPDIR is unwritable; 22 for a TREE with neither tests dir.
# TICKET_SUITE_NO_PYTEST=1 makes this host behave as one with no pytest (tests/test-ticket-suite.sh uses it).
set -uo pipefail
TREE="${1:-.}"
cd "$TREE" 2>/dev/null || { echo "ticket-suite: no such tree: $TREE" >&2; exit 22; }
[ -d tests ] || [ -d hooks/tests ] || { echo "ticket-suite: $TREE has no tests/ or hooks/tests/" >&2; exit 22; }
T="${TICKET_SUITE_TIMEOUT:-900}"; L="${TMPDIR:-/tmp}/one.log"
: > "$L" 2>/dev/null || { echo "ticket-suite: cannot write $L (TMPDIR): refused before any file ran" >&2; exit 3; }
HAVE_PYTEST=0; PYW=()
if [ "${TICKET_SUITE_NO_PYTEST:-}" != 1 ] && python3 -c 'import pytest' 2>/dev/null; then
  HAVE_PYTEST=1
  # pytest 8 skips a failing `async def test_` with this warning (0); pytest 9 fails it and has no such class.
  python3 -c 'import pytest,sys; sys.exit(0 if hasattr(pytest, "PytestUnhandledCoroutineWarning") else 1)' 2>/dev/null \
    && PYW=(-W error::pytest.PytestUnhandledCoroutineWarning)
fi
read -r -d '' CLASSIFY <<'PY'
import ast, sys
p = sys.argv[1]
try:
    with open(p, "rb") as fh:
        tree = ast.parse(fh.read(), p)
except Exception:
    print("script"); sys.exit(0)          # it cannot parse: run as a script it fails, red either way
def is_guard(n):
    if not isinstance(n, ast.If) or not isinstance(n.test, ast.Compare): return False
    t = n.test
    if len(t.ops) != 1 or not isinstance(t.ops[0], ast.Eq) or len(t.comparators) != 1: return False
    nm = lambda x: isinstance(x, ast.Name) and x.id == "__name__"
    mn = lambda x: isinstance(x, ast.Constant) and x.value == "__main__"
    a, b = t.left, t.comparators[0]
    return (nm(a) and mn(b)) or (mn(a) and nm(b))
TC = {"TestCase", "IsolatedAsyncioTestCase"}
known, ok_methods = set(), set()
def tc_base(b):
    if isinstance(b, ast.Attribute) and b.attr in TC and isinstance(b.value, ast.Name) and b.value.id == "unittest": return True
    return isinstance(b, ast.Name) and (b.id in TC or b.id in known)
for n in tree.body:
    if isinstance(n, ast.ClassDef) and any(tc_base(b) for b in n.bases):
        known.add(n.name)
        for m in n.body:
            if isinstance(m, (ast.FunctionDef, ast.AsyncFunctionDef)): ok_methods.add(id(m))
star = any(isinstance(n, ast.ImportFrom) and any(a.name == "*" for a in n.names) for n in ast.walk(tree))
tests = untrusted = False
def visit(node, owner):       # owner: None (module level), the enclosing ClassDef, or "fn" (inside a function body)
    global tests, untrusted
    for c in ast.iter_child_nodes(node):
        if isinstance(c, (ast.FunctionDef, ast.AsyncFunctionDef)):
            if c.name.startswith("test"):
                tests = True
                # a module-level test*, or a test* method of a class unittest cannot run, needs pytest. A def nested in a
                # function body is a factory product that runs only once attached (to a TestCase: unittest runs it).
                if owner is None or (isinstance(owner, ast.ClassDef) and id(c) not in ok_methods): untrusted = True
            visit(c, "fn")
        elif isinstance(c, ast.ClassDef):
            visit(c, "fn" if owner == "fn" else c)
        else:
            visit(c, owner)
visit(tree, None)
guards = [n for n in tree.body if is_guard(n)]
if not tests and not star:
    print("script"); sys.exit(0)
imports_unittest = any(isinstance(n, ast.Import) and any(a.name == "unittest" and a.asname is None for a in n.names) for n in tree.body)
SAFE = {"verbosity", "buffer", "failfast", "catchbreak", "warnings", "tb_locals", "durations"}
def trusted(g):
    if g.orelse or len(g.body) != 1: return False
    s = g.body[0]
    if not (isinstance(s, ast.Expr) and isinstance(s.value, ast.Call)): return False
    c, f = s.value, s.value.func
    if not (isinstance(f, ast.Attribute) and f.attr == "main" and isinstance(f.value, ast.Name) and f.value.id == "unittest"): return False
    if c.args: return False
    for k in c.keywords:
        if k.arg in SAFE: continue
        if k.arg == "exit" and isinstance(k.value, ast.Constant) and k.value.value is True: continue
        return False
    return True
if not star and not untrusted and imports_unittest and len(guards) == 1 and trusted(guards[0]):
    print("trusted")
elif guards:
    print("pytest+script")
else:
    print("pytest")
PY
refused=0
for f in hooks/tests/test-*.sh tests/test-*.sh; do
  [ -f "$f" ] || continue
  timeout -k 5 "$T" bash "$f" > "$L" 2>&1; echo "$f $?"
done
for f in hooks/tests/test_*.py tests/test_*.py; do
  [ -f "$f" ] || continue
  kind=$(python3 -I -c "$CLASSIFY" "$f" 2>/dev/null) || kind=pytest+script
  case "$kind" in
    script|trusted) timeout -k 5 "$T" python3 -I "$f" > "$L" 2>&1; echo "$f $?" ;;
    pytest|pytest+script)
      if [ "$HAVE_PYTEST" != 1 ]; then
        echo "ticket-suite: $f has tests that need pytest ($kind) and this host has none: refused" > "$L"
        echo "$f REFUSED"; refused=$((refused+1)); continue
      fi
      timeout -k 5 "$T" python3 -m pytest -q -p no:cacheprovider "${PYW[@]}" "$f" > "$L" 2>&1; r=$?
      if [ "$kind" = pytest+script ]; then timeout -k 5 "$T" python3 -I "$f" >> "$L" 2>&1; r2=$?; [ "$r" = 0 ] && r=$r2; fi
      echo "$f $r" ;;
  esac
done
# test-like files outside the loop's patterns: named, never silently skipped (r1 review note 2)
find -L hooks/tests tests -maxdepth 4 -mindepth 1 \( -name 'test*' -o -name '*_test.py' -o -name '*-test.sh' \) \
  \( -name '*.py' -o -name '*.sh' \) 2>/dev/null | LC_ALL=C sort | while IFS= read -r p; do
  case "$p" in
    hooks/tests/*/*|tests/*/*) ;;
    hooks/tests/test_*.py|tests/test_*.py|hooks/tests/test-*.sh|tests/test-*.sh) [ -f "$p" ] && continue ;;
  esac
  echo "ticket-suite: not run (outside the loop's patterns, or not a regular file): $p" >&2
done
[ "$refused" = 0 ] || { echo "ticket-suite: $refused file(s) refused (no pytest on this host): this listing cannot be compared" >&2; exit 3; }
exit 0
