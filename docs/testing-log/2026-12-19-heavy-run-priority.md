# tests/test-heavy-run.sh section 18 (17 before the rebase onto main's --detach, #533): heavy-run.sh --priority WHY

Source: the lead's order of 2026-12-18 (TOOLING-FRICTION 014bfcb), pulled forward on 2026-12-19 when a lane's long
rerun held one lane host's lock while three gates waited behind it. A gate that merges a fixed head for a review round
outranks a rerun, and before this there was no way to say so: the queue is first come, first served.

**What it pins (11 new checks; 103 in the file):**
- Order: with a holder, then a normal waiter, then a `--priority` waiter, the priority run goes second and the normal
  one third. The priority run never preempts the holder.
- The holder line carries `priority=<why>`, and `LOCK.priority.log` gets exactly one line with who, host, why and the
  command.
- A lane's priority without the lead's quoted word (`lead HH:MM: "<the words>"`) is 22: not run, not logged, no
  ticket left. With it, the run goes and is logged.
- One slot: while a live priority run waits, a second `--priority` is 75 at once, names the first (who and why), and
  its command does not run.
- Usage: an empty reason, a missing reason and a reason with a control character are each 22.
- The lead names come from `HEAVY_RUN_LEADS`, else `config.json` `.flow.leads`; a positive control shows an unlisted
  name refused when the list comes from the config.
- A priority ticket's name fits the old ticket pattern (20 digits, pid, start time) and sorts before a normal ticket,
  so an older copy of the script waiting in the queue also yields to it.
- `--host` passes the priority to the chosen host: the remote holder line carries it.

**Red first:** the section against the unchanged script: 94 passed, 9 failed (17e passes on the old script too, as a
usage error, so it is a pin, not a red).

**Green:** 103 passed, 0 failed.

**Mutants (tests/perturb-heavy-run.sh, ONLY='^priority', by hand):** 8 new mutants, one per rule: the ticket named as a
normal one, the one-slot refusal dropped, the lead check dropped, the lead list not read, the log line not written, the
holder line without the reason, the reason not sent to a remote host, the reason not checked. Results: see the PR.

# tests/test-heavy-run.sh section 19: heavy-run.sh --bulk (and --normal)

Source: the lead, 12:5x on 2026-12-19. Gates waited behind mutation jobs on every lane host: one waited 90 minutes,
and another host was 10 deep. Gates for the next review rounds and deploy must not queue behind mutants.

**What it pins (24 new checks; 127 in the file):**
- Order:
  - a normal run queued after two bulk runs goes first, and the bulk runs keep arrival order;
  - a bulk run waits behind an earlier normal one;
  - priority, then normal, then bulk, with the bulk run arriving first and the priority run last.
- Auto-class:
  - `perturb-x.sh`, `run-mutants.sh`, `mut-job.sh` and `MUT-Upper.sh` are bulk by themselves (`class=bulk(auto)`);
  - `run.sh` stays normal;
  - an auto-bulk run waits behind a normal run that arrives after it.
- `--normal` overrides the auto-class: no class on the holder line, and the run keeps its arrival place.
- Usage: `--bulk` with `--priority` (in either order), with `--normal` and with `--probe` is 22, with nothing run and
  no ticket left.
- Compatibility with an older copy. `tests/fixtures/heavy-run-normal-only.sh` is main's `scripts/heavy-run.sh` at
  bbac54d, which has no priority and no bulk. It:
  - waits while a bulk run holds the lock;
  - is not starved by a bulk ticket that arrives behind it;
  - still goes first when it arrives after a bulk waiter.
  The bulk ticket fits the old 20-digit pattern (`1` and 19 digits) and sorts last.
- The holder line ends `class=bulk`, the ticket names who and class, and the waiting line says `class=bulk`. `--host`
  passes `--bulk` and `--normal` on.

**Known limit, by design:** there is no starvation guard. A bulk run waits as long as normal runs keep arriving, and its
`--wait` still bounds it (75, command not run). `--host auto` counts a bulk ticket as a whole one.

**Red first:** 1e67028 against the unchanged script: 108 passed, 21 failed (two of the failures are "never queued"
lines that only print on a failure). The 18f usage checks and "run.sh stays normal" pass on the old script too: an
unknown flag is 22 there, and no run names a class. They are pins, not reds.

**Green:** 127 passed, 0 failed (105 s under the idle I/O class), so `MUTANT_TIMEOUT` now defaults to 240.

**Mutants (tests/perturb-heavy-run.sh, ONLY='bulk|normal|class', by hand):** 8 new mutants, one per rule:
- the bulk ticket sorts as a normal one;
- the auto-class is dropped;
- `--normal` is ignored;
- the auto-class is case-sensitive;
- `--bulk` with `--priority` is allowed;
- the class is missing from the holder line;
- `--bulk` is not sent to a remote host;
- `--normal` is not sent to a remote host.
Results: see the PR.

**Rebased onto main's --detach (#533, eb78f2b), 2026-12-19:**
- Main's section 17 (--detach and the session cap) keeps its number; --priority is now section 18 and --bulk is 19.
- The priority check runs before the detach and cap re-run (a bad reason is still 22 at once).
- The re-run (`again()`) carries --priority, --bulk and --normal.
- New checks:
  - 19i: --detach with --bulk, --normal or --priority: the unit's holder line shows the class or the priority;
  - 19j: an attached --bulk run capped inside a session stays bulk.
- New mutants: the re-run drops --bulk, --normal or --priority.
- The perturb bound is now 300 s.
- Suite at the rebased head: 154 passed, 0 failed (104 s, idle I/O class).

**xreview r1 on #526 (MERGE-AFTER-FIXES), fixed 2026-12-20:** section 20 of `tests/test-heavy-run.sh` pins each fix with
a barrier, not a timing guess. The barriers are a holder that runs until a file appears, a waiter seen blocked in flock(1)
as its child process, and a stub `date` first on PATH. The stub can hold a run right after it reads the clock, and can
return any clock.
- F1, the order at the lock: a normal waiter sits in a 60 s flock wait (the production POLL) when a live priority ticket
  is queued. When the holder ends, the waiter wins the flock, looks at the queue again, gives the lock back, and runs only
  after the run ahead is gone. Fix: the queue is checked again after every flock that succeeds.
- F2, the slot race: run A is held after reading the clock, before writing its ticket, and run B tries the slot. Exactly
  one runs; the other is 75 with "the priority slot is taken".
  - With the clock stepped back, a second run whose ticket sorts first is still refused.
  - While the slot mutex is held, a priority run writes no ticket.
  - Fix: the clock read, the ticket write and the check happen under `LOCK.slot` (fd 8, 10 s bound, closed before CMD).
    Any other live priority ticket means the slot is taken.
- F6, the audit line: an unwritable priority log, or one that is a directory, is 74. CMD does not run, and the lock is
  free after. Fix: the log line is written before the run, and a failure refuses the run.
- F5, the lead list: `HEAVY_RUN_LEADS='*'` does not make a name that is a file in the working directory a lead. A name
  listed among others still is (control). Fix: the list is split into an array, never globbed.
- F3, the clock: past 2^63 ns (the year 2262) each class's ticket name is exact. A clock before 2001-09-09 is 22. Fix:
  tickets come from the clock's 19 digits as a string. The supported range, 2001-09-09 to 2286-11-20 UTC, is stated, and
  names inside it are unchanged.
- F4, no fix, now stated in the header: a steady stream of priority runs can keep a normal waiter from ever running (its
  `--wait` bounds the wait). An older copy does not look again after its flock.

Red against 1fd199a: 160 passed, 9 failed. Green: 169 passed, 0 failed.

Mutants: 9 new, one per fix:
- no second look after the flock;
- the slot mutex dropped;
- the slot judged by arrival order only;
- the mutex kept into CMD;
- the ticket clock by arithmetic;
- the clock range unchecked;
- an unlogged priority run allowed;
- a failed append unnoticed;
- the leads globbed.

Nine older mutants were rewritten to the new lines (the lock and wait mutants, the three start-time ones, the
priority-ticket, leads, logging and bulk-ticket ones). All 95 apply exactly once (checked with the test run stubbed). The
18 new or rewritten ones ran for real on a copy, one at a time: 18 red, problems=0 (115 s per test run).

Not covered:
- F5's printable delimiters in holder and log fields (`cmd=` inside a reason) stay ambiguous: those lines are for people;
- a real older copy taking the lock ahead of a priority run (the limit is stated, not tested);
- auto-classification edge cases (`bash -c 'bash tests/perturb-x.sh'` is not bulk by itself);
- a missing or malformed config.json for the lead list.

## Merge with main (2026-12-24)

Main had added gate slots (N per host), the --small and --long classes, --queue and the job record. Resolution: the
size class (CLASS) is main's; priority and bulk became an order in that class's queue (ORDER, ticket names). After a
slot is won the queue is read again (every run now ahead must still have a free slot). --queue reads the arrival time
of priority and bulk tickets. The reservation mutex variable is PSLOT (SLOT is the slot number). The holder line says
order=bulk where the branch said class=bulk. New section 25 (2 slots and --queue). tests/test-heavy-run.sh 434/434.
Ten mutants in tests/perturb-heavy-run.sh do not apply on main itself and still do not here.
