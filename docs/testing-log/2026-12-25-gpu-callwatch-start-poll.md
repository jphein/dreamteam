# tests/test-gpu.sh: wait for the callwatch stand-ins on what callwatch reads (2026-12-25)

**Order:** TOOLING-FRICTION 2026-12-15 15:55: a full tests/run.sh under load failed test-gpu.sh with "stand-in OBS did
not start". It passed alone, and a full rerun at the same head passed. PR #713 (opened 12-25 PST). Finished by
drain-gpu1 (Sen 12-27 17:15, finish register). #739 (12-26) fixes the same row with an OBS-only wait; it is closed as a
duplicate of this one.

**Change (test only):** `holds <pid> <comm> <dev>` polls for up to 10 s until the process's comm matches and it holds an
fd linking to the device. That is the same `find /proc/<pid>/fd -lname <dev>` read callwatch itself makes. It replaces
the 1 s OBS comm poll and both fixed `sleep 0.3` waits for the call readers. `START_LAG=1.2` starts the stand-in OBS
and the first call reader that late on every run, so every run proves the waits outlast a slow start.

**Checks (gpu1, main ca230c4f merged in, e101db2c):**
- 429/0 at the merge.
- Mutant, the poll cut to 1 s (`seq 100` -> `seq 10`): 423/7. Red rows: "stand-in OBS did not start", "the call
  reader did not open the device", "no pause on a call", and the four that follow from them.
- The PR's own red (deec6d7: START_LAG only, main's waits): 400/6, as the PR records. Not rerun here; the mutant above
  is the same failure on the merged tree.

**Not covered:** a start slower than 10 s.
