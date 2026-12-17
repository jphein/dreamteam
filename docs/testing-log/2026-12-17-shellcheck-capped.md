# tests/test-shellcheck-capped.sh (new): scripts/shellcheck-capped.sh

Source: TOOLING-FRICTION 8d10c2b (2026-12-17 13:55: shellcheck 0.11.0 grew past 6-7 GB RSS twice on familiar). The order is
Sen's, 14:3x and 14:4x 12-17. No gate wrapper in dreamteam, realmwatch, teamclaude, forge-gateway, techempower or claude-config calls
shellcheck, so the wrapper is the form to use for a run by hand. A claude-config guard that refuses a bare `shellcheck` on familiar
follows as its own PR.

**What it pins (16 checks; a python stand-in shellcheck records its argv, its cgroup and its RLIMIT_AS):**
- Scope path (`systemd-run --user --scope -q -p MemoryMax=<cap> -p MemorySwapMax=0`):
  - a 400 MB allocation under a 64M cap is killed with rc 137;
  - one stderr line names shellcheck, the cap, `scope` and the file;
  - the stand-in ran in a `run-*.scope`.
- Scope controls:
  - under the cap the run gives rc 0 and no cap line;
  - shellcheck's own rc 1 passes through;
  - argv arrives unchanged, including a path with a space;
  - auto mode picks the scope when a user manager answers.
- ulimit path (`SHELLCHECK_CAP_SYSTEMD_RUN=` means systemd-run is absent):
  - a 600 MB allocation under a 256M cap gives rc 137 and the line names `ulimit`;
  - the stand-in sees RLIMIT_AS equal to the cap, and no scope is used.
- ulimit controls:
  - rc 0 under the cap, and rc 1 passes through;
  - the default cap is 1G.
- Usage errors:
  - no shellcheck gives rc 127;
  - a malformed cap gives rc 2, and shellcheck is not run.
- The stand-in exits 251 on MemoryError, as GHC's runtime does on heap exhaustion. Without that, a python rc of 1 would read as findings.

**Mutants (tests/perturb-shellcheck-capped.sh, by hand): 9/9 red.** Each removes one rule:
- the scope without MemoryMax;
- the fallback without ulimit;
- a cap stop keeps its own rc;
- a cap stop is silent;
- auto never picks the scope;
- findings read as a cap stop;
- the default cap is not 1G;
- a malformed cap runs anyway;
- a missing shellcheck reads as clean.

Red first: the suite ran against the main branch, without the script: 15 of 16 failed. The one pass was the negative control
"absent systemd-run: no scope".

**The real binary (0.11.0 on familiar, by hand):**
- the wrapper lints its own three files clean (rc 0);
- `SHELLCHECK_CAP=3M` in scope mode is killed with rc 137 and the line;
- `SHELLCHECK_CAP=20M` in ulimit mode makes GHC abort with "osReserveHeapMemory: Failed to allocate heap storage" (rc 134), which the
  wrapper reports as a cap stop with rc 137.

**Not covered:**
- the 6-7 GB blowup on teamclaude wz-dispatch.sh itself; the cap bounds it but was not run against that file;
- a host where `ulimit -v` is refused (rc 125 path);
- the mise-install fallback when no `shellcheck` on PATH answers `--version` (familiar's shim case); it was exercised by hand only: the real-binary runs above used it, since this shell had no `shellcheck` on PATH.
