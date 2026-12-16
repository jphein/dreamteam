# test-open-work-fresh: the deferrals fixture takes the suite's clock (2026-12-15)

**Suite:** `tests/test-open-work-fresh.sh`.

**What broke:** the suite pins `NOW=1797400000`, but `mkroll` wrote `DEFERRALS-2026-12-10.md` with the wall clock's
mtime. The check "an older-named file modified later than the newest-by-name is flagged" touches the older-named copy to
`NOW+100` (2026-12-15 21:48:20 PST). Once the wall clock passed that, the newest-by-name file was the later one too,
nothing was flagged, and the suite went red on main for every PR (first seen in the #471 full gate on gpu0, 23:26).

**Fix:** `mkroll` stamps the file with `touch -d "@$NOW"`, so every mtime in the deferrals checks is relative to the
suite's clock.

**Evidence:** main, two runs on serialhub at 23:3x: 22 passed, 1 failed (this check). With the fix: 23 passed, 0 failed.
Mutant: the reader's "modified after the newest-by-name" note commented out → this check FAILS (22/1), so it still pins
the reader.

**Not a valid control (recorded so nobody repeats it):** moving `NOW` three years back to simulate a later wall clock
fails two other checks, because the fixtures' dated names (2026-12-10) are then in NOW's future; that tests the names,
not the clock.

**Not covered:** other suites that pin a clock but write files with the wall clock's mtime were not audited.
