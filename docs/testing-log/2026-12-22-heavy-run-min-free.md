# heavy-run: free-space preflight (--min-free-gb)

Order: the lead, 2026-12-22 11:4x, after a GPU gate host reached 51 MB free at 11:36 and a gate died mid-rsync (a lane
host's root had filled at 05:10 the same day).

**Suite:** `tests/test-heavy-run-disk.sh` (21 checks; `df` is a stub through `HEAVY_RUN_DF` that prints `df -Pk` output
and logs the directory it was asked about; no overlay unless a case writes one through `HEAVY_RUN_CONFIG`). It was red
before the change (5 passed, 14 failed).

What it pins:
- Under the 10 GB default: 75, one line naming the host, the free GB (`5.0 GB free`) and the floor; CMD not run; no
  ticket in the queue and no holder file.
- Over the floor, and exactly at it, CMD runs.
- `--min-free-gb 3` lowers it. `--min-free-gb 0` turns it off, and df is never asked.
- `HEAVY_RUN_MIN_FREE_GB` sets it, and the flag beats it.
- The overlay's `.heavyRun.minFreeGB` raises it over a lower flag, never lowers it, and a value that is not a whole
  number is ignored.
- df failing, or answering no number: 75, CMD not run, nothing left behind (unknown is never plenty).
- df is asked about the job's working directory.
- `--probe`: 5 "low on disk" under the floor, 0 over it.
- `--small` too, and `--long` (its own lock): 75 under the floor with no ticket or holder, and it runs over the floor.
- A bad flag or env value is 22.
- `--host auto` names a host that is low on disk and never picks it, not even as the busy fallback.

The existing suites pin the preflight off (`HEAVY_RUN_MIN_FREE_GB=0`, `HEAVY_RUN_CONFIG` pointing nowhere), as they pin
the memory floor: `tests/test-heavy-run.sh` 335/0 and `tests/test-heavy-run-capacity.sh` 73/0 after the rebase onto the `--long` class (#595).

**Mutants:** `tests/perturb-heavy-run-disk.sh`, 15, all applied, all red:
no preflight at all · default floor 0 · env ignored · flag ignored · bad value accepted · overlay ignored · overlay may
lower · unknown is plenty · under the floor runs · floor off by GB/GiB · wrong directory asked · probe says free when low
· auto picks a low host · line names no host · the long class skips it.

**Live, free space where jobs run (12-22 11:5x):**
- The lane host: 11.4 GB.
- GPU host 0: 14.8 GB.
- GPU host 1: 5.2 GB. It would refuse every job under the 10 GB default until space is freed, which is the intent.

**Not covered:**
- A `--detach` run under the floor: the unit starts, and its log ends `heavy-run: exit 75`. The preflight runs inside
  the unit, not before it.
- The real `config_merge.py` overlay of a real host (the tests use a plain config file).
