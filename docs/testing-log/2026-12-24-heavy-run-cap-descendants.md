# heavy-run: the hold cap ends every descendant

Order: Flow row 221f413b. The hold cap (`timeout -k 30 HOLDMAX`) sends TERM, then KILL, to the job's process group. A child
that calls setpgid (a nested `timeout`, `setsid`) is not in that group: it outlived the cap and ran on outside any slot.

**Change:** every process the job starts inherits a tag in its environment (`HRJOB_<ns>_<pid>=1`: one name per run, so a
nested heavy-run keeps the outer tag; not `HEAVY_RUN_*`, so a `--detach` unit started from the job does not carry it). At
the cap, after timeout, and while the slot is still held, `capsweep` reads the process table for the tag. It names each
tagged process still running (pid and command) and sends it TERM. Any still running after `HEAVY_RUN_CAP_GRACE` seconds
(default 30, the same as timeout's `-k 30`) gets KILL, and that is said. Any still running after the KILL is named as
running outside any slot. A pid is signalled only while it still has the start time it was found with.
`HEAVY_RUN_PROC` (default `/proc`) is the table it reads, a seam for the suite.

**Suite:** `tests/test-heavy-run.sh` section 22 (14 checks; the suite is now 387/0). It was red before the change (section
22 alone: 5 passed, 5 failed).
- 22a: a capped job that starts `timeout 300 bash -c '...; exec sleep 300' &`: 124; the nested timeout and its child both
  end; the escapee is named with its pid and command; the run ends within 12 s.
- 22b: a `setsid` escapee that ignores TERM ends (124) through KILL after `HEAVY_RUN_CAP_GRACE=1`; the KILL is said and
  no survivor is claimed; the run ends within 10 s. The default grace in the script is 30.
- 22c: a process still running after KILL is named `still running after KILL, outside any slot`. It is faked through
  `HEAVY_RUN_PROC`: the job copies its own environ and stat under a pid above pid_max, so the kill always fails.
- 22d, the negative controls: a capped job whose children all end with its group adds no line. A job that ends under
  the cap and leaves a `setsid` child behind (rc 0) is not swept, because only the cap sweeps.

**Mutants:** `tests/perturb-heavy-run.sh`, 9 new ones. Each was run against section 22 by hand, and every one was applied and
red: no sweep · job not tagged · escapee unnamed · no KILL · KILL unsaid · survivor unsaid · grace ignored · grace default not
30 · sweeps a finished job. Four existing mutants (job inherits the lock, inherited ignores kept, only HUP reset, old env drops
the job) had their match text updated for the tag in the launch line. They were not re-run against the whole suite.

**Not covered:** a descendant that drops the tag (`env -i`, a fresh environment at exec), or whose environ this user cannot
read (another user, a setuid program), is not found. That limit is stated in the script header. The start-time check against
pid reuse is not tested. Nothing tests a nested heavy-run keeping the outer tag. The sweep holds the slot for up to about
GRACE + 2 s more after the cap.

## 2026-12-29: main merged in (drain-gpu1, finish register)

- Main merged at d365797e. Three files conflicted:
  - `scripts/heavy-run.sh`:
    - the header: main's hold-cap text (FULL RUN 7200, submitted=, frozen waiters) plus this PR's descendant paragraph,
      which now says only the heavy hold cap sweeps, not main's newer `--small` cap;
    - the launch: main's line (small cap, the admission-lock fd `{AFD}` closed, PIPE reset) with the tag added. The
      fallback launch is now `env -- "$TAGV=1" …`, since the tag needs env.
  - `tests/test-heavy-run.sh`: main's section 22 (the perturb bar) kept; this PR's section renumbered 23.
  - `tests/perturb-heavy-run.sh`: main's launch mutants with the tag; "cap: job not tagged" matches main's PIPE launch.
- test-heavy-run at the merge: 402/0. The merged test over main's heavy-run.sh: 396/6, all six in section 23. The
  escapees of that red run (nested timeout, its child, the setsid loop) were gone afterwards, via the test's own reap.
- perturb-heavy-run, five mutants (MUTANT_TIMEOUT=480; the control is 219 s on gpu1 under load, past the default 150):
  inherited ignores kept, PIPE not reset, old env drops the job, cap: no sweep, cap: job not tagged. All RED.
- Open design question: #725 ends a capped job's processes by systemd scope membership ("never by a process group, a
  session or a pattern"). This PR finds them by an environment tag. Sen decides which one goes forward.
