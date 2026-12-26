#!/usr/bin/env python3
"""Mutation table for the empty plan-chat skip in scripts/watch-once.sh (perturb-watch-once-empty-plan-chat.sh, by hand).
usage: mutants-watch-once-empty-plan-chat.py list | apply IDX SRC DST   (exit 3 when the old text is not found exactly once)"""
import sys

RE = "EMPTY_PC_RE='^\\[plan-chat\\][[:space:]]*$'"
M = [
    ("E1-empty-treated-as-wake", '  empty_plan_chat_line "$line" && continue\n', ''),
    ("E2-trailing-space-form-only", RE, "EMPTY_PC_RE='^\\[plan-chat\\] $'"),
    ("E3-one-blank-at-most", RE, "EMPTY_PC_RE='^\\[plan-chat\\][[:space:]]?$'"),
    ("E4-any-plan-chat-line-skipped", RE, "EMPTY_PC_RE='^\\[plan-chat\\]'"),
    ("E5-start-anchor-dropped", RE, "EMPTY_PC_RE='\\[plan-chat\\][[:space:]]*$'"),
    ("E6-no-summary", 'agents_summary\nempty_pc_summary\n', 'agents_summary\n'),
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
