# heavy-run 16f: the --small case runs on any host, gate hosts included

**Suite:** `tests/test-heavy-run.sh`, check 16f (an inherited SIGPIPE ignore is reset to default in the job).

**Order:** finish register, Sen 2026-12-27 (drain-gpu1, Flow 988e03c5). Found by dreamteam#499's gpu1 full suite at
7e6b323d (157/158 suites): the one red was 16f, from #796 (9c52f027), not #499.

**Cause:** 16f's third case runs `heavy-run.sh --small`. Earlier, the suite unsets HEAVY_RUN_HOSTS after block 15, so
heavy-run uses its default gate list (serialhub gpu0 gpu1), and `--small` is refused on a gate host that is not a lane host
(rc 22: "this host (gpu1) is in HEAVY_RUN_HOSTS and not in HEAVY_RUN_LANE_HOSTS"). The check was green only on serialhub
(the default lane host) and on hosts outside the gate list.

**Change:** the 16f run names this host in HEAVY_RUN_LANE_HOSTS, the documented exception. The refusal itself stays with
18e and 18h, which set both lists explicitly.

**Red first (gpu1)**
- Main's suite: 386 passed, 1 failed (`16f (0 --small): control bit 1, rc 22, job bit x`).
- With the fix: 387 passed, 0 failed; all three 16f cases pass (hold 0, hold 60, --small).
- Mutant, heavy-run's `env --default-signal=HUP,INT,PIPE` cut to `HUP,INT`: 384 passed, 3 failed. 16f's hold-0 and
  hold-60 cases go red (job bit 1), and so does 17f2. The --small case stays GREEN under this mutant. Measured on gpu1, the
  small job's wrapper (lane-tmp-run.sh) still held SIGPIPE ignored (SigIgn 0x1004), yet the job under it read SigIgn 0.
  So on the small path the reset happens in another step, not identified here. This PR makes that case run on a gate host
  instead of being refused. It does not make it a test of line 1242.

**Not covered**
- A run on gpu0 (same default list, same refusal; inferred, not run there).
- Which step clears SIGPIPE for a --small job (above). If that step changes, 16f's --small case is the check that would
  see it.
