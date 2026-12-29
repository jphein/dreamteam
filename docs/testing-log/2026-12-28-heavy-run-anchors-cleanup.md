# heavy-run suites: every mutant still applies, and cleanup runs only in the suite's own shell

**Suites:** `tests/test-heavy-run-anchors.sh` and `tests/test-heavy-run-cleanup.sh` (new); `tests/test-heavy-run-summary.sh`
and `tests/test-flow-callout.sh` 6f2 (changed); the EXIT trap of every other heavy-run suite.

**What they pin:**
- anchors: each mutant of every `tests/perturb-heavy-run*.sh` has its old text in the script exactly once and changes it. It
  replays the runners' own `mutant` calls with a stub; no mutant is run.
- cleanup: each heavy-run suite's EXIT trap, taken from its file, leaves the suite's directory alone in a child and removes it
  in the suite's own shell. A suite must keep that directory in `T` or `W`; any other name is a FAIL, not a skip.
- summary: a shard's suite names are cleaned of control bytes.
- flow-callout 6f2: the budget clock starts before the tmux fallback, now with a deliberate 1 s slow start.

**Red first:** anchors was red on 11 mutants that applied nowhere; all 11 were repointed and each was then run and turned its
suite red. The mutant "shard names raw" was not red before the summary case. With the slow start, 6f2's old numbers fail with
calls=0; the late-clock mutant is still red. Cleanup is red when a suite's trap loses its `$BASHPID` test.

**Not covered:** the other mutants were checked for applying, not run. The race itself (a child killed between its fork and its
exec) is a few microseconds wide and is not reproduced.

**PR and order:** dreamteam#833; friction rows 2026-12-26 06:03 and 2026-12-27 12:58, 15:05 and 16:45.
