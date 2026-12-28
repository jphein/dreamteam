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

## Round 3 (xreview #499 r2 fixes)

- **r2 #1, a filter per restart.** Each run had its own process substitution (grep and lineout), so every heir that
  kept the output kept one more filter alive. The loop now has ONE output path for its life: every run writes into the
  loop's own stdout, a pipe read by one filter and one lineout started with the loop. New case 4d: every run leaves a
  heir holding the output, at a 1 s backoff; the processes in the wrapper's subtree (heirs, sleeps and runs left out;
  the least of three samples) are counted after 3 starts and after 8. Red first against ef8e148: 13 after 3, 33 after
  8. At the fix: 5 and 5. Control: every run's heir is alive.
- **r2 #2, "watch ended" could overtake the run's line.** The loop's lines now go into the same pipe after the run has
  ended, so a line the run wrote first comes out first, and nothing waits for a heir's EOF. The loop's own lines carry
  a per-loop random token that the filter strips (`mode 0|1` sets whether the lock-held line is dropped; `say` is a
  line to print). New case 4e: shims on PATH make the run's path slow (grep 3 s, a lineout python 1 s) and the watch's
  output goes to a consumer that keeps its first line and ends. Red first against ef8e148: the consumer got "watch
  ended". At the fix: the run's line. Control: a shim delayed the run's lines.
- **Not pinned before: a signal exit.** New case 6b: a run that ends by TERM is said as exit 143. Green at ef8e148 (the
  behaviour was already right); mutant P18 (`rc=$(( $? & 127 ))`) applied by hand on a scratch copy fails exactly
  this check (43 passed, 1 failed).
- **New with the shared pipe: an unterminated last line.** New case 6c: a run that prints a line without a newline and
  exits; that line comes out on its own, the "watch ended" line after it is whole, nothing else (no token) reaches the
  watch. Green at ef8e148 too (each run then had its own lineout).
- **r2 #3, the runner skipped its baseline with ONLY.** The baseline now runs for every invocation, and a failed
  baseline stops the runner (exit 1) before any mutant.
- Mutants repointed to the new code: P5 (the mode line), P12 (the listening pattern), P13 (the run piped through
  `cat`, which waits for the heir's EOF). New: P16 every run gets an output process of its own, P17 the "watch ended"
  line bypasses the run's output path, P18 a signal exit said as the bare signal number, P19 an unterminated last line
  is dropped. Every mutant's pattern was checked to occur in the script; only P18 was run (by hand).

Suite at this head: 44 passed, 0 failed (ef8e148 with the new suite: 42 passed, 2 failed).

## Round 4 (2026-12-27, drain-gpu1: main merged, Oracle at 97109ce6)

**Oracle: MERGE-WITH-ROWS** at 97109ce6 (comment on #499). Row 2, fixed here: the hourly repeat of "watch ended" was a
literal 3600 with no seam and no mutant, so deleting it left every check green. It is now `PLAN_CHAT_REPEAT` (whole
seconds 1..86400, else 3600, through `pc_int`).

**New checks (5b):** exits at once, 1 s apart, repeat 2: the streak is said 2 or more times in 5.5 s, never every exit.
A repeat of 0 takes the default: one line over 3 or more exits.

**Red first:** the suite with the old sen-watch.sh: 45 passed, 1 failed (the repeat check). With the fix: 46/0.
Mutants P20 (the repeat time not read) and P21 (PLAN_CHAT_REPEAT not checked) added; P4 repointed at the new line; ALL MUTANTS RED (P1-P21, 21 of 21).

**Open rows, not fixed here:**
- Oracle row 1: under `watch-once.sh`, each `[plan-chat]` line ends the watch. The loop's first "watch ended" line
  therefore wakes the lead, and the re-arm is the real restart. The backoff and the once-per-streak line work only for a
  direct run. Whether watch-once should take that line as a note is the lead's call.
- Oracle row 3: after a first exit for another reason, the lock-held line is dropped for the whole streak. A lock held
  for good then shows only as the hourly "watch ended", without its cause.
