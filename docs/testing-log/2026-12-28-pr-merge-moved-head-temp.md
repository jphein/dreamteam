# tests/test-pr-merge-stamp.sh: the moved-head refusal leaves no temp file (2026-12-28)

**Order:** drain-gpu1, Flow row for this PR (Sen's finish drain, 12-28). On 12-28 every gpu1 full suite (dreamteam #564, #570 and
#572) failed test-pr-merge-stamp. Its checks all passed, but run.sh refused the suite for one leftover temp file `pr-merge.XXXXXX`.

**Cause:** scripts/pr-merge.sh makes `$lerr_f` before it reads the file list. Every exit after that removes it except one: on a PR
over 300 files, a head that moved while the list was read refused with exit 3 and left the file. Found by an EXIT trap on a copy
of the script: the leaking exit was status 3 with nchanged=301 and the file list read.

**Change:** that refusal removes `$lerr_f` first. **Suite:** the existing big-moved case (line 124) now runs with its own TMPDIR,
and a new row checks that nothing is left there.

**Checks (gpu1, main 49f195b7):** red on main's script (`FAIL: the moved-head refusal left a temp file: pr-merge.SYViVG`, 1
FAILED); green at the fix (all ok, 0 entries left in a fresh TMPDIR). test-pr-merge-base, -filelist-error and -local-gate all ok.
The mutant is main's script itself (the removed `rm -f` is the whole fix).

**Not covered:** pr-merge.sh still has no EXIT trap. A later exit added between the temp file and its removal would leak again,
and run.sh's temp check is what catches it.
