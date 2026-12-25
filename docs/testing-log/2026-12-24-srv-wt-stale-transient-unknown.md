# srv-wt-stale: a transient unknown process is not a fail (Flow row e00d5dbf)

Suite: `tests/test-srv-wt-stale.sh` (section 4, 420 checks in all; 407 on the earlier lib plus the new section), mutants in
`tests/perturb-srv-wt-stale.sh`.

Why: the first live run of the installed unit failed "1 by the process table: a process of this user could not be
inspected", and three probes of the table minutes later found none. A process of this user (sudo, ssh, a hook) refused a
read of its cwd, then exited or exec'd before the follow-up `lstat` in `refused_by_design`, which read the vanished view as
"not by design", so it counted as unknown.

What it pins:
- a view whose cwd read is refused and whose cwd entry then vanishes (ENOENT, ESRCH) is gone, skipped (control: refused
  and still there is unknown);
- an unknown is read once more after `DREAMTEAM_SRVWT_RETRY_SECS` (0 in the driver); clean the second time, not counted;
  a hit on the second read is a hit; unknown on both reads with the process still there counts (unknown is never ok);
  unknown, then the process gone at the second look, is not counted;
- the fail line names up to 3 unknowns as `pid comm step errno` (`; unknown: 9 ? task EACCES` through the real
  kernel's refusal in the shell cases); a comm is cut to a safe alphabet; one process is named once across passes;
- a dir held by a live readable process is dropped from the list and is no fail (item 5: already true; pinned).
The race cases need a read that fails once and then does not, so a python driver embedded in the suite patches the lib's
`os.readlink` and `os.lstat`; the real-kernel refusals stay the shell cases above it.

Red first: on the lib of 96377043 the suite gives 407 passed, 13 failed (the 12 new races/names and the driver's exit
status); on the new lib 420 passed, 0 failed.

Mutants (8, `tests/perturb-srv-wt-stale.sh`, labels "a vanished view is unknown", "an unknown is not read again", "a
process gone at the re-read counts", "the re-read hit is dropped", "unknowns are never named", "more than three are named",
"one process is named twice", "a comm is printed raw"); results in the PR body.

Memory: the unit gets `MemoryHigh=1G`, `MemoryMax=3G`. Measured: `du -skx` over 600k hard-linked files peaks at 10 MB; the
2.4 G peak is inferred to be page cache and slab charged to the unit's cgroup (reclaimable), not measured on the lead host.
Not covered: a unit-level test of the limits (only `systemd-analyze verify`), and the real race itself (only simulated).
