# HANDOFF rotation on PreCompact, and CHECK handoff-size (2026-12-20)

**Order:** Flow row 45b17c44, from the lead. A lane resumes after a compaction by reading its HANDOFF whole; three lane HANDOFFs
were measured at 1.96 MB, 722 KB and 213 KB.

**Suites:**
- `tests/test-handoff-rotate.sh` (97 checks): `scripts/lib/handoff_rotate.py hook` and its launch from `scripts/compact-guard.sh`.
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
- `tests/test-handoff-size-check.sh` (33 checks): `scripts/handoff-size-check.sh` on fixture files of exact sizes.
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
- `tests/test-compact-guard-hermetic.sh` (10 checks, new): the rotation that `compact-guard.sh` launches never reaches real state from a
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

**Not covered:**
- A writer that takes no lock and appends to the OLD file after the next rotation has replaced `.prev`.
- A second writer that changes the HANDOFF between the swap and the swap back (the `.conflict-*` branch: no test drives it).
- A SIGKILL at the hook's deadline between the archive step and the rename. The dedupe case above pins only what the next run does
  after it.
- A fsync that fails.
- A real compaction in a live lane session (no probe).
- The full `tests/run.sh` at this head (the lead gates it).
