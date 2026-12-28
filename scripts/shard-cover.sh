#!/usr/bin/env bash
# shard-cover.sh [--root TREE] LOG... — the full gate's line from the shard runs of one tree, or a refusal.
#   Each LOG is the output of one `RUN_SHARD=R bash tests/run.sh` (a heavy-run log is fine): its last line starting
#   "SHARD " is read, "SHARD R PASS (n/n of T suites)" or "SHARD R FAILED: k/n of T suites — names".
#   The full gate's line is printed only when those shard lines keep every suite of TREE/tests exactly once (a suite
#   is kept by the range holding its first letter after "test-"; carried suites run again by design and do not count)
#   and every T equals the suites TREE/tests holds now:
#     ALL SUITES PASS (T/T)                exit 0, every shard passed
#     FAILED: k/T suites — names           exit 1, the failing suites of every shard, each once
#   Anything else is refused, exit 1, with no gate line: a LOG with no shard line or an unreadable one, a suite no
#   shard keeps (missing shard), a suite two shards keep (duplicated or overlapping shard), another tree's count.
#   TREE defaults to the tree this script is in. Exit 22 for bad arguments. (Oracle r1 on dreamteam#802: a shard's
#   own last line must never read as the full gate; this is the one place that joins them.)
set -uo pipefail
export LC_ALL=C
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
if [ "${1:-}" = --root ]; then [ -n "${2:-}" ] || { echo "usage: shard-cover.sh [--root TREE] LOG..." >&2; exit 22; }; ROOT=$2; shift 2; fi
[ "$#" -gt 0 ] || { echo "usage: shard-cover.sh [--root TREE] LOG..." >&2; exit 22; }
[ -d "$ROOT/tests" ] || { echo "shard-cover: no tests dir under $ROOT" >&2; exit 22; }
refuse() { echo "shard-cover: $*"; echo "shard-cover: NOT the full gate; no gate line"; exit 1; }

suites=(); for t in "$ROOT"/tests/test-*.sh; do [ -f "$t" ] && suites+=("${t##*/}"); done
T=${#suites[@]}
[ "$T" -gt 0 ] || refuse "no suites under $ROOT/tests"

ranges=(); anyfail=0; declare -A failed=(); order=()
for log in "$@"; do
  [ -f "$log" ] && [ -r "$log" ] || refuse "$log: not a readable file"
  l=$(grep -a '^SHARD ' -- "$log" | tail -n 1)
  [ -n "$l" ] || refuse "$log: no shard line (a full run's log, or not a RUN_SHARD run of tests/run.sh)"
  if [[ "$l" =~ ^SHARD\ ([a-z](-[a-z])?)\ PASS\ \(([0-9]+)/([0-9]+)\ of\ ([0-9]+)\ suites\)$ ]] \
     && [ "${BASH_REMATCH[3]}" = "${BASH_REMATCH[4]}" ] && [ "$((10#${BASH_REMATCH[4]}))" -gt 0 ]; then
    r=${BASH_REMATCH[1]}; lt=$((10#${BASH_REMATCH[5]}))
  elif [[ "$l" =~ ^SHARD\ ([a-z](-[a-z])?)\ FAILED:\ ([0-9]+)/([0-9]+)\ of\ ([0-9]+)\ suites\ —(.*)$ ]] \
     && [ "$((10#${BASH_REMATCH[3]}))" -gt 0 ] && [ "$((10#${BASH_REMATCH[3]}))" -le "$((10#${BASH_REMATCH[4]}))" ]; then
    r=${BASH_REMATCH[1]}; lt=$((10#${BASH_REMATCH[5]})); names=${BASH_REMATCH[6]}; anyfail=1
    while IFS= read -r w; do
      [ -n "$w" ] && [ -z "${failed[$w]:-}" ] && { failed[$w]=1; order+=("$w"); }
    done < <(grep -oE 'test-[A-Za-z0-9._-]+\.sh|\([^)]*\)' <<< "$names")
  else
    refuse "$log: unreadable shard line: $(printf '%s' "$l" | head -c 200 | tr -c '[:print:]' '?')"
  fi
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

echo "shard-cover: ${#ranges[@]} shards (${ranges[*]}) keep all $T suites, each once"
if [ "$anyfail" = 0 ]; then echo "ALL SUITES PASS ($T/$T)"; exit 0; fi
echo "FAILED: ${#order[@]}/$T suites — ${order[*]}"; exit 1
