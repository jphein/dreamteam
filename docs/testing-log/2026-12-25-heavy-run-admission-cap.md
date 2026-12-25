# heavy-run: admission cap on load and working payload; the payload meter; --host carries the hold cap (2026-12-25)

**Order:** Flow ad0149a0 (the lead, 2026-12-25): three gate hosts reached a 1-min load of 33-69 overnight, because
heavy-run admitted a job by its own class's slot count alone; jobs started over plain ssh or any other way, and every
other class's units, were invisible to it. The cap: before ANY start, 1-min load < 1.5 x nproc AND fewer than 6
heavy-run units with a working payload. Also the tooling-friction row of 2026-12-25 04:26 (a --host run did not carry
HEAVY_RUN_MAX_HOLD over ssh, so a granted longer hold was lost on the far host).

**Change:**
- `scripts/heavy-run-meter.sh` (new): `payload=N load=L nproc=P`, or `--json` with every unit. A heavy-run-* user unit is
  WORKING when its cgroup (or one below it) holds a process that has run at least 10 s and is none of heavy-run's own
  waiting processes: heavy-run.sh itself (program or a shell's script operand, by exact basename), the --detach wrapper
  line, sleep, flock, and the ssh of a --host run (its command names heavy-run.sh). Age from /proc (uptime less the
  start tick). The rule was proven on a loaded host: the CPU-delta rule counted waiters. Two corrections to the field
  meter, both seen live on the lane host at 04:4x: a waiter's `flock -w 60 9` (a one-slot host's lock wait) read as
  payload, and a --host unit's ssh read as payload here although its job ran on the far host.
- `scripts/heavy-run.sh`: after the queue, with the slot held (arrival order kept; the holder line says `admitting`),
  under one host-wide admission lock, read the meter; over either limit, let the lock go, print the reading, sleep
  HEAVY_RUN_ADMIT_POLL (default 30, never less) or what is left of --wait, read again; at the deadline 75, CMD not run,
  recorded. Every class obeys. The admission lock stays held HEAVY_RUN_ADMIT_SETTLE (default 15) s past each start by a
  sleep of the wrapper's own (the job never gets fd 8), so the next start's meter can see the job: one start per host per
  settle window. An unreadable meter counts as over, said, bounded by --wait. 0 turns a limit off; both 0 skip the meter
  and the lock. Knobs are validated before any class or host goes its way (22); HEAVY_RUN_MAX_HOLD, for a heavy job,
  is now validated too (it fell back to 3600 unsaid). --probe and --queue never read the meter.
- `--host` exports HEAVY_RUN_MAX_HOLD, HEAVY_RUN_MAX_LOAD and HEAVY_RUN_MAX_PAYLOAD into the far run string when they are
  set here; the far side's heavy-run applies the cap on the far host.

**Suites:**
- `tests/test-heavy-run-meter.sh` (new, 23 checks; stub systemctl, cgroup and /proc trees, loadavg, nproc, CLK_TCK). Red on
  main: the meter does not exist (0/1).
- `tests/test-heavy-run-admit.sh` (new, 54 checks; the real meter through its seams, a stand-in sleep that logs each request and
  returns at once for 5 s or more, STUB_ON_SLEEP to change the reading "during" a wait, a stub ssh that drops the
  HEAVY_RUN_MAX_* variables as ssh does). Red on main: 17 passed, 37 failed (the passes are the controls: under the
  cap, --probe, both limits off).
  Pins: under both limits runs at once; over the load waits 30 s, says the reading, runs when it falls; over the payload
  the same; waiter-only and fresh-helper units are not payload; expiry 75 with CMD not run, said, recorded; a reading
  that falls only at the deadline does not run late; --wait 0 over is 75 at once; the holder says `admitting` while it
  waits and not once running; poll under 30 is 30, 45 is 45; an unreadable or missing meter is over; --small and --long
  obey; 0 turns each limit off, both 0 skip the meter and the lock; an explicit HEAVY_RUN_MAX_LOAD replaces the default;
  --probe is never limited and ignores a bad knob; the defaults (6, 30, 15); eleven bad knob values are 22 with CMD not
  run, a --host one before any ssh; a symlinked admission lock is 22 and not followed; the settle holds the lock past a
  start and the job holds no fd 8; two runs released together start a settle apart; --host forwards the three
  variables when set and nothing when not, and the far host applies the cap.
- The five existing heavy-run suites now pin the cap off (`HEAVY_RUN_MAX_LOAD=0 HEAVY_RUN_MAX_PAYLOAD=0`), as they pin the
  memory floor and the free-space preflight: the host's own load and units never decide there. With the change, one at a
  time under ionice/nice: test-heavy-run 383/0, -capacity 73/0, -disk 21/0, -summary 50/0, -toolchain 29/0; also
  test-testing-log 7/0, test-roster 54/0.

**Mutants:** `tests/perturb-heavy-run-admit.sh` (both new suites per mutant).

**Not covered:**
- The meter's race where a unit's cgroup vanishes between the directory check and the read (a gone cgroup is not payload;
  the read of one that still exists and cannot be read is 3). Not reproducible hermetically without a timing seam.
- A job outside a heavy-run unit is seen by the load alone, which lags about a minute; two attached runs released together
  inside one settle window are bounded by the settle, not by the meter.
- The live path: the meter was run by hand on the lane host (11 units, payload 2, agreeing with the field meter but for the
  two corrections above); no admission wait was run on a real host.
