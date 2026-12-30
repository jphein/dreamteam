# quota-resume: a seat notice with no input box read is named, not skipped

**Suite:** `tests/test-quota-resume.sh`, three checks after "seat path on by default".

**Order:** finish register, Sen 2026-12-27 10:0x (drain-gpu1, Flow e3ae7cee). Source: TOOLING-FRICTION 2026-12-18 19:14
(a walled lane sat unseen). That row was fixed by #576 (8e0aca29). This carries the one piece of closed draft #534 that
#576 did not: in `seat_wall()`, a pane whose box pane_plain reads as `none` returned with no line entry.

**What it pins**
- The fixture: the real seat capture (`tests/fixtures/seat-wall-pane.txt`) with the frame's two rules removed. The ❯ line
  and the notice under it are still there, so `look()` finds the seat wall. With no frame, pane_plain reads `none`.
- A seat serving and no input box read: no `send-keys` at all, and the CHECK line names the pane as
  `fx-seat (seat wall: no input box read on screen: not typed into)`.
- The pane is named exactly once: the no-box reason ends its turn, and no later check adds a second reason.

**Red first**
- Main's `scripts/quota_resume.py` with these tests: 2 failed (the naming check and the once check), all else pass.
- Mutant, the `return` after naming removed (falls through to `not_a_composer`, which names it a second time): 1 red,
  the once check. Without that check the mutant passed, because neither path sends a key.

**Not covered**
- A live pane in this state. A frame-less ❯ line under a seat notice was not captured on a real host; the fixture is
  made from the 12-05 capture.
- Whether the lead's watch reads this reason any differently from the other "not typed into" reasons (it is the
  same line shape).
