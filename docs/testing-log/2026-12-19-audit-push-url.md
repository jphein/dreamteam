# CHECK audit-push-url (none-yet row 6, Flow da8f83d0), 2026-12-19

The rule it mechanises: audit and exploit work stays in a clone whose push URL is disabled, in a bundle, or in a private
repository (2026-12-13: audit branches were pushed to a public fork). Until now its mechanism read "none yet".

## Red first
- tests/test-audit-push-url.sh committed before the script existed: 1 passed, 17 failed. The one pass is the no-write check,
  which holds trivially when nothing runs.

## Fix
- scripts/audit-push-url-check.sh: 18 passed, 0 failed (lead host, idle I/O class).
- The DISABLED rule is also reached by the local-path rule when the push URL is a bare word (`DISABLED-no-public-push` reads
  as a relative path), so a first perturbation run left "DISABLED not honoured" green. A second disabling form, the old URL
  with a `DISABLED:` prefix, is decided by the DISABLED rule alone; with that case the mutant goes red.

## Perturbations (tests/perturb-audit-push-url.sh, each on a copy, one at a time)
The four the brief named, and five more: 9 mutants, problems=0.
- the pushurl not read (url only);
- unknown visibility taken as private;
- the AUDIT marker dropped;
- the branch prefixes dropped;
- security-audit/ not counted;
- DISABLED not honoured;
- a non-GitHub host taken as safe;
- a missing root taken as zero;
- the clone not named.

## Not verified
- A live run against the real roots and the GitHub API (the timer is not installed by this change).
- `gh api` visibility for a repository the token cannot see reads as unknown and warns; that is the intended fail-closed
  reading, not checked against a live private repository.
