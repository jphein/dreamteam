#!/usr/bin/env bash
# dreamteam — the stamp-guard bash oracle in the suite (Flow eb161bd7, Sen 15:11).
#
# tests/oracle-stamp-guard.py runs every command in tests/oracle-stamp-guard.cases under REAL bash in a sandbox (stub
# signer, stub key, stub gh/curl, strace on opens and execs) and compares what bash actually did (ran the signer, read
# the key, posted a stamp-shaped body) with scripts/stamp-guard.sh's enforce verdict for a non-lead session. Any
# FAIL-OPEN row is red. This wrapper only puts it in tests/run.sh; it FAILS when strace cannot trace, because an oracle
# that cannot see the opens would report every key read as "not read" and pass (a zero from a blind instrument).
set -uo pipefail
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
if ! command -v strace >/dev/null 2>&1; then
  echo "oracle-stamp-guard: FAIL — strace is not installed; the oracle cannot see opens or execs"; exit 1
fi
# positive control: strace must see this very open, or the oracle is blind (ptrace_scope, a container without ptrace)
probe="$(mktemp -d)"; trap 'rm -rf -- "${probe:?}"' EXIT
: > "$probe/seen"
if ! strace -f -qq -e trace=openat,open -o "$probe/trace" cat "$probe/seen" >/dev/null 2>&1 \
   || ! grep -q "$probe/seen" "$probe/trace"; then
  echo "oracle-stamp-guard: FAIL — strace runs but did not record a known open (positive control); the oracle would be blind"
  exit 1
fi
PYTHONDONTWRITEBYTECODE=1 python3 -I "$ROOT/tests/oracle-stamp-guard.py"
