# pr-merge.sh --method squash|merge (tests/test-pr-tools.sh)

Order: friction row 2026-12-15 21:56 PST (Sen): pr-merge.sh always squash-merged, and teamclaude keeps merge commits for its
upstream-sync history, so a lane had to ask before merging teamclaude #188. Lane: nebula-management.

**What changed in the suite.** The `gh` stub in `tests/test-pr-tools.sh` now appends the `merge_method=` field it was sent to the
call line in `calls.log` (`PUT repos/o/r/pulls/1/merge merge_method=squash`), so a check asserts what was SENT to the merge API,
not only what the script printed. Earlier greps on `PUT repos/o/r/pulls/1/merge` still match.

**New checks (8):**
- no flag sends `merge_method=squash` and the MERGED line says `by squash` (red before the change: the line had no method);
- `--method merge` sends `merge_method=merge`, the MERGED line says `by merge commit`, and `new main head:` is still printed (the
  cascade reads it) (red before: usage error);
- `--dry-run --method merge` names the method and issues no PUT (red before: usage error);
- `--method rebase`, `--method SQUASH` and `--method ''` are usage errors (exit 2) before ANY API call (calls.log empty);
- `--method` with no value after the operands is a usage error before any call.
The four usage-error checks passed before the change too (an unknown option was already a usage error): they are the controls.

**Mutants (red, by hand, restored and cmp-checked):** M1 the PUT ignores `$METHOD` (1 FAIL); M2 the method is not validated (3
FAIL: rebase, SQUASH, '' reach the API); M3 the label is always squash (2 FAIL). Suite 39/0 at the head; `test-pr-merge-stamp.sh`
all ok (45).

**Review round 1 (xreview gpt-6.1-sol, HOLD), fixed in the second commit:** `--gated-sha` took the NEXT flag as its value, so
`--method merge --gated-sha --dry-run o/r 1` dropped the dry run and merged (pre-existing); now an empty or flag-like value is a usage
error (any other non-head value still just re-gates). The old missing-value check never reached the handler (`o/r 1 --method` failed
the operand count). The usage-error checks are now one helper, each asserting exit 2 and an EMPTY call log: `--method` alone,
`--method --dry-run o/r 1`, `o/r 1 --method`, the r1 case, `--gated-sha` alone, `--gated-sha ''`, `--bogus`; plus the other flag order
(`--method merge --dry-run`) works. Suite 46/0; M4 (the `--gated-sha` check removed) → 2 FAIL (the r1 case and the empty value).

**Review round 2 (HOLD), fixed in the third commit:** the repo operand check `*/*` let `/`, `o/`, `/r`, `o/r/x` reach the
API (pre-existing); now exactly `owner/repo` (letters, digits, `_.-`). usage_case adds those four, `o r/x`, `or`, and a non-numeric PR.
Suite 53/0; M5 (the old `*/*` check) → 5 FAIL.

**Review round 3 (HOLD), fixed in the fourth commit:** `o/..`, `o/.`, `../r` passed the character check, and PR `0`/`000`
reached the API. Dot segments and a leading zero are now usage errors; tests add those plus `./r` and `01`. Suite 60/0;
M6 (dot check removed) 4 FAIL, M7 (zero allowed) 3 FAIL.

**Review round 4 (HOLD), fixed in the fifth commit:** the owner part allowed `_` and `.` (`o_/r` reached the API). The
owner is now letters, digits and hyphens, not starting with a hyphen; tests add `o_/r`, `o./r`, `-o/r`. Suite 63/0; M8 (old
owner rule) 2 FAIL; all eight mutants red.

**Review round 5 (HOLD), fixed in the sixth commit:** owners ending in a hyphen, with a double hyphen, or over 39
characters reached the API. The owner is now GitHub's rule (single hyphens between letters and digits, 1-39) and the name is
capped at 100. Tests add `o-/r`, `o--x/r`, a 40-character owner, a 101-character name, and a negative control: five valid
edge names (`a-b/r`, a 39-character owner, a 100-character name, `jphein/r.name_x-1`, `A1-b2-C3/.github`) still reach the
API. Suite 72/0; M8 (r4 owner rule) 3 FAIL, M9 (no length caps) 2 FAIL; all nine mutants red.

**Review round 6 (HOLD), fixed in the seventh commit:** the `{0,38}` counted letters and digits only, so a hyphenated
owner of 41 characters passed. The owner length is now checked as a whole (`${#owner} -le 39`); tests add a 41-character
alternating-hyphen owner (refused) and a 39-character one (valid, negative control). Suite 74/0; M9 (length check removed)
2 FAIL; all nine mutants applied and red.

**Not covered:** a real merge commit on GitHub (the stub answers the PUT); `rebase` is refused by design, not tested against the API;
callers (`~/work/checks/prmerge.sh`, cascade.sh) pass extra flags through unchanged but no suite runs them with `--method`.
