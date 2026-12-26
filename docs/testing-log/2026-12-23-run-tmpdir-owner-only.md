# run.sh: a suite's padded TMPDIR is owner-only (2026-12-23)

**Suite:** `tests/test-run-tmpdir.sh` (`tests/run.sh`). Order: Flow row 05c973e8 (owner Sen, 12-23 17:00), a main red since
#554 (0b4bb3b).

## The red

#554 gave each suite its own TMPDIR, padded to at least `RUN_TMPDIR_MIN` characters, made with `mkdir -p`. Under umask 002
those dirs (`tmp`, the padding, the suite's own) are 0775. `scripts/lib/ssh-mux.sh` refuses a base with a group- or
other-writable dir above it (`mux_trusted`), so under `run.sh` no case of `test-transcripts-push-mux.sh` ever got a master:
33 passed, 24 failed, 34 logins on the head. The same suite alone passed 57/0.

The control, on main with the same padded path of 142 characters:

| TMPDIR | modes | transcripts-push-mux |
|---|---|---|
| short (47 chars) | 0700 | 57/0 |
| padded (142 chars) | 0775 | 33/24, the full run's red exactly |
| padded (142 chars) | 0700 | 56/1 (see Not covered) |

## The change

- `run.sh` makes the suite's dirs under `umask 077`, whatever the caller's umask.
- New case 6: under umask 002, a fake suite walks from its TMPDIR up to the caller's dir and records each mode. It requires at
  least 4 dirs read, none group- or other-writable, and the run to pass.

## Red first

- Case 6 at main: red, three dirs at 775 (`tmp`, the padding, the suite's own).
- Suite at the head: 21 passed, 0 failed.
- `tests/perturb-run-tmpdir.sh`, run.sh mutants: 10 red, 0 still green, 0 not applied. That includes:
  - new: the suite's dirs take the caller's umask;
  - new: no padding;
  - repointed: "one TMPDIR for every suite" (since #554 its text was `st="$PRIV/tmp/$name"`, no longer in run.sh, so it printed
    NOT APPLIED).

## Not covered

- The padded 0700 run still failed one mux case, "the rsync -e string carries the ControlPath and stays free of spaces in
  paths". The short 0700 run passed it. It looks like an effect of path length, not mode, and is not fixed here.
- The two oracle-stamp-guard mutants of the perturb file were not rerun (this PR does not touch that file).
