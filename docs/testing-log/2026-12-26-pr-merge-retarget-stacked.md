# pr-merge.sh --delete-branch: PRs stacked on the branch (2026-12-26)

**Order:** friction row 2026-12-26 22:27 (pr-merge.sh). A merge with `--delete-branch` deleted a branch that another open PR was
based on. GitHub closes such a PR when the ref is deleted through the API; it does not retarget it.

**Fix:** before the delete, `scripts/pr-merge.sh` lists the open PRs based on the branch (REST) and PATCHes each one's base to the
merged PR's base. The PATCH answer must name that base. If the list cannot be read or a PATCH fails, the branch is kept, the PR is
named, and the exit is 5 (the merge stands). `scripts/cascade.sh` stops on 5 and says the PR merged.

**Suite:** `tests/test-pr-tools.sh`, 14 new rows (111 in all). On the old script 11 fail; 3 are controls that pass on both.
- retarget: each stacked PR is PATCHed before the DELETE; the list asks for `state=open` and the branch; a PR on another base is left
  alone; the output names each PR moved; the new base is the merged PR's base, not a literal main;
- controls: nothing stacked means no PATCH and the branch goes; no `--delete-branch`, or a branch kept because it moved, means no PATCH;
- kept branch, exit 5: a PATCH refused with 422, a PATCH answered with the old base, a list that is an HTTP error, an object, or empty;
- the cascade's message, and the dry run's line.

**Mutants** (`tests/perturb-pr-merge.sh`): M28 to M38 are new, each red. M28 deletes without retargeting; M29 skips the PATCH and claims
the move. M09, M10 and M11 no longer applied, because the refusal's text had been rewritten since; they are aimed at the current text.

**Not covered:** a PR opened on the branch between the list and the delete is not seen. No live merge was made: the base filter was
read from the live API, the PATCH and the DELETE only from the `gh` stub.
