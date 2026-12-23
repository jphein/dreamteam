# pr-merge.sh --gate-rc/--suite/--ran-on (tests/test-pr-merge-local-gate.sh)

**Order:** Sen, 2026-12-18 13:2x, Flow c417a47f. Lane: realmwatch (Morpheus).

**Why.** Sen ruled that CHECK ci-master should stop judging GitHub Actions for jphein/* repos (JP 12-15: Actions are out there) and read each repo's local gate line instead. That line is the `local-gate` commit status posted by `scripts/local-gate-status.sh`. Measured 12-18 13:4x: 0 of 46 jphein repos pushed in the last 30 days carry it, on the newest merged PR head or on the default-branch head. As a control, dreamteam#478's head does carry it, and the reader sees it. `pr-merge.sh` never posted the status, and a squash merge creates a new sha anyway. So the line ci-master would read did not exist. This change makes every locally gated merge leave one on the default branch.

**What changed.**
- `pr-merge.sh --gated-sha <sha> --gate-rc 0 --suite "<cmd>" [--ran-on HOST]`: after the merge, the commit the merge API returned (its own answer, not the branch head read afterwards) gets `local-gate` success through `local-gate-status.sh`, with the PR's URL as `target_url`.
- The status is posted only when the gated shortcut was taken (head == `--gated-sha`). A moved head re-gates by CI, and the output says no local-gate was posted.
- Both flags or neither, and only with `--gated-sha`. A non-zero `--gate-rc` is a usage error: a red gate never merges under a pass mark.
- `--suite` refuses an empty value, a value that looks like a flag, and a newline. `--ran-on` takes `local-gate-status.sh`'s host rule and is checked before the merge.
- A failed post never undoes the merge: exit 0, plus `LOCAL-GATE NOT POSTED` on stderr with the command to post it by hand.
- `DREAMTEAM_LOCAL_GATE_STATUS` overrides the poster (tests).

**New suite (17 checks):** `tests/test-pr-merge-local-gate.sh`. A fake `gh` returns a merge sha that differs from the branch head read afterwards, and a fake poster records its argv.
- Red before the change: 8 FAIL (the post, its report, no-ran-on, moved head, dry run, failed post, bad merge sha, the `.sha` read).
- The usage-error checks passed before too (an unknown flag was already a usage error); they are the controls.

**Mutants (red, restored, cmp-checked):**

| Mutant | Result |
|---|---|
| LOCAL_OK never set | 6 FAIL |
| post even when the head moved | 1 FAIL |
| post on the branch head instead of the merge answer | 2 FAIL |
| accept any `--gate-rc` | 1 FAIL |
| no 40-hex check on the merge sha | 1 FAIL |
| `--ran-on` dropped | 1 FAIL |

`tests/test-pr-merge-stamp.sh`, `tests/test-pr-tools.sh` and `tests/test-local-gate-status.sh` are still green.

**Next:** realmwatch CHECK ci-master reads the newest default-branch `local-gate` status for jphein/* repos (Sen: after this merges), with "N no local gate" as a warn only when the count grows.

## 2026-12-22 — xreview r1 (DO-NOT-MERGE, 7 notes) answered

Merged origin/main first (main had since made the merge verdict read `merged:true`; the merge jq now also returns `.sha`).
Then: the status is posted only when the merge commit's tree equals the gated head's tree, and two unreadable trees never
compare equal (#1); `merged:false` in a 2xx answer is NOT MERGED, exit 3 (#2, main's check, now tested here);
`--gate-rc`, `--suite` and `--ran-on` are each allowed once and a non-zero rc is refused where it is read (#3); a blank
suite is refused and the suite is documented as the caller's attestation (#4); the by-hand line is `printf %q`-quoted with
the PR url, and a merge answer without a sha prints the recovery steps (#5); the fake answers the merge PUT only for a jq
reading `.merged` and `.sha`, the moved-head case records that the gate ran, and duplicate-flag, `merged:false`,
changed-tree and empty-tree cases were added (#6). `tests/test-pr-merge-local-gate.sh` all ok (10 red on the r1 code);
11/11 mutants red; test-pr-merge-stamp.sh and test-pr-tools.sh (85) still pass. #7 (the status fields) rests on
local-gate-status.sh's own tests.
