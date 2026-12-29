#!/usr/bin/env python3
"""Mutation table for the per-lane running cap in scripts/heavy-run.sh (perturb-heavy-run-lane-cap.sh, by hand).
usage: mutants-heavy-run-lane-cap.py list | apply IDX SRC DST   (exit 3 when the old text is not found exactly once)"""
import sys

IF = 'if [ "$LANECAP" != 0 ] && [ "$lr" -ge "$capnow" ]; then'
M = [
    ("L1-cap-ignored", IF, "if false; then"),
    ("L2-cap-off-by-one", IF, 'if [ "$LANECAP" != 0 ] && [ "$lr" -gt "$capnow" ]; then'),
    ("L3-default-cap-three", "LANECAP=${HEAVY_RUN_LANE_CAP-2}", "LANECAP=${HEAVY_RUN_LANE_CAP-3}"),
    ("L4-cap-value-not-validated", '[[ "$LANECAP" =~ ^[0-8]$ ]] ||', "true ||"),
    ("L5-stale-pid-counted", '[ -n "$p" ] && kill -0 "$p" 2>/dev/null && c=$((c + 1))', '[ -n "$p" ] && c=$((c + 1))'),
    ("L6-other-lanes-counted", '[ "$w" = "$me" ] && [ -n "$p" ]', '[ -n "$w" ] && [ -n "$p" ]'),
    ("L7-small-class-not-counted", ' "${HEAVY_RUN_SMALL_LOCK:-$HOME/.cache/heavy-small.lock}" "${HEAVY_RUN_LONG_LOCK:-$HOME/.cache/heavy-long.lock}"; do',
     ' "${HEAVY_RUN_LONG_LOCK:-$HOME/.cache/heavy-long.lock}"; do'),
    ("L13-long-class-not-counted", ' "${HEAVY_RUN_LONG_LOCK:-$HOME/.cache/heavy-long.lock}"; do', '; do'),
    ("L8-waiting-ticket-not-marked", '    [ "$marked" = 1 ] || { mark 1; marked=1; }\n    [ "$capsaid" = "$capnow" ]', '    [ "$capsaid" = "$capnow" ]'),
    ("L9-wait-never-gives-up", 'before_dl || { echo "heavy-run: lane cap: $(clean "$WHO" 64) stayed', 'true || { echo "heavy-run: lane cap: $(clean "$WHO" 64) stayed'),
    ("L10-running-count-not-said", 'has $lr units running', 'has ? units running'),
    ("L11-cap-zero-means-one", '[ "$LANECAP" != 0 ] && [ "$lr" -ge "$capnow" ]', '[ "$lr" -ge "$capnow" ]'),
    # one slot per lane while another lane waits (2026-12-26 17:40 rule)
    ("L14-waiting-lane-ignored", '[ "$(lane_behind "$lr")" -gt 0 ]; then', 'false; then'),
    ("L15-equal-lanes-step-aside", 'if running.get(w, 0) < mine))', 'if running.get(w, 0) <= mine))'),
    ("L16-marked-tickets-counted", 'if not l or l.startswith("mem "):\n            continue\n        w = re.match(r"who=(\\S+) ", l)',
     'if not l:\n            continue\n        w = re.search(r"who=(\\S+) ", l)'),
    ("L17-stale-ticket-counted", 'if st is None or (m.group(2) != "0" and st != m.group(2)):\n            continue\n', ''),
    # L18 (the step-down's LANECAP > 1 guard dropped) is retired as equivalent (Sen 12-29 12:44): the same test goes on to ask
    # 1 <= lr < LANECAP, which already needs LANECAP >= 2, and the start-up check keeps LANECAP in 0-8. Both forms agree, and call
    # lane_behind equally often, for every LANECAP 0-8 and lr 0-20; the guard only reads first. It survived on main too.
    ("L19-step-down-not-said", 'capnow=1; capwhy="cap 1 while another lane waits', 'capnow=1; capwhy="cap 1 (another lane'),
    # the lane lock: the cap check and the slot take are one step for a lane (incident 2026-12-26 20:0x)
    ("L20-claim-skipped", 'elif lane_claim "$@"; then break', 'elif true; then break'),
    ("L21-claim-no-recount", 'if [ "$lr2" -ge "${capnow:-$LANECAP}" ]; then flock -u "$lf"', 'if false; then flock -u "$lf"'),
    # #772 r1 row 1: the lane lock itself (oracle mutants O1 and O3; the suite's races 17 and 18 kill them)
    ("L22-claim-without-the-lane-lock", 'flock -w 30 "$lf" || { exec {lf}>&-; return 1; }', 'true || { exec {lf}>&-; return 1; }'),
    ("L23-a-lane-lock-per-class", '/heavy-lane.$(clean "$WHO" 64', '/heavy-lane.$CLASS.$(clean "$WHO" 64'),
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
