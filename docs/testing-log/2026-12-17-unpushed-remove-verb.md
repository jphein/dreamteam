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
- The live list is opened under the lock with O_NOFOLLOW and fstat'd. A symlink swapped in after the lock is refused and left as it
  was (remove 22, add 1; see the exit codes below).
- Exit codes of remove: 0 removed · 1 not listed (and nothing else) · 22 usage, the list or lock file refused or unreadable, the
  list changed during the edit, or a failed write, rename or sync · 75 the lock is held. add keeps 1 for the same refusals and
  failures: that is its documented contract since Part 1 and no other add outcome is 1 (3 listed, 4 refused), so it stays for
  compatibility. Before review round 1 below, remove returned 1 for these as well, which the docs did not say.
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
- **Count:** the full runner ran on the mutant host 2026-12-17 18:50:19 to 20:44:12 (126 mutants then): 110 red, 1 not red, 15 not applied.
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

## Review round 1 (cross-model, on the PR head 1ad27f1)

**What changed** (`scripts/lib/unpushed_allowlist.py`, `scripts/unpushed-local-only.sh`):
1. **Durability.** After `os.replace`, the list's directory is opened `O_DIRECTORY` and fsynced. Success is reported only after
   that. A failed directory sync is exit 22 for remove (the rename is done, so the list holds the edit, but it is not confirmed on
   disk). A write, rename or temp-creation failure (ENOSPC partway included) is handled, never a traceback: the temp file is
   removed, the original stays byte for byte, and the exit is 22 for remove, 1 for add.
   **Mode and ownership policy:** the replacement is a NEW file. It is `fchmod` 0600 on the descriptor, whatever the umask, and
   owned by the invoking user. The old file's mode, group, ACLs and xattrs are not preserved.
2. **One reading.** remove takes the hit from the single `parse_records` it rebuilds from (`accepted_in(recs)`). It no longer
   parses a second time through `accepted_records(old)`, so a path that resolves differently in a second parse cannot make remove
   delete a record that the first parse refused.
3. **Exit codes.** remove's refusals and failures are 22. See the rule above for why add keeps 1.

**Suite:** `tests/test-unpushed-allowlist.sh`, 97 checks (80 + 17 new; the unreadable-list check is skipped when run as root).
- **Red first:** the new file against the unchanged 1ad27f1 code gives 86 passed, 11 failed. The 11:
  - the symlink-after-lock loop for remove, now exact (rc 1, wanted 22);
  - the alias flip deletes the refused record;
  - the alias is resolved twice;
  - ENOSPC (a traceback, rc 1);
  - a symlinked list, an unreadable list, a symlinked lock file, and a swap after the read (each rc 1);
  - the mode under umask 0277 (0400);
  - the sync order (no directory fsync);
  - a failed directory sync (rc 0).
- **Green after the fix:** 97 passed, 0 failed. `tests/test-unpushed-bundle.sh` passes 188/0.
- **New fixtures, each with an exact exit code, exact surviving bytes (`cmp`) and no temp file left:**
  - an accepted record among a comment and refused rows that hold `\xff` (bad date, bad name, no reason) and an accepted
    unterminated record holding `\xff`, with a positive control that the file holds five 0xff bytes;
  - an alias/canonical duplicate pair, removed by either spelling;
  - the same pair under a deterministic realpath stub that answers the alias's first resolution truly and every later one with
    another repo (the alias must be resolved exactly once);
  - a write stub that writes half the temp file and raises ENOSPC (the original is unchanged; a marker proves the stub fired);
  - the four refusals above at exactly 22;
  - the replacement's mode and owner (0644 before, 0600 after, under umask 0277);
  - the order `fsync-file replace fsync-dir <inode of the list's directory>`, and a failed directory sync.
- The symlink-after-lock loop now requires exactly 1 (add) and 22 (remove), not just any nonzero exit.
- The 7 new checks that were already green at 1ad27f1 are coverage pins: the `\xff` fixture (3) and the plain alias pair (3) test
  behaviour the old code already had, and the ENOSPC positive control (1). The `\xff` fixture was shown red by hand with mutant
  127 on a scratch copy: 96 passed, 1 failed, only that fixture (0xff came back as EF BF BD). The alias pair is pinned by mutant
  128, which has not been run yet.

**Mutants** (`tests/perturb-unpushed-allowlist.sh`, 134 now; numbers at this head). Mutant 76, "remove touches refused records",
is repointed to the `accepted_in(recs)` line. Nine are new, one per new rule, and each was checked to apply and compile:
- 126 remove reads the list twice;
- 127 remove re-encodes the kept lines;
- 128 duplicates judged by spelling, not resolved path;
- 129 remove's refusals are exit 1;
- 130 a failed write escapes as a crash;
- 131 a failed write leaves its temp file;
- 132 replacement mode left to the umask;
- 133 directory not synced after the rename;
- 134 a failed directory sync reported as success.

Only 127 has been run so far (by hand, red). The rest are run by the runner on the mutant host.

**The remove-specific subset versus the full runner.** The acceptance check for this PR is the remove subset,
`PERTURB_ONLY="76 77 78 126 127 128 129 130 131 132 133 134"`, which must come back all red. The FULL runner does not pass at this
head and is not an acceptance check here: its last line requires zero not-red and zero not-applied mutants. A pattern-presence
pass at this head (each mutant applied in memory, no suite run) finds these 14 stale mutants whose patterns are absent:
- 61 .git identity not compared;
- 86 allowlist inside the checks dir accepted;
- 87 allowlist inside the state dir accepted;
- 88 hard link to a state file not compared;
- 90 allowlist path not resolved through symlinks;
- 91 collision guard first: disabled;
- 92 guard and publication wrapper both absent;
- 97 unresolvable allowlist path ignored;
- 98 CHECK believes a bundle on git bundle verify alone;
- 99 the pack trailing checksum is not compared;
- 103 the newest bundle file counts even when it is invalid;
- 104 invalid files take retention slots;
- 107 pack validation open can block on a FIFO;
- 108 pack validation follows a symlink.

Mutant 115, "invalid/ as a symlink is followed", applies but was NOT RED in the 2026-12-17 run. All 15 are the same on main and
none is a remove mutant. They are repointed in their own test-only PR. (The mutant numbers quoted earlier in this entry are from
the 2026-12-17 file and have shifted since.)

## Review round 2 (xreview on c348fe6: MERGE-AFTER-FIXES, items 2 to 4)

- **Item 2.** `cmd_remove` returned 4 when the target path could not be resolved; remove's documented outcomes are 0, 1, 22 and 75,
  so it is now 22.
- **Item 3.** `locked_edit` waited and answered 75 ("the lock is held") for ANY error from the lock call. Now only contention
  (`EWOULDBLOCK`, `EAGAIN`) is waited out; any other error (for example `ENOLCK`) is the verb's failure code: 22 for remove, 1 for add.
- **Item 4.** Remove had no injection for temp creation, the temp file's fsync or the rename.
- **Red before, green after** (`tests/test-unpushed-allowlist.sh`): 97 passed before; 106 passed, 0 failed after. Run against the
  c348fe6 library with the new tests: 103 passed, 3 failed in four of five reruns (the unresolvable target answered 4; remove with
  `ENOLCK` answered 75; add with `ENOLCK` answered 75 instead of 1). The one run that read "102 passed, 4 failed" had a 4th failure that
  was NOT the library: a flaky older check, "a record ending in jp\r\n was accepted", which also failed once in six runs on the
  fixed library as "missing refusal 'line 1 refused: bad date'" (the refusal text was in the output). Cause: the suite runs with
  `pipefail`, and `printf ... | grep -q` can fail on SIGPIPE when grep exits on its match before printf writes its newline.
  Fixed in round 3 by reading the variable with a here-string (`grep -q ... <<< "$out"`) in every such check; four runs after the fix: 111/0 every time.
  The temp-creation, temp-sync and rename injections already held at 22 on c348fe6: coverage pins, not red-first.
- **New fixtures** (driver `drv2.py` gained `DRV_REALPATH_RAISE`, `DRV_FLOCK_ERRNO`, `DRV_MKSTEMP_FAIL`, `DRV_FILESYNC_FAIL`,
  `DRV_REPLACE_FAIL`), each with exactly the named exit code, the original byte for byte (`cmp`) and no temp file left:
  an unresolvable target (22) with a negative control (the same unlisted path resolving normally is 1); `ENOLCK` for remove (22,
  no "lock is held" message) and for add (1); a genuinely held lock for remove (75); and the three write-path injections for remove (22).
  A final negative control runs the same driver with no injection and removes the record.
- Not run: the 12-mutant acceptance subset (item 5) and any new mutants for items 2 and 3; the full suite. Only this suite was run.

## Review round 3 (xreview on 95402f3: MERGE-AFTER-FIXES)

- **Lock descriptor.** The lock-acquisition loop moved into `_take_lock`, called inside the `try/finally` that closes the
  descriptor, so the 75 return and the non-contention return both close it. Test: an in-process `locked_edit` with a failing lock
  call must return 22 (`ENOLCK`) or 75 (`EWOULDBLOCK`, wait 0) and leave the process's open descriptors unchanged. Red on 95402f3
  (one descriptor left open in both), green now.
- **Failures that escaped as exit 1.** A `DREAMTEAM_UNPUSHED_LOCK_WAIT` that is not a number, and a resolution error from a
  configured root while `parse_records` judges the list (any `ValueError` or `OSError` out of the verb's judging step), are now the
  verb's failure code: 22 for remove, 1 for add. Tests: remove with a bad wait value (22, no traceback, list unchanged), add with a
  bad wait value (1; this one already held, a coverage pin), remove with an unresolvable root (22). The two remove tests are red on 95402f3 (rc 1, a traceback).
- **Perturb runner.** With `PERTURB_ONLY` set, the runner first runs all three suites unmutated and stops ("BASELINE NOT GREEN") if
  any is red; at the end it requires that every distinct selected id was selected and reported (red, not red or not applied),
  else "SELECTION NOT RUN IN FULL" and a non-zero exit. Whole-run mode is unchanged. NOT RUN: the runner changes were only syntax-checked
  (`bash -n`), because mutants and the commits suite are frozen.
- Suite: 106 before, 111 passed, 0 failed after. Not run: the bundle and commits suites, any mutant, the 12-mutant subset.

## Review round 4 (xreview on 96180db: MERGE-AFTER-FIXES)

- **PERTURB_ONLY validation.** Before any suite runs, every token must be a canonical positive integer (no sign, no leading zero,
  no suffix) no larger than the number of mutants the runner declares; anything else exits 2 with "refused, nothing was run".
  The ids are then de-duplicated exactly (they were counted with `sort -un`, which let "76 76junk" collapse to one id).
- **Runner controls** (in `tests/test-unpushed-allowlist.sh`; the real runner's header and footer around two stub mutants, a stub
  library and stub suites, so no real mutant runs; `PERTURB_RUNNER=<file>` points the section at another runner): a whole run, a valid
  selection ("baseline green", red 2), a duplicate selection ("2 2 1 2", red 2), seven refused selections ("1 2junk", "0", "01", "3",
  "-1", "1,2", "+1": exit 2, no baseline run), and a red baseline (exit 1, "BASELINE NOT GREEN", no mutant reported).
  Against the round-3 runner (96180db) the seven refusals are red (7 failed, 115 passed); the whole-run, valid, duplicate and
  red-baseline controls already held there and are coverage pins.
- **Remaining pipe-to-grep checks.** The last `printf '%s' "$out" | grep -q "tab or newline"` and the `status | grep -q "refused"`
  in the control-character loop are here-strings now; the only pipes into grep left in the file are `grep -c` counts (no early exit).
- Suite: 111 before, 122 passed, 0 failed after. Still not run: the 12-mutant acceptance subset, the bundle and commits suites.

## Review round 5 (xreview on 5a50075: MERGE-AFTER-FIXES, one item)

- **Glob expansion before validation.** `for tok in $PERTURB_ONLY` and the unquoted `sort -un` pipe expanded a token such as `*` to
  the file names in the current directory, so `PERTURB_ONLY='*'` run from a directory holding only a file named `1` passed as id 1.
  The runner now turns globbing off (`set -f`), splits the value into an array with `read -ra`, validates the quoted elements and
  de-duplicates those.
- **Control** (`tests/test-unpushed-allowlist.sh`, the runner-control section): `PERTURB_ONLY='*'` from a directory holding files `1`
  and `2`, with a stub suite that writes a marker if invoked; must exit 2, say "refused, nothing was run" and leave no marker.
  Against the 5a50075 runner it is red (exit 0, the suite ran): 122 passed, 1 failed. Now 123 passed, 0 failed.
- Still not run: the 12-mutant acceptance subset, the bundle and commits suites.

## Review round 6 (xreview on 337a7c9: MERGE-AFTER-FIXES, one item)

- **Only the first line was read.** `read -ra _ids <<< "$PERTURB_ONLY"` stops at the first newline, so `$'76\njunk'` ran 76 and
  `$'76\n77'` ran only 76. The value is now split whole: with globbing off, `_ids=( $PERTURB_ONLY )` under `IFS=$' \t\n'`
  (restored afterwards), then validated and de-duplicated as before.
- **Controls** (runner-control section of `tests/test-unpushed-allowlist.sh`): a two-line selection `$'1\n2'` runs both ids (red 2);
  a valid first line followed by an invalid token (`$'1\njunk'`, `$'1\n3'`, `$'1\n0'`, `$'1\n*'`) exits 2, "refused, nothing was run",
  with no suite marker. Against the 337a7c9 runner five are red (the two-line selection ran one id; the four invalid selections
  ran the first line and exited 0): 124 passed, 5 failed. A tab/space/trailing-newline separator control already held there (coverage pin).
  Now 129 passed, 0 failed (three runs).
- Still not run: the 12-mutant acceptance subset, the bundle and commits suites.
