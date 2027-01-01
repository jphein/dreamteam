#!/usr/bin/env bash
# dreamteam — the stamp-guard bash oracle in the suite (Flow eb161bd7, Sen 15:11).
#
# tests/oracle-stamp-guard.py runs every command in tests/oracle-stamp-guard.cases under REAL bash in a sandbox (stub
# signer, stub key watched by inotify, stub gh/curl that record bodies) and compares what bash actually did (ran the
# signer, opened the key, posted a stamp-shaped body) with scripts/stamp-guard.sh's enforce verdict for a non-lead
# session. Any FAIL-OPEN or UNMODELLED row is red. The oracle first proves its key-read instrument can see (a read
# through a symlink from a child after a cd is seen; a failed open and a stat are not) and exits 22 when it cannot:
# that is a FAIL here, never a pass, because a blind oracle would call every key read "not read".
set -uo pipefail
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
# A case's own temp dir stays in its sandbox: the oracle runs each case with a bare environment (no TMPDIR from the
# caller), and a case such as `T=$(mktemp -d); cd "$T"` (the "absolute key-like path" replay) left one dir in the
# host's /tmp per run. The case's mktemp, in the environment the oracle gives it, must land under the sandbox root.
PYTHONDONTWRITEBYTECODE=1 python3 -I - "$ROOT/tests/oracle-stamp-guard.py" <<'PY'
import importlib.util, os, shutil, subprocess, sys, tempfile
import sys as _nobc; _nobc.dont_write_bytecode = True; spec = importlib.util.spec_from_file_location("oracle", sys.argv[1]); o = importlib.util.module_from_spec(spec)
spec.loader.exec_module(o)
base = tempfile.mkdtemp(prefix="sg-oracle-tmpcheck-")
try:
    p = o.sandbox(base)
    made = subprocess.run(["bash", "-c", "mktemp -d"], cwd=p["work"], env=o.base_env(p), capture_output=True, text=True).stdout.strip()
    inside = bool(made) and os.path.realpath(made).startswith(os.path.realpath(p["root"]) + os.sep)
    print("PASS: a case's mktemp -d lands in its sandbox" if inside else "FAIL: a case's mktemp -d lands outside its sandbox: " + made)
    if made and not inside and os.path.basename(made).startswith("tmp."):
        shutil.rmtree(made, ignore_errors=True)   # the one this check made, by its exact path
    sys.exit(0 if inside else 1)
finally:
    shutil.rmtree(base, ignore_errors=True)
PY
trc=$?
PYTHONDONTWRITEBYTECODE=1 python3 -I "$ROOT/tests/oracle-stamp-guard.py"
rc=$?
[ "$trc" -eq 0 ] || { echo "oracle-stamp-guard: FAIL — a case's temp dir escapes its sandbox"; [ "$rc" -eq 0 ] && rc=1; }
[ "$rc" -eq 22 ] && echo "oracle-stamp-guard: FAIL — the oracle could not run or its instrument is blind (rc 22)"
exit "$rc"
