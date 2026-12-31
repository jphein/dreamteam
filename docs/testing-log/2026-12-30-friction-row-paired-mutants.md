# perturb-friction-row.sh: two surviving mutants now remove the whole rule (2026-12-30)

**Suite:** `tests/perturb-friction-row.sh` (by hand), over `tests/test-friction-row.sh`. Friction rows of 12-26 01:39 and 02:29. Tests only: no script changes.

**Why they survived:** each mutant removed one of several checks that refuse the same input, so the suite was right to stay green.
- `shipped: the header is a row`: the search takes dated lines only, the header is never in the parser's table lines, and the marked row must be a ledger row. Any one of them keeps a mark off the header.
- `r4: control characters written`: `no_ctl` and the row check (`has_ctl`) read the same lines.

The friction rows say that no test covers these cases. The tests exist (a `--shipped` key that only the header holds; r4.5 and r5.3 for control bytes), so no test was added.

**Change:** `m` takes more than one old/new pair and applies them together. Both mutants now remove every check of their rule.

**Checked:** before, both STILL GREEN (435 passed, 0 failed with each). Now both red, with the unmutated copy green. The other mutants all still apply through the new `m`.

**Not covered:** the other mutants were not run again against the suite. A dated row with two blanks after its first `|` is a ledger row to the parser, but `--shipped` does not find it; left as it is.
