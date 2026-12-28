# pr-merge.sh and lead-stamp: a stamp's condition travels with it (2026-12-25)

**Suites:** `tests/test-pr-merge-stamp.sh` (`scripts/pr-merge.sh`), `tests/test-lead-stamp.sh` (`scripts/lead-stamp`).
**Mutants:** `tests/perturb-pr-merge.sh` (M39-M41; M28-M30 before the merge with main), `tests/perturb-lead-stamp-mail.sh` (eight new). Order: Flow row
343a0ea8 (the lead, 2026-12-25).

## What happened

claude-config#483, a guard PR, was ruled MERGE at 03:23 with a condition: "merge via pr-merge.sh after the full
claude-config suite's line at f1f67c49". The stamp comment and its mail said only `merge --gated-sha`. The PR was merged
at 03:24 with `--gated-sha` alone, before the full-suite line existed. The condition stayed on the PR, in the ruling,
and nothing carried it to the merge.

## The change

- `scripts/pr-merge.sh`: on a PR that touches a `SENSITIVE_RE` path, `--gated-sha` also needs `--gate-rc 0 --suite
  <cmd>` (the full-suite line).
  - Without it the run is exit 2, once the file list is read. It names the sensitive paths and the allowed form:
    `--gated-sha <head> --gate-rc 0 --suite "<the full suite command>" [--ran-on HOST]`. A dry run says the same.
  - An ordinary PR with `--gated-sha` alone, and any PR through the CI gate (no `--gated-sha`), are unchanged.
- `scripts/lead-stamp`: both stamp modes read the PR's comments before posting. The mail appends the newest trusted
  ruling's condition.
  - The condition is the whole sentence that holds the word `merge` in the ruling's body (the first such sentence).
    The header line, with its verdict, is not searched. A sentence over 400 characters is cut, and the mail says so.
  - The word is `merge` or `Merge`, never `MERGE`: that is a verdict ("r2 MERGE (rounds 2)"). `mergeable`,
    `pr-merge.sh` and `DO-NOT-MERGE` are not the word.
  - The mail reads `stamped o/r#N at <sha40>: merge --gated-sha · condition (ruling <id>): "<sentence>"`.
  - A ruling with no such sentence gives ` · ruling <id>: no condition line`.
  - A ruling counts only from an OWNER or MEMBER, the authors `pr-merge.sh` takes a stamp from.
  - With no such ruling, the mail is exactly as before.
  - The by-hand line of a failed mail (exit 6) and the dry run carry the same text.
  - An unreadable comment list refuses before anything is posted.

## Red first

- pr-merge, against main's script: 2 failed. A sensitive PR with `--gated-sha` alone merged, and so did its dry run.
  The controls passed: the suite flags given, the CI path, an ordinary PR.
- lead-stamp, against main's script: 234 passed, 6 failed. The mail had no condition.
  - The control passed: an untrusted author's ruling is not quoted.
- After review round 1: pr-merge-stamp all ok, pr-merge-local-gate all ok, pr-tools 85/85, lead-stamp 247/0; mutants
  25/25 red (lead-stamp) and 30/30 red (pr-merge). The whole sentence of #483's real ruling is quoted.
- A positive control on real comments, read-only: the reader was run over the comments of claude-config#483 and three
  rulings on this repo's PRs.
  - The first version matched case-blind, and on #483 it quoted the verdict "MERGE (rounds 2)." instead of the
    condition.
  - The fixture now carries that shape. The reader takes `merge`/`Merge` only, and #483 gives its real condition.
- Perturbations, run by hand under a 2 GB file cap and a timeout:
  - the sensitive check dropped: 2 failed
  - the condition left out of the mail: 6 failed
  - the word matched case-blind again: 4 failed

## Review round 1

- The first version quoted from the word on, so "Do not merge before X" was mailed as "merge before X", "After X,
  merge" lost X, and "then merge." read as no condition. Red: 10 failed (new cases and the old ones that expected
  the shorter quote), 235 passed.

- A COLLABORATOR's later ruling replaced the owner's condition. Red: 1 failed. The ruling's `lead-ruling: v1`
  signature is not required: it can only be rebuilt for a ruling that cites a canonical verdict comment, so
  requiring it would drop the condition of any other ruling.

- The no-CI hint suggested `--gated-sha` alone, which a sensitive PR refuses. It now names the suite flags. Red: 1
  failed.

## Not covered

- `scripts/cascade.sh` merges with `--gated-sha` after the CI gate, and passes no suite flags. A sensitive PR in a
  cascade now stops with the exit-2 message and has to be merged by hand with the suite line, or without
  `--gated-sha`.
- The condition is quoted, not checked. Nothing verifies that the full-suite line it names exists before the merge.
  `--gate-rc 0 --suite` is the caller's attestation, as before.
- A ruling whose condition sits in its header line, or uses a word other than "merge", reads as "no condition line".
