# transcript-archive: the source is renamed aside, re-verified, then unlinked (Flow fa909e8d)

**Suite:** `tests/test-transcript-archive.sh`. Earlier entry: `2026-12-22-transcript-archive-key-argv.md`.

**The fault (xreview #601 r1 point 4, pre-existing since #592):** after the post-copy check (the source's size, mtime and
sha256 equal to what was copied, not live, not held open) the script wrote the marker and ran `rm`. A writer appending
between that check and the `rm` lost its bytes, and the marker claimed an archive of a file that no longer matched.

**The fix:** the source is renamed aside in its own directory (`.<name>.removing.<pid>`, one atomic rename, so a new open of the
path no longer reaches it); nothing may hold the aside copy open and it must still have the size, mtime and sha256 the archive
holds; only then is it unlinked. A mismatch puts it back with `mv -n` (never over a new file at the path; if one is there, the
old bytes stay at the aside name and the FAILED line names it), drops the marker, and fails the file.

**What it pins (new):**
- 6c: the lane-registry stub's SECOND read (the re-read after the post-copy check) appends a line to the source; the source is
  back with that line, no marker, FAILED "the source changed after the check", nothing left aside;
- 6e: the same moment, the first byte rewritten in place with the mtime put back (same size, same mtime): only the sha256
  re-read sees it; put back, no marker, FAILED, and the source differs from the archive copy;
- 6d (control): the counter runs, the write goes to another file: archived, nothing left aside.

**Red first:** against main's script, 6c and 6e fail (43 passed, 2 failed); 45 passed, 0 failed with the fix.

**Changed (case 13):** it grepped only "changed", which the new aside FAILED line also carries, so the mutant that drops the
check before the marker ("source change not seen") survived the new code (the aside check still kept the file). Case 13 now
requires "the source changed during the copy: kept", which only the check before the marker prints.

**Mutants (`tests/perturb-transcript-archive.sh`):** the sha256 not re-read aside; a changed source not put back; the
marker kept on a mismatch; the aside copy left behind; "source not removed" repointed at the rename. Whole file: 43 mutants
RED, 0 problems (42 in one run, "source change not seen" rerun alone after case 13 was tightened).

**Not covered:** a writer that opens the PATH after the rename creates a new file there; that file is kept and is not this
run's concern (the next run judges it). The window between the holder read and the unlink is covered only for a writer that
already held the file open (it is seen by the holder read) or reaches it by its old path (it cannot, after the rename).

Order: Sen 2026-12-23 10:13 (Flow fa909e8d, part of cbec3d5d).
