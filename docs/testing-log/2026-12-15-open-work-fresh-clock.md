# test-open-work-fresh: no fixture or reader clock comes from the wall clock (2026-12-15)

**Suite:** `tests/test-open-work-fresh.sh`.

**What broke:** the suite pins `NOW=1797400000`, but `mkroll` wrote `DEFERRALS-2026-12-10.md` with the wall clock's
mtime. The check "an older-named file modified later than the newest-by-name is flagged" touches the older-named copy to
`NOW+100` (2026-12-15 21:48:20 PST). Once the wall clock passed that, the newest-by-name file was the later one too,
nothing was flagged, and the suite went red on main for every PR (first seen in the #471 full gate on gpu0, 23:26).

**A second one, due 2026-12-16 21:46:** `rd` runs the reader at `OPEN_WORK_NOW="${RUN_NOW:-$NOW}"`, and `RUN_NOW` (the
seed's commit time, i.e. the wall clock) was still set after the ledger block. So the deferrals and plan checks measured
age against the wall clock: "last modified 30 d ago" reads 30 d only while the wall clock is within a day of NOW.

**Fix:** every fixture mtime is pinned to NOW (the deferrals list, the conflict copy, the triage files, the plan file,
its uncommitted row at NOW+60 and its later commits at NOW+60·i); `RUN_NOW` is unset once the ledger block ends. NOW
takes `OPEN_WORK_FRESH_TEST_NOW` when set, only so the next point can be shown.

**Evidence (serialhub, 2026-12-15 23:4x):** NOW at the pinned value (wall clock ~1 h after), at wall+2 d (wall clock
before NOW) and at wall-4 d (wall clock well after): the fix 23/0 at all three; main 22/1, 22/1 and 21/2. Mutant: the
reader's "modified after the newest-by-name" note commented out → that check FAILS (22/1).

**Not a valid control (recorded so nobody repeats it):** moving NOW three years back fails two other checks, because
the fixtures' dated names (2026-12-10) are then in NOW's future; that tests the names, not the clock.

**Not covered:** other suites that pin a clock and write files with the wall clock's mtime were not audited.
