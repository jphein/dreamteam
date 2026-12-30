# heavy-run: the record-waiter case bounds run= like wait=

**Source:** two lane-host full suites at an unrelated PR head (a perturb-file-only change) each failed 1/131 in `tests/test-heavy-run.sh`,
case 21b: `FAIL: record waiter: rc 0 [end=… who=jr-q2 class=heavy queue=1 holder=jr-hold wait=4 run=1 exit=0 cmd=true]`.

**Cause:** `run=` is `SECONDS` after CMD minus `SECONDS` before it, in whole seconds, so `true` reads `run=1` when the two reads land in
different seconds, as on a loaded gate host. The case required `run=0`. Same class as `wait=[01]` in case 21a (Flow d0d59b25).

**Change:** the jr-q2 pattern takes `run=[01]`. Everything else it pins is unchanged: queue 1 at entry, the holder named, a wait counted,
exit 0, the cmd.

**Checked:** the real line against the old pattern gives rc 1 (the false red); against the new one, rc 0. A `run=0` line is still
accepted and a `run=2` line still refused (`hrrun-demo`, four cases). The suite at the fix, alone.

**Not covered:** no deterministic red for the timing itself; the real line above stands in for it.
