# The line-atomic race control reads the load first (PR #727)

**Why:** tests/test-sen-watch-lineatomic.sh proves its race is real with a control: the old `sed -u` writer must lose lines in the same race. Under a full tests/run.sh on a busy host, the two writers sometimes ran one after the other, so the old writer lost nothing (whole=6000 bad=0). The control then called the test blind and failed it, though alone it was green every time.

**Change:** the control reads the 1-minute load and the CPU count before its race.
- At 0.5 or more per CPU, a lossless old writer is "not measured (load N)", a NOTE and not a failure.
- Below that, it is still a FAIL, naming the load: a blind instrument at rest is a real red.
- An unreadable load counts as at rest, so there is never a free pass.
- The checks on lineout itself fail on any lost line at any load.
- New seams: LINEATOMIC_W, LINEATOMIC_LOADAVG, LINEATOMIC_NPROC, LINEATOMIC_ONLY=race.
- tests/test-sen-watch-lineatomic-control.sh drives the test with a lossless `sed` stub and stubbed loads.

**Checks (gpu1, 12-29, drain-gpu1, main merged at 0f1a3c5d):**
- Control suite 6/0. Line-atomic suite 47/0; its real control passed at load 11.53 on 8 CPUs (whole=5974 bad=26).
- Red: the control suite against main's line-atomic test, 2 passed, 4 failed (no "not measured", rc 1 on a busy host, the load not named, the lossy-writer seam absent).
- Mutants, each red: always busy; never busy; threshold 5.0; the load not named in the red; the LINEATOMIC_W seam ignored.
- Two survivors, both equivalent. A busy host whose old writer does lose lines printing a NOTE instead of a PASS changes no exit code. Ignoring LINEATOMIC_ONLY only runs more checks.

**Not covered:** the real race at an exact 0.5-per-CPU load (the threshold is checked only at 0.10 and 7.50 on 8 CPUs, plus the 5.0 mutant).
