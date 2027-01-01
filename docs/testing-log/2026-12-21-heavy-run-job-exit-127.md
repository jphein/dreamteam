# tests/test-heavy-run.sh: a job's own 127 and a passed-on TERM (2026-12-21)

**Order:** PR #570, opened 12-21 after #555's re-wait loop dropped every 127 (a gate whose job file never reached the host read
green). Finished by drain-gpu1 under Flow 5ba0ba05 (Sen 12-28 08:16: "rework test-only, keep the TERM-pass test").

**Change (test only):** the code fix landed on main separately as #607 (6a21f665, the `reaped` rule: a 127 is dropped only from a
wait after the job was reaped). This PR's own heavy-run.sh change is dropped in the main merge (0ad52035), so scripts/heavy-run.sh
is byte-identical to main. What stays is four rows in section 1 of tests/test-heavy-run.sh:
- `bash -c 'exit 127'` comes back 127, and a missing job script comes back 127 (main's test-heavy-run-toolchain.sh row 10 pins
  the first through heavy, --small and detached; this file pins it on the plain path too);
- a TERM passed on while waiting, the job answering 127: 127 comes back, not the interrupted wait's 143 (uncovered on main);
- two TERMs passed on, the second after the job acked the first, the job exiting 9: 9 comes back (uncovered on main).
The signal rows run a copy of heavy-run.sh with no lane-tmp-run.sh beside it and HEAVY_RUN_MAX_HOLD=0, so the job itself gets
the TERM; the job says ready only once the wrapper catches TERM (SigCgt bit 15); solo_end bounds each at 10 s.

**Checks (gpu1, main f22a2ab0 merged in):** test-heavy-run 394 passed, 1 failed; the one red is 16f, main's own defect on
gate hosts (fixed by #826). All four rows pass.
**Mutants of main's rule** (scratch/drain-gpu1/mut570.sh, a throwaway worktree, the whole file each): `reaped=1` on every
wait: the TERM-127 row red. The reaped check dropped (every 127 dropped): the plain 127, missing script and TERM-127 rows red.
No re-wait after a passed-on signal: both TERM rows red (143).

**Not covered:** a passed-on INT or HUP (the trap is the same line); the --small path's wait (`wait -n -p` beside the mark's
sleep, set only for the --small class) is not exercised: these rows run as heavy jobs.
