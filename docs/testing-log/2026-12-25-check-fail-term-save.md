# check-fail-dedupe.py: a TERM between print and save waits for the save; dead writers' temp files are swept (2026-12-25)

**Suite:** `tests/test-sen-watch-check-fail.sh`, sections (8), (8b), (9) and (9b) new.

**Why:** watch-once TERMs the check-fail follower right after its first line. A TERM between the deduper's print and its
save lost the save (the next watch re-announced the fail) and left `STATE_FILE.tmp.<pid>` behind (51 in a real state dir,
2026-12-25). Friction row 2026-12-18 21:16. PR 675; round-1 review findings F1, F3, F6, F7 folded in.

**What it pins:**
- (8) a TERM while the deduper is held between print and save (`CHECK_FAIL_HOLD_AFTER_PRINT=<file>`: it waits until the
  file exists, so the window stays open on any load): line printed, state saved, no temp file, exit 143, next run silent;
- (8b) TERM then HUP in the window: ends by the first (143), state saved;
- (9) the sweep at start removes this host's `<state>.tmp.<host>.<pid>` and old-format `<state>.tmp.<pid>` files of a gone
  writer that are at least 10 min old; kept: another host's file, a younger file, a live pid's file, a non-pid name;
- (9b) a real writer held inside its save (`CHECK_FAIL_HOLD_IN_SAVE=<file>`) keeps its temp file through another
  deduper's sweep (age floor 0 via `CHECK_FAIL_SWEEP_MIN_AGE`, test mode) and then finishes its save.

**Red on the old code for the right reason:** main's deduper plus only the 4-line hold seam fails (8) on the lost save
itself ("the TERM lost the save"), not only on the exit code.

**Mutants (all red):** deferral off (3), first signal wins off (1), age floor off (1), any host swept (1), pid probe off
(3), sweep off (2).

**Not covered:** KILL between print and save (one lost save, by design); a pid namespace that shares a host name; a real
watch-once run end to end.
