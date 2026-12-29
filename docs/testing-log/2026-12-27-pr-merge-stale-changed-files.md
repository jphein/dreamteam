# pr-merge.sh: a stale changed_files on a stacked PR (2026-12-27)

**Order:** friction line 1288 (2026-12-26 15:09, pr-merge.sh), Flow de0d344d (Sen 12:21). car-coop#28 was stacked on another PR. After
that one merged, the PR's `changed_files` still counted the old base (68) while the compare by sha listed 29, so the stamp gate
refused a stamped PR ("cannot read a complete file list"). A PATCH of the PR's base to the base it already had refreshed the count.

**Fix:** in `scripts/pr-merge.sh`, when the validated compare read fails, the compare's own count is asked for. Only a readable
count that differs from `changed_files` leads to ONE refresh: PATCH base=<its base> (the answer must name that base), the head
read again and unchanged, `changed_files` read again, and the same validated read run once more. Any failure on that path refuses
(exit 3), as before. The count probe only decides whether to refresh; the list judged is the one the validated read returned. A
dry run writes nothing: it refuses and prints the PATCH command.

**Suite:** `tests/test-pr-merge-stamp.sh`, 7 new rows (212 in all). The fake `gh` serves a PATCH of the base and a count that
changes after it (`REFRESHED_CHANGED`, `PATCH_FAIL`). On the old script 4 fail: the refresh that merges, the message when one
refresh does not help, the dry run's hint with no PATCH, and a sensitive path judged after the refresh. 3 are controls that pass on
both: a failing PATCH, a head that moved across the refresh, and no PATCH for an unusable answer (an empty entry, an error object).
`tests/test-pr-merge-local-gate.sh` is unchanged and green (31).

**Mutants** (`tests/perturb-pr-merge.sh`): M42 to M46 are new, one per rule: the PATCH dropped, the head not re-read, a dry run that
refreshes, a refresh on any failed read, no validated read after the refresh. Run 2026-12-27: 46 mutants, 45 RED, one
NOT APPLIED: M37's anchor (`-f "base=$base" --jq '.base.ref'`) now also matches the refresh line, so it is anchored on the
retarget loop's `pulls/$n"` and was rerun alone: RED. `PERTURB_ONLY=<ERE>` reruns only the mutants whose name matches (no match:
exit 2, nothing judged).

**Oracle nits (nebula, comment 8132149918):** N1, a PR retargeted between the first read and the refresh was PATCHed back to
the old base: red row stale-retargeted (04407149: rc 0, merged), fixed by reading `.base.ref` again just before the PATCH and
refusing (exit 3) when it changed; mutant M47 drops that check: RED. N2 (the PATCH is an "edited" event and a write made
before the stamp check) is said in the script's comment. Rerun: stamp all ok, local-gate all ok, pr-tools 111/111,
testing-log 7; `PERTURB_ONLY='^M(37|4[2-7]) '` 7 mutants, 7 RED.

Since the merge of main d37caf68 (2026-12-28) the mutants M42 to M47 named here are M60 to M65: main took those numbers. Since train cb12
(2026-12-29), where #818 took M60 to M62, they are M63 to M68.

**Not covered:** no live PATCH was made by this PR. That a same-base PATCH makes GitHub count again rests on the manual fix of
car-coop#28 (friction line 1288); if GitHub counts asynchronously, one re-read can still be stale, and the refusal then says
"after a refresh". A stale count over 300 goes to the PR files endpoint, which this does not refresh.

**Cut from cb11 (2026-12-29): a temp file left behind.** teamclaude bisected a leftover `pr-merge.XXXXXX` to this PR: main
leaves 1, main with this PR 7. The refresh added exits between `$lerr_f`'s mktemp and its removal (dry run, PATCH failed,
head moved, retargeted), and the first `changed_files` read moved into that window (its 2 exits). **Change:** an EXIT trap
removes `$lerr_f` from its mktemp to its removal, then is cleared; it also covers main's moved-head exit over 300 files
(#830 fixes that line by itself; the two merge cleanly). **Test:** `run()` in test-pr-merge-stamp.sh gives each run an empty
TMPDIR and fails the row when anything is left: 7 FAIL at 5f23b12c (red 92c97e0f), all ok at the fix; main's script: 1.
Mutant M66 (the trap dropped; M69 since train cb12): RED, 8 failing. M60 to M65 (M63 to M68 since cb12) still RED. pr-merge-base, -filelist-error, -gate-line,
-local-gate and pr-tools all ok with 0 entries left in a fresh TMPDIR. One perturb baseline run was red in test-pr-tools
("failing check not caught") and green on three reruns, here and at 5f23b12c: a flake, not this change.
