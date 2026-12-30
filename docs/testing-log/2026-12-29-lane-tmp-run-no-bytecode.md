# 2026-12-29 · lane-tmp-run: a heavy-run unit writes no bytecode and sets no pycache prefix

Flow 2467f0f1 (fleet warning of 12-29 00:36). Suite: `tests/test-lane-tmp-run.sh`; mutants: `tests/perturb-lane-tmp-run.sh`.

**The fault.** Since 12-20 `scripts/lane-tmp-run.sh`, which heavy-run.sh runs every job through, exported a writable
per-run `PYTHONPYCACHEPREFIX`. A mutant runner that keeps ONE work dir inside one unit then ran the previous mutant's
bytecode: Python trusts a `.pyc` by the source's whole-second mtime and its size, so two same-size mutants applied within
one second read the first one's code. That gives a false SURVIVED or a false red.

**What the suite pins now.**
- Case 1: the job gets `PYTHONDONTWRITEBYTECODE=1`. A caller's `PYTHONPYCACHEPREFIX` is left as it was, and none is set when the caller had none.
- Case 1b (new): two mutants of an imported module (`V = "A"`, then `V = "B"`), the same size and the same mtime second, run in one job from one work dir by a runner that sets nothing itself. The output must be `A B`, and no `__pycache__` or `.pyc` may be left in the work dir.
- Red at main (b8ba5aea): `A A`, plus three env rows; 4 FAIL, 51 pass. At the fix: 55/0.

**Mutants.** "bytecode written in the job" and "the per-run prefix back" replace "no PYTHONPYCACHEPREFIX"; both go red.

**Not covered.**
- `python3 -I` ignores both variables (`-I` implies `-E`), so an isolated run keeps whatever bytecode rule it sets itself (friction row 736; dreamteam#698).
- A runner that exports its own variables wins inside its own run: `tests/run.sh` and `scripts/perturb.sh` set `PYTHONPYCACHEPREFIX=/dev/null/pyc`, `scripts/shard-at.sh` a per-shard prefix, and open #756 changes `tests/run.sh` to a per-run prefix with `PYTHONDONTWRITEBYTECODE` unset. Those are their own rows.
