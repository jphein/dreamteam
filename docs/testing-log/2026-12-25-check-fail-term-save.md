# check-fail-dedupe.py: a TERM between print and save waits for the save; dead writers' temp files are swept (2026-12-25)

**Suite:** `tests/test-sen-watch-check-fail.sh`, sections (8) and (9) new.

**Why:** watch-once TERMs the check-fail follower right after its first line. A TERM between the deduper's print and its
save lost the save (the next watch re-announced the fail) and left `STATE_FILE.tmp.<pid>` behind (51 in a real state dir,
2026-12-25). Friction row 2026-12-18 21:16. PR 675.

**What it pins:**
- (8) a TERM during the new test pause between print and save: line printed, state saved, no temp file, exit 143, the next
  run silent;
- (9) a dead pid's temp file is swept at start; a live pid's file and a non-pid name are kept (controls).

**Seam:** `CHECK_FAIL_PAUSE_AFTER_PRINT=<secs>`, test mode only.

**Mutants:** no deferral (`if _busy:` to `if False:`): red 2. No sweep (`sweep_tmp(path)` to `pass`): red 1.

**Not covered:** KILL between print and save (still one lost save, by design); a real watch-once run end to end.
