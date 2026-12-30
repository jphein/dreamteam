#!/usr/bin/env python3
"""Mutation table for heavy-run.sh --shard I/N and scripts/lib/heavy-run-shard.sh (perturb-heavy-run-shard.sh, by hand).
usage: mutants-heavy-run-shard.py list | apply IDX SRC DST   (exit 3 when the old text is not found exactly once)
Each entry names its file: "hr" is scripts/heavy-run.sh, "lib" is scripts/lib/heavy-run-shard.sh."""
import os
import sys

M = [
    ("S1-env-not-dropped", "hr", 'SHARD=""; SHARDSET=0; SHW=""; unset HEAVY_RUN_SHARD', 'SHARD=""; SHARDSET=0; SHW=""'),
    ("S2-range-not-checked", "hr",
     ' || [ "${BASH_REMATCH[1]}" -gt "${BASH_REMATCH[2]}" ]; then\n    echo "heavy-run: --shard takes',
     '; then\n    echo "heavy-run: --shard takes'),
    ("S3-leading-zero-and-zero-allowed", "hr", "  re='^([1-9][0-9]{0,2})/([1-9][0-9]{0,2})$'", "  re='^([0-9]{1,3})/([0-9]{1,3})$'"),
    ("S4-not-perturb-ok", "hr", 'perturbish "$@" || { echo "heavy-run: --shard is for', 'true || { echo "heavy-run: --shard is for'),
    ("S5-blind-job-ok", "hr", 'readsshard "$@" || {', 'true || {'),
    ("S6-detach-drops-shard", "hr", '  [ "$SHARDSET" = 0 ] || AGAIN+=(--shard "$SHARD")\n', ''),
    ("S7-ssh-drops-shard", "hr", '  [ "$SHARDSET" = 0 ] || run="$run --shard $(q "$SHARD")"', '  :'),
    ("S8-twice-ok", "hr", '[ "$SHARDSET" = 0 ] || { echo "heavy-run: --shard given twice', 'true || { echo "heavy-run: --shard given twice'),
    ("S9-not-exported", "hr", '  export HEAVY_RUN_SHARD="$SHARD"; SHW=', '  SHW='),
    ("S10-mode-conflict-ok", "hr", 'if [ "$SHARDSET" = 1 ] && { [ "$PROBE" = 1 ]', 'if false && { [ "$PROBE" = 1 ]'),
    # #793 Oracle r1 (comment 8129669618): every record names the shard
    ("R1-record-no-shard", "hr", 'class=$CLASS${SHW} hold=${HOLDMAX:--}', 'class=$CLASS hold=${HOLDMAX:--}'),
    ("R2-holder-no-shard", "hr", 'class=$CLASS${SHW} $tok submitted=', 'class=$CLASS $tok submitted='),
    ("R3-unit-start-no-shard", "hr", 'class $2${3:+, shard $3}, started', 'class $2, started'),
    ("R4-unit-shard-exit-line-lost", "hr", '[ -z "$s" ] || echo "heavy-run: shard $s exit $r"; ', ''),
    ("R5-shard-not-recorded", "hr", 'SHW=" shard=$SHARD"   #', 'SHW=""   #'),
    ("L4-subshell-allowed", "lib", '[ "${BASH_SUBSHELL:-0}" = 0 ] || {', 'true || {'),
    ("L5-subshell-no-kill", "lib", 'sleep 1; kill -KILL "$$" 2>/dev/null; ', ''),
    ("L1-round-robin-off-by-one", "lib", '% BASH_REMATCH[2] + 1 )) = ', '% BASH_REMATCH[2] )) = '),
    ("L2-count-not-advanced", "lib", 'HEAVY_RUN_SHARD_K=$((HEAVY_RUN_SHARD_K + 1))', ':'),
    ("L3-no-shard-takes-none", "lib", '[ -n "${HEAVY_RUN_SHARD:-}" ] || return 0', '[ -n "${HEAVY_RUN_SHARD:-}" ] || return 1'),
]
if __name__ == "__main__":
    if sys.argv[1] == "list":
        for n, f, _, _ in M:
            print(f"{n} {f}")
        sys.exit(0)
    i, src, dst = int(sys.argv[2]), sys.argv[3], sys.argv[4]
    n, f, old, new = M[i]
    if f == "lib" and os.path.basename(src) == "heavy-run.sh":   # a caller that passes heavy-run.sh for every entry (the
        src = os.path.join(os.path.dirname(src), "lib", "heavy-run-shard.sh")   # anchors test): the lib entry's own file
    s = open(src).read()
    if s.count(old) != 1:
        print(f"{n}: old text found {s.count(old)} times")
        sys.exit(3)
    open(dst, "w").write(s.replace(old, new))
