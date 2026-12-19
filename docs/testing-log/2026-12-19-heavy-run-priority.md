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
