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

**Oracle r1 (teamclaude-oracle-fg, 8197318602), finding 1, fixed.** For waits over 30 s, the last line could blame the wrong lock.
After a failed 30 s try the run naps; if the deadline falls in that nap, the next look's `before_dl || break` leaves for the generic exit.
That exit said `not acquired in Ns; held by: holder unknown (no ...lock.holder ...)`, naming a slot lock that was free. Now the
lane-lock branch sets `lockmiss=1`, each look that tries again clears it, and the generic exit names the lane lock while it is set
(`lane lock busy: <path> stayed held to the Ns deadline`). Row **21**: the lane lock is held, `--wait 33` with a 10 s nap. The
row checks: busy said once, 75, CMD not run; and its last line names the lane lock to the deadline, with no "not acquired" or
"holder unknown". No seam was added: the row is a real 30 s try (about 35 s of the suite). Red at 7816dfdf: 45 passed, 1 failed
(`not acquired in 33s; held by: holder unknown`). Fixed: 46 passed, 0 failed (203 s). Findings 2–4 are not changed here (2 and 3
are LOW/NIT, 4 predates the PR); see Not verified.

**Delta confirm (same reader, 8197921791): two findings from that fix, both fixed.**
- **A. Mutant L27 survived.** With the deadline exit in the lane-lock branch disabled, the run reaches the new generic exit, which
  prints the same line with the same 75, so no row can tell them apart (46 / 0; this log had said 43 / 1). L27 is retired as an
  equivalent mutant, with a comment in the table. The branch's own exit stays: it ends without one more look (a memory read and a
  lane count).
- **B. `lockmiss` could go stale.** It was cleared only by a look that tried again. The memory branch and the cap branch nap and
  `continue` before that clear, so a lane-lock miss followed by a cap miss that cleared in the last nap was still blamed on the lane
  lock. Both branches now clear it. Row **22**: the lane lock is held through the first 30 s try, then let go while two lane1 units
  start, so the next look waits on the cap. The units end in that look's nap, and the deadline (38 s, 5 s naps) comes before
  another try. The last line must not blame the lane lock. Red at a11c6b72: 46 passed, 1 failed (`lane lock busy ... stayed held to
  the 38s deadline`). Fixed: 47 passed, 0 failed (214 s). Mutant L30 (the cap branch's clear removed): 46 / 1. The memory branch's
  clear has no row of its own (the same shape, read only). Row 21 now counts the busy line (exactly once), per the reader's nit.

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
| L27 the busy-lock deadline not said (waits on) | retired: equivalent since the r1 fix (46 / 0 at a11c6b72), see above | — |
| L28 the holder file kept past the unlock | 43 / 1 | row 20: `present-and-free` |
| L29 the lane-lock miss forgotten in the nap (r1 fix) | 46 / 1 (again at this head) | row 21 |
| L30 the lane-lock miss kept past a cap miss (delta fix) | 46 / 1 | row 22 |

## Not verified

- A real SIGSTOPped heavy-run holding the lane lock. Row 19 holds it with a plain `flock`, which is the same lock from the waiter's
  side.
- With no clock (`left_us` prints 0), the lane-lock wait would be one try that does not wait. Bash 5 always has `EPOCHREALTIME`.
- The `exec {lf}>>"$LANELOCK"` failure still returns 1, said as the cap (r1 finding 2, LOW, not blocking, left as it is). The
  start-up check refuses a link or a non-regular file (exit 22), not a regular file the run cannot open: an unwritable lane lock file
  is reported as the lane's cap.
- Any `flock` error in the claim is said as "busy" (r1 finding 3, NIT). In practice only the timeout can happen there, because the
  file is already open.
- The memory branch's `lockmiss` clear: no row (the cap branch's has row 22 and L30).
- Row 22 and row 21 are timed by real naps; on a heavily loaded host a look can slip past its window. The reader found no timing that
  makes the fixed code fail row 21.
- Older than this PR (r1 finding 4, not changed): the release's flat 10 s waits for the queue lock (two places) can pass `--wait`; the first look is
  exempt from the late check; a TERM during the lane-lock wait leaves the `flock` child holding the slot until its wait ends.
- The full gpu1 run.sh, which is not run per PR (Sen 01:38). Only this suite and the other heavy-run suites ran here (those at
  7816dfdf; the r1 fix changes only the lane-lock branch and the generic exit).
