# tests/test-heavy-run.sh section 17: heavy-run.sh --priority WHY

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
