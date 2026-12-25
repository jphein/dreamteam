# 2026-12-19: CHECK lane-transcript-size and the lane rotation runbook

**The order:** Flow row 796d175e, widened 2026-12-19 10:1x from the lead to every lane (due 2026-12-21 17:00). Four
transcripts on the fleet host were over 1 GB that morning, and each re-read fed an NVMe stall.

**What was added:**
- `scripts/lane-transcript-size-check.sh [--json]`. Every lane record of this host in the lane registry, parked lanes
  included, is measured by its session id. It warns over 300 MB and fails over 500 MB; both limits are set by env or
  config (`.laneTranscript`, apart from the lead's `.leadTranscript`). A lane that cannot be judged makes the line fail.
- `scripts/lib/transcript-size.sh`: the measurer, moved out of `scripts/lead-transcript-size-check.sh` so the lead
  check and the lane check find and measure a transcript the same way. The lead check's lines are unchanged.
- `docs/CHECKS.md` row `lane-transcript-size`.
- `docs/LANE-ROTATION.md`, the procedure a lane runs on itself: long jobs first, a handoff, a fresh session through
  `lane-launch.sh`, a probe, a pane swap, the record rewritten, and the old session ended by the new one.

**Suite: `tests/test-lane-transcript-size.sh`, 63 checks.** Every transcript is sparse (`truncate -s`). A fake
registry listing is used for most cases, and one block runs the real `lane-registry.sh` on a private registry dir. It
checks:
- ok, warn and fail, and the four edges (exactly a limit is not over it);
- several lanes over a limit are named largest first, and the fail and warn groups are both named;
- a lane with no session id, no transcript of its id, a symlink or a directory at the name, or two transcripts of its
  id is "not judged" and a fail, never an ok;
- **the positive control:** a 900 MB transcript of another session, newer than the lane's, is not reported. The same
  file IS reported once the listing names it;
- a session resumed in another directory is found by its id, and the record's own project dir wins;
- a registry that cannot be listed (exit 1 with no line, or no registry script) is a fail; refused records are a
  warn, and ride on a fail; no lane registered is ok and says so;
- limits from env, config, env over config; the lead's `.leadTranscript` limits do not apply to lanes; bad limits fail;
- the real registry: two records read, the parked one judged;
- the three-segment line, the host suffix, `--json` items (an unknown lane as `unknown`), an inherited
  `CHECK_LINE_JSON` ignored, a bad argument 22, no items temp file left;
- the CHECKS.md row and the runbook exist; the runbook keeps the old session until the new one answers, and deals with
  long jobs first.

**The lead suite after the move into the lib:** `tests/test-lead-transcript-size.sh` 59 passed, 0 failed.

**Red first:** before the docs existed, 4 of 63 failed (the four docs checks); the script's checks were written with it.

**Mutants, each on its own copy of the tree:**

| Mutant | Checks red |
|---|---|
| fail limit `-gt` made `-ge` | 1 |
| the lib's symlink refusal dropped | 2 |
| a lane without a session id skipped silently | 4 |
| lanes ordered by name, not size | 1 |
| a registry that cannot be listed falls through | 2 |
| two transcripts of one id accepted | 1 |

**Live read, 2026-12-19 10:2x, on the fleet host (checks dir redirected to a scratch dir, nothing published):**
`fail`, 7 of 8 lanes over 500 MB (the largest 1319 MB), 1 over 300 MB. The sizes matched a by-hand `stat` of each
record's transcript.

**shellcheck** (`-S warning`): clean on the check, the lib, the lead check and the new test.

**Not covered:**
- No timer or units.
- The runbook's steps were not run against a live lane. They are commands to run, not a script with its own suite.
- A FIFO swapped in between the name check and the open would block the open: bash has no `O_NONBLOCK` (as in the lead
  check). **Superseded by review round 1** (the open is O_NONBLOCK now).

**Superseded by review round 2 (the other-window path was removed; what follows is history).**

**Added after a live rotation (2026-12-19):** one lane rotated by starting its new session in a second window,
without the pane swap. The SessionStart hook left the record on the old pane, because that pane still held the
lane's interactive session (`lane-registry.sh` hook rules). Nothing re-pointed it after the old window exited, so
the record was rewritten by hand. The runbook now has a section for this path, with the hand record step and why the
hook does not do it. Check 13 pins that section (the suite is 64/64); against the doc before this change it is red.
The section's command block passes `bash -n`.

## After review round 1

- The runbooks' rollback blocks are now run as written by `tests/test-rotation-runbooks.sh` (38 checks, a private tmux
  server, sleepers for the two sessions); the helpers they source are `scripts/lib/rotation.sh`.
- The transcript is opened O_NOFOLLOW|O_NONBLOCK from its project dir's descriptor (suite now 79 checks, the lead's 61).
- 15 mutants on copies, each red.

## After review round 2

- A pane that cannot be judged is no longer read as empty; a dir a shared group can write is refused; the largest
  lane is chosen by bytes; rotating into another window is documented as not supported.

## After review round 3

- The threat model is stated: single-user lane hosts, a size measurement, not a boundary against hostile local users.
  An access ACL on the project dir is refused.
- No whole tmux session is killed: `rotation_retire` judges every pane and kills the judged ones by id.
- A first probe needs a nonempty new id.

## After review round 4

- `rotation_retire` reads each judged pane's pid and start time again before killing it, the kill is guarded by the tmux
  server, and a session that still has panes afterwards is an incomplete retirement (rc 1) for every caller.
- Step 9's block is now run by the suite, with `systemctl` stubbed.

## After review round 5

- The kill's server-side condition also needs the window to be in no other session (`window_linked` 0), so a link made
  after the reads refuses. The start-time parser has its own test with spaces and parentheses in the command name.
