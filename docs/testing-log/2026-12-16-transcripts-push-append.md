# transcripts-push append mode (2026-12-16)

**Order:** Sen 2026-12-16 07:48, NVMe endurance step 2 ("transcripts out of Syncthing plus an rsync --append-verify shipper"),
approved as design; deploy after the palace freeze ends (09:45). Lane nebula-management.

**Why:** measured on familiar 2026-12-16, Syncthing wrote 442 of 501 MB per 60 s of the NVMe's writes. Syncthing (like the
shipper's default mode) writes a whole new copy of a file and renames it over the old one on every update. One 435 MB
transcript was rewritten 7 times in 10 min (3.05 GB).

**Suite:** `tests/test-transcripts-push-append.sh` (new; 23 checks at round 1, 43 at round 2, 50 at round 3, 62 at round 4, 76 at round 5). It is hermetic: a temp share with a stub mountpoint, and
a logging shim in front of the real rsync. It pins:
- **Control (default mode):**
  - a grown transcript is replaced by a new copy (its inode changes);
  - rsync gets `--partial-dir` and `--no-whole-file`, the 300 MB cap reaches it, and the partial directory exists;
  - the 120 s quiet period holds a fresh file back.
- **Append mode (`TRANSCRIPTS_APPEND=1`):**
  - the same grown file is updated in place: same inode, content equal, and the old part unchanged;
  - rsync gets `--append-verify` and neither of the default mode's two flags;
  - no partial directory is created;
  - `--max-size=999999M` (the cap is lifted), and a file changed just now is sent (no quiet period);
  - a given `TRANSCRIPTS_MAX_MB` or `TRANSCRIPTS_QUIET_S` still wins;
  - a destination copy whose start differs is resent whole by rsync's verify and ends equal;
  - a destination copy that is longer is left as it is (rsync's `--append` rule, stated as a limit);
  - `yes`, `2`, `true`, ` 1` and `-1` are each a fail line, and `0` is the default mode.

**Mutants:** `tests/perturb-transcripts-push-append.sh` A1 to A36, all red at round 5 (since round 4 the runner makes each mutant by literal replacement). An unchanged copy runs first as the control and
stays green.
- A1: whole-file flags in append mode. Red on the inode check, and also on the longer-copy check.
- A9: `--append` without the verify. Red on the flags check, and also on the different-start resend.
- The others: cap not lifted, quiet period not lifted, any mode value accepted, partial directory made in append mode, a
  given cap ignored, a given quiet period ignored, append mode on by default.

**Round 2 (xreview #474 r1 HOLD):**
- **The finding:** an append pass never looks again at a destination copy that is the same size or longer, so a rewrite, a cut, or
  a repair stopped halfway would stay wrong.
- **Evidence on the source side:** Claude Code appends. This session's transcript was past 40 compactions on 2026-12-16 and still
  began with its 2026-11-18 records.
- **Fix, a verify pass:** every 24 h (`TRANSCRIPTS_VERIFY_H`, 0 = never) the pass copies with `--checksum` and the partial
  directory. Each copy that differs is replaced by a new file renamed over it (atomic for a reader). The stamp is renewed only
  when the pass covered every file (rsync exit 0, nothing left unstarted, none over the cap); a symlinked stamp is replaced,
  never followed.
- **New checks:**
  - an append pass leaves a same-size wrong copy and a longer copy alone (the control);
  - the verify pass repairs both, with a new inode;
  - the line says "verify pass";
  - the stamp is renewed, after which the pass appends again;
  - with no stamp the pass verifies;
  - a failed verify keeps the old stamp, and the next pass verifies again;
  - a file over the cap keeps the old stamp;
  - `VERIFY_H=0` never verifies;
  - a symlinked stamp's target is untouched;
  - the default mode never verifies;
  - an empty `TRANSCRIPTS_APPEND`, and bad `TRANSCRIPTS_VERIFY_H` values, are fail lines.
- **Tail-only writes are measured now, not inferred from the inode.** The rsync shim records its child's total `write()` bytes
  (`/proc/<pid>/io` wchar, which counts reaped children). Positive control: the default mode wrote 446,614 bytes for a
  439,113-byte file. Append mode wrote 896 bytes for the same file grown by 211.

**Round 3 (xreview #474 r2 HOLD):**
- **Append passes run `--append`, not `--append-verify`.** `--append-verify` resends a file in place when its whole-file check
  fails, which rewrites bytes a reader may already have read, and a resend stopped halfway leaves a copy that is no prefix
  of its source. It also reads both whole files every time a file grows. `--append` only adds at the end, so the verify pass
  is the one repair, and it repairs by rename.
  - New check: a wrong-start copy keeps its first bytes and its inode, and only grows to the source's size. The verify pass
    then makes it equal.
  - Mutant A9 is now "`--append-verify`".
- **A file over the cap no longer keeps the verify pass due.** Before, every pass verified, copying whole files, while that
  file stayed big.
  - New checks: the stamp is renewed and the file is still named; the next pass appends.
  - Mutant A15 is now "over the cap keeps it due".
- **The verify pass is one rsync over the whole list.** The pass budget only stops new batches, so it can never cut a
  verify pass short and make it restart from the top.
  - New check: batch 0 MB and budget 1 s give 1 call. Control: an append pass with batch 0 MB makes one call per file.
  - Mutant A20.
- **`TRANSCRIPTS_VERIFY_H` refuses a leading zero** (`010` would be octal 8; `08` is an arithmetic error).
  - Mutant A21.
- **Seen, not changed here:** the older settings (`TRANSCRIPTS_MAX_MB`, `_QUIET_S`, `_PASS_BUDGET_S`, `_BATCH_MB`,
  `_RSYNC_TIMEOUT`, `_DEST_TIMEOUT`) accept a leading zero the same way. That predates this PR and is left as a friction row.

**Round 4 (xreview #474 r3 HOLD):**
- **The findings:**
  - a verify pass longer than the unit's 45-minute limit restarted from the top: starvation, and append passes locked out;
  - rsync exit 24 (a file vanished) kept it due every pass;
  - a stamp that could not be written read as ok.
- **The pass is now a verify cycle.** Every pass appends first, then checks ONE chunk: the next files by name (C order) after a
  saved cursor, up to `TRANSCRIPTS_VERIFY_CHUNK_MB` (2048; at least one file), in one rsync.
  - Exit 0 or 24 moves the cursor (a vanished file has nothing left to check).
  - Any other end keeps the cursor, so the next pass checks the same chunk again.
  - With nothing left after the cursor the cycle is complete: the stamp is written and the cursor removed.
  - A cursor or stamp that cannot be written is a warn.
  - State paths are never followed as symlinks.
- **New checks:**
  - chunk 0 MB runs one pass per file (10 passes for 10 files), and every pass also appended;
  - the chunks named every file once, in name order;
  - wrong copies at both ends of the order are repaired;
  - a failed chunk keeps the cursor and warns, the next pass checks it again, and then the cursor moves;
  - exit 24 moves the cursor;
  - an unwritable stamp (a directory) warns;
  - a symlinked cursor starts the cycle from the first name and leaves its target untouched;
  - a cycle with a file over the cap completes, and the next pass only appends;
  - bad `TRANSCRIPTS_VERIFY_CHUNK_MB` values are fail lines.

**Round 5 (xreview #474 r4 HOLD):**
- **The findings:**
  - a single slow file was retried forever;
  - the chunk's partial directory was made before the appends, so a failure of it blocked them;
  - any append failure blocked every chunk;
  - an unchecked sort or chunk-list write could advance or complete a cycle;
  - a cursor that could not be removed went unsaid.
- **The fixes:**
  - each chunk is bounded by `TRANSCRIPTS_VERIFY_CHUNK_S` (1200 s, inside the unit's 45 min);
  - a chunk gets at most two tries a cycle (`transcripts-push.verify-retry`): a second failure of the chunk starting at that name
    moves the cursor past it, and the line names it;
  - the partial directory is made inside the chunk step, after the appends;
  - a chunk runs whatever the appends returned, except when the destination was out of reach (rsync 10, 12, 30, 35, 255; said);
  - the sorted list is built whole and counted against the list, and the chunk file is counted, before any progress;
  - a cursor that stays after a complete cycle is a warn.
- **New checks:**
  - first failure retried, and the second passes the chunk over and names it;
  - a chunk past its time bound ends (exit 124) and is retried, not waited out;
  - an append failure (23) still lets the chunk run, while 255 skips it and says so;
  - no partial directory: the appends still ran, with a warn;
  - a failed sort: no chunk, cursor or stamp, with a warn;
  - a cursor that cannot be removed: warn;
  - bad `TRANSCRIPTS_VERIFY_CHUNK_S` values are fail lines.
- **Mutants:** A28 to A36.

**Round 6 (xreview #474 r5 HOLD):**
- **The findings:**
  - a retry marker that could not be written (a directory there, say) made every failure a first failure, so a failing chunk
    was retried on every pass and the cycle never ended;
  - a marker left when a cycle completed without its chunk was not cleared, so the next cycle's first failure of that chunk
    was passed over with no retry;
  - a marker that could not be removed went unsaid.
- **The fixes:**
  - a first failure whose marker cannot be written counts as the second: the chunk is passed over, and the line says why;
  - the marker is cleared (`clear_retry`) after a chunk succeeds, after its second failure, and when a cycle completes;
  - a marker that stays after a removal is a warn.
- **New checks (79 in all):**
  - a directory as the marker: the failed chunk is passed over at once, and both the write and the removal are said;
  - a stale marker is cleared when the cycle completes (cursor past every name);
  - the next cycle's first failure is then retried, not passed over (the marker is not removed by the test between them).
- **Mutants:**
  - A37: an unwritten marker still means a retry;
  - A38: a stale marker survives completion;
  - A39: a marker that stays is not said.
  - A14 was re-pointed to the new success line.

**Also green at this change:**
- `tests/test-sync-phase2.sh`: 178 passed.
- `tests/test-transcripts-push-mux.sh`: 46 passed.

**Not covered:**
- Append mode over ssh to a real familiar. The suite uses a local share. The live probe is the first deploy on one host,
  with familiar's NVMe write counter read before and after.
- A reader that keeps a byte offset per file and meets a verify pass's rename: it sees a new file (new inode) with the corrected content. How palace's miner treats a replaced file was not checked here.
- A reader meeting a half-appended last record. Palace's readers skip a line that does not parse (`json.JSONDecodeError`
  in `clients/hook.py`), as they already do for a live session's own transcript. That was read in the code, not tested here.
- The chunk file's write check: the suite cannot make one `printf` into the chunk file fail, so no mutant pins it (read in the code).
- The `.stignore` change that takes transcripts out of Syncthing. That is host configuration, done at deploy, after
  append mode is proven on one host.
