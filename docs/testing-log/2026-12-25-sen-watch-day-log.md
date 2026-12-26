# 2026-12-25 · sen-watch keeps its lines in a day file

Friction row 2026-11-24 (lead Monitors). Tooling class.

## The gap

The lead's sen-watch Monitor reports "output at tasks/<id>.output", but no such file exists. Its events arrive only as
notifications, so a lead resuming after compaction cannot re-read what the watch said.

## The fix

- Every sen-watch line goes through `lineout`.
- `lineout` now also appends each line it DELIVERED to `$LINEOUT_LOG_DIR/sen-watch-YYYY-MM-DD.log`:
  - the line is written as `HH:MM:SS <line>`, one `O_APPEND` write per line, mode 0600;
  - the file is named per line, so it rolls at midnight.
- `sen-watch.sh` exports the dir from `SEN_WATCH_LOG_DIR`. The default is the repo's `scratch/lead/sen-watch`, which is gitignored. Setting it empty turns the log off.
- A log that cannot be written never costs a delivery. A line that was not delivered is not logged.

## Suite: `tests/test-sen-watch-daylog.sh` (12 checks)

Red first: 6 passed, 4 failed on main. The other sen-watch suites are unchanged: check-fail 159, lanes 33, lineatomic 47,
seen-mark 8, sweep-stderr 36.

## Mutants: `tests/perturb-sen-watch-daylog.sh` (10, all red)

- logging before delivery;
- a failed write swallowed and then logged;
- no time stamp;
- truncating instead of appending;
- a log error costing the delivery;
- unset meaning the current dir;
- logging the raw line instead of the delivered one;
- the empty override ignored;
- a default outside `scratch/lead`;
- `SEN_WATCH_LOG_DIR` not read.

## Not covered

- The midnight roll: the name is computed per line, but no test moves the clock.
- The live watch: the lead restarts it after merge.
