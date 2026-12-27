# perturb.sh: one mutation by hand, never on a dirty tree (2026-12-26)

**Order:** friction row 2026-12-20 03:03 ("perturbation by hand"), the third loss of this kind: a file was perturbed with sed,
then `git checkout --` put it back and took the file's own uncommitted fix with it. Sen 12-20: a perturb runner must refuse a
dirty tree.

**Suite:** `tests/test-perturb.sh` (new, with `scripts/perturb.sh`), 77 checks on throwaway repos. It pins:
- red is rc 0, still green is rc 1, and the mutant's own output is shown;
- a tracked change anywhere (unstaged, staged, or hidden by assume-unchanged) is refused before anything is written or run;
  control: an untracked file does not refuse and survives;
- what would prove nothing is not a red: a test that fails on the clean tree (3), a sed that changes nothing (22), a mutated
  run that ends in 124, 126, 127 or by a signal (6);
- the file is back at the starting commit after red, green, TERM, INT, HUP and a reader that left, and after a test that edits
  or commits it; the test's own children end on a signal; a moved HEAD is rc 5;
- no post-checkout hook, no caller's GIT_DIR, no sed `w`, no symlink or untracked target; Python's bytecode rule is set.

**Red first:** 41 checks failed before the script existed.

**Mutants:** `tests/perturb-perturb.sh`, 27, all red, about 45 s with four at a time. The first round had 30 and 7 stayed green:
three removed signal traps that bash's EXIT trap already covers (the traps are gone from the script), four showed gaps in the
suite (now closed).

**Not covered:** SIGKILL (the mutation stays, and the next run refuses the dirty tree); a mutant that fails on a syntax error
counts as red, so the tail it prints has to be read; a concurrent edit by someone else during the run.
