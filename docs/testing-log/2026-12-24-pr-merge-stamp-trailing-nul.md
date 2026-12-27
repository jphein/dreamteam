# pr-merge stamp gate: a NUL after the sha (2026-12-24)

**Order:** Flow 43951817, from the dt#637 xreview round 4 (low finding 5): the stamp reader's NUL handling was pinned only for a
NUL inside the sha. A reader that turned a trailing NUL into whitespace would take `sen-stamp: <sha>` followed by a NUL as the
stamp line.

**Suite:** `tests/test-pr-merge-stamp.sh`, three new `refused` cases after "a NUL inside the sha":
- a NUL after the sha, then a newline;
- a NUL after the sha as the last byte;
- a NUL then spaces and a CR after the sha.

They pass on main (the reader already keeps a NUL as a non-hex character), so they are pins, not a fix.

**Perturbation** (a copy of the tree per mutant, run through heavy-run on a small slot):
- control (no change): rc 0, 0 failures;
- the reader maps NUL to a space: rc 6, 6 failures (all three new cases, in both the live and the dry path);
- the reader drops NUL (the bash `$(...)` behaviour): rc 8, 8 failures (the older inside-the-sha case and the new ones).

Both mutants fail the new cases, so the cases can see the bug they pin.
