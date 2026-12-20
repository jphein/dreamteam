# friction-row.sh: a Lane column, --count --by-lane, --migrate-lane (Flow 630329cd), 2026-12-19

The plan's burn-down shows each lane's open registers. Its tooling column read nothing per lane: the ledger had no
lane. This change gives every row one and writes the per-lane count the plan reads.

## Shape
- `| Date | Tool | What happened | Lane | Fix |`: the Lane cell sits BEFORE Fix because every reader takes the LAST
  cell as the fix: the plan's `tooling_unmarked` (`cells[-1]`), `open_work.py` (Fix/Status in the last column), and this
  script's own marks (`${old% |}`). The incident key stays date, tool, what happened; the lane is not part of it.
- Open = the Fix cell names none of closed, shipped, fixed, merged, done (whole word, any case). That is the plan's
  own fleet rule (asked for by the plan lane), so the lanes sum to the plan's fleet total.
- A row's lane in the count: its due mark's owner (who owes the fix), else its Lane cell, else `fleet`.

## Red first
- 14 cases committed before the code: 128 passed, 14 failed (ffaa4de). Two more were found by running the move on a
  copy of the real ledger, each red before its fix:
  - dated rows after a blank line inside the ledger (the real one has three, at lines 176, 195 and 199) were left
    without a lane;
  - a damaged row with three cells, once given a lane, looked like a row written by an old copy of the script, and
    the next run gave it a second lane.

## Fix
- tests/test-friction-row.sh: 144 passed, 0 failed (gawk on the lead host).
- The real ledger on a stub (main at c7cd686, 755 dated rows, lanes from `flow list --json`):
  - the move changes 731 lines: the header, the separator and 729 rows (684 of four cells, 45 with a stray pipe,
    which get the lane before their last cell). The 26 rows with fewer than four cells are left as they are.
  - A second run is 4 (nothing to do).
  - `--count --by-lane` sums to 321, the same number the plan's own rule gives on that file.
  - mawk (one lane host's awk) and gawk give byte-identical results.

## Perturbations (tests/perturb-friction-row.sh, on a copy)
20 new mutants, one per rule of the new code. Results are in the PR's gate line.

## Not verified
- The move has not run on main yet; it runs once after the merge, by hand, with `--dry-run` first.
- A row written by an old copy of the script (a host whose tree is not yet aligned) after the move has four cells. The
  plan and the count read it correctly (fix last; lane `fleet`). open_work.py pads it, so it reads its Fix as empty
  (open) until `--migrate-lane` is run again.
- The timer is in systemd/; installing it on the lead host is a step after the merge.
