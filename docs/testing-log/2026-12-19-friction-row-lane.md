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

## Round 1 (xreview, DO-NOT-MERGE), 2026-12-25
- **The header first.** A compact header (`|Date|Tool|What happened|Fix|`) or one with trailing blanks matched the
  header test but was not rewritten, while its rows were; the next run gave every row a second lane. Now the header and
  its separator are checked and converted BEFORE any row (spaced, compact or mixed delimiters, trailing blanks; an
  unknown header or a separator whose cells do not match: 22, no PUT). A second run is byte-identical, 4, no PUT.
- **The scope.** The ledger table is its header, the separator, then dated rows and blank lines up to the first line
  that is neither; everything outside it is kept byte for byte (a second table after prose is untouched). A dated row
  before the header or after the table ended is ambiguous: 22, no PUT. Undated rows inside the table: refused (they
  are named, the migration does not run), never skipped silently.
- **Rows that do not fit.** A row with more or fewer cells than the header (an unescaped ` | ` in Fix, a damaged
  row), a compact row or an undated row refuses the WHOLE migration, and every such line is named in one message, so
  the repair is one pass. Lane is never put before the last fragment of a Fix. The old rule (a short row left as it
  is, a long row given its lane before its last cell) is gone.
- **The real ledger today** (main, 1049 dated rows): 978 rows of four cells, 71 that do not fit (1 of two cells, 25 of
  three, 39 of five, 6 of six). So the migration will refuse on main, naming those lines, until they are repaired
  (escape the stray pipe as `\|`, or fill the missing cell); that repair is a separate, reviewed step.
- **The 409.** A test now refuses the first PUT once after a foreign four-cell row landed on the remote: the second PUT
  holds that row, migrated with the rest (it passed on the old code too: the structure was right; it is now pinned).
- **The reader of `--out`** (usage header): valid for at most 3 hours after its `at`; a missing, unparsable or older
  file is unknown, never zero. The reader enforces it, not this script.
- Red: 7f69570 (10 FAIL on 7d42815). The compact-header case in that commit split its label on the header's first
  pipe and tested a header with none; corrected in the fix commit, and the corrected case is red on 7d42815 too (run
  on a copy with the old script: 10 FAIL, the compact case among them). Green after the fix: 250 passed, 0 failed.
- **Mutants** (the 20 migrate mutants of tests/perturb-friction-row.sh, on a copy, one at a time): 9 existing (4
  re-anchored to the new code) and 11 new. 19 red at first; "an unknown header passes" stayed green, because its rows
  then refused as "a dated row before the ledger header" and the test only looked for "header". The test now requires
  the unknown-header message on line 3; that mutant is red. 20 of 20 red.
- **The real ledger, dry run** (main's file through the suite's stub gh, 2026-12-25): 22, no PUT, "71 row(s) do not
  fit the ledger, the whole migration refused", the first 40 line numbers listed and the first three explained.

## Not verified
- The move has not run on main yet; it runs once after the merge, by hand, with `--dry-run` first.
- A row written by an old copy of the script (a host whose tree is not yet aligned) after the move has four cells. The
  plan and the count read it correctly (fix last; lane `fleet`). open_work.py pads it, so it reads its Fix as empty
  (open) until `--migrate-lane` is run again.
- The timer is in systemd/; installing it on the lead host is a step after the merge.
