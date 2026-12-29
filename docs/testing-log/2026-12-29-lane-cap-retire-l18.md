# tests/mutants-heavy-run-lane-cap.py: L18 retired as an equivalent mutant (2026-12-29)

**Order:** Sen 12-29 12:44. L18 survives on main, so `tests/perturb-heavy-run-lane-cap.sh` (which exits 0 only on ALL KILLED) cannot pass. Retire it as equivalent, in its own small PR. drain-gpu1.

**Change:** the L18 row (`if [ "$LANECAP" -gt 1 ] && [ "$lr" -ge 1 ]` becomes `if [ "$lr" -ge 1 ]`, at the step-down in `scripts/heavy-run.sh`) is replaced by a comment that says why it is equivalent. `scripts/heavy-run.sh` is not changed. The table now lists 21 mutants.

**Why it is equivalent:**
- The same `if` goes on to test `[ "$lr" -lt "$LANECAP" ]` after `[ "$lr" -ge 1 ]`. Together those need LANECAP ≥ 2.
- The start-up check refuses any HEAVY_RUN_LANE_CAP outside 0–8 (exit 22).
- So the `-gt 1` guard only short-circuits a test that is false anyway. `[` has no side effects, and `lane_behind` is not called in either form when LANECAP ≤ 1.

**Checks (gpu1):**
- **Exhaustive comparison** (`scratch/drain-gpu1/l18equiv.sh`, not committed): both conditions, for LANECAP 0–8, lr 0–20 and `lane_behind` 0 or 1, gave 378 cases and 0 disagreements, in both the result and the number of `lane_behind` calls.
  - Positive control: the original with `-lt` changed to `-le` gives 7 disagreements, so the comparison can see a difference.
- **L18 alone** against main's script (168ca0fa), through `LANE_CAP_SCRIPT` the way the runner applies it: SURVIVED (the lane-cap suite passed, 118 s). This is the red: the whole runner cannot end ALL KILLED on main.
- `python3 -I tests/mutants-heavy-run-lane-cap.py list` gives 21 names, none of them L18.

**Not covered:**
- The full perturb run at this head. It was submitted through heavy-run; its result goes on the PR.
- L22 (the claim without the lane lock) is caught only some of the time by races 17 and 18 (#776), so one full run can still end PERTURB FAIL on L22 for that reason.
- L27 is retired separately in #845 (stamped, cb16).
