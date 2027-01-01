# pr-gate: the NO CHECKS line names the way through (2026-12-27)

**Order:** friction row 2026-12-15 16:49. On a repo without CI `pr-gate.sh` exits 4 and said only "gate on the local
suite + review". `pr-merge.sh` has named `--gated-sha` for that case since 2026-12-24; the gate's own line, which is all
a caller sees who runs the gate alone, did not.

**What changed.** On a head with no check runs `pr-gate.sh` now asks whether that head's tree holds `.github/workflows`:
- none: the line ends with the command for this very PR, ready to paste: the sibling `pr-merge.sh` (its path quoted, and
  written from `~` when it is under the home directory: the line may be pasted into a public PR),
  `--gated-sha <full head sha>`, the `--gate-rc 0 --suite` flags `pr-merge.sh` always asks for (since #815), then the repo and the PR;
- there are workflows: it says so and names no way through, because the checks may still be on their way;
- it cannot tell: it says that, and names no way through.

Exit code 4, the one-line form and the start of the line are as before. `workflows/overnight.js` tells the merge warden to
ignore such a printed command: exit 4 stays "do not merge" for it.

**Suites:**
- `tests/test-pr-gate-nochecks.sh`, 27 checks, a fake `gh`, no network. The printed command is run word for word as a
  dry run, on an ordinary and on a sensitive PR and from a directory whose name holds a space and a quote; `pr-merge.sh`
  accepts it and makes no merge call. Six unreadable, truncated or odd tree answers name no way through. Controls: a
  green, a red and a running verdict never name it.
- `tests/test-overnight-workflow.sh`: one check on the warden's prompt.

**Red first**, three times: 5 of the first 11 checks failed on main's script. For the review's four additions 10 of the 22 failed
on the first fix, and the new warden check failed. Then 2 of the 5 home-directory
checks failed; the other 3 are controls.

**Mutants:** `tests/perturb-pr-gate-nochecks.sh`, 25, run by hand. The PR says how they came out.

Unchanged and green: `test-pr-tools.sh` (111), `test-pr-merge-stamp.sh`, `test-pr-merge-local-gate.sh`.

**Not covered:**
- CI that is not in `.github/workflows` (an outside service that posts check runs later) still reads as "no CI".
- `pr-merge.sh` prints its own hint after exit 4, with or without workflows; it is not changed here.
