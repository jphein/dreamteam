# 2026-12-17: unpushed-local-only.sh remove, back as its own change

**The order:** Flow row 78c0618e (issue 372 follow-up): bring back the `remove` verb that Sen cut from Part 1 (PR 375, ruling
2026-12-10 20:17: "the tail is the surface"), with the narrowed contract in the docstring and the tests. The patch was saved at the
cut (`git diff -R` at the Part 1 head f4e4bfa) and is applied here on top of Part 2 (#385). Three of its files had moved since
(CHECKS.md row, the helper's docstring and dispatch, the mutant list) and were merged by hand. `docs/TESTING-LOG.md` is frozen, so this
entry replaces the patch's edit of that file.

**The rule now** (`scripts/unpushed-local-only.sh remove <path>`, `scripts/lib/unpushed_allowlist.py cmd_remove`):
- One ordered reading (`parse_records`) is used by the reader, by add's duplicate check and by remove. The first valid record for a
  resolved path is the accepted one. remove deletes only that record, and a later refused duplicate stays byte for byte.
- Every line keeps its own terminator (`split_keepends`), and the file is rebuilt by concatenation. An unterminated last record, CRLF
  (refused) lines, blank lines and comments are unchanged.
- Existing records are validated (`check_line`) before any `realpath`, so a NUL path or a bad date blocks nothing and is never a
  duplicate.
- The live list is opened under the lock with O_NOFOLLOW and fstat'd. A symlink swapped in after the lock is refused (22) and left as
  it was.
- Exit codes: 0 removed · 1 not listed · 22 usage or a refused list.
- **Contract (narrowed, kept from review round 5 of Part 1):** the lock covers cooperating runs of this helper. An external same-user
  swap, or a writer that does not take the lock, between the final lstat and `os.replace` is outside the contract. The identity check
  narrows that window and cannot close it; the replace then wins, the swapped-in content is overwritten and never merged, and no temp
  is left. One deterministic test pins this (the driver wraps `os.replace`).

**Suite:** `tests/test-unpushed-allowlist.sh`, 80 checks.
- **Red first:** the same file run against main 520878a fails 14, all of them remove cases (verified 2026-12-17 18:3x).
- The remove cases:
  - remove and list;
  - remove of an unlisted path is 1;
  - 8 concurrent removes leave no line;
  - byte-for-byte `cmp` cases: the unterminated last record, a middle record, the first record, the only record (terminated and not),
    and refused, blank, comment and unterminated-tail lines left untouched;
  - the NUL path / bad date / malformed line list, with realpath forced to raise;
  - the duplicate pair;
  - the symlink-after-lock swap.
- `tests/test-unpushed-bundle.sh` (188) and `tests/test-unpushed-commits.sh` (477) pass.
  - One comment in the bundle suite no longer says there is no remove verb.
  - One fixture in the bundle suite is stronger (see mutant 14 below).

**Mutants:** `tests/perturb-unpushed-allowlist.sh`.
- The Part 1 mutant "remove verb still answered" is dropped (it pinned the cut).
- The patch's remove-only mutants are back:
  - remove touches refused records;
  - remove rebuilds with newline joins;
  - line terminators dropped on split.
- Two mutants from main did not test anything; both are fixed here.
  - **Mutant 10, "stale bundle not noticed":** NOT APPLIED. Its pattern (`... not in heads):`) no longer exists, because the lib now
    reads `stale = ... not in adv.values()`. It is repointed to that line (`stale = False`).
  - **Mutant 14, "prune takes foreign files":** NOT RED on main 520878a too (bundle suite 188/0 with the mutant applied). The
    keep-two fixture `<stem>-2020.bundle` was an empty file. bundle-ok calls an empty file invalid, so it was left in place whether
    or not the glob matched it. The fixture is now a valid r1 bundle (a copy of the first one), so only the name keeps it out of the
    prune. With `PERTURB_ONLY=14` the mutant is red, and the bundle suite still passes 188/0.
- **Count:** the full runner ran on serialhub 2026-12-17 18:50:19 to 20:44:12 (126 mutants then): 110 red, 1 not red, 15 not applied.
  The 16 non-red lines were each re-read:
  - One was a duplicate: "refused records counted as listed" stood twice. The patch's form (`accepted_records`, the helper this
    lib now uses) is red. Main's form (`parse_records(...) if rec is not None and rec[3] is None`) no longer matches and is
    dropped, so the file now holds 125. With `PERTURB_ONLY=80` the kept form is red.
  - The other 14 not-applied mutants, and the not-red one ("invalid/ as a symlink is followed"), are the same on main 520878a.
    The same patterns are absent there (checked by a presence pass over main's runner and files), and with `PERTURB_ONLY=113`
    main's copy of that mutant is NOT RED.
  - Eight of them were already absent at the Part 2 head 9ba25d9: PR 379 re-ran only each round's new mutants. Seven more went
    stale with #395.
  - None of the 15 is a remove-verb mutant. They are repointed in their own test-only PR, not here.
  - The remove-verb mutants (remove touches refused records; rebuilds with newline joins; terminators dropped on split) and
    repointed mutants 10 and 14 are all red in this run.

**Not covered:** an external writer that does not take the lock (outside the contract, above); the CHECK's reading of a list edited by
remove is the same reader as for add, not tested again here.
