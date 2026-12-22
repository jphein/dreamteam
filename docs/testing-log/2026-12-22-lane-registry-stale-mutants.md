# 2026-12-22 — perturb-lane-registry: stale mutants repointed (friction row 000a6e8)

**Suite:** `tests/perturb-lane-registry.sh` (by hand, not under `run.sh`), mutating `scripts/lane-registry.sh`,
`scripts/lib/lane-launch-lib.sh` and `scripts/lane-relaunch.sh`. `tests/test-lane-registry.sh` itself is unchanged.

**Why:** the lane-registry and relaunch scripts changed under the perturb file (session_kind counting Claudes, the
`--` end of options, `alive` resolving the binary by path, `say` in the relaunch, the brief reading `$r`), so 13 of its
mutants searched for text that no longer exists. Such a mutant is NOT APPLIED and tests nothing.

**What changed, per mutant:**
- Repointed to the current text (same rule, same intent): an empty command line reads as interactive; `-p`/`--print` not
  looked for; `--print` not looked for; an argument containing `-p` is a `-p`; no Claude above the hook is interactive;
  alive: a session name is enough; alive: any claude on the host counts; alive: a name that starts with claude counts;
  relaunch: the env file is not sourced; relaunch: `--dry-run` starts lanes; brief: an unknown screen reads as taken.
- Split: "a shell or headless run keeps the recorded pane" is now two mutants, "a shell keeps the recorded pane" and
  "a headless run keeps the recorded pane", one per branch of the rule.
- Retired, with a comment in place: "a run another session started counts" (it had become the same edit as "session_kind
  takes the first Claude as the only one"), and "a version number as comm is interactive" (the rule was inverted on
  12-11: since 2.1.334 every Claude Code process has a version number as comm, and session_kind reads no comm now).

**Red first:** every mutant applies (0 NOT APPLIED) and each one turns `tests/test-lane-registry.sh` red; the counts are
on the PR. The control (no mutant) is green.

**Not covered:** a mutant that applies but fails by a build error is not told apart from a real red by the runner; each
red line was read for a test failure, not a syntax error.
