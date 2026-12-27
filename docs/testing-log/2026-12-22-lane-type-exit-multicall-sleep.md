# 2026-12-22: lane-type --exit's leftover-Claude stand-in; the bytecode rule in its perturbation runner

Flow bd8fd5bc (main red since #588 on a gate host). Suites: `tests/test-lane-type-exit.sh`, `tests/test-perturb-bytecode.sh`;
runner `tests/perturb-lane-type-exit.sh`.

**Cause, leftover claude.** The case made its stand-in by copying `sleep` to a file named `claude`. Where `sleep` is a
multi-call binary that picks its utility by its own file name (rust-coreutils, Ubuntu 26.04), the copy prints
`coreutils: unknown program 'claude'` and exits 1 at once, so no leftover existed and lane-type rightly said rc=0. Where
`sleep` is GNU coreutils the copy sleeps and the case passed, which is why it was green on some gate hosts and red on others.
The `exec -a "claude --resume …"` cases are not affected: the per-utility binary keeps argv[0] and sleeps (probed on the
rust-coreutils host).

**Fix.** The stand-in is a shell that renames itself `claude` through `/proc/$$/comm` (as `infra()` already does), starts its
`sleep` child before it opens the transcript (so it is the only holder) and waits. A new control asserts the stand-in is
running with comm `claude` before lane-type is judged, so a stand-in that dies reads as the test's fault, not lane-type's.

**Cause, bytecode.** `perturb-lane-type-exit.sh` (from #588) names a `.py` and runs `python3` but never exported the rule
line `test-perturb-bytecode.sh` looks for. It now exports `PYTHONDONTWRITEBYTECODE=1 PYTHONPYCACHEPREFIX=/dev/null/pyc`
(its own line: the rule's grep is anchored at the end of the line).

**Red first.** A multi-call-shaped `sleep` built for the run (C, dispatches on `/proc/self/exe` like the rust binary; positive
control: copied as `claude` it exits 1; negative control: under `exec -a` it sleeps) put first on PATH:
- main 49ec65b: `leftover claude rc=0` in 3 of 3 runs (the gate host's signature); `test-perturb-bytecode.sh` 18/1.
- this branch: 28/0, 28/0 (third run: one host-noise failure, below); with the host's own GNU `sleep` 28/0;
  `test-perturb-bytecode.sh` 19/0.

**Not covered.** Host noise: lane-type counts a younger process of the same user whose open files cannot be read as "not
proven", so an `sshd` session or an `apport` that starts during a case can make that case read NOT clean (seen here on `plain`
and `bg`, on the gate host as `bg`/apport). Not this change; reported as its own row.
