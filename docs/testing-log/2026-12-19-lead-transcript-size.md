# 2026-12-19: CHECK lead-transcript-size and the lead rotation runbook

**The order:** Flow row 796d175e (2026-12-19 08:0x, due 2026-12-21 17:00). The lead's session transcript was 510 MB,
and an I/O stall report that morning measured 547 MB a minute read from the NVMe.

**What was added:**
- `scripts/lead-transcript-size-check.sh [--json]`. It warns over 300 MB and fails over 500 MB; both limits are set
  by env or config. The transcript is found by the session id in the lead record, never by the newest file. The
  record is `lead.session`, read through `scripts/lib/lead-record.sh`.
- `docs/CHECKS.md` row `lead-transcript-size`.
- `docs/LEAD-ROTATION.md`, the procedure the lead runs on itself.

**Suite: `tests/test-lead-transcript-size.sh`, 59 checks (57 at the first commit).** Every transcript is sparse (`truncate -s`), so nothing
real is written or read. It checks:
- ok, warn and fail, and the four edges (exactly a limit is not over it);
- limits from env, from config, and env over config;
- a bad limit, and a warn limit not below the fail limit, are a fail;
- no lead record, a record without a session id, a `session=` that is not an id, or a record others can write is a
  fail that says why, never an ok;
- a record whose id has no .jsonl is a fail that names the id, never an ok;
- **the positive control:** a 900 MB transcript of another session, newer than the lead's, is not reported. The same
  file IS reported once the record names it, so the instrument can see;
- a symlink, or a directory at the name, is refused;
- a session resumed in another directory is found by its id. Two copies of it are a fail, and the record's own
  project dir wins over the others;
- the three-segment line, the host suffix, `--json` items, an inherited `CHECK_LINE_JSON` ignored, a bad argument 22;
- the fixture holds no data blocks;
- the CHECKS.md row and the runbook exist, and the runbook says a teammate never kills or rotates the lead.

**Red first:** before the script existed, 50 of 56 failed. The 6 that passed were 4 absence checks and 2 checks of the fixture
itself.

**Mutants, each on its own small copy:**

| Mutant | Checks red |
|---|---|
| warn threshold never applied | 9 |
| fail threshold never applied | 4 |
| the newest file measured instead of the id's | 4 |
| a missing record reported as ok | 7 |
| a record whose transcript is missing reported as ok | 2 |

**Not covered:**
- No timer or units.
- The runbook's steps were not run against a live lead. They are commands to run, not a script with its own suite.
- A FIFO swapped in between the name check and the open would block the open: bash has no `O_NONBLOCK`. **Superseded by review round 1** (the open is O_NONBLOCK now).
