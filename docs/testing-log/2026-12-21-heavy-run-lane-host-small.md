# heavy-run --small on a lane host that is also a gate host (2026-12-21)

**Order:** the lead's ruling of 2026-12-21 03:43 (option c). `--small` was refused on every host in `HEAVY_RUN_HOSTS`, and the perturb
bar refuses a heavy perturb or mutant job on those same hosts. So a lane whose own host is a gate host (serialhub) could run its
mutant records nowhere on its own host.

The spec:
- A new list, `HEAVY_RUN_LANE_HOSTS` (default `serialhub`). A host on both lists may run `--small` jobs, perturb and mutant jobs
  included, with the same small lock, queue, priority and memory floor as any other host. Entries are compared by short name, as the
  gate list's are.
- A gate-only host (gpu0, gpu1 by default) still refuses `--small` (22). The refusal now says the host is in `HEAVY_RUN_HOSTS` and not
  in `HEAVY_RUN_LANE_HOSTS`.
- The perturb bar for heavy jobs is unchanged on every host. The lane list never lifts it.
- An empty `HEAVY_RUN_LANE_HOSTS` (set, but empty) gives the old behaviour: every gate host refuses `--small`.
- No guard path, so the guard round cap does not apply.

**Suites:** `tests/test-heavy-run.sh`, new section 18h; 165 checks in all. Section 18 now exports `HEAVY_RUN_LANE_HOSTS=""`, so 18e's
refusals, which use the real short name, do not change with the host that runs the suite.
- Red first: the new test against the unchanged script gave 157 passed, 7 failed. The 7 were the lane+gate small runs (perturb job,
  priority, a job script naming perturb, holder), the gate-only refusal's new wording (its rc was already 22), the default lane list,
  and the default lane host's run. Green: 164/0, then 165/0 with the "empty is not the default" check added with the mutants.
  `tests/test-heavy-run-capacity.sh` is unchanged and stays green (57/0) against the new script.
- The host name always comes from the stub `hostname` (`STUB_HOSTNAME`), never the machine's own. The checks pin:
  - a lane+gate host: `--small` runs a perturb-named job and a job script whose non-comment line runs one (dotted list entries
    included), still under `ionice -c3 nice -n 15`, on the small lock with `class=small`;
  - a gate-only host beside a lane host: 22, said, CMD not run;
  - a heavy perturb job aimed at a lane+gate host (this host, `--host` naming it, `--host auto`): still 22 from the bar;
  - an empty lane list: `--small` on a gate host is 22 again, and an empty list is not read as the default;
  - a lane host not on the gate list: `--small` and a heavy perturb both run, as before;
  - the defaults: the lane list is `serialhub`, a host on both default lists runs `--small`, and the first default gate host that
    is not a lane host (gpu0) refuses it.
- Negative controls: a lane host off the gate list (small and heavy); a lane+gate host with a perturb job under `--small`.

**Mutants:** `tests/perturb-heavy-run.sh`, 7 new, 88 in all: lane list not read, every gate host exempt, lane name compared
unshortened, default lane list changed, an empty list read as the default, the lane list lifting the heavy bar, the refusal's
wording. Each one's old text was checked to occur exactly once in the script. They have not been run on this PR's host; the runner
is a by-hand step.

**Not covered:**
- a real gate host (the host name is stubbed);
- a host whose `hostname -s` differs from the name in either list (an alias): the compare is by short name only;
- the new mutants' red, until the runner is run.
