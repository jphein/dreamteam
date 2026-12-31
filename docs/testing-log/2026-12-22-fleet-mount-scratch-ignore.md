# fleet-mount: scratch on the share has one transport (the Syncthing ignore line + a per-host CHECK)

Order: Flow row 1777a3e4, re-scoped by Sen 12-22 08:2x (no bind mounts; another lane reviews).
- (a) fleet-mount.sh writes `/<project>/scratch` into the lane host's `~/Projects/.stignore`, idempotent, red first.
- (b) A per-host CHECK.
- (c) The one-transport paragraph in the script's header.

**Suite:** `tests/test-fleet-mount-scratch.sh` (28 checks; a temp projects dir and a mount point that is never mounted; the
CHECK line goes to a temp checks dir through the shared writer). It was red before the change (2 passed, 13 failed).

What it pins:
- `scratch-ignore` adds one line per `~/Projects/<p>/scratch` that is a symlink whose target is under the mount point:
  - a plain scratch dir, or a symlink elsewhere, gets no line;
  - older lines stay;
  - a second run changes nothing;
  - a line already there, bare or with `(?d)`, is not repeated;
  - a file without a final newline is not glued to the new line;
  - the target is read with readlink and never resolved, so the mount point is never touched;
  - a symlinked `.stignore` is refused (3) and its target untouched;
  - a project name outside `[A-Za-z0-9._-]` gets no line and is named;
  - a missing `.stignore` is created;
  - root is refused (2).
- `scratch-check`:
  - fail naming every share-backed scratch without its line (and only those);
  - ok once all are there;
  - ok saying "no scratch" when none links into the share.
- `install` runs `scratch-ignore` as SUDO_USER (a stub runner). Without one it names the step it did not run.
- An unknown mode is 2, and the usage names the new modes.
- Review r1 (peer lane), all 4 taken; the 6 new cases were red before the fix (19 passed, 6 failed):
  1. REQUIRED. `.stignore` is first match wins, and a pattern on a directory covers what is under it. So a scratch
     line counts only above the first barrier: a `!` line (also inside the `(?i)`/`(?d)` prefixes) or an `#include`.
     New lines are written there, in place (inode, owner and mode kept).
  2. The ok line says the line is there, not that Syncthing obeys it.
  3. A relative link into the share is read lexically (`realpath -m -s`) and gets its line. A mount point with a
     trailing `/` was already refused (2).
  4. One run at a time: a flock outside ~/Projects; a held lock is 3 and writes nothing.
- Review r2 (peer lane), all 3 taken; the 3 new cases were red first (25 passed, 3 failed):
  1. REQUIRED. The in-place write truncates first. A full copy is now kept outside ~/Projects before it, and a write
     that fails (a stub writer: half a line, then exit 1) is answered by writing the copy back: 3, file unchanged,
     copy and new text kept and named. A good write leaves neither behind.
  2. The header comment is written once (a later project adds only its line).
  3. Under `install`, the lock and the temp dir are passed under the user's own home (`runuser` keeps root's
     XDG_RUNTIME_DIR).
- `tests/test-fleet-mount.sh` is unchanged and still green (65/0). Its "note" checks first caught the no-user line, which
  then said "note:" and was reworded.

**Mutants:** `tests/perturb-fleet-mount-scratch.sh`, 27, all applied, all red:
target resolved instead of read · any symlink counts · plain dirs count · names not checked · the (?d) form not seen ·
every line re-added · symlinked .stignore followed · root may write · no newline before append · check misses a missing
line · check ok when lines are missing · check exits 0 on fail · install skips scratch-ignore · install silent with no
user · usage hides the new modes · appended, not above the barrier · a line below a ! counts · ! inside a prefix
not seen · #include not a barrier · relative links skipped · no lock · ok claims the outcome · a failed write not
undone · no copy kept before the write · a good write leaves its files · header written every time · install lock in
root's env.

**Units:** `systemd/dreamteam-scratch-ignore.{service,timer}` (daily 05:25, read only, enabled by hand per lane host).
`systemd-analyze --user verify` is clean. The row is in docs/CHECKS.md.

**Live (by hand, 2026-12-22):**
- On the lane host with the 7 lines, `scratch-check` at the first head read ok (7 dirs), and `scratch-ignore` changed
  nothing (sha256 of the file the same before and after).
- After review r1 the same host reads FAIL (7 of 7): its 7 lines sit below `!/<p>/**/.cargo/config.toml` lines, which
  win for such a file under a scratch dir. That is the reviewer's case, found on the real file. Running
  `scratch-ignore` there after merge fixes it.
- Positive control there: a copy missing one line reads fail, naming it.
- The other hosts were read only:
  - two GPU hosts have 8 share-backed scratch symlinks each and no line;
  - two more have 1 each and no line;
  - no "traverses symlink" lines in either GPU host's recent syslog.
- Their lines are a deploy step after merge, not part of this PR.

**Not covered:**
- `install` under real sudo with `runuser` (the tests stub the runner and skip the root check).
- The timer on a host (deploy).
