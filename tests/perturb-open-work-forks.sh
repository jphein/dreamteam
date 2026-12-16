#!/usr/bin/env bash
# dreamteam perturbation — the open-work `forks` source rules, each turned off in a COPY of open_work.py; tests/
# test-open-work-forks.sh must go red on every one. A mutant that is not applied tests nothing: each edit asserts its
# anchor is present, and a control run of the unmodified copy must be green first.
set -uo pipefail
# friction row 537: a mutant must run its own source, never a cached one
export PYTHONDONTWRITEBYTECODE=1 PYTHONPYCACHEPREFIX=/dev/null/pyc
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
TMP="$(mktemp -d)"; trap 'rm -rf "$TMP"' EXIT INT TERM
PASS=0; FAIL=0
ok()  { PASS=$((PASS+1)); echo "PASS: $1"; }
bad() { FAIL=$((FAIL+1)); echo "FAIL: $1"; }

mkcopy() { rm -rf "$TMP/c"; mkdir -p "$TMP/c/scripts/lib" "$TMP/c/tests"
  cp "$ROOT/scripts/open-work.sh" "$TMP/c/scripts/"; cp "$ROOT/scripts/lib/"{open_work.py,unpushed_commits.py,check-line.sh} "$TMP/c/scripts/lib/"
  cp "$ROOT/tests/test-open-work-forks.sh" "$TMP/c/tests/"; }
red() { ! PYTHONDONTWRITEBYTECODE=1 OPEN_WORK_TEST_ROOT="$TMP/c" bash "$TMP/c/tests/test-open-work-forks.sh" >/dev/null 2>&1; }

mkcopy
if PYTHONDONTWRITEBYTECODE=1 OPEN_WORK_TEST_ROOT="$TMP/c" bash "$TMP/c/tests/test-open-work-forks.sh" >/dev/null 2>&1; then ok "control run: the unmodified copy is green"; else bad "control run: the unmodified copy is red"; fi

mutate() {   # mutate <label> <anchor> <replacement>
  mkcopy
  python3 -I - "$TMP/c/scripts/lib/open_work.py" "$2" "$3" <<'EOF'
import sys
p, a, b = sys.argv[1:4]
s = open(p).read()
assert s.count(a) == 1, "anchor not found exactly once: " + a
open(p, "w").write(s.replace(a, b))
EOF
  if [ $? -ne 0 ]; then bad "$1: the mutant was NOT applied"; return; fi
  if red; then ok "$1: the suite went red"; else bad "$1: the suite stayed green"; fi
}

mutate "M1 fork-only and dormant owe their commits" 'if r["decision"] in FORK_NO_DEBT:' 'if False:'
mutate "M2 the owner-confirmed count is ignored" 'if owed not in ("", None):' 'if False:'
mutate "M3 a stale file is believed" 'if (NOW - ran) > FORK_DRIFT_MAX_DAYS * 86400:' 'if False:'
mutate "M4 an old-shaped row (no decision key) is believed" 'need(r, ["decision", "ahead"], f"forks: {r['"'"'repo'"'"']}")' 'pass'
mutate "M5 an unmeasured fork reads as zero" 'if r["state"] == "fail" or r.get("timeout"):' 'if False:'
mutate "M6 a retired fork owes" 'if r["state"] == "retired":' 'if False:'
mutate "M7 a non-count owed is believed" 'if v not in ("", None) and (not isinstance(v, int) or isinstance(v, bool) or v < 0):' 'if False:'
mutate "M8 no rows is a zero" 'or not doc["rows"]:' ':'

echo "open-work forks perturbation: $PASS passed, $FAIL failed"
[ "$FAIL" = 0 ]
