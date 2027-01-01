#!/usr/bin/env python3
"""Mutation table for the parallel cap in scripts/heavy-run.sh (perturb-heavy-run-parallel.sh, by hand).
usage: mutants-heavy-run-parallel.py list | apply IDX SRC DST   (exit 3 when the old text is not found exactly once)"""
import sys

ON = 'if [ "$ONLANEHOST" = 1 ]; then   # the PARALLEL CAP'
TEST = '[[ "${!v-}" =~ ^[1-9]$ ]] && [ "${!v}" -le "$PARCAP" ] || export "$v=$PARCAP"'
M = [
    ("P1-never-set", ON, 'if false; then   # the PARALLEL CAP'),
    ("P2-set-on-every-host", ON, 'if true; then   # the PARALLEL CAP'),
    ("P3-default-four", 'PARCAP=${HEAVY_RUN_PARALLEL-2}', 'PARCAP=${HEAVY_RUN_PARALLEL-4}'),
    ("P4-a-higher-number-stays", TEST, '[[ "${!v-}" =~ ^[1-9]$ ]] || export "$v=$PARCAP"'),
    ("P5-a-lower-number-is-raised", TEST, 'export "$v=$PARCAP"'),
    ("P6-zero-stays", '=~ ^[1-9]$ ]] && [ "${!v}"', '=~ ^[0-9]$ ]] && [ "${!v}"'),
    ("P7-jobs-left-out", 'for v in JOBS MUTANT_JOBS PERTURB_JOBS; do', 'for v in MUTANT_JOBS PERTURB_JOBS; do'),
    ("P8-mutant-jobs-left-out", 'for v in JOBS MUTANT_JOBS PERTURB_JOBS; do', 'for v in JOBS PERTURB_JOBS; do'),
    ("P9-perturb-jobs-left-out", 'for v in JOBS MUTANT_JOBS PERTURB_JOBS; do', 'for v in JOBS MUTANT_JOBS; do'),
    ("P10-the-caller-can-raise-it", '[[ "$PARCAP" =~ ^[12]$ ]]', '[[ "$PARCAP" =~ ^[1-9]$ ]]'),
    ("P11-the-value-is-not-checked", '[ "$ONLANEHOST" = 0 ] || [[ "$PARCAP" =~', 'true || [[ "$PARCAP" =~'),
    ("P12-its-own-name-not-exported", '  export HEAVY_RUN_PARALLEL="$PARCAP"\n', ''),
    ("P13-a-leading-zero-passes", '=~ ^[1-9]$ ]] && [ "${!v}"', '=~ ^0?[1-9]$ ]] && [ "${!v}"'),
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
