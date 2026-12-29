# scripts/pr-merge.sh: a failed comments read is read once more, then fails closed (2026-12-26)

**Order:** PR #740 (opened 12-26 PST). #703, opened at the same time with the same fix, was closed as a duplicate on 12-29, and its clamp and bounded-pre-merge rows are folded in here. Finished by drain-gpu1 (Sen 12-27 17:15, finish register; Sen 12-29 01:38: red + mutants + own suites, then the cb12/cb13 train gate).

**Change:**
- A one-off failure of the PR comments read (the stamp gate's first read, or its read just before the merge) is read once more after a pause. A read that keeps failing still fails closed: exit 3, no merge.
- The pause, `DREAMTEAM_PR_READ_RETRY_S`, is 0–30 whole seconds, read in base 10. Anything else (99999, 31, abc, -1, 007x, a 20-digit string that wraps to -1 in bash) is the 3 s default. Without the clamp, 99999 stalled a merge for about 28 hours.

**Checks (gpu1, main merged in at ca230c4f; conflicts in two test files resolved: main's M28–M59 kept and the retry mutant renumbered M60; main's local-gate poster kept):**
- At the head: test-pr-merge-stamp all ok; test-pr-tools 112/0; test-pr-merge-local-gate ok.
- The PR's first test against main's pr-merge.sh: 3 FAILED (retry first, retry second, retry bounded).
- The clamp rows against the unclamped script: 3 FAILED. 99999 and 31 stall and are killed at 124 by the rows' own 15 s timeout; 08 is passed through unparsed.
- Mutants, all RED: M18, M24, M25 (the reads #703 renamed), M60 (no retry), M61 (no clamp), M62 (no length guard, caught by the 20-digit row), M63 (octal).
- M09–M11 (#744's subject) are RED on this merge with main's own text, so #744 is moot.

**Not covered:** a real GitHub API failure (the fake gh fails on cue); the full gpu1 suite (withdrawn per Sen 01:38).
