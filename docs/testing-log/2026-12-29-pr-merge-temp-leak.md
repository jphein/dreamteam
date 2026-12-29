# 2026-12-29 · pr-merge: no temp file left behind on any exit

Flow 93fd8b97 (cb11's n-r ticket failed on it). Suite: `tests/test-pr-merge-stamp.sh`; mutants: `tests/perturb-pr-merge.sh` (M60, M61).

**The fault.** `scripts/pr-merge.sh` makes two temp files, `pr-merge.XXXXXX`: one for the file-list read's stderr and one for the
merge answer. Each was removed by hand on the paths that reached its `rm`. The refusal for a PR of more than 300 files whose head
moved while its file list was read exited without removing the first. The stamp suite's "big-moved" row takes that path, so every
run of the suite left one `pr-merge.*` in TMPDIR. `tests/run.sh` failed the suite for the leftover even though all of its own rows
passed (3 of 3 runs at e243abbd).

**What the suite pins now.**
- `run()` gives every call of the script an empty TMPDIR of its own (`$t/tmp`) and records anything the call leaves there.
- The big-moved row checks that its own refusal removed its temp file.
- A final row fails if any call in the suite left anything behind, naming the call, its exit status and the entries.
- Red at main (c902dc49): 2 FAIL (both naming the big-moved run), 204 ok. At the fix (e8314bef): 206/0 on three runs, with nothing
  left in TMPDIR.

**The fix.** One EXIT trap, set just before the first `mktemp`, removes both files when they are set. The existing `rm -f` lines stay.

**Mutants.** M60 drops the trap and M61 makes the trap keep the file list's file. Both are red (3 failing rows each), and the
baseline passes.

**Not covered.**
- A SIGKILL of the script leaves its temp file, as before; no trap runs then.
- The other pr-merge suites were run with an empty TMPDIR each and left nothing (stamp, base, filelist-error, gate-line,
  local-gate, cascade-local-gate, pr-tools, lead-stamp, train-gate-doc), but only the stamp suite counts leftovers as a row.
