# Mutants of friction-row.sh that no longer tested anything (2026-12-31)

**Files:** `tests/perturb-friction-row.sh` (175 mutants, was 174), `tests/perturb-friction-row-cmd.sh` (48). Both exited 1 on main.

**Why:** #709 moved the closed checks to `last_state`, so the text of three mutants (a closed row dated, closed twice, closed not
counted) was gone. A second use of the same text left two command mutants (a command with a row file, `gitleaks:allow` honoured)
with two matches where one is needed. "The commit names the host" changed `WHO`, which nothing has read since the commit message
stopped naming the filer, so it stayed green.

**Now:** the five aim at the text that holds the rule today. The host mutant changes the commit message itself, and a new one puts
the lane there. The unread `WHO=` line and two comments that still said the message names the filer are gone from the script.

**Checked:** the suite on the unmutated tree, 453 passed; the seven changed or new mutants, all red, each at the check named for its
rule; every mutant of both files applied once (no suite run). **Not run:** the suite against the other 216 mutants.
