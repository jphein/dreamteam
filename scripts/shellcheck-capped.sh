#!/usr/bin/env bash
# scripts/shellcheck-capped.sh — run shellcheck under a memory cap (TOOLING-FRICTION 8d10c2b, 2026-12-17 13:55: shellcheck
# 0.11.0 on one script grew past 6-7 GB RSS twice on familiar; the harness reaped the lead's watches and two lanes'
# waiters for low memory).
#
# Usage: scripts/shellcheck-capped.sh [shellcheck args…]      (the arguments go to shellcheck unchanged)
#
# The cap: a transient user scope, `systemd-run --user --scope -q -p MemoryMax=<cap> -p MemorySwapMax=0`, so the
# kernel kills shellcheck inside its own cgroup and nothing else on the host. Where systemd-run is absent or no user
# manager answers, `ulimit -v <cap>` in a subshell instead (an address-space cap: the allocation fails and GHC's
# runtime exits non-zero; measured 2026-12-17 on 0.11.0: rc 254 "malloc: failed", rc 139 below that).
#
# Exit: shellcheck's own codes 0-4 pass through (0 clean, 1 findings, 2-4 shellcheck's own errors). A run the cap
# stopped exits 137 with one stderr line that names shellcheck, the cap and the arguments:
#   e.g. stderr: shellcheck-capped: shellcheck stopped by the 1G memory cap (scope; rc 137): -S warning scripts/x.sh
# 127: no runnable shellcheck found.
#
# Env (seams; tests/test-shellcheck-capped.sh):
#   SHELLCHECK_CAP            the cap, systemd size syntax: <n>K|M|G (default 1G)
#   SHELLCHECK_BIN            the shellcheck to run (default: `shellcheck` on PATH when it answers --version, else the
#                             newest mise install; friction 2026-12-16: familiar's mise shim says "No version is set")
#   SHELLCHECK_CAP_MODE       auto (default) | scope | ulimit
#   SHELLCHECK_CAP_SYSTEMD_RUN  the systemd-run to use (default: the one on PATH; empty = treat as absent)
set -uo pipefail

CAP="${SHELLCHECK_CAP:-1G}"
MODE="${SHELLCHECK_CAP_MODE:-auto}"
me="shellcheck-capped"

cap_kb() {  # <n>[K|M|G] -> KiB for ulimit -v; empty on a malformed cap
  local n="${1%[KkMmGg]}" u="${1: -1}"
  case "$n" in ''|*[!0-9]*) return 1 ;; esac
  case "$u" in
    K|k) echo "$n" ;;
    M|m) echo $((n * 1024)) ;;
    G|g) echo $((n * 1024 * 1024)) ;;
    *) return 1 ;;
  esac
}
KB=$(cap_kb "$CAP") || { echo "$me: SHELLCHECK_CAP '$CAP' is not <n>K|M|G" >&2; exit 2; }

BIN="${SHELLCHECK_BIN:-}"
if [ -z "$BIN" ]; then
  if command -v shellcheck >/dev/null 2>&1 && shellcheck --version >/dev/null 2>&1; then
    BIN=$(command -v shellcheck)
  else
    for c in "$HOME"/.local/share/mise/installs/shellcheck/*/shellcheck-v*/shellcheck; do
      [ -x "$c" ] && BIN="$c"   # glob order is version order for 0.x.y; the last runnable one wins
    done
  fi
fi
[ -n "$BIN" ] && [ -x "$BIN" ] || { echo "$me: no runnable shellcheck (set SHELLCHECK_BIN)" >&2; exit 127; }

if [ "${SHELLCHECK_CAP_SYSTEMD_RUN+set}" = set ]; then SR="$SHELLCHECK_CAP_SYSTEMD_RUN"; else SR=$(command -v systemd-run 2>/dev/null || true); fi

if [ "$MODE" = auto ]; then
  MODE="ulimit"
  if [ -n "$SR" ] && [ -x "$SR" ] && "$SR" --user --scope -q true >/dev/null 2>&1; then MODE=scope; fi
fi

case "$MODE" in
  scope)
    [ -n "$SR" ] && [ -x "$SR" ] || { echo "$me: SHELLCHECK_CAP_MODE=scope but no systemd-run" >&2; exit 2; }
    "$SR" --user --scope -q -p "MemoryMax=$CAP" -p MemorySwapMax=0 -- "$BIN" "$@"
    rc=$? ;;
  ulimit)
    ( ulimit -v "$KB" || exit 125; exec "$BIN" "$@" )
    rc=$? ;;
  *) echo "$me: SHELLCHECK_CAP_MODE '$MODE' is not auto|scope|ulimit" >&2; exit 2 ;;
esac

# 0-4 are shellcheck's own. Anything else under a cap is the cap (scope: SIGKILL from the cgroup OOM killer = 137;
# ulimit: the runtime's allocation failure, 251/254, or a signal). 125 = ulimit itself refused.
if [ "$rc" -le 4 ]; then exit "$rc"; fi
if [ "$rc" -eq 125 ] && [ "$MODE" = ulimit ]; then echo "$me: ulimit -v $KB refused; shellcheck not run" >&2; exit 2; fi
args="$*"
echo "$me: shellcheck stopped by the $CAP memory cap ($MODE; rc $rc): ${args:0:200}" >&2
exit 137
