# sen-watch restarts its plan-chat child (tests/test-sen-watch-plan-chat.sh)

Order: friction row 361 (2026-12-04 18:0x). The watch was re-armed at once, and the new plan-chat child found watch.lock still held by
the dying old watcher. It printed "another watch is already running" and exited, and JP's plan-chat lines went unwatched for 7
minutes. Sen 2026-12-16 04:18 ordered the lane's own friction rows, oldest first, one PR each. Lane: nebula-management.

**What changed.** `scripts/sen-watch.sh` runs plan-chat through `plan_chat_loop`:
- the child restarts whenever it ends while the watch lives;
- the delay starts at `PLAN_CHAT_BACKOFF_MIN` (5 s) and doubles up to `PLAN_CHAT_BACKOFF_MAX` (300 s);
- a run of `PLAN_CHAT_HEALTHY` (60 s) or more resets the delay and starts a new streak;
- a streak is said once (`[plan-chat] watch ended (exit N after Ds); restarting it in Xs ...`), then at most hourly, and within a streak
  plan-chat's lock-held line is dropped.

**The suite (new, 14 checks)** cuts `lineout` and `plan_chat_loop` out of the script and runs them unmodified. A stub plan-chat stands in
(`PLAN_CHAT`, its starts counted), with a stand-in parent (`PC_PARENT`, a sleep):
- takeover: two lock-held exits, then the third start hears JP; his line arrives, the lock-held line once, "watch ended" once, no
  listening line, and the loop ends once the parent is gone;
- backoff: the lock held throughout, MIN 1, MAX 4: 3 to 5 starts in 8.5 s (4 measured; a constant delay gives 9), "watch ended" once;
- a healthy run (HEALTHY 1, each run 2 s): each exit is said, with the delay back to 1 s;
- the parent already gone: no child starts;
- static: the watch starts `( plan_chat_loop ) &` and the old one-shot child line is gone.

**Mutants (`tests/perturb-sen-watch-plan-chat.sh`, by hand, all RED):**

| Mutant | What it breaks | Failing |
|---|---|---|
| P1 | the one-shot child is back | 1 |
| P2 | no restart | 5 |
| P3 | no backoff | 1 (9 starts) |
| P4 | every exit is said | 2 |
| P5 | the lock-held line repeats | 1 |
| P6 | the loop ignores its parent | 1 |
| P7 | a healthy run keeps the streak | 1 |

**A test-harness trap, found here:** a TERM sent to a `sleep &` right after the fork can be lost (the first draft's case 4 then waited
120 s in `wait`). The stand-in parents are now ended with SIGKILL and reaped, and the "parent gone" case uses a parent that has already
exited.

**Not covered:**
- **The plan half of the row:** plan-chat itself retrying its lock for 30 s lives in plan.realm.watch, not here.
- **The re-arm habit:** the lead stopping the old Monitor before arming the new one is a practice, with no mechanism here.
- **The live watch:** the suite runs the function, not a live sen-watch under a Monitor.
