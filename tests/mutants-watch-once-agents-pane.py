#!/usr/bin/env python3
"""Mutation table for the agents-pane skip in scripts/watch-once.sh (perturb-watch-once-agents-pane.sh, by hand).
usage: mutants-watch-once-agents-pane.py list | apply IDX SRC DST   (exit 3 when the old text is not found exactly once)"""
import sys

M = [
    ("A1-skip-not-called", '  agents_pane_line "$line" && continue\n', ''),
    ("A2-start-anchor-dropped", "AGENTS_RE='^\\[sweep\\] pane", "AGENTS_RE='\\[sweep\\] pane"),
    ("A3-shape-loosened", "AGENTS_RE='^\\[sweep\\] pane ([^ :]+/agents %[0-9]+): ctx ([0-9]+)% \\(not the lane.s own pane %[0-9]+: no /compact here\\)$'",
     "AGENTS_RE='^\\[sweep\\] pane ([^ :]+/agents %[0-9]+): ctx ([0-9]+)% '"),
    ("A4-agents-not-required", "pane ([^ :]+/agents %[0-9]+): ctx", "pane ([^ :]+): ctx"),
    ("A5-logged-every-time", '  grep -qsF -- "\t$key\t" "$AGENTS_LOG" && return 0\n', ''),
    ("A6-key-without-value", '  local key="${BASH_REMATCH[1]} ${BASH_REMATCH[2]}%"', '  local key="${BASH_REMATCH[1]}"'),
    ("A7-key-without-pane-id", '  local key="${BASH_REMATCH[1]} ${BASH_REMATCH[2]}%"', '  local key="${BASH_REMATCH[1]%% *} ${BASH_REMATCH[2]}%"'),
    ("A8-unwritable-log-silent", '    echo "watch-once: cannot write $AGENTS_LOG; the agents-pane reading is still not an event: $1" >&2\n', '    :\n'),
    ("A9-no-summary", 'note_summary\nagents_summary\n', 'note_summary\n'),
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
