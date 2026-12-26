- **tests/test-sen-watch-lineatomic.sh** (49 checks, +2): the CONTROL is now retried. It proves the race is real, by
  showing the old `sed -u` writer losing lines. Friction row 2026-12-18 17:06: in a full run under load, one race lost
  nothing (whole=6000 bad=0) and the control read red with no defect; alone it lost lines 3 of 3.
  - `control_race WRITER...` runs one race per writer until one loses a line. It prints "lost after N: <counts>" or
    "no loss in N: <counts>". The real control gets five `sed -u` attempts.
  - The writers are a seam, so the attempts themselves are pinned:
    - a quiet first attempt (the line-atomic writer) followed by real ones passes, as "lost after 2" or "after 3";
    - two quiet attempts stay red ("no loss in 2"), so the control can still fail.
  - Red first: commit 3befd2eb keeps the old single attempt, and both new pins fail (47 passed, 2 failed).
  - Mutants, one per rule, each on a copy: the first attempt decides · no loss passes · a quiet race counted as a loss.
    3 applied, 3 red.
  - Not covered: how many real attempts are enough under a given load. Five is a judgment: alone, every measured race
    lost lines.
