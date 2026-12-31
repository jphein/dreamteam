#!/usr/bin/env bash
# ticket-suite.sh [TREE] — the per-file suite loop of a merge-result gate ticket (job.sh), one place instead of a copy
# per ticket (fleet row d313214f, 12-28). Runs every TREE/hooks/tests and TREE/tests test file and prints one line per
# file: "<path relative to TREE> <rc>", or "<path> REFUSED". A ticket compares two such listings (base and head) for newly
# failing files, and must treat a non-zero exit of this script as "the listing cannot be compared" (setup failed).
#   test-*.sh   bash FILE
#   test_*.py, test-*.py   read with Python's ast (never grep), then:
#     - the trusted shape runs itself: every test* is a method of a TestCase class defined in the file,
#       there is no module-level test* def, no star import, no load_tests, no module-level import, assignment or plain
#       class binding a test* name (any case; the TestCase names excepted), and the file's one main guard is its LAST
#       statement and exactly `unittest.main(...)` with no positional argument and no argv/module/exit=False/testRunner
#       keyword: python3 -I FILE (unittest.main finds every TestCase test and exits non-zero on a failure);
#     - the exit shape runs itself too: the file's LAST statement is a module-level sys.exit(...) and nothing in it shows
#       a test (no test* def or binding, no star import, no from-import of a module outside the standard library, no word
#       unittest or pytest as a name, attribute or import). pytest cannot collect such a file: importing it raises the
#       exit, rc 3 even when the script passes. With any sign of a test in it the file goes to pytest, and reads red;
#     - every other file goes to pytest (python3 -m pytest -q on it), whether or not a `def` shows a test (r2 review:
#       an imported test or TestCase, type(), setattr or an assigned factory product shows none). pytest's rc 5 (no
#       tests collected) hands the verdict to python3 -I FILE; a file with a main guard also runs as a script after a
#       passing pytest (the first non-zero rc is the file's). A guard is not taken as proof that the tests run: it can
#       be `pass`, call one test of two, or call pytest.main without sys.exit (r1 review). On a host with no pytest such
#       a file reads REFUSED (a plain script with no tests too: the safe side) and the script exits 3 after the loop:
#       two listings that both say REFUSED must never compare equal and pass (a bare rc 5 did).
#   Test-like files the loop does not list (tests/sub/..., x_test.py, a broken link, a file in a linked dir)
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
    print("pytest"); sys.exit(0)          # it cannot parse: pytest reports the error (red), or no pytest: REFUSED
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
# r2 review: no early "script" exit. A file with no test a `def` shows can still hold tests (an imported test or
# TestCase, type(), setattr, an assigned factory product or lambda): anything not trusted goes to pytest, and pytest's
# rc 5 ("no tests collected") is the one thing that hands the verdict to the file's run as a script.
def binds(): # (name, how) for every name a module-level statement binds: imports, assignment targets, classes
    out = []
    def walk(stmts):
        for n in stmts:
            if isinstance(n, (ast.Import, ast.ImportFrom)):
                for a in n.names:
                    if a.name != "*": out.append(((a.asname or a.name).split(".")[0], "import"))
            elif isinstance(n, ast.ClassDef):
                out.append((n.name, "class" if n.name not in known else "testcase"))
            elif isinstance(n, (ast.FunctionDef, ast.AsyncFunctionDef)):
                out.append((n.name, "def"))
            else:
                for x in ast.walk(n):
                    if isinstance(x, ast.Name) and isinstance(x.ctx, ast.Store): out.append((x.id, "assign"))
                for f in ("body", "orelse", "finalbody", "handlers"):
                    sub = getattr(n, f, None)
                    if isinstance(sub, list): walk([y for y in sub if isinstance(y, ast.stmt)] + [z for h in sub if isinstance(h, ast.ExceptHandler) for z in h.body])
                for c in getattr(n, "cases", []) or []: walk(c.body)
    walk(tree.body)
    return out
def binds_hidden_test():
    # a module-level import, assignment or plain class binding a test* name (any case; the TestCase names excepted),
    # or anything binding load_tests: unittest.main would not run it, or would run only what load_tests returns
    for name, how in binds():
        if name == "load_tests": return True
        if how in ("import", "assign", "class") and name.lower().startswith("test") and name not in TC: return True
    return False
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
def exits_last(): # the last statement is sys.exit(...), sys being the plainly imported module
    n = tree.body[-1] if tree.body else None
    if not (isinstance(n, ast.Expr) and isinstance(n.value, ast.Call)): return False
    f = n.value.func
    return (isinstance(f, ast.Attribute) and f.attr == "exit" and isinstance(f.value, ast.Name) and f.value.id == "sys"
            and any(isinstance(m, ast.Import) and any(a.name == "sys" and a.asname is None for a in m.names) for m in tree.body))
def shows_a_test():
    if star or tests or untrusted or binds_hidden_test(): return True
    for n in ast.walk(tree):
        if isinstance(n, ast.ImportFrom) and (n.level or (n.module or "").split(".")[0] not in sys.stdlib_module_names): return True
        words = [a.name for a in n.names] if isinstance(n, ast.Import) else [n.module or ""] if isinstance(n, ast.ImportFrom) \
            else [n.id] if isinstance(n, ast.Name) else [n.attr] if isinstance(n, ast.Attribute) else []
        if any(w.split(".")[0] in ("unittest", "pytest") or w in TC for w in words): return True
    return False
# trusted also needs (r2): the guard is the file's last statement (a TestCase defined after it never runs), no
# load_tests, and no module-level binding of a test* name that unittest cannot see
if (not star and not untrusted and imports_unittest and len(guards) == 1 and trusted(guards[0])
        and tree.body[-1] is guards[0] and not binds_hidden_test()):
    print("trusted")
elif exits_last() and not guards and not shows_a_test():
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
for f in hooks/tests/test[_-]*.py tests/test[_-]*.py; do
  [ -f "$f" ] || continue
  kind=$(python3 -I -c "$CLASSIFY" "$f" 2>/dev/null) || kind=pytest+script
  case "$kind" in
    trusted) timeout -k 5 "$T" python3 -I "$f" > "$L" 2>&1; echo "$f $?" ;;
    pytest|pytest+script)
      if [ "$HAVE_PYTEST" != 1 ]; then
        echo "ticket-suite: $f has tests that need pytest ($kind) and this host has none: refused" > "$L"
        echo "$f REFUSED"; refused=$((refused+1)); continue
      fi
      timeout -k 5 "$T" python3 -m pytest -q -p no:cacheprovider "${PYW[@]}" "$f" > "$L" 2>&1; r=$?
      # pytest's 5 is "no tests collected": then, and when it passed and the file has a guard, the script run decides
      if [ "$kind" = pytest+script ] || [ "$r" = 5 ]; then
        timeout -k 5 "$T" python3 -I "$f" >> "$L" 2>&1; r2=$?; { [ "$r" = 0 ] || [ "$r" = 5 ]; } && r=$r2
      fi
      echo "$f $r" ;;
  esac
done
# test-like files outside the loop's patterns: named, never silently skipped (r1 review note 2)
find -L hooks/tests tests -maxdepth 4 -mindepth 1 \( -name 'test*' -o -name '*_test.py' -o -name '*-test.sh' \) \
  \( -name '*.py' -o -name '*.sh' \) 2>/dev/null | LC_ALL=C sort | while IFS= read -r p; do
  case "$p" in
    hooks/tests/*/*|tests/*/*) ;;
    hooks/tests/test[_-]*.py|tests/test[_-]*.py|hooks/tests/test-*.sh|tests/test-*.sh) [ -f "$p" ] && continue ;;
  esac
  echo "ticket-suite: not run (outside the loop's patterns, or not a regular file): $p" >&2
done
[ "$refused" = 0 ] || { echo "ticket-suite: $refused file(s) refused (no pytest on this host): this listing cannot be compared" >&2; exit 3; }
exit 0
