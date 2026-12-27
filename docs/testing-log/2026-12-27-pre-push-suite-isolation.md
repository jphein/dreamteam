# pre-push hook suite and mutant runner: git config isolation, scratch base dir (follow-up to #567)

Suites: `tests/test-pre-push-hook.sh`, `tests/perturb-pre-push-hook.sh`, new `tests/test-pre-push-hook-isolation.sh`.

Findings from review of the same files in sibling repos: (1) the suite moved `HOME` but not `GIT_CONFIG_GLOBAL`, so a caller exporting it
had that file overwritten by the fixture's identity; (2) the mutant runner (and, in this copy, the suite) called `mktemp` under
`${XDG_RUNTIME_DIR:-$HOME/.cache}` without making it, so a fresh `HOME` failed before the baseline.

Fix: the suite sets `GIT_CONFIG_GLOBAL` (a file in its fixture home) and `GIT_CONFIG_SYSTEM=/dev/null` before any `git config`; both
files make the base dir first, with the failure handled.

Checks (red first): `test-pre-push-hook-isolation.sh` has two. (B) `GIT_CONFIG_GLOBAL` at a file with known contents, the suite run under a
fresh `HOME`, the file asserted byte-identical. (A) the mutant runner under a fresh `HOME` with `XDG_RUNTIME_DIR` unset reaches a green
baseline. Both fail before the fix and pass after. The suite is unchanged in what it checks (15). The 12 mutants of the hook are unchanged.

Not covered: the mutant runner's later mutants under a fresh `HOME` (only its baseline is checked there).
