#!/usr/bin/env bash
# split-suites.sh [--apply] TREE RANGE — the suites one half of a split gate keeps (Sen 2026-12-27 00:5x, friction 97f73ae).
#   RANGE is a bracket range of first letters after "test-": a-g, s-z, m.
#   Kept: TREE/tests/test-[RANGE]*.sh. Carried: every TREE/tests/test-*.sh that a kept or carried suite names
#   (test-<name> with or without .sh, anywhere in its text, comments too: carrying one too many costs time, dropping
#   one costs a false red), followed down the chain until nothing new is named. Dropped: the rest.
#   Prints the kept and carried paths, one per line, and on stderr one summary line:
#     split-suites: range a-g: kept N, carried M, dropped K
#   --apply also deletes the dropped suites (only tests/test-*.sh files directly in TREE/tests; nothing else).
#   Exit 0; 22 for bad arguments or no TREE/tests.
set -uo pipefail
apply=0; [ "${1:-}" = --apply ] && { apply=1; shift; }
W=${1:-}; RANGE=${2:-}
[ -n "$W" ] && [ -n "$RANGE" ] || { echo "usage: split-suites.sh [--apply] TREE RANGE" >&2; exit 22; }
[[ "$RANGE" =~ ^[a-z](-[a-z])?$ ]] || { echo "split-suites: RANGE must be like a-g or m, not '$RANGE'" >&2; exit 22; }
[ -d "$W/tests" ] || { echo "split-suites: no tests dir under $W" >&2; exit 22; }

declare -A all=() keep=() why=()
for t in "$W"/tests/test-*.sh; do [ -f "$t" ] && all[${t##*/}]=$t; done
for n in "${!all[@]}"; do
  b=${n#test-}
  case "${b:0:1}" in [$RANGE]) keep[$n]=1; why[$n]=kept ;; esac
done
# follow the names down the chain: a queue of suites still to read
queue=("${!keep[@]}")
while [ "${#queue[@]}" -gt 0 ]; do
  n=${queue[0]}; queue=("${queue[@]:1}")
  while read -r c; do
    c="$c.sh"
    [ -n "${all[$c]:-}" ] && [ -z "${keep[$c]:-}" ] || continue
    keep[$c]=1; why[$c]=carried; queue+=("$c")
  done < <(grep -ohE 'test-[a-z0-9-]*[a-z0-9]' -- "${all[$n]}" | sort -u)
done
kept=0; carried=0; dropped=0
for n in $(printf '%s\n' "${!all[@]}" | sort); do
  case "${why[$n]:-}" in
    kept) kept=$((kept + 1)); echo "${all[$n]}" ;;
    carried) carried=$((carried + 1)); echo "${all[$n]}" ;;
    *) dropped=$((dropped + 1)); [ "$apply" = 1 ] && rm -f -- "${all[$n]}" ;;
  esac
done
echo "split-suites: range $RANGE: kept $kept, carried $carried, dropped $dropped" >&2
exit 0
