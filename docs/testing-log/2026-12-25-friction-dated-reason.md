# tests/test-friction-row.sh: --dated --reason carries the re-date's reason on the row (2026-12-25)

**Order:** friction row 2026-12-25 09:48 (the burn-down promise asks that a re-date carry its reason on the row; one
12-25 reason ended up on a Flow row instead); PR #701 (opened 12-25 PST). Finished by drain-gpu1 (Sen 12-27 17:15,
finish register, oldest first).

**Change:** `friction-row.sh --dated <row> <date> <owner> --reason '<why>'` writes `; due: <date> <owner> (<why>)`.
The reason gets the --closed checks (trimmed, not empty, at most 200 characters, no `|`, `;`, line break, `(` or `)`,
and the public check). A re-date replaces the one due mark, so an old reason never stays. `--count`, `due_owner` and
the replace matcher all read the optional ` (<why>)`.

**Merge with main (12-29, main 020c8de7):** main's #798 added scrub-check (the private deny-list) for a row's text
and a --closed reason, and deliberately leaves a --dated mark unscanned (its owner is a lane name by design). This PR's
reason is free text inside that mark, so after the merge it reached the public ledger unscanned. The reason is now
scanned on its own, without the owner. Conflicts: the option variables (both kept), and the end of the suite (main's
section 19, then this PR's rows as section 20).

**Checks (gpu1):**
- After the merge, before the scan fix: 432/0.
- The new rows went red: `20 reason deny: rc=0 puts=1` (434/1). With the fix: 435/0.
- New rows: a deny-listed name in the reason gives 22 with nothing written and the value never echoed; control: a
  lane-named owner with a clean reason is written; a failing scanner gives 3.
- Mutant "reason: not scanned" (added to perturb-friction-row.sh): red, 434/1.

**Not covered:** the full perturb-friction-row run (only the new mutant was run by hand).
