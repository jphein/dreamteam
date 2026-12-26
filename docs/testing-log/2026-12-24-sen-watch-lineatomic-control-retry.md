# tests/test-sen-watch-lineatomic.sh: the sed -u CONTROL is retried, bounded (2026-12-24)

**Suite:** `tests/test-sen-watch-lineatomic.sh` (51 checks, +4). Order: Flow row fda6a3ce. The CONTROL (the old `sed -u`
writer must lose lines in the two-writer race) ran once. Under load one run can come out clean, and then the suite went red
though nothing was wrong.

## The change

`control_retry <tries> <trial...>` runs the trial up to `tries` times and stops at the first run that loses a line. The
CONTROL fails only when every run in a row is clean. The count is `LINEATOMIC_CONTROL_TRIES`, default 5; a value that is not
a positive number falls back to 5. The pass line names the run that saw the loss.

## Pins (stub trial, a counter file)

- two clean runs, then a loss: passes and stops after run 3;
- never a loss: fails after exactly 5 runs (bounded, no endless loop);
- a loss on run 1: one run, no retry;
- `tries=junk`: 5 runs.

## Red first

Mutant: the loop bound fixed at 1 (the old single try), applied in place and then restored: 3 red (loss on run 3, never a
loss, tries=junk). Restored: 51/51.

## Not covered

- How often a real clean run happens under load. Five tries is a guess, not a measurement; the stub proves the bound, not
  the rate.
- A mutant with no upper bound was not run. On the never-a-loss stub it would hang rather than go red.
