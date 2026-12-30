# heavy-run: mutant-ok gate hosts (Flow 654c8f86)

**Suite:** `tests/test-heavy-run.sh` section 18m; mutants in `tests/perturb-heavy-run.sh` ("mutant-ok: …").

**Why:** the perturb bar refused every perturbation or mutant run on every gate host, so mutant runs had a single host.
When that host was dark for 3 h on 2026-12-30, every mutant run in the fleet stalled.

**What it pins:** `HEAVY_RUN_MUTANT_HOSTS` is a host list (read by `hostlist()`, default empty).

Red on main (commit 16fd057b):
- A heavy perturb job aimed at a gate host on the list runs there, matched by gate identity (case, domain, root dot,
  `;` separators). A job script that runs a perturb is covered too.
- A bad entry in the list is 22, and the message names the list.
- With the heavy lock held, the job is 75 at `--wait 0` and does not run. It takes the same queue as any heavy job and
  never goes ahead of it.
- A `--host` run to a flagged host carries the list. The stub ssh drops it, as real ssh carries no environment.

Green on main and kept:
- An unflagged gate host beside a flagged one is still 22: run on it directly, or aimed at it with `--host`.
- `--host auto` is still 22.
- With no list (the default), every gate host still refuses.

**Mutants:**
- list ignored
- any gate host
- auto lifts too
- raw names
- no host list
- not over ssh

**Not covered:**
- The lane cap and the load hold for such a job: it goes through the ordinary heavy path after the bar, with no new
  branch, and `test-heavy-run-lane-cap.sh` and `test-heavy-run-admit.sh` cover that path.
- Which hosts to flag: that is configuration, the caller's environment, as for the other two lists.
