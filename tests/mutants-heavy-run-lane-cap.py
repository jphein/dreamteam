#!/usr/bin/env python3
"""Mutation table for the per-lane running cap in scripts/heavy-run.sh (perturb-heavy-run-lane-cap.sh, by hand).
usage: mutants-heavy-run-lane-cap.py list | apply IDX SRC DST   (exit 3 when the old text is not found exactly once)"""
import sys

IF = 'if [ "$LANECAP" != 0 ] && [ "$(lane_running)" -ge "$LANECAP" ]; then'
M = [
    ("L1-cap-ignored", IF, "if false; then"),
    ("L2-cap-off-by-one", IF, 'if [ "$LANECAP" != 0 ] && [ "$(lane_running)" -gt "$LANECAP" ]; then'),
    ("L3-default-cap-three", "LANECAP=${HEAVY_RUN_LANE_CAP-2}", "LANECAP=${HEAVY_RUN_LANE_CAP-3}"),
    ("L4-cap-value-not-validated", '[[ "$LANECAP" =~ ^[0-8]$ ]] ||', "true ||"),
    ("L5-stale-pid-counted", '[ -n "$p" ] && kill -0 "$p" 2>/dev/null && c=$((c + 1))', '[ -n "$p" ] && c=$((c + 1))'),
    ("L6-other-lanes-counted", '[ "$w" = "$me" ] && [ -n "$p" ]', '[ -n "$w" ] && [ -n "$p" ]'),
    ("L7-small-class-not-counted", ' "${HEAVY_RUN_SMALL_LOCK:-$HOME/.cache/heavy-small.lock}"', ""),
    ("L13-long-class-not-counted", ' "${HEAVY_RUN_LONG_LOCK:-$HOME/.cache/heavy-long.lock}"; do', '; do'),
    ("L8-waiting-ticket-not-marked", '    [ "$marked" = 1 ] || { mark 1; marked=1; }\n    [ "$capsaid" = 1 ]', '    [ "$capsaid" = 1 ]'),
    ("L9-wait-never-gives-up", 'before_dl || { echo "heavy-run: lane cap: $(clean "$WHO" 64) stayed', 'true || { echo "heavy-run: lane cap: $(clean "$WHO" 64) stayed'),
    ("L10-running-count-not-said", 'has $(lane_running) units running', 'has ? units running'),
    ("L11-cap-zero-means-one", '[ "$LANECAP" != 0 ] && [ "$(lane_running)"', '[ "$(lane_running)"'),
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
