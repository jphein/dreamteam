# pr-merge.sh --delete-branch moves stacked PRs first (2026-12-24)

**Order:** 2026-12-24 07:5x, lane morpheus-palace: `pr-merge.sh --delete-branch` merged techempower-org/mempalace#802 and
deleted its head branch, which GitHub answered by CLOSING #804 (stacked on it). A closed PR whose head is then force-pushed (the
rebase it needs anyway) can never be reopened; #804 was saved only by recreating the base ref, reopening, retargeting and deleting
the ref again by hand. CLAUDE.md "the tooling is an artefact too".

**Suite:** `tests/test-pr-merge-retarget.sh` (new, 9 checks, fake `gh`, no network). It pins:

- an open PR based on the merged branch is moved to the merged PR's base BEFORE the branch is deleted (call order read from the
  fake's log), and the run prints `moved #N from <branch> to <base>`;
- every stacked PR is moved (two);
- with none stacked the branch is deleted as before;
- the branch is KEPT (exit 0, the merge stands, `KEPT branch …` on stderr) when the open-PR list cannot be read, when a move is
  refused, when a move's answer does not name the new base, and when a list entry is not a PR number;
- without `--delete-branch` nothing is listed, moved or deleted; `--dry-run` moves nothing and says it would.

**Mutants (all red):** no move at all; a failed list still deletes; a refused move still deletes; any answer counts as moved;
non-number entries pass; `keep` ignored at the delete; the move names the merged branch instead of the base. Script:
palace-nemotron `scratch/palace-lane/xr1219/retarget-perturb.sh`. `tests/test-pr-merge-stamp.sh` and
`tests/test-pr-merge-local-gate.sh` still pass.

**Not covered:** a stack of more than one level (a PR based on a PR based on the merged branch) is moved one level only, which is
all GitHub's close needs; the real GitHub answer to `PATCH pulls/N base=…` is read only through `.base.ref` (the fake answers it);
`cascade.sh` passes `--delete-branch` through unchanged and was not re-tested.
