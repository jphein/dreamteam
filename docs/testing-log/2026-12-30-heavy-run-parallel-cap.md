# heavy-run.sh: at most two mutants side by side on a lane host (2026-12-30)

**Suite:** `tests/test-heavy-run-parallel.sh`. Mutants: `tests/perturb-heavy-run-parallel.sh`.

**Why:** a lane host stood at load 25-30 on 8 cores, over its admission limit of 12, so its only small slot was held by a job that could not start. In a 20 s sample the largest user was one unit running four mutants at once.

**Change:** on a lane host, in every class, the job sees `HEAVY_RUN_PARALLEL=2`, and `JOBS`, `MUTANT_JOBS` and `PERTURB_JOBS` are brought down to it. Those are the names the mutant runners read already. A caller can set 1, never more than 2. On other hosts the environment is left as it was.

**Not covered:** heavy-run.sh cannot count the mutants inside a job. A job that sets its own number, or takes it as an argument, is not held; such a runner has to read `HEAVY_RUN_PARALLEL` itself.

**Also here:**
- The lead's next mark reaches a run that holds the slot over the admission cap and has not started its job: that run lets the slot go to the marked ticket, says so, and goes back to its place (friction row 2026-12-30 20:11). `test-heavy-run-admit.sh` section 20.
- The lane lock has a test that does not depend on timing (`test-heavy-run-lane-cap.sh` 19). A claim that skips the lock used to pass when the waiters happened not to meet.
- `--queue --json`: the header names `lane_cap`, and a ticket set aside for the next mark is tested to read as neither memory nor lane cap.
