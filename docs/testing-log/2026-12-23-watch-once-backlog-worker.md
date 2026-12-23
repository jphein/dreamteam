# watch-once.sh: a backlog-worker row's due nudge is skipped (2026-12-23)

**Suite:** `tests/test-watch-once-dedupe.sh`, section 13 new.

**Why:** the plan's due nudge for a row owned by the backlog worker has no lane mailbox to go to, so it comes to the
lead's watch as "no raven mailbox for backlog-worker, so this due nudge stays with you" (about 40 a night). The worker's
queue and its run summary are the instrument for those rows (Flow 2089b2bb, lead's ruling 12-23 03:4x), so each one
woke the lead for nothing.

**What it pins:**
- 13: a plan-chat task line with that exact shape is skipped (the next line is the event);
- 13b (control): the same nudge for a lane that has no mailbox is printed: a real lane gone missing still wakes the lead;
- 13c (control): an ordinary due nudge ("due 10:00 and no word since …") is printed.

The pattern names the sender as `from=plan-chat@` with any host after it.

**Red first:** on main the suite is 16/1 (case 13); with the skip, 17/0.

**Mutants** (by hand, each on a copy of the tree): the skip widened to any lane name (13b red) · the skip line removed
(13 red). Both red.

**Not covered:** the CHECK that counts overdue rows lives in another repo, so the matching exclusion for backlog-worker
rows there is not part of this change.
