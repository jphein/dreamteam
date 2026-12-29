#!/usr/bin/env python3
"""Mutation table for the muted check-fail list in scripts/watch-once.sh (perturb-watch-once-muted.sh, by hand).
usage: mutants-watch-once-muted.py list | apply IDX SRC DST   (exit 3 when the old text is not found exactly once)
Equivalent (named, not killed): dropping the name-shape check in mute_add: the lookup is by the EXACT name a line carries, which
is always a valid name, so a malformed entry can never match a line either way.
Anchors carry the leading newline and indent where watch-once.sh has a longer line ending the same way (host_muted_line,
the host mute's own printf, from #678), so each old text is found exactly once."""
import sys

M = [
    ("M1-muted-never-skipped", '\n  muted_line "$line" && continue', '\n  false && continue'),
    ("M2-muted-ends-the-watch", '\n  muted_line "$line" && continue', '\n  muted_line "$line" && break'),
    ("M3-tag-anywhere-in-the-line", "MUTED_RE='^\\[check-fail\\] CHECK (", "MUTED_RE='\\[check-fail\\] CHECK ("),
    ("M4-muted-line-not-printed", "\n  printf '%s (muted)\\n' \"$1\" >&2\n", "\n"),
    ("M5-total-not-counted", "muted_total=$((muted_total + 1))", "muted_total=$((muted_total + 0))"),
    ("M6-per-name-count-not-counted", "+ 1 )); muted_total", "+ 0 )); muted_total"),
    ("M7-summary-never-printed", '\nmuted_summary\nhmuted_summary\n', '\nhmuted_summary\n'),
    ("M8-file-ignored", 'mute_file="${SEN_WATCH_MUTED_FILE:-$ROOT/scripts/watch-once.muted}"', 'mute_file=/nonexistent'),
    ("M9-env-ignored", 'set -f; mute_add $mute_env; set +f', 'set -f; set +f'),
    ("M10-comments-not-stripped", 'ml=${ml%%#*}; set -f', 'set -f'),
    ("M11-last-line-without-newline-lost", 'while IFS= read -r ml || [ -n "$ml" ]; do', 'while IFS= read -r ml; do'),
    ("M12-commas-not-split", 'mute_env=${mute_env//,/ }', 'mute_env=$mute_env'),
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
