#!/usr/bin/env bash
# shard-at.sh: rerun one pytest shard's exact file list, in the same order, at another commit, to tell an
# order-dependent failure that is already on the base (a row) from one the branch brought (the branch fixes it).
# Sen's reading rule, 2026-12-25: red at the base in the same order = pre-existing; green there = the branch's.
#
#   shard-at.sh CLONE PY COMMIT K [REPEAT_TEST REPEATS]
#
# CLONE  a git clone on a branch (never a synced tree); it is checked out at COMMIT and put back on the branch.
# PY     the python whose pytest runs (a venv's bin/python).
# COMMIT the commit to run at.
# K      the shard number: its list is LOGDIR/shard-K.txt, one test file per line, in run order. "-" skips the shard.
# REPEAT_TEST REPEATS  optional: run that one test alone REPEATS times at COMMIT, then at the branch head.
#
# LOGDIR is SHARD_AT_LOGDIR, else CLONE/../gate-logs-<clone name>. SHARD_AT_METER names a command whose last output
# line is printed before the shard and before each repeat (a load reading). Unset, the line says "none", why, and the
# host's /proc/loadavg, so a run never comes back with no load figure. heavy-run --detach forwards only PATH and
# HEAVY_RUN_* into its unit, so SHARD_AT_METER set in front of heavy-run never arrives (three mempalace 769 runs on
# gpu1, 12-25): set it inside the command, `heavy-run.sh --detach LOG ... -- env SHARD_AT_METER=... bash shard-at.sh`.
# Output: "== SHARD-AT", "meter before", "shard K at COMMIT rc=N <pytest tally>" and the FAILED/ERROR ids, the repeat
# lines, and "HEAD at end <sha> branch <branch>". Exit 2: a usage or checkout problem. Run it under heavy-run.
set -u
[ $# -ge 4 ] || { echo "usage: shard-at.sh CLONE PY COMMIT K [REPEAT_TEST REPEATS]" >&2; exit 2; }
CLONE=$1 PY=$2 AT=$3 K=$4 RT=${5:-} RN=${6:-0}
cd "$CLONE" || exit 2
L=${SHARD_AT_LOGDIR:-$CLONE/../gate-logs-$(basename "$CLONE")}
[ "$K" = - ] || [ -s "$L/shard-$K.txt" ] || { echo "no shard list $L/shard-$K.txt" >&2; exit 2; }
mkdir -p "$L/pyc" || exit 2
meter() {
  if [ -n "${SHARD_AT_METER:-}" ]; then bash -c "$SHARD_AT_METER" 2>/dev/null | tail -n 1; return; fi
  local la; la=$(cut -d' ' -f1-3 /proc/loadavg 2>/dev/null) || la=unreadable
  printf 'none (SHARD_AT_METER unset: heavy-run --detach does not forward it; set it inside the command: -- env SHARD_AT_METER=... bash shard-at.sh) loadavg %s\n' "$la"
}
export PYTHONDONTWRITEBYTECODE=1
PYTHONPYCACHEPREFIX=$(mktemp -d -p "$L/pyc" a.XXXX) || exit 2
export PYTHONPYCACHEPREFIX
BR=$(git branch --show-current)
[ -n "$BR" ] || { echo "the clone is not on a branch" >&2; exit 2; }
git checkout -q "$AT" || exit 2
find . -name __pycache__ -prune -exec rm -rf {} + 2>/dev/null
echo "== SHARD-AT $K at $(git rev-parse HEAD) (branch $BR) host $(hostname) $(date +%FT%T%z)"
if [ "$K" != - ]; then
  echo "meter before: $(meter)"
  # The list is taken at the branch head, so it can name a test file the branch adds. That file does not exist at
  # COMMIT, and pytest then refuses the whole invocation ("ERROR: file or directory not found", no tests ran;
  # mempalace 769 proof1, 2026-12-25 11:24). Keep the order, drop such files, and name them.
  : > "$L/shard-$K-at-$AT.txt"; : > "$L/shard-$K-at-$AT.absent"
  while IFS= read -r f || [ -n "$f" ]; do
    [ -n "$f" ] || continue
    if [ -e "$f" ]; then printf '%s\n' "$f" >> "$L/shard-$K-at-$AT.txt"; else printf '%s\n' "$f" >> "$L/shard-$K-at-$AT.absent"; fi
  done < "$L/shard-$K.txt"
  echo "files at $AT: $(wc -l < "$L/shard-$K-at-$AT.txt") of $(grep -c . "$L/shard-$K.txt"); absent there: $(tr '\n' ' ' < "$L/shard-$K-at-$AT.absent")"
  xargs -a "$L/shard-$K-at-$AT.txt" "$PY" -B -m pytest -q -p no:cacheprovider > "$L/shard-$K-at-$AT.log" 2>&1
  echo "shard $K at $AT rc=$? $(tail -n 1 "$L/shard-$K-at-$AT.log")"
  grep -E "^(FAILED|ERROR)" "$L/shard-$K-at-$AT.log" | sed -E 's/ - .*//; s/^/    /'
fi
if [ -n "$RT" ]; then
  for c in "$AT" "$BR"; do
    git checkout -q "$c"; find . -name __pycache__ -prune -exec rm -rf {} + 2>/dev/null
    pass=0
    for i in $(seq 1 "$RN"); do
      m=$(meter)
      if "$PY" -B -m pytest -q -p no:cacheprovider "$RT" > "$L/rt-$i.log" 2>&1; then r=pass; pass=$((pass + 1))
      else r="FAIL: $(grep -m1 -E '^E ' "$L/rt-$i.log" | cut -c1-120)"; fi
      echo "  run $i at $c: $r ($m)"
    done
    echo "alone x$RN at $c ($(git rev-parse --short HEAD)): $pass passed"
  done
fi
git checkout -q "$BR"
echo "HEAD at end $(git rev-parse HEAD) branch $(git branch --show-current)"
