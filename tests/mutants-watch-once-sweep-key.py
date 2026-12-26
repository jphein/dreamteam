#!/usr/bin/env python3
"""Mutation table for the [sweep] dedupe key in scripts/watch-once.sh (perturb-watch-once-sweep-key.sh, by hand).
usage: mutants-watch-once-sweep-key.py list | apply IDX SRC DST   (exit 3 when the old text is not found exactly once)"""
import sys

KEY = r"""sed -E 's/^(\[sweep\] pane [^:]*: ctx )[0-9]+(% )/\1N\2/; s/^(\[sweep\] pane [^:]*: ctx N% → \/compact held \(tried )[0-9]+( min ago\))$/\1N\2/'"""
M = [
    ("W1-sweep-key-not-folded", '    "[sweep] "*) key=$(printf \'%s\' "$key" | ' + KEY + ') ;;', '    "[sweep] "*) : ;;'),
    ("W2-every-number-folded", KEY, "sed -E 's/[0-9]+/N/g'"),
    # W3 (the [sweep] case guard removed, every source folded) is EQUIVALENT since xreview r3/r4 anchored both folds with ^\[sweep\]:
    # a non-sweep line cannot match either expression, so the guard is belt and braces. W7 and W11 cover the anchors themselves.
    ("W4-min-ago-not-folded", r"; s/^(\[sweep\] pane [^:]*: ctx N% → \/compact held \(tried )[0-9]+( min ago\))$/\1N\2/'", "'"),
    ("W11-min-ago-fold-on-any-sweep-line", r"s/^(\[sweep\] pane [^:]*: ctx N% → \/compact held \(tried )[0-9]+( min ago\))$/\1N\2/", r"s/\(tried [0-9]+ min ago\)$/(tried N min ago)/"),
    ("W5-percentage-not-folded", r"'s/^(\[sweep\] pane [^:]*: ctx )[0-9]+(% )/\1N\2/; ", "'"),
    ("W6-printed-line-is-the-key", '  h=$(printf \'%s\' "$key" | sha256sum | cut -c1-32)', '  h=$(printf \'%s\' "$1" | sha256sum | cut -c1-32)'),
    ("W7-percentage-fold-not-anchored", r"s/^(\[sweep\] pane [^:]*: ctx )[0-9]+(% )/\1N\2/", r"s/(ctx )[0-9]+(% )/\1N\2/"),
    ("W8-percentage-fold-any-percent", r"s/^(\[sweep\] pane [^:]*: ctx )[0-9]+(% )/\1N\2/", r"s/[0-9]+%/N%/"),
    ("W9-backlog-nudge-skip-removed (#629)", "  [[ $line =~ $BW_NUDGE ]] && continue\n", ""),
    ("W10-lane-note-footer-not-skipped (#629)", 'if [ -n "$frame" ] && [[ $line == "[plan-chat] ↩ plan-chat reply $frame \\""* ]]; then frame=; continue; fi', ":"),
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
