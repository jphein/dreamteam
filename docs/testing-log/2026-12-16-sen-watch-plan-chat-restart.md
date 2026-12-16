# sen-watch restarts its plan-chat child (tests/test-sen-watch-plan-chat.sh)

Order: friction row 361 (2026-12-04 18:0x). The watch was re-armed at once, and the new plan-chat child found watch.lock still held by
the dying old watcher. It printed "another watch is already running" and exited, and JP's plan-chat lines went unwatched for 7
minutes. Sen 2026-12-16 04:18 ordered the lane's own friction rows, oldest first, one PR each. Lane: nebula-management. PR #473.

**What changed.** `scripts/sen-watch.sh` runs plan-chat through `plan_chat_loop`.
- **Restart:** the child restarts whenever it ends while the watch lives. The delay starts at `PLAN_CHAT_BACKOFF_MIN` (5 s) and doubles
  up to `PLAN_CHAT_BACKOFF_MAX` (300 s). A run of `PLAN_CHAT_HEALTHY` (60 s) or more resets the delay and starts a new streak.
- **Lines:** a streak is said once (`[plan-chat] watch ended (exit N after Ds); restarting it in Xs ...`), then at most hourly. Within a
  streak, plan-chat's lock-held line is dropped.
- **Lifetime (review round 1):** the child runs in the background and is looked at every second. When the watch is gone, the child gets
  TERM, then KILL after 5 s. A TERM to the loop ends its child too, and the backoff checks the watch every second.
- **Timings:** each must be a whole number in range, else its default.
- **No line lost in the gap:** plan-chat keeps its cursor in `watch.json`, and the next start replays from it (plan-chat's own
  `watch()`, read 2026-12-16).

**The suite (new; 19 checks at round 1, 29 now)** cuts `lineout`, the `pc_*` helpers, `plan_chat_loop` and `pc_stop` out of the script and runs them
unmodified. A stub plan-chat stands in (`PLAN_CHAT`; every start counted, its pid written), with a stand-in parent (`PC_PARENT`, a
sleep).
- **Takeover:** two lock-held exits, then the third start hears JP. His line arrives, the lock-held line once, "watch ended" once, no
  listening line. Then only the parent is killed: the loop ends and the running child is ended with it.
- **TERM:** a TERM to the loop ends its running child.
- **TERM ignored:** a child that ignores TERM is killed, and the loop ends.
- **Backoff:** the lock held throughout, MIN 1, MAX 4: 3 to 5 starts in 8.5 s (4 measured). With no backoff, 9; and when the first
  draft's suite ran with empty timings, 555. "watch ended" is said once, and the loop ends within seconds of the parent going during a
  backoff.
- **Exit status and reset:** exit 3 is reported as exit 3. After two quick exits, a run that lasted HEALTHY resets the delay to 1 s and
  is said.
- **Bad timings:** MIN 0, MAX abc and HEALTHY -1 take 5 s and 300 s (1 start in 3 s).
- **No parent:** with the parent already gone, no child starts.
- **Static:** the watch starts `( plan_chat_loop ) &`, and the old one-shot child line is gone.

**Mutants (`tests/perturb-sen-watch-plan-chat.sh`, by hand):**

| Mutant | What it breaks |
|---|---|
| P1 | the one-shot child is back |
| P2 | no restart |
| P3 | no backoff |
| P4 | every exit is said |
| P5 | the lock-held line repeats |
| P6 | the loop ignores its parent |
| P7 | a healthy run keeps the streak |
| P8 | a running child is not supervised |
| P9 | a TERM to the loop leaves its child |
| P10 | no KILL after TERM |
| P11 | the backoff ignores the parent |
| P12 | the timings are not checked |
| P13 | the exit status is not the child's |

Mutants P1 to P21 (P19 retired at round 5) are applied and red at the round-5 head; the counts are in the PR.

**Review round 2 (HOLD), fixed in the third commit.**
- **Inherited writer:** a descendant that inherited the output pipe could hang the drain and outlive the watch. Each run (plan-chat, the
  filter and the line writer) is now one process group in its own session (`setsid`, as for the CHECK-fail follower), supervised and
  stopped as a group.
- **Leading zero:** a leading zero passed the check, and bash arithmetic reads it as octal; it is now refused.
- **Zombie parent:** a parent that was killed but not yet reaped counted as alive. The parent is now checked like the child (`ps` stat,
  not `kill -0`).
- **TERM race:** a TERM between starting a run and recording it left the child running. The trap now only sets a flag, and the loop acts
  on it within a second.

Five new checks, 24 in all:
- **Inherited writer:** a descendant holding the pipe is ended with the run.
- **Zombie parent:** a never-reaped killed parent counts as gone; a control first confirms it is a zombie.
- **TERM during start-up:** a TERM at 7 moments from 0.02 to 0.5 s leaves no child and no loop.
- **Leading zero:** 010 and 08 take the defaults.

Mutants added:

| Mutant | What it breaks |
|---|---|
| P14 | a leading zero accepted |
| P15 | a zombie parent counted as alive |
| P16 | the stop reaching the run's pid, not its group |

No mutant is claimed for the TERM race: that check is probabilistic.

**Review round 3 (HOLD), fixed in the fifth commit.**
- **Before setsid:** until the run's `setsid` has executed, no group with the run's number exists. The loop then fell into a blocking
  `wait`, saw neither the watch go nor its TERM, and cleared `cpid` with the run still alive. A run is now alive while its pid OR its
  group is (`pc_run_alive`), for the supervision and for the stop, so the loop's `wait` only reaps a run that has ended or been stopped.
- **The "watch ended" line:** it was written synchronously, so a full output pipe that nobody read could hold the loop past the watch.
  It is now bounded (`timeout -k 1 5`): given up after 5 s.

Three new checks, 27 in all:
- **Before setsid (parent gone; TERM to the loop):** a `setsid` shim on PATH waits 10 s with TERM ignored before it runs the real one. The run
  is stopped by its pid, the loop ends, and plan-chat never starts.
- **Full pipe:** the loop writes into a FIFO filled up front and never read; the parent goes, and the loop still ends.

Mutants added:

| Mutant | What it breaks |
|---|---|
| P17 | the run supervised by its group only |
| P18 | the "watch ended" line not bounded |
| P19 | the stop waiting on the group only |

**Review round 4 (HOLD), fixed in the sixth commit.**
- **HUP:** a HUP to the watch's process group reached the loop, which trapped only TERM. The loop died and left the run alive in its own
  session. HUP now sets the same stop flag as TERM.
- **Out of scope:** INT cannot reach the loop (an asynchronous job of a non-interactive shell ignores it), and a KILL to the loop
  cannot be handled at all.

One new check, 28 in all: a HUP to the loop ends its run and the loop. Mutant P20 (HUP not trapped) is red.

**Review round 5 (HOLD), fixed in the round-5 commit.**
- **A probe killed by a group-wide signal:** a HUP or TERM to the watch's whole process group can kill the loop's own `ps` probe,
  which then reads as "the run is gone". In the review's case, plan-chat had exited and left a descendant (output sent elsewhere)
  keeping its group alive. The loop let go of the run without stopping it, and the descendant lived on.
- **The fix:** a stopping loop now always stops its run before it lets go of it, and the stop always ends with KILL to the group.

One new check, 29 in all: a `ps` shim on the loop's PATH marks each probe and pauses 3 s. The HUP goes to the loop's group during
that pause, and the surviving descendant must be stopped and the loop must end.

Mutants:
- P21 (no stop after the supervision loop) is red. Applied to this commit's code, it reproduces the reported bug.
- P19 (the stop waiting on the group only) is retired: the KILL that ends every stop is unconditional now, and P10 pins it.

**A test-harness trap, found here:** a TERM sent to a `sleep &` right after the fork can be lost (the first draft's last case then
waited 120 s in `wait`). The stand-in parents are ended with SIGKILL and reaped, and the "parent gone" case uses a parent that has
already exited.

**Review round 6 (HOLD), fixed in the round-6 commit.**
- **A reused pid:** the KILL to the run's pid was unconditional. After bash has reaped the run, Linux can hand that pid to an
  unrelated process (pids are allocated cyclically), and the KILL would reach it.
- **Group before pid:** the KILL went to the group first, then the pid, which left a window before `setsid` where the pid was
  signalled after the group's.
- **The fix:**
  - The pid is signalled only while bash's own job table lists it as running (`pc_job_running`, from `jobs -rp`, a builtin,
    written to a private file because command substitution would fork). A reaped run is not listed, so a reused pid is never
    signalled.
  - The pid comes before the group, for TERM and for KILL.
  - The group signals are unchanged (a group id still in use is not reused).
  - When the job table cannot be written, the run counts as running (fail closed), so a run with no group yet is still stopped.
  - The duplicate stop inside the supervision loop is gone: the loop breaks, and the one stop after it runs.

Four new checks, 33 in all:
- a pid that is not one of the loop's jobs gets no signal;
- the order is pid then group, for TERM and for KILL;
- a run that ignores TERM is gone after the stop;
- with an unreadable job table, a run with no group is still stopped.

Mutants P22-P25 are red (each tried alone):
- P22 and P23: KILL or TERM to a pid that is not a job;
- P24: the group before the pid;
- P25: an unreadable table reads as not running.

P8 and P10 were re-pointed to the new lines, and both are red.

**A mutant that survived once:** in the full mutant run (other suites running on the host at the same time), P17 (the run
supervised by its group only) survived once. It was red alone, and red three times out of three with a parallel suite running.
The cause was not found; the gate run is the full suite alone.

**The suite at the round-6 head (serialhub, 2026-12-16 10:12-10:44):**
- 15 runs; 3 failed one check each.
- The first two failures' output was not kept.
- The third, kept (10:42, load 8.7), was check 5 again: "exit 3 after 2s" where the pattern allowed 0 or 1 s.
- **Fixed in this commit:**
  - the exit-status check accepts any whole number of seconds (the duration is not what it pins);
  - the healthy-run check accepts 2 s or more (HEALTHY is 2, so its lower bound still matters).
- P7 and P13 are still red against the widened checks.

**Not covered:**
- **The plan half of the row:** plan-chat itself retrying its lock for 30 s lives in plan.realm.watch, not here.
- **The re-arm habit:** the lead stopping the old Monitor before arming the new one is a practice, with no mechanism here.
- **The live watch:** the suite runs the functions, not a live sen-watch under a Monitor, and the replay-from-cursor contract is read
  from plan-chat's source, not tested here.
- **Timing under load:** check 5 expects a quick exit to read "after 0s" or "after 1s". One run on serialhub at 08:37 on 2026-12-16
  (15-min load 7.3, right after the full mutant run) read "after 2s" and failed; two reruns at 08:40 were 29/29. That check is older
  than round 5 and had no margin for a loaded host. Its duration bound was dropped at round 6 (see above). The other timed checks
  (backoff counts, "within 2 s") still have fixed margins.
