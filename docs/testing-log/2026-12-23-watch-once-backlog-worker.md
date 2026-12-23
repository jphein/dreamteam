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

## A lane-note's frame footer (Sen 12-23 11:5x, the same row)

**Why:** at 11:55 ten lane-notes ended the lead's watch four times in one minute. The plan's watch frames each message
as a head (`[plan-chat · plan-chat system · <time> · msg N · ask …]`), a body, hint lines and a footer
(`↩ plan-chat reply N "…"  ·  ask verbs: …`). The head, body and hints of a card echo were already skipped; the footer
was not, and it is what woke the watch (read from the lead's own task outputs). A lane-note is a notice for its lane,
never a wake for the lead.

**The change:** a skipped card-echo head records its msg id, and the footer of THAT message is skipped with it. The old
head-only skip line is gone (the new case covers it).

**What it pins:**
- 14: a whole lane-note frame (head, body, two hint lines, footer) then a mail line: the mail line is the event;
- 14b (control): a footer of another message after a skipped head is printed;
- 14c (control): a footer with no skipped head before it is printed (JP's own frames end the watch at their head).

**Red first:** before the change 19/1 (case 14, the footer printed); with it 20/0.

**Mutants** (by hand, each on a copy): the head records no frame (14 red) · any footer goes after a skipped head (14b
red) · a card-echo head is printed (14, 14b red) · the backlog-worker skip removed (13 red). 4 red of 4.

**Not covered:** the CHECK that counts overdue rows lives in another repo, so the matching exclusion for backlog-worker
rows there is not part of this change.

## Cross-model round 1 (CHANGES, three points)

- (1) **The narrower head skip printed a card-echo head with no msg id**, which the old skip hid. The old skip is kept
  after the new one as the fallback, and it clears the frame (no footer is known to be its own). Case 15a.
- (2) **The backlog-worker skip matched a fragment anywhere in a line**, so a JP line or a lane's mail quoting a nudge
  was hidden. It is now one regex from the start of the line: plan-chat's envelope (time, `from=plan-chat@host`), one
  raven id, one 8-hex flow id, then `no raven mailbox for backlog-worker`. Cases 15b (a JP line), 15c (a lane's mail),
  15e (the exact shape from another sender).
- (3) **The flow wildcard could swallow another lane's nudge** whose row text quotes the backlog-worker phrase. The
  flow id is bounded. Case 15d.

Red first against 0abf15cc: 21/4 (15a–15d; 15e passed there too, the old pattern also needed plan-chat). Suite 25/0.
**Mutants** (each on a copy): no fallback head skip (15a) · the nudge unanchored (15b) · any flow id (15d) · any sender
(15e) · the nudge skip removed (13). 5 red of 5.

## Cross-model round 2 (MERGE, one non-blocking note)

The fallback's frame clearing had no case of its own (15a starts with no frame). Case 15f: a msg head, then a no-msg
head, then the first head's footer: the footer is printed. Mutant "the fallback keeps the frame": 15f red. Suite 26/0.
