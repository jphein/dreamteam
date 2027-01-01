#!/usr/bin/env bash
# dreamteam test runner — executes every tests/test-*.sh and aggregates results.
#
# Each suite is standalone (own PASS:/FAIL: lines, exits non-zero on any failure)
# and self-isolating (PATH-stubbed free/ps/pgrep, fixture team configs, temp
# state via the scripts' DREAMTEAM_* env seams — no production script is touched).
#
# Usage: bash tests/run.sh        # exit 0 iff every suite is green
#        RUN_SHARD=a-g bash tests/run.sh   # only the suites scripts/split-suites.sh keeps for that range (below);
#                                          # its last line is the shard's own; scripts/shard-cover.sh joins shards
set -uo pipefail
DIR="$(cd "$(dirname "$0")" && pwd)"
# A suite's tests hold at any TMPDIR path length (2026-12-22: three teamclaude tests overflowed a fixed bound by the temp
# path's length under heavy-run's private TMPDIR and passed everywhere else). Each suite's TMPDIR is padded to at least
# RUN_TMPDIR_MIN characters (default 96, about what a heavy-run job already gives), so such a test fails on every host.
RUN_TMPDIR_MIN="${RUN_TMPDIR_MIN:-96}"
case "$RUN_TMPDIR_MIN" in ''|*[!0-9]*) echo "run.sh: RUN_TMPDIR_MIN must be a whole number, got '$RUN_TMPDIR_MIN'; no suite run"; exit 1 ;; esac
# RUN_SHARD=<range> (Flow 7ce588ae): a full-suite gate is cut into tickets of at most 90 minutes, one per range of first
# letters after "test-" (a-g h-k l-m n-r s-s t-z; tests/test-run-shard.sh proves those six keep every suite once). The
# suites run are exactly what scripts/split-suites.sh lists for the range: tests/test-[RANGE]*.sh (kept) plus every
# suite those name, down the chain (carried, run as suites of their own beside the kept ones, as the --apply gate tree
# ran them). Nothing is deleted: a suite that runs others itself (test-compact-guard-hermetic.sh) finds the whole tree.
# The range is one letter or first-last with first <= last (g-a would keep nothing); anything else, or set but empty,
# runs no suite. Unset: every suite, as always. The check runs in the C locale: in en_US.UTF-8 [a-z] matches é.
# A shard never ends with the full gate's line (Oracle r1 on dreamteam#802: heavy-run --summary read a shard's
# "ALL SUITES PASS (21/21)" as "suites 21/21 pass", and self-audit would have published it as the suite result). Its
# last line is "SHARD R PASS (n/n of T suites)" or "SHARD R FAILED: k/n of T suites — names", T being every suite in
# the tree; only scripts/shard-cover.sh prints "ALL SUITES PASS (T/T)", from shard lines that keep every suite once.
# heavy-run forwards only PATH and HEAVY_RUN_*: a shard is "heavy-run.sh … -- env RUN_SHARD=a-g bash tests/run.sh".
# The shard line ends " at HEAD" (money r2 N1 on dreamteam#802: shard-cover joins only shards of one head): git's HEAD
# when this tree is the top of a git checkout; else RUN_SHARD_HEAD when it is 40 hex (a git archive copy: the caller
# says which commit it is, "-- env RUN_SHARD=s-s RUN_SHARD_HEAD=<sha40> bash tests/run.sh"); else "unknown", which
# shard-cover refuses.
shard_head() {
  local top
  if top=$(git -C "$1" rev-parse --show-toplevel 2>/dev/null) && [ "$(cd "$top" 2>/dev/null && pwd -P)" = "$(cd "$1" && pwd -P)" ] \
     && git -C "$1" rev-parse --verify -q HEAD 2>/dev/null; then return; fi
  if [[ "${RUN_SHARD_HEAD:-}" =~ ^[0-9a-f]{40}$ ]]; then echo "$RUN_SHARD_HEAD"; else echo unknown; fi
}
shard_ok() ( LC_ALL=C; [[ "$1" =~ ^[a-z](-[a-z])?$ ]] && ! { [ "${#1}" -eq 3 ] && [[ "${1:2:1}" < "${1:0:1}" ]]; } )
if [ -n "${RUN_SHARD+x}" ]; then
  if ! shard_ok "$RUN_SHARD"; then
    echo "run.sh: RUN_SHARD must be a letter or a range like a-g (first <= last), got '$RUN_SHARD'; no suite run"; exit 1
  fi
fi

# No suite may touch REAL state (2026-11-17: a mutated run.sh kept an inherited checks dir and its cleanup rm -rf'd
# familiar's real ~/.local/state/checks). So every suite runs with a PRIVATE HOME and a private checks dir, both under
# ONE dir this script creates itself; the cleanup target is only ever that dir, never a path from the environment,
# and the trap is set only after the dir is known to exist. No suite runs if it cannot be made. The live roster check
# is opt-in (DREAMTEAM_ROSTER_LIVE=1) and reads the real team config through DREAMTEAM_REAL_HOME, read-only.
PRIV="$(mktemp -d 2>/dev/null)"
if [ -z "$PRIV" ] || [ ! -d "$PRIV" ] || ! mkdir -p "$PRIV/home/.config" "$PRIV/home/.local/state" "$PRIV/home/.local/share" "$PRIV/home/.cache" "$PRIV/checks"; then
  echo "run.sh: cannot create a private test home; no suite run"; exit 1
fi
trap 'rm -rf -- "$PRIV"' EXIT
# Bytecode (friction rows 537, 736, 743; tests/test-perturb-bytecode.sh): a .py mutant must never run a previous break's
# bytecode, and no run reads another run's cache. The prefix is this run's own new dir (removed with $PRIV), so the
# standard library is compiled once per run and read after that; the /dev/null/pyc this replaced hid the installed .pyc
# and made every python3 start recompile what it imported (27 ms -> 135 ms). PYTHONDONTWRITEBYTECODE stays unset: it
# would keep that cache from being written. python3 -I ignores both variables; tree-module loads set
# sys.dont_write_bytecode in the code instead (the static rule in test-perturb-bytecode.sh).
export PYTHONPYCACHEPREFIX="$PRIV/pyc"
unset PYTHONDONTWRITEBYTECODE
# node's compile cache (module.enableCompileCache(), used by tsc and eslint) goes to <os.tmpdir()>/node-compile-cache when
# NODE_COMPILE_CACHE is unset, i.e. into a suite's own TMPDIR below, where it would read as that suite's leftover. It is
# a cache, not a leftover: keep it in this run's private dir, outside every suite's TMPDIR (removed with it at exit).
export NODE_COMPILE_CACHE="${NODE_COMPILE_CACHE:-$PRIV/node-compile-cache}"
export DREAMTEAM_REAL_HOME="$HOME" HOME="$PRIV/home" DREAMTEAM_CHECKS_DIR="$PRIV/checks" \
       XDG_CONFIG_HOME="$PRIV/home/.config" XDG_STATE_HOME="$PRIV/home/.local/state" \
       XDG_DATA_HOME="$PRIV/home/.local/share" XDG_CACHE_HOME="$PRIV/home/.cache" \
       DREAMTEAM_HOST=dreamteam-test   # an inherited XDG dir never leaks in; no real host's config.<host>.json applies

# No suite may start a REAL dreamteam-* scope (friction cce39c2: test-lifecycle and then test-roster ran
# spawn-accounting.sh unguarded, and each full run left a real dreamteam-<clone>.scope running `sleep infinity`; 23
# swept on 2026-12-15). A systemd-run shim is first on PATH under every suite: a call naming a dreamteam-* unit is
# recorded with the suite's name and NOT run, and the run fails. A call with neither (a system-manager call, or
# --version) goes to the real systemd-run. A suite's own stub still comes first. No shim where the host has no
# systemd-run.
# Flow row 4fc22976: NO suite under run.sh may reach the REAL user manager either. A call carrying --user is recorded
# with the suite's name, NOT run (exit 1, as on a host with no user manager, so a suite's own "where there is one"
# guard skips), and the run fails. The two real-user-manager groups (lead-watchdog's named scope and survival past the
# unit, quota-resume's socket path through the manager) live in tests/probe-lead-watchdog-systemd.sh and
# tests/probe-quota-resume-socket.sh, by hand.
REAL_SR=$(command -v systemd-run 2>/dev/null || true)
if [ -n "$REAL_SR" ]; then
  mkdir -p "$PRIV/sr-bin" || { echo "run.sh: cannot create the systemd-run shim; no suite run"; exit 1; }
  cat > "$PRIV/sr-bin/systemd-run" <<EOF
#!/bin/bash
for a in "\$@"; do
  case "\$a" in
    --user) user=1 ;;
    --unit=dreamteam-*|dreamteam-*.scope|dreamteam-*.service) blocked=1 ;;
  esac
  [ "\${prev:-}" = --unit ] && case "\$a" in dreamteam-*) blocked=1 ;; esac
  prev=\$a
done
if [ "\${user:-0}" = 1 ]; then
  printf '%s: systemd-run %s\n' "\${DREAMTEAM_RUN_SUITE:-?}" "\$*" >> "$PRIV/systemd-run.user-calls"
  exit 1
fi
if [ "\${blocked:-0}" = 1 ]; then
  printf '%s: systemd-run %s\n' "\${DREAMTEAM_RUN_SUITE:-?}" "\$*" >> "$PRIV/systemd-run.calls"
  exit 0
fi
exec "$REAL_SR" "\$@"
EOF
  chmod +x "$PRIV/sr-bin/systemd-run"
  export PATH="$PRIV/sr-bin:$PATH"
fi

declare -A SHARD=()
if [ -n "${RUN_SHARD+x}" ]; then
  ROOT="$(cd "$DIR/.." && pwd)"
  list=$(bash "$ROOT/scripts/split-suites.sh" "$ROOT" "$RUN_SHARD" 2>"$PRIV/shard.err"); lrc=$?
  sum=$(tail -n 1 "$PRIV/shard.err" 2>/dev/null)
  if [ "$lrc" -ne 0 ] || ! [[ "$sum" =~ ^split-suites:\ range\ [a-z-]+:\ kept\ ([0-9]+),\ carried\ ([0-9]+),\ dropped\ ([0-9]+)$ ]]; then
    echo "run.sh: scripts/split-suites.sh gave no list for shard $RUN_SHARD (rc $lrc: $(head -c 300 "$PRIV/shard.err" 2>/dev/null)); no suite run"; exit 1
  fi
  sk=${BASH_REMATCH[1]}; sc=${BASH_REMATCH[2]}; sd=${BASH_REMATCH[3]}
  while IFS= read -r p; do [ -n "$p" ] && SHARD[${p##*/}]=1; done <<< "$list"
  if [ "${#SHARD[@]}" -ne $((sk + sc)) ]; then
    echo "run.sh: shard $RUN_SHARD: split-suites.sh listed ${#SHARD[@]} suites but counted $((sk + sc)); no suite run"; exit 1
  fi
  echo "run.sh: shard $RUN_SHARD: kept $sk, carried $sc, skipped $sd" >&2
fi

fail=0; ran=0; total=0; failed_suites=""
for t in "$DIR"/test-*.sh; do
  [ -f "$t" ] || continue
  name="$(basename "$t")"; total=$((total + 1))
  [ -n "${RUN_SHARD+x}" ] && [ -z "${SHARD[$name]:-}" ] && continue
  ran=$((ran + 1))
  echo "━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━ $name"
  # TMUX unset for every suite: the weekly audit runs this under a systemd timer, where TMUX is never set, so an
  # interactive run must see the same environment (self-audit 2026-11-15: test-standards.sh read the caller's tmux).
  # Each suite gets a TMPDIR of its own (TMP and TEMP too), $PRIV/tmp/<suite>: a temp entry the suite leaves there is
  # a failure of that suite, named with the count and its first 3 entries, and counted like a failed suite. A leftover
  # in a shared TMPDIR fills the host's /tmp (a RAM disk on the lead host) and never says which suite left it.
  # padded to RUN_TMPDIR_MIN: $PRIV/tmp/<p…>/<suite>, the padding in components of at most 200 characters
  pad=""; need=$(( RUN_TMPDIR_MIN - ${#PRIV} - ${#name} - 4 ))
  while [ "$need" -gt 0 ]; do c=$(( need > 200 ? 200 : need )); pad="$pad/$(printf "%${c}s" '' | tr ' ' p)"; need=$(( need - c - 1 )); done
  st="$PRIV/tmp${pad:-/p}/$name"
  # owner-only whatever the caller's umask: ssh-mux refuses a base with a group- or other-writable dir above it
  ( umask 077 && mkdir -p "$st" ) || { echo "run.sh: cannot create $st; no suite run"; exit 1; }
  # RUN_SHARD is this run's alone, read once above: a suite that runs a run.sh of its own (test-self-audit.sh runs a copy
  # on its probe suite) must not shard it (gate dt802g 2026-12-27 15:49: under s-s that copy ran nothing, 5 FAIL)
  src=0; env -u TMUX -u RUN_SHARD DREAMTEAM_RUN_SUITE="$name" TMPDIR="$st" TMP="$st" TEMP="$st" bash "$t" || src=$?
  why=""; [ "$src" -eq 0 ] || why="exit $src"
  left=$(find "$st" -mindepth 1 -maxdepth 1 -printf '%f\n' 2>/dev/null | LC_ALL=C sort)
  if [ -n "$left" ]; then
    n=$(printf '%s\n' "$left" | wc -l)
    why="${why:+$why; }left $n temp $([ "$n" -eq 1 ] && echo entry || echo entries): $(printf '%s\n' "$left" | head -3 | tr '\n' ' ' | sed 's/ $//')"
  fi
  rm -rf -- "$st"
  if [ -z "$why" ]; then
    echo "  → $name: OK"
  else
    echo "  → $name: FAILED ($why)"
    fail=$((fail + 1)); failed_suites="$failed_suites $name"
  fi
  echo ""
done

echo "═══════════════════════════════════════════════"
if [ "$ran" -eq 0 ]; then
  echo "no test suites found in $DIR"; exit 1
fi
if [ -s "$PRIV/systemd-run.calls" ]; then
  echo "A REAL dreamteam-* scope would have started (friction cce39c2), from:"
  sed 's/^/  /' "$PRIV/systemd-run.calls" | head -20
  fail=$((fail + 1)); failed_suites="$failed_suites (a dreamteam scope reached)"
fi
if [ -s "$PRIV/systemd-run.user-calls" ]; then
  echo "The REAL user manager would have been reached (Flow row 4fc22976; such checks are tests/probe-*.sh, by hand), from:"
  sed 's/^/  /' "$PRIV/systemd-run.user-calls" | head -20
  fail=$((fail + 1)); failed_suites="$failed_suites (a --user systemd-run reached)"
fi
if [ -n "${RUN_SHARD+x}" ]; then
  head=$(shard_head "$ROOT")
  if [ "$fail" -eq 0 ]; then echo "SHARD $RUN_SHARD PASS ($ran/$ran of $total suites) at $head"; exit 0; fi
  echo "SHARD $RUN_SHARD FAILED: $fail/$ran of $total suites —$failed_suites at $head"; exit 1
fi
if [ "$fail" -eq 0 ]; then
  echo "ALL SUITES PASS ($ran/$ran)"; exit 0
fi
echo "FAILED: $fail/$ran suites —$failed_suites"; exit 1
