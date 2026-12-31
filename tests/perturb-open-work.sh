#!/usr/bin/env bash
# dreamteam perturbation — the open-work rule is "a source that cannot be read, or cannot prove it sees, is an error,
# never a zero". Break that rule in a COPY of the scripts, two ways, and require tests/test-open-work.sh to go red on each.
# A test that stays green here would not catch the regression it exists for.
set -uo pipefail
# friction row 537: a .py mutant must never run a previous break's bytecode (tests/test-perturb-bytecode.sh)
export PYTHONDONTWRITEBYTECODE=1 PYTHONPYCACHEPREFIX=/dev/null/pyc
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
TMP="$(mktemp -d)"; trap 'rm -rf "$TMP"' EXIT INT TERM
PASS=0; FAIL=0
ok()  { PASS=$((PASS+1)); echo "PASS: $1"; }
bad() { FAIL=$((FAIL+1)); echo "FAIL: $1"; }

mkcopy() { rm -rf "$TMP/c"; mkdir -p "$TMP/c/scripts/lib" "$TMP/c/tests"
  cp "$ROOT/scripts/open-work.sh" "$ROOT/scripts/friction-row.sh" "$TMP/c/scripts/"; cp "$ROOT/scripts/lib/"{open_work.py,unpushed_commits.py,check-line.sh} "$TMP/c/scripts/lib/"
  cp "$ROOT/tests/test-open-work.sh" "$TMP/c/tests/"; }

mkcopy
if OPEN_WORK_TEST_ROOT="$TMP/c" "$TMP/c/tests/test-open-work.sh" >/dev/null 2>&1; then ok "control run: the unmodified copy is green"; else bad "control run: the unmodified copy is red"; fi

# P1: the control read no longer matters: an empty open list from a blind reader becomes a zero
mkcopy
python3 - "$TMP/c/scripts/lib/open_work.py" <<'EOF'
import sys
p = sys.argv[1]; s = open(p).read()
a = s.index("def control_empty"); b = s.index("# ----", a)
s = s[:a] + "def control_empty(proof_items, what):\n    return\n\n\n" + s[b:]
open(p, "w").write(s)
EOF
if OPEN_WORK_TEST_ROOT="$TMP/c" "$TMP/c/tests/test-open-work.sh" >/dev/null 2>&1; then bad "P1 (a blind reader's zero is believed): the test stayed green"; else ok "P1 (a blind reader's zero is believed): the test went red"; fi

# P2: an unreadable source is reported as ok with count 0 instead of an error
mkcopy
python3 - "$TMP/c/scripts/lib/open_work.py" <<'EOF'
import sys
p = sys.argv[1]; s = open(p).read()
s = s.replace('res[name] = {"status": "error", "count": None, "error": str(e), "items": []}',
              'res[name] = {"status": "ok", "count": 0, "items": []}')
open(p, "w").write(s)
EOF
if OPEN_WORK_TEST_ROOT="$TMP/c" "$TMP/c/tests/test-open-work.sh" >/dev/null 2>&1; then bad "P2 (an unreadable source reads as zero): the test stayed green"; else ok "P2 (an unreadable source reads as zero): the test went red"; fi

# P3: the ledger is read from the (possibly lagging) working copy instead of the fetched ref
# P4: a failed fetch is swallowed (a stale ref is read as if it were fresh)
for P in P3 P4; do
  mkcopy; cp "$ROOT/tests/test-open-work-fresh.sh" "$TMP/c/tests/"
  PERTURB="$P" python3 - "$TMP/c/scripts/lib/open_work.py" <<'EOF'
import os, sys
p = sys.argv[1]; s = open(p).read()
if os.environ["PERTURB"] == "P3":
    a = "    data = git_bytes(repo, \"show\", f\"{ref}:{rel}\")\n"
    assert a in s
    s = s.replace(a, "    data = open(os.path.join(repo, rel), \"rb\").read()\n    want = blob_id(data)\n", 1)
else:
    a = "    git_bytes(repo, \"fetch\", \"--quiet\", remote, f\"+refs/heads/{branch}:refs/remotes/{remote}/{branch}\")\n"
    assert a in s
    s = s.replace(a, "    try:\n        git_bytes(repo, \"fetch\", \"--quiet\", remote, f\"+refs/heads/{branch}:refs/remotes/{remote}/{branch}\")\n    except SourceError:\n        pass\n", 1)
open(p, "w").write(s)
EOF
  if OPEN_WORK_TEST_ROOT="$TMP/c" "$TMP/c/tests/test-open-work-fresh.sh" >/dev/null 2>&1; then bad "$P (freshness rule off): the freshness test stayed green"; else ok "$P (freshness rule off): the freshness test went red"; fi
done

# P5: the asks split no longer reconciles with the CLI read (a blind API that returns [] would publish a split)
mkcopy
python3 - "$TMP/c/scripts/lib/open_work.py" <<'EOF'
import sys
p = sys.argv[1]; s = open(p).read()
a = "        if set(api) != set(cli):\n"
assert a in s
s = s.replace(a, "        if False:\n", 1)
open(p, "w").write(s)
EOF
if OPEN_WORK_TEST_ROOT="$TMP/c" "$TMP/c/tests/test-open-work.sh" >/dev/null 2>&1; then bad "P5 (split reconcile off): the test stayed green"; else ok "P5 (split reconcile off): the test went red"; fi

# P6: the exception text of the authenticated request is written into the note again (the key can ride along)
mkcopy
python3 - "$TMP/c/scripts/lib/open_work.py" <<'EOF'
import sys
p = sys.argv[1]; s = open(p).read()
a = 'f"the JP/household split is unavailable ({type(e).__name__}{code}); the count is complete'
assert a in s
s = s.replace(a, 'f"the JP/household split is unavailable ({type(e).__name__}: {str(e)[:80]}); the count is complete', 1)
open(p, "w").write(s)
EOF
if OPEN_WORK_TEST_ROOT="$TMP/c" "$TMP/c/tests/test-open-work.sh" >/dev/null 2>&1; then bad "P6 (key can leak through an exception text): the test stayed green"; else ok "P6 (key can leak through an exception text): the test went red"; fi

echo "open-work perturbation: $PASS passed, $FAIL failed"
[ "$FAIL" = 0 ]
