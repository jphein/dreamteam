# tests/test-open-work.sh: a friction row marked closed or fixed is closed (2026-12-25)

**Order:** open-work listed friction rows as open although they carried a `--closed` mark (its reader looks only at how
the Fix cell begins, and `--closed` appends to whatever is there, usually "open ..."). PR #711 (opened 12-25 PST).
Finished by drain-gpu1 (Sen 12-27 17:15, finish register, oldest first).

**Change:** scripts/lib/open_work.py: a `; closed: <reason> <date>` or `; fixed: <sha|owner/repo@sha> <date>` mark
(the two marks friction-row.sh writes) closes the row unless a later reopened mark follows. The fixed mark is matched
with friction-row.sh's own MARK pattern, character for character, so text after the date still counts.

**Checks (gpu1, main ca230c4f merged in, 90489815):**
- test-open-work at the merge: 110/0.
- This PR's test over main's open_work.py: 106/4. The red rows are the closed mark, the shipped mark, text after the
  date, and the MARK pin.
- perturb-open-work at the merge: 7/0 (the control green, every mutant turned the test red).

**Not covered:** a row without a mark still follows open-work's own wording rule (stricter than friction-row's); the
reopened mark on terminal-led cells follows #709.
