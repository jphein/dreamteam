# tests/test-prune-nights.sh: rule 5b, a night clone whose linked worktrees all live inside it may move

**The order:** issue 250, option B; PR 510. The prune ran every night and kept every clone for ".git/worktrees exists", because the
coordinator creates its worktrees inside the clone (`<clone>/.claude/worktrees/wf_*`), so one rename moves them with it.

**What changed:** `scripts/lib/prune_nights.py`: `layout()` requires `.git/worktrees` to be a plain directory instead of refusing
it; `worktrees()` implements rule 5b. Every linked worktree must be inside the clone (its gitdir link names `<clone>/<rel>/.git`
and that file names the entry back; no `..`; each component opened without following a symlink from the held clone), not locked,
present, clean by rule 5 (`tree_clean()`, shared with the clone), and on a branch or detached on a commit a remote-tracking branch
holds. `home_of()` maps a `.pruning-<name>-<12 hex>` set-aside name back to `<name>`, so the second judgement after the set-aside
rename reads the same worktree. Each worktree's HEAD, index and reflog count toward the quiet period.

**Checks:** a night of its own. Moved: a clean worktree on a pushed branch; a worktree detached on origin/main. Kept: a dirty
worktree; a locked one; one detached on a local-only commit; one outside the clone (left untouched); one whose directory is gone.
A quarantined clone renamed back has a whole worktree. Red on ad22703: 8 ("its storage is not its own"). Green 192/192.
Perturbation on a full copy (no mapping from the set-aside name back): 3 red, failing safe (both movable clones kept, "found after
it was set aside"). Dry run on the real nights, read-only: 12 of 22 clones would move, 10 kept, each for a named reason.

**Not covered:** a worktree changed between the second judgement and the rename; a clone restored to another path needs
`git worktree repair`.
