# pr-merge.sh: a merge ledger per host, and a reminder to align (2026-12-29)

**Suites:** `tests/test-pr-merge-ledger.sh` (new), `tests/test-pr-merge-gate-line.sh`, `tests/test-pr-merge-stamp.sh`,
`tests/test-pr-merge-local-gate.sh`, `tests/test-pr-merge-base.sh`, `tests/test-pr-merge-filelist-error.sh`,
`tests/test-cascade-local-gate.sh`, `tests/test-pr-tools.sh`.
**Mutants:** three, by hand on a copy (through `MERGE_SCRIPT`). Order: realmwatch Flow row 7fb540de (Sen, 2026-12-29 22:18).

## What happened

On 12-29 rw#941 merged without anyone aligning familiar's synced tree, and realmwatch's CHECK tree-behind-head said only
"N path(s) behind HEAD". It took a hunt to find who had merged it. Git cannot say: a squash commit's committer is GitHub,
and every lane merges as the same GitHub user.

## The change

- After every merge, pr-merge.sh appends one tab-separated line to the merged repo's synced tree, at
  `~/Projects/<repo name>/scratch/pr-merge/merged-<host>.tsv`. The line holds: time, repo, pr, merge sha, and the paced
  user (`GH_PACED_WHO`, else `ASK_WHO`, reduced to plain characters; empty when neither is set, and the output says so).
  - It is one file per host, so Syncthing never sees two writers.
  - A host without that tree skips the line and says so.
  - A write that fails is said and never fails the merge. A refused merge writes nothing.
- When that tree has its own `.git` on this host, the output ends with an `align:` line naming
  `align-synced-tree.sh --require-clean <tree> <base>`.
- realmwatch's tree-behind-head reads every host's file to name the merger (rw#953).

## Results

- `test-pr-merge-ledger.sh`: 11 ok. It was red first against the unchanged script. Its exact-output check caught a bug
  in the first draft: with a name set, `${lwho:- …}` expanded to the name a second time.
- The other seven suites: 0 FAIL.
- Each mutant was red:
  - the name not reduced: 1 FAIL;
  - the align line without `.git`: 1 FAIL;
  - no skip for a missing tree: 3 FAIL.
- None of the suites created `~/Projects/r` (they merge `o/r`).
- shellcheck was not run: familiar has no shellcheck.
