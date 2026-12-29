#!/usr/bin/env python3
"""Mutation table for the second --small slot in scripts/heavy-run.sh (perturb-heavy-run-small-slots.sh, by hand).
usage: mutants-heavy-run-small-slots.py list | apply IDX SRC DST   (exit 3 when the old text is not found exactly once)"""
import sys

SHUT = '{ [ "${1:-0}" != 0 ] || [ "$(nfree)" -lt "$SLOTS" ]; }'
M = [
    # the load gate
    ("S1-second-job-at-any-load", '  ! shut "$1" || return 1\n', ''),
    ("S2-load-at-the-limit-is-low", '-lt "$LIMIT" ]   # whole', '-le "$LIMIT" ]   # whole'),
    ("S3-unreadable-load-is-low", '(\\.[0-9]+)?$ ]] && [ "$((10#', '(\\.[0-9]+)?$ ]] || return 0; [ "$((10#'),
    ("S4-only-slot-two-is-gated", SHUT, SHUT.replace('[ "$(nfree)" -lt "$SLOTS" ]', '[ -s "$LOCK.holder" ]')),
    ("S5-a-job-alone-is-gated-too", SHUT, 'true'),
    ("S20-a-younger-waiter-takes-the-one-start", SHUT, '[ "$(nfree)" -lt "$SLOTS" ]'),
    ("S21-the-limit-is-the-cores", 'LIMIT=$((CORES * 3 / 2))', 'LIMIT=$CORES'),
    ("S22-the-limit-is-twice-the-cores", 'LIMIT=$((CORES * 3 / 2))', 'LIMIT=$((CORES * 2))'),
    ("S23-the-limit-rounds-up", 'LIMIT=$((CORES * 3 / 2))', 'LIMIT=$(((CORES * 3 + 1) / 2))'),
    # how many, where, and which class
    ("S6-three-small-slots", '[[ "$SLOTS" =~ ^[12]$ ]]', '[[ "$SLOTS" =~ ^[123]$ ]]'),
    ("S7-count-not-validated", '[[ "$SLOTS" =~ ^[12]$ ]] ||', 'true ||'),
    ("S8-long-gets-the-slots", 'if [ "$CLASS" = small ]; then   # A SECOND', 'if [ "$CLASS" != heavy ]; then   # A SECOND'),
    ("S9-heavy-gets-the-slots", 'if [ "$CLASS" = small ]; then   # A SECOND', 'if [ "$CLASS" != long ]; then SHORT=${SHORT:-x}   # A SECOND'),
    ("S10-heavy-is-gated", '  [ "$CLASS" = small ] && [ "$SLOTS" -gt 1 ] && ! lowload', '  LIMIT=${LIMIT:-12}; [ "$SLOTS" -gt 1 ] && ! lowload'),
    ("S11-another-host-has-two", 'HEAVY_RUN_HOST_SMALL_SLOTS-serialhub=2}', 'HEAVY_RUN_HOST_SMALL_SLOTS-serialhub=2 gpu0=2}'),
    ("S12-no-host-has-two", 'HEAVY_RUN_HOST_SMALL_SLOTS-serialhub=2}', 'HEAVY_RUN_HOST_SMALL_SLOTS-}'),
    ("S13-count-from-env-ignored", 'if [ -n "${HEAVY_RUN_SMALL_SLOTS:-}" ]; then', 'if false; then'),
    # the reads
    ("S14-queue-calls-a-shut-slot-free", 'if [ "$free" = 1 ] && shut; then', 'if false; then'),
    ("S15-probe-ignores-the-load", '! shut "$n" || { echo "heavy-run: busy: $(says "$n"); $SHUTSAYS"; exit 75; }', ':'),
    ("S16-probe-ignores-the-memory-floor", 'if underfloor; then echo "heavy-run: busy', 'if false; then echo "heavy-run: busy'),
    ("S17-the-wait-does-not-say-why", 'last=$(says "$n"); ! shut "$n" || last="$last; $SHUTSAYS"', 'last=$(says "$n")'),
    # the wait
    ("S18-a-waiter-spins-on-the-free-slot", '  ! shut "$1" || kept=1 ', '  : '),
    ("S19-the-load-falls-unseen", '    [ "$kept" = 0 ] || [ "$1" != 0 ] || ! lowload || return 0 ', '    : '),
]
if __name__ == "__main__":
    if sys.argv[1] == "list":
        for n, _, _ in M:
            print(n)
        sys.exit(0)
    i, src, dst = int(sys.argv[2]), sys.argv[3], sys.argv[4]
    n, old, new = M[i]
    s = open(src).read()
    if s.count(old) != 1:
        print(f"{n}: old text found {s.count(old)} times")
        sys.exit(3)
    open(dst, "w").write(s.replace(old, new))
