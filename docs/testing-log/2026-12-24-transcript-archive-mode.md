# transcript-archive: the script is committed executable

**Order:** Flow row 97f20990. `scripts/transcript-archive.sh` was tracked as mode 100644, so running it by path exited 126.

**Change:** the script's index mode is now 100755 (content unchanged, same blob).

**Suite:** `tests/test-transcript-archive.sh` gains one check (43 in all): the index entry for the script has mode 100755.
It runs only where the index entry IS this file (its blob equals `git hash-object` of the file); in a synced tree whose
`.git` lags, the mode is unknowable from that host and the case prints SKIP, the same shape as the lane-style hook's check.

**Red first:** the new check alone, at the old mode (100644), failed: `the script's index mode is 100644, not 100755`
(42 passed, 1 failed). After `git update-index --chmod=+x`: 43 passed, 0 failed. Running the script by path then exits 2 on a
bad flag (usage), not 126.

**Not covered:**
- No mutant in `tests/perturb-transcript-archive.sh`: that runner mutates the script's text, and the mode is not text.
- A tree without `.git`, or whose `.git` lags, skips the check rather than failing it.
