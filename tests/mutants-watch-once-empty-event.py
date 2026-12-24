#!/usr/bin/env python3
"""Mutation table for the empty plan-chat event skip in scripts/watch-once.sh (perturb-watch-once-empty-event.sh, by hand).
usage: mutants-watch-once-empty-event.py list | apply IDX SRC DST   (exit 3 when the old text is not found exactly once)"""
import sys

OLD = r'''if [[ $line =~ ^\[plan-chat\][[:space:]]*$ ]]; then'''
M = [
    ("E1-empty-event-not-skipped", OLD, "if false; then"),
    ("E2-only-the-exact-tag-and-one-space", OLD, r'''if [[ $line == "[plan-chat] " ]]; then'''),
    ("E3-whitespace-is-not-empty", r'[[:space:]]*$ ]]; then', r'\ ?$ ]]; then'),
    ("E4-any-source-trimmed", OLD, r'''if [[ $line =~ ^\[[a-z-]+\][[:space:]]*$ ]]; then'''),
    ("E5-tag-anywhere-with-any-text", OLD, r'''if [[ $line =~ ^\[plan-chat\] ]]; then'''),
    ("E6-skip-is-logged-elsewhere", "/watch-once-skipped.log\" 2>/dev/null", "/watch-once-elsewhere.log\" 2>/dev/null"),
    ("E7-skip-ends-the-watch", "    continue\n  fi\n  case \"$line\" in\n    \"[plan-chat] [plan-chat · plan-chat system", "    break\n  fi\n  case \"$line\" in\n    \"[plan-chat] [plan-chat · plan-chat system"),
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
