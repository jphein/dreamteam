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
- the real file is never written (both runs use a throwaway worktree) and is HEAD's after red, green, TERM, INT, HUP, KILL
  and a reader that left, and after a test that edits or commits; the test's own children end on a signal; a moved HEAD is rc 5;
- no post-checkout hook, no caller's GIT_DIR, no sed `w`, no symlink or untracked target; Python's bytecode rule is set.

**Red first:** 41 checks failed before the script existed.

**Mutants:** `tests/perturb-perturb.sh`, 27, all red, about 45 s with four at a time. The first round had 30 and 7 stayed green:
three removed signal traps that bash's EXIT trap already covers (the traps are gone from the script), four showed gaps in the
suite (now closed).

**Oracle round (2026-12-26 23:25, MERGE-WITH-ROWS, PR comment 8114806624) and its fix (Sen 23:2x: rows 1 and 4 on the PR):**
- Row 1: the mutation lived in the real worktree, so a SIGKILL, an OOM kill or `timeout -k` left it there. Both runs now
  happen in a detached throwaway worktree of the starting commit under `${XDG_CACHE_HOME:-~/.cache}`; ignored inputs are
  linked in from the real tree. The real file is never written, so there is nothing to restore.
- Row 4: an errexit inherited through SHELLOPTS turned a red into rc 1; `set +e` at the top.
- Red first: 7 checks failed at ead95bf2 (TERM/INT/HUP saw the mutation in the real file; a group KILL left it and the next
  run refused; SHELLOPTS=errexit gave rc 1). Suite now 92 checks; mutants 31 of 31 red (seven new for the worktree code;
  two survivors pinned by tests: a non-top directory must say why, and a moved HEAD of the REAL tree is still rc 5).
- Rows 2 (finish's TERM wait has no bound), 3 (a skip-worktree file; now moot for the real tree, the throwaway checkout
  ignores the flag) and 5 (the signal-ignore mutant) are Flow rows.

**Not covered:** a mutant that fails on a syntax error counts as red, so the tail it prints has to be read; a concurrent edit
by someone else during the run; untracked inputs that git does not ignore are not in the throwaway worktree (the clean run
then fails with rc 3, which says so); a killed run leaves its scratch dir under the cache dir (the next run prunes the
worktree entry).
