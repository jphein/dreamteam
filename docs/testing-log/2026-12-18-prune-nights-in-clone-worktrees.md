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

**Review round 1:** five findings, four fixed in code and one written down as a limit. (1) An ignored file in a linked worktree
keeps the clone (`status --ignored=matching` for worktrees only; the clone's own ignored build output is still not looked at).
(2) A worktree entry's `commondir` must be exactly `../..`, read as data before any git call names the entry. (3) `home_of()` is
gone: a set-aside writes a record `<.pruning-name>.home` holding its name, read back for an interrupted set-aside, removed when
the directory is put back or moved, and never judged as an entry. A set-aside directory with no record is judged by its own name.
(4) Git reads the worktree through the descriptor the no-follow walk opened (`--work-tree=/proc/<pid>/fd/<n>`), and the walk is
done again afterwards; a path that no longer leads to that directory keeps the clone. (5) The unlocked window between the second
judgement and the rename is written into the header as a limit. Red on d5c0216: 8 of 205. Green 205/205. Perturbations on a full
copy: no `--ignored` in a worktree is red; the other seven are written and wait for a lane host (about 3.5 min each).
Lane-host run of those seven and the eighth (no `--ignored`): 7 red; the one still green, the work tree by its path with the
re-walk kept, is red when the re-walk is removed too (the two checks back each other up).

**Review round 2:** four findings, two fixed in code and two written as the trust boundary. (3) A record left by a run that died
between writing it and the rename aside (no directory carries its name) is removed and listed under `records_removed`, so it
neither holds an emptied night nor waits for a later directory of that name; a record whose directory is there stays. (4) Only a
plain file with a record-shaped name is a record: a directory (or anything else) with such a name is judged like any other entry,
and a record dropped earlier in the run with its directory is skipped. (1) Git canonicalizes the `/proc/<pid>/fd/<n>` work tree to
a path, and (2) a record names its clone's home without proof of who wrote it: both need a same-user process racing or forging
inside an old night, which could delete the clone outright, so the header states the trust boundary (the night tree is written
only by this user's own processes) instead of a defence. Red at 92f816c: 208 passed, 2 failed (exactly the two new checks).
Green 210/210. Four perturbations for the new code wait for a lane host.
