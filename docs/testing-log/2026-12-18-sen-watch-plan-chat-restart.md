# tests/test-sen-watch-plan-chat.sh (new): sen-watch.sh restarts its plan-chat child

Source: TOOLING-FRICTION row 361 (2026-12-04 18:01). The watch was re-armed at once. The new plan-chat child found `watch.lock`
still held by the dying old watcher, said "another watch is already running" and exited, so JP's plan-chat lines went
unwatched for 7 minutes.

This PR supersedes #473 (Sen 12-18 13:5x). Eight xreview rounds on #473 all found problems in its own lifetime code: a
holder process (`pc_hold`) and the loop's stop. Meanwhile main gained `lib/die-with-parent.py` (#484), which already does
that job: PDEATHSIG, including on SIGKILL of the watch; a subreaper; its own session; and a TERM-then-KILL sweep that waits
until no descendant is left. So this PR keeps only the restart loop and runs it whole under that wrapper. The holder and
the stop are gone, and the loop sends no signal and sets no trap.

**What it pins (25 checks; the real functions and the launch line, cut from the script, run under the real wrapper against
a stub plan-chat and a stand-in watch that starts the line and then execs sleep):**
- Static:
  - the script parses;
  - the launch line is exactly `DIE_WITH_PARENT_PPID=$$ python3 -I "$DWP" -- bash -c plan_chat_loop &`;
  - the old one-shot plan-chat line is gone;
  - the loop has no `kill`, `trap` or `setsid`;
  - `pc_int` keeps 7 and gives the default for `0 010 08 abc -1 3601 1234567` and an empty value.
- Takeover: two lock-held exits, then the third start gets the lock and JP's line arrives. The lock-held line is said once,
  "watch ended" is said once, and the listening line is dropped.
- Lifetime, against the wrapper:
  - The watch is KILLed while a run is live: the run, the loop and the wrapper are gone within 4 s.
  - xreview #473 r8 finding 3, kept as a check: TERM to the wrapper, a second TERM 0.2 s later, and a run that ignores
    TERM. The wrapper exits only after the run is gone.
  - TERM to the loop itself: the loop, its run and the wrapper all end.
  - xreview #473 r8 finding 4, kept as a check: the run's leader exits at once and leaves two heirs that both ignore TERM.
    One is in a session of its own with its output on /dev/null; the other holds the output pipe. Controls confirm both
    are alive and that the first leads its own session. When the watch is KILLed, the wrapper exits only after both
    heirs are gone.
- Backoff: with MIN 1 and MAX 8 and the lock always held, there are 3 to 5 starts in 8.5 s (4 measured), and the streak
  is said once, naming the delay and the ceiling.
- Exit status and reset: an exit of 3 is reported as 3. A run of 2 s with HEALTHY 2 resets the streak and the delay to 1 s.
- Bad timings: MIN 0 does not spin (1 start in 3 s), and a bad MIN or MAX takes 5 s and 300 s. 010 and 08 take the
  defaults too.

**Mutants** (`tests/perturb-sen-watch-plan-chat.sh`, by hand): 12 of 12 are red, all applied. P1 brings back the one-shot
child; P2 stops the restart; P3 removes the backoff; P4 says every exit; P5 repeats the lock-held line; P6 runs the loop
outside the wrapper; P7 makes a healthy run keep the streak; P8 skips the timing pattern check; P9 reports `$?` instead of
the child's status; P10 skips the range check; P11 has the loop trap TERM and signal its group; P12 stops dropping the
listening line.

**Also run at this head:** test-watch-orphans 31, test-sen-watch-check-fail 128, -lanes 33, -lineatomic 47, -seen-mark 8,
-sweep-stderr 36, all passing. No process from these runs was left behind (checked with `ps` after the suite and the mutants).

**Not pinned:** a descendant in uninterruptible sleep. After KILL, the wrapper gives up at grace + 3 s, says "descendants
still present", and exits. That bound is the wrapper's own documented limit, and a test cannot make D-state on demand.
SIGKILL of the wrapper itself leaves only CMD's own PDEATHSIG, which is also a documented limit of the wrapper.

## Round 2 (xreview #499 r1 fixes)

- **r1 #1, the loop waited on the whole pipeline.** A descendant of the run that kept the output pipe open kept the
  filter alive, and with it the loop: no restart, and the run's measured length grew to the heir's. The run now writes
  into a process substitution and the loop waits for the run's own pid only (`wait "$!"; rc=$?`). New case 4b: the
  first run's leader exits and leaves a heir holding the output while the watch lives; the restart happens, the next
  run's line arrives, the run is measured as 0-1 s, the first run's line is not lost, and (control) the heir is alive
  through it; when the watch is KILLed the heir and the wrapper are gone within 4 s. Red first: the new suite against
  the round-1 script fails exactly the two 4b checks (32 passed, 2 failed).
- **r1 #2, `gone_within` had no delay.** It is now a millisecond deadline polled every 0.1 s, with a self-check (a live
  pid is waited for the whole 1 s) and a control (a pid that ends in 0.5 s is seen gone within 3 s).
- **r1 #3, the harness supplied the exports.** The `export -f` lines are now read from the script (every one above the
  launch line, verbatim) and are the only exports the stand-in watch runs. New case 4c: `PLAN_CHAT` unset, the stub at
  `HOME/.local/bin/plan-chat`, and the loop starts it.
- **r1 #6, any nonzero status counted as RED.** The runner now says RED only for the suite's own exit 1 with at least
  one `FAIL` line; a timeout, another status or no `FAIL` line is BROKEN and fails the run. An unmutated baseline copy
  must pass first. Python runs with `-B` and `PYTHONDONTWRITEBYTECODE=1`. P2 and P9 are repointed to the new wait line;
  new mutants: P13 the loop waits for the whole pipe again, P14 `plan_chat_loop` is not exported, P15 the default path
  is wrong.

Suite at this head: 34 passed, 0 failed.
