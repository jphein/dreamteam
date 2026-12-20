# CHECK audit-push-url (none-yet row 6, Flow da8f83d0), 2026-12-19

The rule it mechanises: audit and exploit work stays in a clone whose push URL is disabled, in a bundle, or in a private
repository (2026-12-13: audit branches were pushed to a public fork). Until now its mechanism read "none yet".

## Red first, three times
- tests/test-audit-push-url.sh committed before the script existed: 1 passed, 17 failed. The one pass is the no-write check,
  which holds trivially when nothing runs.
- After the first live run: a worktree counted as a second clone, a transient visibility failure read as unknown: 18 passed,
  3 failed before the fix.
- After the second live run: unreadable repositories counted but not named: 22 passed, 1 failed before the fix.

## Fix
- scripts/audit-push-url-check.sh: 23 passed, 0 failed (lead host, idle I/O class).
- The DISABLED rule is also reached by the local-path rule when the push URL is a bare word (`DISABLED-no-public-push` reads
  as a relative path), so a first perturbation run left "DISABLED not honoured" green. A second disabling form, the old URL
  with a `DISABLED:` prefix, is decided by the DISABLED rule alone; with that case the mutant goes red.

## Live runs (read-only, state and checks dirs redirected, nothing published)
- First: warn, 11 of 12. Nine of the eleven were worktrees of one repository; one public repository read as unknown once
  while ten other reads of it answered.
- After the dedupe and the retry: warn, 2 of 3 (two repositories with `audit/` branches and a public push URL), plus 3
  repositories unreadable (worktrees whose main checkout is gone), now named in the list.

## Perturbations (tests/perturb-audit-push-url.sh, each on a copy, one at a time)
14 mutants, problems=0. The four the brief named come first; the other ten follow.
- the pushurl not read (url only)
- unknown visibility taken as private
- the AUDIT marker dropped
- the branch prefixes dropped
- security-audit/ not counted
- DISABLED not honoured
- a non-GitHub host taken as safe
- a missing root taken as zero
- the clone not named
- a worktree counted as a second clone
- a failed visibility read not retried
- visibility asked again for every remote
- an unreadable repository not listed
- an unreadable repository taken as ok

## Not verified
- The timer is not installed by this change; the live runs were by hand.
- A worktree with its own config (extensions.worktreeConfig) could carry different remotes; it is folded into its
  repository's first path.
