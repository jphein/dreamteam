# HANDOFF rotation on PreCompact, and CHECK handoff-size (2026-12-20)

**Order:** Flow row 45b17c44, from the lead. A lane resumes after a compaction by reading its HANDOFF whole; three lane HANDOFFs
were measured at 1.96 MB, 722 KB and 213 KB.

**Suites:**
- `tests/test-handoff-rotate.sh` (143 checks at the round 3 fixes; 138 at round 2; 126 at round 1; 97 at first): `scripts/lib/handoff_rotate.py hook` and its launch from `scripts/compact-guard.sh`.
  Hermetic: the config and this host's overlay, a lane registry written through `scripts/lane-registry.sh record`, the HANDOFFs and
  the log are in one temp dir; host names and the clock are fixed (`DREAMTEAM_HOST`, `DREAMTEAM_CHECK_HOST`, `DREAMTEAM_HANDOFF_NOW`).
  It pins:
  - one rotation keeps exactly the RESUME block; the archive is one marker line (with the sha256 of the moved text) plus the moved
    text, byte for byte. The fixture has a level-3 heading and a fenced `## ` inside the block, a byte that is not UTF-8 and no final
    newline in the moved text.
  - the HANDOFF keeps its mode and a new archive takes it; no temp file is left behind; a clean rotation writes nothing to stderr.
  - a second rotation with nothing new changes nothing. After a new block on top, the old block is appended once, after a newline,
    under its own marker.
  - a run that stopped after the archive step (the archive already ends with this text under a marker with its sha) is not appended
    twice. Negative control: the same text under a marker with another sha is appended.
  - files left untouched, with no archive and one logged line: no RESUME heading; a first `## ` heading that is not RESUME; no `## `
    heading at all; a RESUME heading inside a fence.
  - a title above the RESUME heading is kept with the block.
  - over the line limit (205 lines): the block is kept whole, the rest is moved, and a warning goes to the log and to stderr. Exactly
    200 lines gives no warning. The limit is a setting, and the default (200) is what the base fixture uses.
  - the archive cannot be written (a read-only archive file, a read-only directory): the HANDOFF is untouched and rc is 0.
  - a flock held by another process: the file is skipped. Negative control: once the lock is released, the same file rotates.
  - between the archive write and the replace (a tests-only pause, `DREAMTEAM_HANDOFF_ROTATE_PAUSE`):
    - the archive is emptied: the HANDOFF is untouched ("does not hold the moved text");
    - the HANDOFF is written: it is left as the writer left it, and the archive holds the copy.
  - two registry records with one session id: ambiguous, so nothing is rotated.
  - refused: a symlinked HANDOFF (its target is untouched), a symlinked archive (its target is untouched), a FIFO (no hang).
  - unlisted files are never touched: another HANDOFF in the same dir; lane b's file while lane a compacts; a session that is not a
    registered lane; a lane with nothing listed.
  - config: disabled; an invalid overlay; a listed `CLAUDE.md`, relative path, archive name or path with `..` is refused as config.
  - fail open: a payload that is not JSON, or one with no session id, gives rc 0.
  - through `compact-guard.sh`: PreCompact rotates and still prints the snapshot systemMessage. PostCompact does not rotate. A
    failing rotation gives rc 0, exactly one `compact-guard: handoff rotation:` stderr line, and the message is still printed.
- `tests/test-handoff-size-check.sh` (35 checks at the round 1 fixes; 33 at first): `scripts/handoff-size-check.sh` on fixture files of exact sizes.
  - Under (12000 bytes) and AT (150000) the limit is ok; over (150001) is warn.
  - The line names lane, file and KB, and says "no RESUME heading at the top: not rotated" for a file the rotation cannot touch.
  - One line with three segments.
  - `warnKB` is a setting, and its default (150) is pinned with a config that has no section.
  - fail, never a zero: missing, symlink, directory, nothing listed, an invalid overlay, a limit that is a string, a listed name
    that is not `HANDOFF*.md`. fail wins over warn and still names the files over the limit.
  - The name carries the host off familiar; a bad argument is 22; a line that cannot be published is 1; `--json` writes the sidecar.
  - The units verify (`systemd-analyze`, with a broken timer as the positive control), and the CHECKS.md row exists.
- `tests/test-compact-log.sh` check 15 (no `timeout` on PATH): the hook now prints two can't-start lines, one per launcher (compaction
  log, HANDOFF rotation), each counted exactly once. Before, it expected one line in all.
- `tests/test-compact-guard-hermetic.sh` (24 checks at the round 3 fixes, five suites; 20 at round 2; 19 at round 1; 10 at first, new): the rotation that `compact-guard.sh` launches never reaches real state from a
  suite. Each suite that runs `compact-guard.sh` (test-compact-log, test-lifecycle, test-palace, test-handoff-rotate) is run
  STANDALONE on a copy of the repo, shaped like a lane host: a temp HOME, an overlay for the host that lists a lane HANDOFF, and no
  DREAMTEAM_* seam inherited. Each must leave `$HOME/.claude/state/dreamteam/handoff-rotation.log` absent and the listed HANDOFF
  unchanged.
  - Positive control: the rotation run directly in that environment does write that log.
  - A last check fails when a suite that names `compact-guard.sh` is missing from the list.
  - The fix: test-compact-log, test-lifecycle and test-palace now export `DREAMTEAM_HOST=dreamteam-test` (as `run.sh` does; no
    overlay of that name exists), a temp `DREAMTEAM_LANE_REGISTRY` and a temp `DREAMTEAM_HANDOFF_ROTATE_LOG`.
  - Red first: before the fix the check was 6 passed, 3 failed. All three suites wrote "the hook payload has no session id" to the
    temp HOME's log.

**Red first:** the two new suites were run against main (no rotation, no CHECK): test-handoff-rotate 44 passed, 53 failed (the 44 are checks that something stays untouched, which main trivially does); test-handoff-size-check 5 passed, 28 failed.

**Mutants:**
- `tests/perturb-handoff-rotate.sh`: 35 of 35 RED, 0 not applied. 32 on `handoff_rotate.py`, 3 on `compact-guard.sh`. It runs
  three at a time (`PERTURB_JOBS`), each on its own copy, after a green control on the unmutated copy. A mutant whose anchor is not
  found once, or that does not parse, counts as NOT APPLIED and fails the harness.
- `tests/perturb-handoff-size-check.sh`: 20 of 20 RED, 0 not applied. 14 on the CHECK script, 6 on `measure`.
- `tests/perturb-compact-guard-hermetic.sh`: 4 of 4 RED, 0 not applied. 4 mutants: one per suite drops its seam line, and one adds a suite that
  names `compact-guard.sh` without being in the list. Each mutant runs only the suite it touches (`HERMETIC_SUITES`).
- Every runner sets `PYTHONDONTWRITEBYTECODE=1` and a fresh `PYTHONPYCACHEPREFIX`, and every Python the suites start runs with `-B`.

**xreview #556 r1 fixes (items 1-3):**
- Item 1, the archive name: replaced or removed after the write leaves the HANDOFF untouched; replaced just before the swap
  writes the moved text to `<archive>.recovered-*` (8d, through the new tests-only pause `DREAMTEAM_HANDOFF_ROTATE_PAUSE_COMMIT`).
- Item 2, a writer after the second read: the commit is one `renameat2(RENAME_EXCHANGE)`; a HANDOFF replaced (mv) or appended in
  place just before the swap is swapped back and kept as the writer left it (8d). The old file stays as `.<name>.prev` (1).
- Item 3, the dedupe path: the accepted archive is fsynced before the trim (4, through `DREAMTEAM_HANDOFF_ROTATE_TRACE`).
- 13 checks red at 37ae8d1; suite 112 passed. Mutants: 7 new in `tests/perturb-handoff-rotate.sh` (42 anchors, each applies once).
- The gate's `test-perturb-bytecode.sh` red: both handoff runners now carry the exact rule line.
- Mutant "dedupe path not made durable" stayed green on the first run: check 4 matched the trace by substring, and the
  surviving `fsync archive dir` line contains `fsync archive`. Check 4 now compares the whole trace (`fsync archive`, then
  `fsync archive dir`). Red by hand on a copy with that mutant (111 passed, 1 failed); suite 112 passed at the new head.

**Round 1 fixes (xreview #556 r1 items 4-7, and what item 2 still left):** one commit, red first.
- Item 2, the rest: the next rotation replaced `.prev` without looking, so a writer that wrote into the old file after it was set
  aside lost that text then. (Superseded by the round 2 fixes below: the timestamp rule is gone.) Then `.prev` was replaced only when it is a plain file whose mtime is older than its ctime (a rename
  sets only the ctime); anything else is renamed to `.<name>.prev-<time>-<hex>` and kept. The old file is compared with what was
  split only after its rename to `.prev`, so a write before the rename is put back and a write after it is newer than the rename.
  After the swap nothing is unlinked: a directory at `.prev` used to fail the rename after the swap, log "HANDOFF untouched" of a
  trimmed HANDOFF and unlink the old file. Checks: a `.prev` written after it was set aside is kept whole (negative control: one
  nobody wrote is replaced, nothing set aside); a directory at `.prev` is set aside whole and the rotation completes.
- Item 4: a registry `list` that exits non-zero (a refused record, which may hold this very session id) rotates nothing; matching
  records are counted, not lane names (a registry stand-in prints two records of one lane: ambiguous; control: one record
  rotates). Project containment is NOT required, by design: the overlay list is the authorization (docstring, WHICH FILES).
- Item 5: wording. `timeout -k 1 3` bounds the rotation alone, adding up to about 4 s to a hook that has no overall deadline
  (`compact-guard.sh` comment, CLAUDE.md). No test: no behaviour changed.
- Item 6: the CHECK refused an 8-digit `warnKB` that the config takes (10000000 KB is now ok; 10000001 is refused as config).
  The header says what the CHECK writes: its own line and sidecar in the checks dir, never a HANDOFF, no network.
- Item 7: the hermetic check now runs each suite with the seams a caller may set INHERITED and pointing at traps (a config whose
  host overlays are FIFOs that mark a read, a registry log, the trace and both pause flags in a dir nothing may touch), requires
  rc 0 from each suite (its exit status was discarded), and `git init`s the copy (test-lifecycle's snapshot names the branch).
  The four suites clear those seams themselves. Refuted in part: the temp dirs under `${XDG_RUNTIME_DIR:-$HOME/.cache}` are the
  repo's convention (10 suites on main, 13 with this PR's), private `mktemp -d` dirs removed on exit; no state path is named.
- Red at ca403ba with the new tests: test-handoff-rotate 118 passed, 8 failed; test-handoff-size-check 34 passed, 1 failed;
  test-compact-guard-hermetic 13 passed, 6 failed (each of the three older suites read the inherited trap config; two of them
  also failed outright). Green at the fix: 126, 35 and 19 passed, 0 failed.
- Mutants: 9 new (4 rotation, 1 CHECK, 4 hermetic: one per suite drops its seam-clearing line), and 4 rotation mutants re-anchored
  to the changed code. Checked statically only (each applies exactly once, the mutated copy differs and parses): 46, 21 and 8.
  Not run yet.

**Round 2 fixes (xreview #556 r2 items 1, 2, and 5):** one commit, red first.
- Item 1: the round 1 timestamp rule is gone (a write then a chmod, or a `touch -m` to an older time, made a written `.prev`
  look reclaimable). Whatever is at `.prev` is always renamed to `.<name>.prev-<time>-<hex>` first, whatever its type or
  timestamps, and the old file takes `.prev` with `renameat2(RENAME_NOREPLACE)` (three tries, then it stops with the old file
  still named). Keeping the earlier `.prev` is routine now: logged, not on stderr. Checks: a `.prev` appended then chmod, and one
  appended then `touch -m` to 2023, each kept whole in a named file; the log names the kept file; silent on stderr. The round 1
  control "a .prev nobody wrote is replaced" is flipped: it is kept under a new name and `.prev` is the file just taken out.
- Item 2: a swap back leaves at `.prev` our trimmed copy (or another writer's file); it is renamed with RENAME_NOREPLACE to
  `.<name>.rollback-<pid>-<hex>` and kept, never unlinked (the `.conflict-*` branch is folded into it; the log says which it
  was). Checks: the two swaps back in 8d each keep the trimmed copy; a descriptor opened on the temp copy during the pause just
  before the swap (the inode a writer gets by opening the trimmed HANDOFF after the swap) is written through after the swap
  back, and that text is in a `.rollback-*` file.
- The only unlink left is the temp copy of the kept part, only before the swap (`tmp` is cleared at the swap and no longer
  set by the swap back). The other writes are O_EXCL creates (temp, recovery file), O_APPEND to the archive, and the tests-only
  pause flag.
- Accepted cost (docstring): `.prev-*` and `.rollback-*` files are kept forever; CHECK handoff-size measures only the listed
  HANDOFFs, so their growth is not measured.
- Item 5: `test-compact-guard-hermetic.sh` exports `HANDOFF_ROTATE_PY` and `COMPACT_GUARD_SH` pointing at trap scripts that
  mark when run, and its `lanehost` clears both; a positive control shows each trap marks. The repo copy's `git init` runs with
  `GIT_CONFIG_GLOBAL=/dev/null`, `GIT_CONFIG_NOSYSTEM=1` and every inherited `GIT_*` unset. The FIFO control has a 30 s timeout.
  The header now bounds the claim to the seams it names.
- Red at 5299594 with the new tests: test-handoff-rotate 131 passed, 7 failed (both item 1 data-loss checks, the log line, the
  flipped control, both item 2 checks of kept copies and the held-descriptor text). test-compact-guard-hermetic 19 passed, 1
  failed (test-handoff-rotate, for the same reasons). Item 5 by itself, on the 5299594 tree with its own suites and an inherited
  `HANDOFF_ROTATE_PY` trap: the old wrapper 6 passed, 1 failed (the trap ran); the new wrapper 8 passed, 0 failed (it did not).
- Green at the fix: test-handoff-rotate 138, test-compact-guard-hermetic 20, test-handoff-size-check 35, test-compact-log 37,
  test-lifecycle 100, test-palace 39; 0 failed.
- Mutants: in `tests/perturb-handoff-rotate.sh`, 3 new ("an earlier .prev is removed", "the timestamp rule is back", "the
  swap-back copy is unlinked"), the 2 timestamp-rule mutants of round 1 dropped (their rule is gone), and 3 re-anchored ("over the
  limit not on stderr", "old file not kept as .prev", "writer's file not put back"). In `tests/perturb-compact-guard-hermetic.sh`,
  1 new ("wrapper keeps HANDOFF_ROTATE_PY and COMPACT_GUARD_SH"); its runner now runs the copy's own wrapper so a rule of the
  wrapper can be mutated. Checked statically only (each applies exactly once, the mutated copy differs and parses): 47, 9 and 21
  (size-check, unchanged). Not run yet.

**Round 3 fixes (xreview #556 r3 items 1 and 4), after main was merged in:** one commit, red first.
- Item 1: `tmp` was set before the exclusive create, so when the temp name was already taken (a leftover of an earlier run killed
  after its swap, which was once the HANDOFF), the cleanup unlinked a file this run never created. The name is now assigned to
  `tmp` only after the O_EXCL open succeeds. Check 8h: the pid and the random suffix are fixed in-process to force the
  collision; the leftover is kept whole, the HANDOFF is untouched, and the run reports "HANDOFF untouched". Control 8i: the same
  in-process call with a free name rotates.
- Item 4: after the swap back renames `.prev` to `.rollback-*`, a later failure (the directory fsync) named `.prev` as holding the
  rest; the report now names the `.rollback-*` file. No test drives a failing fsync (see below).
- Main brought `tests/test-compaction-stamp.sh`, which runs `compact-guard.sh`: it now carries the same fixture host, temp
  registry and logs and the same seam unsets as the other suites, and `test-compact-guard-hermetic.sh` checks it (five suites).
- Red: test-handoff-rotate at 5437dfa with the new checks, 142 passed, 1 failed (the leftover was unlinked). The new wrapper with
  only test-compaction-stamp on the 5437dfa tree: 6 passed, 2 failed (it wrote the rotation log and read the inherited config).
- Green at the fix: test-handoff-rotate 143, test-compact-guard-hermetic 24, test-compaction-stamp 95, test-handoff-size-check
  35, test-compact-log 37, test-lifecycle 100, test-palace 39, test-testing-log 7; 0 failed.
- Mutants: 1 new in `tests/perturb-handoff-rotate.sh` ("a taken temp name is ours": `tmp` set with the name before the create).
  Checked statically (applies once, differs, parses); no existing anchor was on a changed line. Not run yet.

**Not covered:**
- A file created at `.prev` between the set-aside and the RENAME_NOREPLACE rename: the rename refuses and retries, but no test
  drives that race (a mutant that renames with replace there stays green, so none is listed).
- A filesystem with RENAME_EXCHANGE but not RENAME_NOREPLACE (it stops after the swap with the old file named `.rotate-*`).
- The branch where a step after the swap, or after the swap back, raises (it names where the files are and unlinks nothing): no
  test drives it.
- A second writer that changes the HANDOFF between the swap and the swap back (the "another writer's file" case: no test drives it).
- An archive replaced or truncated after its last check: the moved text is in `.prev` (and a recovery file when the check saw
  it), but archive text another process removed is not restored.
- A SIGKILL at the hook's deadline between the archive step and the rename. The dedupe case above pins only what the next run does
  after it.
- A fsync that fails.
- A real compaction in a live lane session (no probe).
- The full `tests/run.sh` at this head (the lead gates it).
