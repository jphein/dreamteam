# heavy-run: the lead's marked ticket skips the cap-1 step-down (2027-01-01)

Suite: `tests/test-heavy-run-lane-cap.sh`, cases 20-22. Order: the lead's ruling, 2027-01-01; friction e4fb556 (a long slot freed while
the lead's next mark named a lane's live ticket; that lane had one unit running and another lane waited with none, so the marked
ticket stepped down to cap 1, was set aside `on=lane`, counted nowhere, and an older ticket of another lane took the slot).

What it pins:
- 20: a lane with one unit running, another lane waiting with none, the lead's mark on the lane's waiting ticket: `--queue --json`
  shows it `lane_cap: false`, and it takes the freed slot ahead of the other lane. Red at main (set aside, the other lane's job runs).
- 21: the same with two tickets of the lane waiting and the mark on the second: only the marked one skips the step-down (the queue
  lists it first, `lane_cap: false`, and the unmarked one `lane_cap: true`); the marked one takes the slot. Red at main.
- 22: control. A lane at its plain cap (two running, free slots) with the mark on its third ticket: it does not start; it starts when
  one of the two ends. Green at main and after the fix.
- 23: across classes. The lane's one running unit is a --long one, the mark (the small lock's own) is on its --small ticket, and
  another lane's small ticket waits with none running: the marked small ticket is not set aside and takes the freed small slot.
  Added after the fix (the fix already covers it); its red is the head's suite run against the red commit's script (LANE_CAP_SCRIPT).

The mark is written by the test as `--next` writes it (`ticket= who= by= at= reason=`), on the ticket named by its waiter's pid.

Mutants (`tests/mutants-heavy-run-lane-cap.py`, `tests/perturb-heavy-run-lane-cap.sh`, which now takes `ONLY=<regex>`):
L31 the exemption dropped (20, 21, 23 go red), L32 any live mark exempts every waiter (21 goes red), L33 the marked ticket's cap raised
past the plain cap (22 goes red).

Not covered: the mark written by `--next` itself (case 23 of `tests/test-heavy-run.sh` covers that path); the small and long classes
beyond case 23 (the step-down and the exemption are the same code in every class); the memory floor with a mark (unchanged, not re-tested here).
