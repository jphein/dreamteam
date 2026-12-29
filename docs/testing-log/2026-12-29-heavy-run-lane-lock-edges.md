# 2026-12-29 · heavy-run.sh: the lane lock's two edges from #772 (issue #774)

Order: drain-gpu1 standing queue (the oldest unowned issue, #774: rows 3 and 4 of the #772 review). Tooling class: gate line on the
PR, then Sen's stamp. Neither edge reopens the race #772 fixed.

## What changed

`scripts/heavy-run.sh`:

1. **The wait for the lane lock is bounded by the deadline, and a busy lock says so (row 3).** `lane_claim` waited a flat `flock -w 30`
   for the lane lock, and a timeout returned the same status as "the lane is at its cap". The run then said `lane cap: <lane> reached
   its cap of N running units` with none of the lane's units running, and `--wait 20` ended about 30 s in. Now the wait is what is left
   of `--wait`, at most 30 s. Past the deadline it makes one try that does not wait (as `--wait 0`'s first look does). A timeout is
   status 2, its own path: `heavy-run: lane lock busy: <path> stayed held while this job took a slot (a stopped holder of it?); the
   slot is let go, waiting again`, said once. At the deadline it ends 75 with `lane lock busy: <path> stayed held to the Ns deadline;
   CMD not run`. The slot and the ticket mark are handled as on the cap path.
2. **The late-deadline path removes our own holder file before it lets the slot go (row 4).** When a later look won the slot (and,
   with the cap on, the lane lock) at or after the deadline, the run let the slot go (`flock -u 9`) and exited 75. The holder file
   `lane_claim` wrote was still there, and the EXIT trap's check-then-remove ran after the unlock. Another job could take the slot and
   move its own holder file into place between our grep and our rm. Its holder file would then be removed, and its lane would go
   uncounted. Now that path removes the holder file first, if it still carries our token (only with the cap on and a token set), and
   then unlocks.

## Suite: `tests/test-heavy-run-lane-cap.sh` (rows 19 and 20, 5 new checks)

- **19.** A plain `flock` holds the lane lock, as a stopped heavy-run holding it would. `--wait 3` ends 75 within 12 s with CMD not
  run, says the lane lock stayed busy to the 3 s deadline, and never says the lane reached or was at its cap.
- **20.** Lane1 has two units running, so the test job's first look waits on the cap. One unit ends, and the next look takes a slot
  and the lane lock. A `head` shim sleeps 8 s inside that look's recount, past the 5 s deadline. It sleeps only while the lane lock
  is held, that is, inside `lane_claim`. The holder file is written after the sleep, so the run goes down "the lock came only at or
  after the deadline". A `grep` shim notes, at each check of a holder file for our token, whether that file exists while its slot is
  already free. Checks: 75, CMD not run, the late line; no check saw our holder file with the slot free; no holder file of the ended
  run is left.
  Both shims probe with a shared try (`flock -n -s`). The first draft probed with an exclusive try, and the two `head`s of
  `lane_running`'s pipeline (`head -c 600 | head -n 1`) saw each other's probe as a held lock. The sleep then came in the first look's
  cap check, and the row never reached the late path. It was found with a standalone copy of the row that logged every `head` call
  and the lock's state.

Red first, against main's script (62d12792) with the new rows: 41 passed, 3 failed (181 s): row 19 ended 75 after 30 s (`rc 75 in 30s`) and said `lane cap: lane1 reached its cap of 2 running
units` (two checks), and row 20 saw `present-and-free .../lock.2.holder` (our holder file still there with its slot free). The
fix: 44 passed, 0 failed (142 s).

## Mutants (`tests/mutants-heavy-run-lane-cap.py`, run by `tests/perturb-heavy-run-lane-cap.sh`)

L20 and L22 were rewritten for the new code: the claim skipped (`lcs=0`), and the claim without the lane lock (`"$lf" || true`). The
new rows:

| Mutant | Result | Caught by |
|---|---|---|
| L20 the claim skipped | 38 / 6 | rows 15, 17, 18 (the cap did not hold), 19, 20 |
| L22 the claim without the lane lock | 42 / 2 | row 19 (rc 0, CMD ran); races 17/18 did not catch it this run (#776: they catch it only some of the time) |
| L24 the lane-lock wait unbounded (flat 30 s) | 43 / 1 | row 19: `rc 75 in 31s` |
| L25 a busy lock returns the cap's status | 43 / 1 | row 19: said `reached its cap` |
| L26 a busy lock said as the cap (status 2 not read) | 43 / 1 | row 19 |
| L27 the busy-lock deadline not said (waits on) | 43 / 1 | row 19: no `stayed held to the 3s deadline` |
| L28 the holder file kept past the unlock | 43 / 1 | row 20: `present-and-free` |

## Not verified

- A real SIGSTOPped heavy-run holding the lane lock. Row 19 holds it with a plain `flock`, which is the same lock from the waiter's
  side.
- With no clock (`left_us` prints 0), the lane-lock wait would be one try that does not wait. Bash 5 always has `EPOCHREALTIME`.
- The `exec {lf}>>"$LANELOCK"` failure still returns 1 (said as the cap). An unopenable lane lock file is refused earlier, at start-up
  (exit 22), unless it changes between start-up and the claim.
- The full gpu1 run.sh, which is not run per PR (Sen 01:38). Only this suite and its perturb ran here.
