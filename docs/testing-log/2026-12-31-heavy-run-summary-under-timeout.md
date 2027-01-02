# heavy-run --summary under timeout(1)

Source: friction row 2026-12-31 11:16, found by the reader of #887. `timeout N heavy-run.sh --summary LOG ...` gave no warning: the
script runs itself again as its own child, and that copy's parent is the script, not timeout.

- **Now:** the first process says the line on stderr before it starts the copy. stdout is still the one result line, and LOG does not
  hold the warning.
- **Suite:** `tests/test-heavy-run-timeout-parent.sh`, 20 checks (was 12). Red first: 3 of the 8 new ones, all on the missing line.
- **Mutants, by hand:** 5 of 5 red (not said, said on stdout, said by the copy too, said for `--wait 0`, the plain run silent), control green.
- `tests/test-heavy-run-summary.sh`: its hang guard put timeout directly over the run, so two checks for an empty stderr saw the line.
  A shell now stands between them; the checks are unchanged.
