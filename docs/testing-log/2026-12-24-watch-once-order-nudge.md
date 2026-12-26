# watch-once.sh: a backlog-worker row's order nudge is skipped too (2026-12-24)

**Suite:** `tests/test-watch-once-dedupe.sh`, sections 42-45 new.

**Why:** section 13 (2026-12-23) skips the plan's nudge for a backlog-worker row, but its pattern named only the due
nudge ("so this due nudge stays with you"). The plan sends the ORDER nudge for the same rows with the same note ("so
this order nudge stays with you"), and those kept waking the lead's watch: of the 210 such lines in a week's mailbox,
171 were order nudges and 39 due nudges. Flow a6476dcb.

**Where it goes:** its own filter, the existing `BW_NUDGE` pattern widened to `(order|due)`, not
`scripts/watch-once.muted`. The muted list takes `[check-fail] CHECK <name>` lines by name only; this line is a plan-chat
task line, and the anchored pattern already carries the guards xreview asked for in round 1 of the predecessor (the
envelope from the start of the line, one raven id, one flow id, the owner).

**Kept as it was:** a lane that has no mailbox still has its nudges printed (13b, 43): for such a lane the nudge is the
only route the order has, while the backlog worker's queue and run summary are that pool's own instrument.

**What it pins:**
- 42: a backlog-worker order nudge is skipped (the next line is the event);
- 43 (control): the order nudge for a lane with no mailbox is printed;
- 44 (control): a backlog-worker nudge of another kind ("so this other nudge") is printed;
- 45 (control): a lane's order nudge whose text quotes the backlog-worker one is printed.

**Red first:** on main's code the suite is 55/1 (case 42); with the change, 56/0.

**Mutants** (each on a copy of `scripts/`, the suite pointed at it with `WO_ROOT`): the pattern back to due only (42) ·
any nudge kind (44) · any lane (13b, 43) · the skip removed (13, 42). See the gate comment for the counts.

**Not covered:** the plan side that sends these nudges (another repo); whether a lane with no mailbox should get its
own route instead of the lead's watch.
