#!/usr/bin/env python3
"""mutants-heavy-run-wait-cpu.py: the mutation table of the wait change in scripts/heavy-run.sh (a queued waiter BLOCKS on a slot lock instead of polling;
friction 5f7e122). list prints the names; apply IDX SRC DST writes the mutant (exit 3: its text is not in SRC, a mutant that tests nothing).
Equivalent by observation, therefore NOT in the table: the jitter (it spreads the looks of a queue; no assertion on it is stable on a clock),
shared versus exclusive for the momentary lock (nothing observable: it is let go at once), the read-write open of the lock (it only matters on an NFS
lock, not reproduced), and every slot being unopenable at once (slot 1 is the lock heavy-run itself opened at start: unreachable)."""
import sys

M = [
    ("W1-queued-look-polls-again", 'qwait "$n"; fi', "nap; fi"),
    ("W2-default-poll-two-seconds", "QPOLL=${HEAVY_RUN_QPOLL:-30}", "QPOLL=${HEAVY_RUN_QPOLL:-2}"),
    ("W3-block-not-clamped-to-the-deadline", '  [ "$us" -gt "$l" ] && us=$l\n  end_us=', "  :\n  end_us="),
    ("W4-no-guard-against-a-free-lock-spin", '[ "$((SECONDS - t0))" -ge 1 ] || sleep 1', ":"),
    ("W5-several-slots-no-five-second-slices", '[ "$SLOTS" -gt 1 ] && [ "$slice" -gt 5000000 ] && slice=5000000', ":"),
    ("W6-slot-rotation-never-advances", "j=$((j + 1))", "j=$j"),
    ("W7-memory-retry-nap-not-marked", '[ "$marked" = 1 ] || { mark 1; marked=1; }   # (Oracle r1 of 761, F1)', ':   # (Oracle r1 of 761, F1)'),
    ("W8-flock-error-read-as-a-timeout", '[ "$rc" = 1 ] || { nap; return 0; }', ":"),
    ("W9-dead-slot-naps-the-whole-wait", 'dead=$((dead + 1)); [ "$dead" -ge "$SLOTS" ] && { nap; return 0; }', "nap; return 0"),
    ("W10-timed-out-slice-leaks-its-fd", '    exec {fd}>&-\n    [ "$rc" = 1 ] ||', '    [ "$rc" = 1 ] ||'),
    ("W11-dead-count-never-resets", "dead=0   # only CONSECUTIVE", ":   # only CONSECUTIVE"),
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
