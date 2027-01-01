# tests/test-mem-gate.sh: the cut lock wait is read from the block message, not raced (2026-12-25)

**Order:** TOOLING-FRICTION "lock at 4.5 s case" (12-25): a #691 gate went red on `lock at 4.5 s: rc=0 4521 ms`, a case
unrelated to #691. PR #710 (opened 12-25 PST, lane-less). Finished by drain-gpu1 (Sen 12-27 17:15, finish register).

**Change (test only):** the case freed the host lock 4.5 s into the holder's clock and expected a block. The gate's cut
wait ends about 4.0 s into the gate's own clock, which starts later on a loaded host, so the lock could free inside the
wait. `tgate` gains `TGATE_LATE` (start the gate N s after the call). The new case keeps the lock past the hook limit,
reads the wait the block message names (it must be 3000-4000 ms), and runs once on time and once 0.7 s late. The gate
script is unchanged.

**Checks (gpu1, main ca230c4f merged in, 04d4d4e5):**
- 105/0 at the merge.
- The red commit's test (e878c58) on the merge: 104/1, `lock at 4.5 s, gate 0.7 s late: rc=0 3915 ms`.
- perturb-mem-gate M20-M26 (the lock-wait set): 7 of 7 RED.

**Not covered:** a host so loaded that the gate starts more than ~1 s late (the 3000-4000 ms window then still holds,
but the on-time run is no longer on time).
