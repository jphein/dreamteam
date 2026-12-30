# heavy-run --side: a side process that ends with its caller

**Suite:** `tests/test-heavy-run-process-group.sh` (32 checks), mutants in `tests/perturb-heavy-run-process-group.sh`.
**Source:** friction row 2026-12-16 08:28: load loops started under `timeout` were stopped with SIGKILL to the timeout
pids, which never reaches what timeout started, so the loops ran orphaned for 100 minutes.

**What it pins:** `--side start` runs CMD as the leader of its own process group; `--side stop` ends the whole group and
counts who survives; a watchdog in the group ends it when the owner is gone or after `--max` seconds; a record is never
overwritten; a pid or group number that now belongs to another process is refused (3) and gets no signal.

**Mutants:** 13, all red, run under a file-size cap. Three of them go red by hanging until the 120 s bound (no setsid, TERM
to the leader only, the group holding the caller's stdout).

**Not covered:** a process that leaves the group by itself (setsid, systemd-run) is outside the claim. With `--max 0` and the
leader gone, only the start-time lower bound tells the group from a later one with the same number.
