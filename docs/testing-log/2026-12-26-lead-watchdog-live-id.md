# tests/test-lead-watchdog.sh: the live-lead ids are per run (2026-12-26)

**Order:** PR #731 (opened 12-26 PST), a test-only fix that unblocks #727. Finished by drain-gpu1 (Sen 12-27 17:15, finish register, oldest first; Sen 12-29 01:38: red + mutants + own suites, then the train gate).

**Change (tests only; scripts untouched):** the live-lead id `LIVE` (and `INNER`, one bit apart) was a fixed string. The watchdog won't treat a lead as gone while any process on the host carries its id, so a second copy of the suite running at once made the childless-shell case see the lead "alive outside the pane", and the lead wasn't relaunched. `LIVE` now comes from the run, as `SID` (S8) already did. The assertions that named `aaaaaaaa` now read `${LIVE:0:8}`. The childless-shell case runs while a process holds the id another run would use, with a control that the holder really carries it.

**Part 1 of the PR is dropped in the merge.** Its stub-file wait (`claude.done`, `stub_done`, `$T/stub.gap`) landed on main another way first, in #733 (23e8a7b3, Flow dbac72ef: the stub writes `claude.starts` last and `started` waits on it). The merge takes main's test and applies only part 2 (a4879ca9..f347f40c) on top of it.

**Checks (gpu1, main merged in):**
- At the head: 234 ok, 0 failed.
- With the fixed id put back, the red is 233/1: "FAIL shell pane not relaunched: … the lead's id aaaaaaaa is in the command line of … (bash), outside lwtest".

**Not covered:** two copies of the suite run at once for real (the holder stands in for the second run); the full gpu1 suite (withdrawn per Sen 01:38; this rides the cb12/cb13 train gate).
