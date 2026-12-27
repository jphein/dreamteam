#!/usr/bin/env python3
"""mutants-heavy-run-wait-cpu.py: the mutation table of the wait change in scripts/heavy-run.sh (a queued waiter BLOCKS on a slot lock instead of polling;
friction 5f7e122). list prints the names; apply IDX SRC DST writes the mutant (exit 3: its text is not in SRC, a mutant that tests nothing).
Equivalent by observation, therefore NOT in the table: the jitter (it spreads the looks of a queue; no assertion on it is stable on a clock) and
shared versus exclusive for the momentary lock (nothing observable: it is let go at once)."""
import sys

M = [
    ("W1-queued-look-polls-again", 'qwait "$n"; fi', "nap; fi"),
    ("W2-default-poll-two-seconds", "QPOLL=${HEAVY_RUN_QPOLL:-30}", "QPOLL=${HEAVY_RUN_QPOLL:-2}"),
    ("W3-block-not-clamped-to-the-deadline", '  [ "$us" -gt "$l" ] && us=$l\n  end_us=', "  :\n  end_us="),
    ("W4-no-guard-against-a-free-lock-spin", '[ "$((SECONDS - t0))" -ge 1 ] || sleep 1', ":"),
    ("W5-several-slots-no-five-second-slices", '[ "$SLOTS" -gt 1 ] && [ "$slice" -gt 5000000 ] && slice=5000000', ":"),
    ("W6-slot-rotation-never-advances", "j=$((j + 1))", "j=$j"),
]

if __name__ == "__main__":
    if sys.argv[1] == "list":
        print("\n".join(n for n, _, _ in M))
    else:
        i, src, dst = int(sys.argv[2]), sys.argv[3], sys.argv[4]
        n, a, b = M[i]
        s = open(src).read()
        if a not in s:
            sys.exit(3)
        open(dst, "w").write(s.replace(a, b, 1))
