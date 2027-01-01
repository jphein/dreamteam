# The pr-merge suites end a call that never returns (2026-12-30)

**Suite:** `tests/test-pr-merge-bounded.sh` (new), over the five `tests/test-pr-merge-*.sh` that run `scripts/pr-merge.sh`: `base`,
`filelist-error`, `gate-line`, `local-gate` and `stamp`. Friction row of 12-30 06:35. Tests only: no script changes.

**Fault:** their `run()` had no limit. One call outlived its test by 41 h at about 70% CPU on a gate host.

**Now** each call is ended after 60 s (`PR_MERGE_TEST_LIMIT`), and the suite stops there, red, with the reason. `timeout` is a process
of its own, so the limit holds even when the suite itself was killed.

**Pinned:** each suite is given a script that spins for ever: it ends red by itself, names the reason and leaves no such script
running. A sixth suite that runs the script is found by its call and held to the same.

**Red first:** all five suites waited until the outer limit. **Mutants:** 4 of 4 red (no limit in two suites, one that goes on after
the ended call, one with a limit of its own).

**Not covered:** what made that one call spin. `pr-merge.sh` returned within 0.1 s in nine tries (its `gh` gone or failing, its temp
dir gone, each option as the last word), so a copy that a mutant had broken is likely, not shown. `tests/test-pr-tools.sh` and
`tests/test-cascade-local-gate.sh` call the script in their own way and have no limit.
