#!/usr/bin/env bash
# shard-cover.sh [--root TREE] LOG... — the full gate's line from the shard runs of one tree, or a refusal.
#   Each LOG is the output of ONE `RUN_SHARD=R bash tests/run.sh` (a heavy-run log is fine): it holds exactly one line
#   "SHARD R PASS (n/n of T suites) at HEAD" or "SHARD R FAILED: k/n of T suites — names at HEAD", and that line ends
#   the log's last run: after it come only heavy-run's own lines ("heavy-run: …"), and the last exit heavy-run states
#   after it is the line's own (0 for PASS, 1 for FAILED). heavy-run --summary and --detach APPEND to a log, so an old
#   PASS above a rerun that was cut off (exit 124, no SHARD line) is refused, never read as passed (money r2 on #802).
#   After the shard line come only blank lines and at most ONE closing line (heavy-run: exit N at …, or heavy-run:
#   --summary end … exit N): any other heavy-run line means a later run started (queued, killed in the queue, an attached
#   rerun that gave up or hit its cap) and stated no shard line of its own, so the old PASS is refused (money r3 on #802).
#   Every shard names the same HEAD, never "unknown", and when TREE is the top of a git checkout HEAD is its HEAD (N1:
#   the suite count alone let shards of different heads join); when TREE is not one, that check is skipped and the
#   script says "root head not checked" on stderr.
#   The full gate's line is printed only when those shard lines keep every suite of TREE/tests exactly once (a suite
#   is kept by the range holding its first letter after "test-"; carried suites run again by design and do not count)
#   and every T equals the suites TREE/tests holds now:
#     ALL SUITES PASS (T/T)                exit 0, every shard passed
#     FAILED: k/T suites — names           exit 1, the failing suites of every shard, each once
#   Anything else is refused, exit 1, with no gate line: a LOG with no shard line or an unreadable one, a suite no
#   shard keeps (missing shard), a suite two shards keep (duplicated or overlapping shard), another tree's count, a log
#   with more than one shard line or with output after it, shards of different heads or of no head.
#   TREE defaults to the tree this script is in. Exit 22 for bad arguments. (Oracle r1 on dreamteam#802: a shard's
#   own last line must never read as the full gate; this is the one place that joins them.)
set -uo pipefail
export LC_ALL=C
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
if [ "${1:-}" = --root ]; then [ -n "${2:-}" ] || { echo "usage: shard-cover.sh [--root TREE] LOG..." >&2; exit 22; }; ROOT=$2; shift 2; fi
[ "$#" -gt 0 ] || { echo "usage: shard-cover.sh [--root TREE] LOG..." >&2; exit 22; }
[ -d "$ROOT/tests" ] || { echo "shard-cover: no tests dir under $ROOT" >&2; exit 22; }
refuse() { echo "shard-cover: $*"; echo "shard-cover: NOT the full gate; no gate line"; exit 1; }

root_head=""; top=$(git -C "$ROOT" rev-parse --show-toplevel 2>/dev/null) \
  && [ "$(cd "$top" 2>/dev/null && pwd -P)" = "$(cd "$ROOT" && pwd -P)" ] && root_head=$(git -C "$ROOT" rev-parse --verify -q HEAD 2>/dev/null)
[ -n "$root_head" ] || echo "shard-cover: $ROOT is not the top of a git checkout: root head not checked (the shards must still name one head)" >&2
suites=(); for t in "$ROOT"/tests/test-*.sh; do [ -f "$t" ] && suites+=("${t##*/}"); done
T=${#suites[@]}
[ "$T" -gt 0 ] || refuse "no suites under $ROOT/tests"

ranges=(); anyfail=0; declare -A failed=(); order=(); head=""
for log in "$@"; do
  [ -f "$log" ] && [ -r "$log" ] || refuse "$log: not a readable file"
  ns=$(grep -a -c '^SHARD ' -- "$log")
  [ "$ns" -gt 0 ] || refuse "$log: no shard line (a full run's log, or not a RUN_SHARD run of tests/run.sh)"
  [ "$ns" -eq 1 ] || refuse "$log: more than one shard line ($ns): one run's log only (heavy-run appends a rerun to the same log)"
  n=$(grep -a -n '^SHARD ' -- "$log" | cut -d: -f1); l=$(sed -n "${n}p" -- "$log")
  # after the shard line: only heavy-run's own lines; anything else is output of a later run
  after=$(tail -n "+$((n + 1))" -- "$log" | grep -a -v -E '^[[:space:]]*$')
  other=$(grep -a -v -m 1 '^heavy-run: ' <<< "$after")
  [ -z "$other" ] || refuse "$log: the shard line does not end the log's last run (later output: $(printf '%s' "$other" | head -c 120 | tr -c '[:print:]' '?'))"
  hx=$(grep -a -oE '^heavy-run: (exit [0-9]+( |$)|--summary end [0-9a-f]+ lines [0-9]+ exit [0-9]+$)' <<< "$after" | tail -n 1 | grep -oE '[0-9]+ ?$' | tr -d ' ')
  if [[ "$l" =~ ^SHARD\ ([a-z](-[a-z])?)\ PASS\ \(([0-9]+)/([0-9]+)\ of\ ([0-9]+)\ suites\)\ at\ ([0-9a-f]{40}|unknown)$ ]] \
     && [ "${BASH_REMATCH[3]}" = "${BASH_REMATCH[4]}" ] && [ "$((10#${BASH_REMATCH[4]}))" -gt 0 ]; then
    r=${BASH_REMATCH[1]}; lt=$((10#${BASH_REMATCH[5]})); lh=${BASH_REMATCH[6]}; want=0
  elif [[ "$l" =~ ^SHARD\ ([a-z](-[a-z])?)\ FAILED:\ ([0-9]+)/([0-9]+)\ of\ ([0-9]+)\ suites\ —(.*)\ at\ ([0-9a-f]{40}|unknown)$ ]] \
     && [ "$((10#${BASH_REMATCH[3]}))" -gt 0 ] && [ "$((10#${BASH_REMATCH[3]}))" -le "$((10#${BASH_REMATCH[4]}))" ]; then
    r=${BASH_REMATCH[1]}; lt=$((10#${BASH_REMATCH[5]})); names=${BASH_REMATCH[6]}; lh=${BASH_REMATCH[7]}; want=1; anyfail=1
    while IFS= read -r w; do
      [ -n "$w" ] && [ -z "${failed[$w]:-}" ] && { failed[$w]=1; order+=("$w"); }
    done < <(grep -oE 'test-[A-Za-z0-9._-]+\.sh|\([^)]*\)' <<< "$names")
  else
    refuse "$log: unreadable shard line: $(printf '%s' "$l" | head -c 200 | tr -c '[:print:]' '?')"
  fi
  [ -z "$hx" ] || [ "$hx" = "$want" ] || refuse "$log: shard $r's line is followed by heavy-run's exit $hx (want $want): a later run ended otherwise"
  # at most one closing line, and nothing else: a second heavy-run line is a later run's (money r3 on #802)
  if [ -n "$after" ]; then
    l1=$(head -n 1 <<< "$after")
    if grep -a -q -E '^heavy-run: (exit [0-9]+( .*)?|--summary end [0-9a-f]+ lines [0-9]+ exit [0-9]+)$' <<< "$l1"; then
      extra=$(sed -n 2p <<< "$after"); else extra=$l1; fi
    [ -z "$extra" ] || refuse "$log: a later run started after shard $r's line and stated no shard line of its own (later: $(printf '%s' "$extra" | head -c 120 | tr -c '[:print:]' '?'))"
  fi
  [ "$lh" != unknown ] || refuse "$log: shard $r names no head (run it in a git checkout, or give RUN_SHARD_HEAD=<sha40>)"
  [ -z "$head" ] || [ "$lh" = "$head" ] || refuse "$log: shards of different heads (${head:0:12} and ${lh:0:12})"
  head=$lh
  [ -z "$root_head" ] || [ "$lh" = "$root_head" ] || refuse "$log: shard $r is at ${lh:0:12}, not the head of $ROOT (${root_head:0:12})"
  [ "${#r}" -eq 1 ] || [[ ! "${r:2:1}" < "${r:0:1}" ]] || refuse "$log: shard $r runs backwards"
  [ "$lt" -eq "$T" ] || refuse "$log: shard $r is of $lt suites; this tree has $T (another tree or another head)"
  ranges+=("$r")
done

missing=(); twice=()
for s in "${suites[@]}"; do
  c=${s#test-}; c=${c:0:1}; n=0
  for r in "${ranges[@]}"; do
    lo=${r:0:1}; hi=${r: -1}
    [[ "$c" =~ ^[a-z]$ ]] && [[ ! "$c" < "$lo" ]] && [[ ! "$c" > "$hi" ]] && n=$((n + 1))
  done
  [ "$n" -eq 0 ] && missing+=("$s")
  [ "$n" -gt 1 ] && twice+=("$s")
done
[ "${#missing[@]}" -eq 0 ] || refuse "${#missing[@]} of $T suites not kept by any shard (ranges ${ranges[*]}): $(printf '%s ' "${missing[@]:0:8}")"
[ "${#twice[@]}" -eq 0 ] || refuse "${#twice[@]} of $T suites kept by more than one shard (ranges ${ranges[*]}): $(printf '%s ' "${twice[@]:0:8}")"

echo "shard-cover: ${#ranges[@]} shards (${ranges[*]}) at ${head:0:12} keep all $T suites, each once"
if [ "$anyfail" = 0 ]; then echo "ALL SUITES PASS ($T/$T)"; exit 0; fi
echo "FAILED: ${#order[@]}/$T suites — ${order[*]}"; exit 1
