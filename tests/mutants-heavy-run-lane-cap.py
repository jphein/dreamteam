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
    ("L18-cap-zero-steps-down", 'if [ "$LANECAP" -gt 1 ] && [ "$lr" -ge 1 ]', 'if [ "$lr" -ge 1 ]'),
    ("L19-step-down-not-said", 'capnow=1; capwhy="cap 1 while another lane waits', 'capnow=1; capwhy="cap 1 (another lane'),
    # the lane lock: the cap check and the slot take are one step for a lane (incident 2026-12-26 20:0x)
    ("L20-claim-skipped", 'else lcs=0; lane_claim "$@" || lcs=$?', 'else lcs=0'),
    ("L21-claim-no-recount", 'if [ "$lr2" -ge "${capnow:-$LANECAP}" ]; then flock -u "$lf"', 'if false; then flock -u "$lf"'),
    # #772 r1 row 1: the lane lock itself (oracle mutants O1 and O3; the suite's races 17 and 18 kill them)
    ("L22-claim-without-the-lane-lock", '"$lf" || { exec {lf}>&-; return 2; }', '"$lf" || true'),
    ("L23-a-lane-lock-per-class", '/heavy-lane.$(clean "$WHO" 64', '/heavy-lane.$CLASS.$(clean "$WHO" 64'),
    # #774: the lane lock's wait is bounded by the deadline and said as itself (row 1); our holder file goes before the slot (row 2)
    ("L24-lane-lock-wait-unbounded", 'lw=$(left_us); [ "$lw" -le 30000000 ] || lw=30000000; [ "$lw" -gt 0 ] || lw=0', 'lw=30000000'),
    ("L25-busy-lock-returns-cap", '{ exec {lf}>&-; return 2; }', '{ exec {lf}>&-; return 1; }'),
    ("L26-busy-lock-said-as-cap", '[ "$lcs" = 2 ] && why=lanelock', '[ "$lcs" = 9 ] && why=lanelock'),
    # L27 (the busy-lock deadline exit disabled) is retired as equivalent (#845 r1 delta, finding A): the generic exit names the lane
    # lock to the deadline with the same 75 when the last miss was the lane lock, so no row can tell the two exits apart.
    ("L30-lane-lock-miss-kept-past-a-cap-miss", 'stayed at its cap of $capnow running units for ${WAIT}s ($capwhy); CMD not run" >&2; jobrec 75 $((SECONDS - t_in)) 0 "$@"; exit 75; }\n    lockmiss=0; looked=1;',
     'stayed at its cap of $capnow running units for ${WAIT}s ($capwhy); CMD not run" >&2; jobrec 75 $((SECONDS - t_in)) 0 "$@"; exit 75; }\n    looked=1;'),
    ("L29-lane-lock-miss-forgotten-in-the-nap", '   lockmiss=1   # remembered', '   lockmiss=0   # remembered'),
    ("L28-holder-kept-past-the-unlock", '  if [ "$LANECAP" != 0 ] && [ -n "${tok:-}" ]; then ! grep -qF -- "$tok" "$HOLDER" 2>/dev/null || rm -f -- "$HOLDER"; fi\n', ''),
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
