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

**Second main merge (1306d3d0, Sen 12-29 11:59, after smol's r1 MERGE 8198075145; a merge, no rewrite).** #837's signed stamps rewrote what this PR wraps. In each file:
- **`scripts/pr-merge.sh`:** this PR's retry block (the pause clamp and `stamp_read`) comes first, then main's allowed_signers check (missing, unreadable or keyless: exit 3), then `stamp_read` in place of `stamp_at_head`. The read before the merge was already `stamp_read`, so both calls retry.
- **`tests/test-pr-merge-stamp.sh`:** main's throwaway signing key, `$SS` stamps and empty-TMPDIR `run` are kept. `DREAMTEAM_PR_READ_RETRY_S=0` is added to the export. `runq` is main's `run` under the 15 s bound. The retry rows read the signed `$SS` that the rows before them write.
- **`tests/perturb-pr-merge.sh`:** main took M60–M69, so this PR's mutants are now M70 (no clamp), M71 (no length guard), M72 (octal) and M73 (no retry; it was M60). M24 and M25 keep the `stamp_read` text. M26 is main's signed exact-head check.
- **Smol's row 3:** in en_US.UTF-8 with `globasciiranges` off, `[0-9]` matches a locale digit such as `٣`. `10#` then fails, and a failed read exited 1, not 3. The pattern now names `[!0123456789]`. The new row runs the script with `bash +O globasciiranges` in en_US.UTF-8, and prints SKIP when that locale is missing. It is red on the merged tree before the fix (rc 1, `10#: invalid integer constant`). Mutant M74 puts `[!0-9]` back. gpu1's bash 5.3.9 rejects every locale digit tried with the option on (its default).
- **At the merged head:** test-pr-merge-stamp all ok. Mutants: M18, M24, M25, M26, M70, M71, M72, M73 and M74 all RED (9 of 9, problems 0). test-pr-tools 112/0 and pr-merge-gate-line all ok. The perturb runner now gives each suite 300 s, not 120 s: the stamp suite ran 123-125 s on a loaded gpu1, and the BASELINE read as broken (rc 99).

**Not covered:** a real GitHub API failure (the fake gh fails on cue); the full gpu1 suite (withdrawn per Sen 01:38).
