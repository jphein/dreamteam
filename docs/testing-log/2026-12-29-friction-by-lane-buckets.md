# friction-row.sh --count --by-lane: shipped, closed, dated, unmarked per lane (Flow 127a0b36), 2026-12-29

- **What:** the JSON gains `by_lane` ({lane: {rows, shipped, closed, dated, unmarked}}), `fleet` (the same five, summed)
  and `taken_at` (= `at`), the three keys the plan's /finish reader takes. `lanes`, `unparsed`, `at` and `main` are as before.
- **The rule:** one bucket per row, by the marks `--shipped`, `--closed` and `--dated` write in its Fix cell, first match
  in that order, else unmarked. The lane is the one `lanes` uses: the due mark's owner, else the Lane cell, else fleet.
- **Red:** 11 of 12 new rows fail on main's script (the twelfth holds `lanes` as it was). **Green:** test-friction-row 447/0.
- **On the real ledger** (read only, blob 8795b1cd): 1559 rows = 498 shipped + 218 closed + 182 dated + 661 unmarked, the
  same `rows` and `marked` as `--count`; `lanes` equal to main's script on the same blob.
- **Mutants:** 21 new in tests/perturb-friction-row.sh; every one applies. Not run yet: they wait for their turn.
- shellcheck not run.
