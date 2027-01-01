# Train gate: one merge-result gate for up to 8 PRs

Fleet ruling of 2026-12-27 for the Jan-5 drain. A train is a set of PRs to one repo that are each ready to merge, gated
once as the tree they make together. It replaces one step only: the full-suite run on each PR's merge result, which goes
stale for every PR after the first one merges. Test: `tests/test-train-gate-doc.sh` keeps this page true to the repo.

Rules:
- **At most 8 PRs** in a train. A red train is bisected (below).
- **Each PR keeps its own** review (the round cap per PR is unchanged), red-first test, perturbation run or mutants, and
  the lead's stamp at the head that merges. The train adds no review and removes none.
- **The repo's main is frozen** while its train is in flight.
- **After the last merge, main's tree equals the train tree.**

## 1. Build

In a clone under `~/srv/wt/` (never a Syncthing'd tree):

1. `git fetch origin main` plus each PR's `refs/pull/N/head`. Check that each head is the sha that was reviewed and
   stamped. A head that moved since then goes back to its own review first.
2. `git switch -C train-N <main sha>`, then for each PR in merge order `git merge --no-ff --no-edit <head sha>`. A
   conflict stops the build. The fix goes in the PR (merge main into it), and its delta gets a review read.
3. Record the main sha, every PR head, the train head and its tree (`git rev-parse HEAD^{tree}`). When rebuilding,
   `git diff --stat train-(N-1) train-N` must show exactly the files that moved, and say so.
4. `git bundle create train-N.bundle train-N train-N-base`, where train-N-base is the main sha.

## 2. Run

The full suite at the train head, split into range tickets of at most 90 minutes each (for example a-g, h-k, l-m, n-r,
s-s and t-z). `scripts/split-suites.sh` keeps a range's suites plus every suite they call. Each ticket dir holds the
bundle, `job.sh`, `split-suites.sh`, `gate.conf` (PR=owner/repo@train-N, TICKET, RANGE, HEAD_SHA = the train head,
BASE = main) and a `SHA256SUMS`.

- Copy each dir with mode 0700 and check it with `LC_ALL=C sha256sum -c` on the host.
- Submit through `scripts/serial-submit.sh` / `scripts/heavy-run.sh`, one ticket of a lane per host at a time.
- A gate `job.sh` holds suites only: perturbation and mutant runs stay off the gate hosts.
- Each ticket prints one `GATE:` line with `rc=`, `failed=[]`, `at_base=[]` and `alone_at_head=[]`.
- The train is green when every range is rc 0.

If main moves before any range has started, stop the waiting tickets, rebuild as train N+1 on the new main and requeue.
If it moves after a range has started, the freeze was broken, and the lead rules. Either rebuild, or let the train finish
and allow a named delta: exactly the files that landed, with their own tests run once on main + the train before the
first merge.

## 3. Merge order

The build order. Before each merge, run the equality check. Merge each PR with:

    scripts/pr-merge.sh --method squash --gated-sha <PR head> --gate-rc 0 --suite "train-N <head8>: a-g h-k l-m n-r s-s t-z rc 0" owner/repo N

Use `--method merge` in a repo that keeps merge commits (read main's shape first). Read `.merged == true` over REST
before the next merge and before any branch delete.

## 4. Equality check

Before each merge: in the clone, `git switch -C check origin/main`, merge the PRs not yet merged in train order, and
compare. `git diff --stat train-N check` must be empty, except for a named delta (an appended row in
docs/TOOLING-FRICTION.md, or the delta the lead allowed in Run). After the last merge: `git diff --stat train-N
origin/main` must be empty with the same exceptions. Post both tree shas on the train's Flow row.

## 5. Freeze

From the first ticket submitted until the last merge, nothing else merges to that repo's main. The train owner tells
the lead when the freeze starts and names the PRs that are waiting. Other lanes' PRs wait for the owner's word. A merge
that lands anyway is handled as in Run.

`pr-merge.sh` holds the freeze (exit 23), a stamped PR included. The train owner sets the marker before the first ticket
and clears it after the last merge:

    scripts/train-freeze.sh set owner/repo train-N <train head sha40> <PR>=<PR head sha40> [...]
    scripts/train-freeze.sh clear owner/repo train-N

A train rebuilt with other PRs or heads is cleared and set again. `scripts/train-freeze.sh show owner/repo` says what is
set, by which session and how long ago. A marker does not expire: one left by a crashed train is cleared by hand, by the
lead. Only the train owner sets and clears it, by convention; nothing enforces that. A merge made outside `pr-merge.sh`
does not see the marker.

The marker directory is made once, by hand, on the fleet's shared disk. On a host where it is **absent**, nothing is
frozen: `pr-merge.sh` prints one line that says so and merges. A directory that is there but **cannot be read**, or a
marker that cannot be read whole, refuses every merge into that branch (exit 3). A marker in the first format, without
its `set` line, is one of those: it refuses every merge, the train's own too, until `clear`.

## 6. Bisect

A red range: read its `GATE:` line first. A suite that is red at base too (`at_base`) is not the train's: the lead
decides whether it blocks. Otherwise, split the train in merge order: main + the first half is a train of its own, built
the same way. Rerun only the red ranges on it. If it is green, the fault is in the second half; split that. Repeat until
one PR is left. That PR leaves the train and goes back to its author red-first. The rest rebuild as the next train. With
8 PRs this takes at most 3 rounds.
