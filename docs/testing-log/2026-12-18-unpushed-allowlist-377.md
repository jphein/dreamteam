# tests/test-unpushed-allowlist.sh, tests/test-unpushed-bundle.sh, tests/test-unpushed-commits.sh: issue 377 follow-ups

**The order:** issue 377, the PR 375 review follow-ups still open at the 2026-12-18 triage, plus two items from the issue's
comments (the invalid/ refusal and the `no-bundle` kind). PR 516.

**Covered:**
- F8: a listed path must be canonical (equal to its own realpath), else `path is not canonical`; `add` records the canonical path.
- F10: the counts are lowered only after the excused rows have left the list; a failed filter is `fail · the allowlist could not
  be applied to the findings`, with no mail.
- F11: the bundle dir, by its canonical path, may not be or lie inside a root: exit 22, nothing created.
- `bundles_of` anchors with `\Z`: a bundle name plus a newline is not a bundle.
- A failed rename of the list leaves no temp file (already so on main; now pinned).
- An unusable `invalid/` (a symlink, not ours) fails the run with exit 1.
- The `no-bundle` kind: excuses the ahead finding only, never a no-remote one; never bundled, held or warned.

**Checks:** red on main ee26bad: allowlist 9, bundle 5, commits 2 (the temp-file pin passed on main, as expected). Green:
allowlist 81/81, bundle 192/192, commits 483/483. `tests/perturb-unpushed-allowlist.sh`: 12 new or rewritten mutants, 12 red. All
133 mutants checked to apply; 15 do not apply on main either (pre-existing, unchanged here).

**Not covered:** the recount after the filter has no failing case of its own; the 15 mutants already stale on main; no run on a
real host's allowlist or bundle dir.
