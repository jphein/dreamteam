# tests/test-sync-phase2.sh: config-pull's ensure_exec checks the bytes it makes executable

**The order:** issue 267; PR 507.

**What changed:** `scripts/lib/config_deploy.py` `ensure_exec(dfd, name, blob)` reads the bytes through the descriptor it opened
with O_NOFOLLOW and returns False unless they are the blob. A leaf replaced by ANOTHER regular file after its bytes were judged is
neither made executable nor passed as current; it counts as a local edit.

**Checks:** test-sync-phase2 180 (+2). The race driver gains `exec-swap-file`. Both race cases now assert an EXACT count: the edits
a plain pass finds in the tree at that moment, plus one. The old `edits=[1-9]` was already met by c.sh from the `appear` case. Red
on 5b77f20: 1 (the swapped-in file became 755, edits unchanged). Perturbation on a copy (the blob comparison removed): 1 red.

**Not covered:** a writer that changes the same inode in place between the comparison and the `fchmod` (the descriptor is the
same file, so the comparison cannot see a later write); the cost of reading every 100755 file on each pass is not measured.
