#!/usr/bin/env bash
# dreamteam test runner — executes every tests/test-*.sh and aggregates results.
#
# Each suite is standalone (own PASS:/FAIL: lines, exits non-zero on any failure)
# and self-isolating (PATH-stubbed free/ps/pgrep, fixture team configs, temp
# state via the scripts' DREAMTEAM_* env seams — no production script is touched).
#
# Usage: bash tests/run.sh                    # exit 0 iff every suite is green
#        RUN_SHARD=2/3 bash tests/run.sh      # only the 2nd of 3 slices of the suites (see below)
set -uo pipefail
# friction row 537: a .py mutant must never run a previous break's bytecode (tests/test-perturb-bytecode.sh)
export PYTHONDONTWRITEBYTECODE=1 PYTHONPYCACHEPREFIX=/dev/null/pyc
DIR="$(cd "$(dirname "$0")" && pwd)"
# A suite's tests hold at any TMPDIR path length (2026-12-22: three teamclaude tests overflowed a fixed bound by the temp
# path's length under heavy-run's private TMPDIR and passed everywhere else). Each suite's TMPDIR is padded to at least
# RUN_TMPDIR_MIN characters (default 96, about what a heavy-run job already gives), so such a test fails on every host.
RUN_TMPDIR_MIN="${RUN_TMPDIR_MIN:-96}"
case "$RUN_TMPDIR_MIN" in ''|*[!0-9]*) echo "run.sh: RUN_TMPDIR_MIN must be a whole number, got '$RUN_TMPDIR_MIN'; no suite run"; exit 1 ;; esac

# RUN_SHARD=k/n runs only the k-th of n slices of the suites (Flow row 8ee669b9: the full suite can outrun heavy-run's
# hold cap). The suites are listed in C-locale order whatever the caller's locale, and suite i (from 0) is in slice
# i mod n + 1, so the n slices of one n cover every suite exactly once, even when they start on different hosts, and
# no slice is more than one suite bigger than another. Unset or empty runs everything. A value that is not k/n with
# 1 <= k <= n (whole numbers, no sign, no leading zero, no spaces), or a slice that selects no suite, runs nothing.
RUN_SHARD="${RUN_SHARD:-}"; shard_k=1; shard_n=1
if [ -n "$RUN_SHARD" ]; then
  if [[ "$RUN_SHARD" =~ ^([1-9][0-9]{0,5})/([1-9][0-9]{0,5})$ ]] && [ "${BASH_REMATCH[1]}" -le "${BASH_REMATCH[2]}" ]; then
    shard_k=${BASH_REMATCH[1]}; shard_n=${BASH_REMATCH[2]}
  else
    echo "run.sh: RUN_SHARD must be k/n with 1 <= k <= n (e.g. 2/3), got '$RUN_SHARD'; no suite run"; exit 1
  fi
fi
mapfile -d '' -t all_suites < <(cd "$DIR" && for f in test-*.sh; do [ -f "$f" ] && printf '%s\0' "$f"; done | LC_ALL=C sort -z)
suites=(); i=0
for f in "${all_suites[@]}"; do
  [ $(( i % shard_n + 1 )) -eq "$shard_k" ] && suites+=("$f")
  i=$((i + 1))
done
shard_note=""
if [ -n "$RUN_SHARD" ]; then
  shard_note="run.sh: RUN_SHARD=$RUN_SHARD: ${#suites[@]} of ${#all_suites[@]} suites"
  if [ "${#suites[@]}" -eq 0 ] && [ "${#all_suites[@]}" -gt 0 ]; then
    echo "run.sh: RUN_SHARD=$RUN_SHARD selects none of the ${#all_suites[@]} suites; no suite run"; exit 1
  fi
  echo "$shard_note"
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

fail=0; ran=0; failed_suites=""
for t in "${suites[@]/#/$DIR/}"; do
  [ -f "$t" ] || continue
  ran=$((ran + 1))
  name="$(basename "$t")"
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
  src=0; env -u TMUX DREAMTEAM_RUN_SUITE="$name" TMPDIR="$st" TMP="$st" TEMP="$st" bash "$t" || src=$?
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
[ -n "$shard_note" ] && echo "$shard_note"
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
if [ "$fail" -eq 0 ]; then
  echo "ALL SUITES PASS ($ran/$ran)"; exit 0
fi
echo "FAILED: $fail/$ran suites —$failed_suites"; exit 1
