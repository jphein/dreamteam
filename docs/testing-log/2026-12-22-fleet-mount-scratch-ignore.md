# fleet-mount: scratch on the share has one transport (the Syncthing ignore line + a per-host CHECK)

Order: Flow row 1777a3e4, re-scoped by Sen 12-22 08:2x (no bind mounts; another lane reviews).
- (a) fleet-mount.sh writes `/<project>/scratch` into the lane host's `~/Projects/.stignore`, idempotent, red first.
- (b) A per-host CHECK.
- (c) The one-transport paragraph in the script's header.

**Suite:** `tests/test-fleet-mount-scratch.sh` (16 checks; a temp projects dir and a mount point that is never mounted; the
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
- `tests/test-fleet-mount.sh` is unchanged and still green (65/0). Its "note" checks first caught the no-user line, which
  then said "note:" and was reworded.

**Mutants:** `tests/perturb-fleet-mount-scratch.sh`, 15, all applied, all red:
target resolved instead of read · any symlink counts · plain dirs count · names not checked · the (?d) form not seen ·
every line re-added · symlinked .stignore followed · root may write · no newline before append · check misses a missing
line · check ok when lines are missing · check exits 0 on fail · install skips scratch-ignore · install silent with no
user · usage hides the new modes.

**Units:** `systemd/dreamteam-scratch-ignore.{service,timer}` (daily 05:25, read only, enabled by hand per lane host).
`systemd-analyze --user verify` is clean. The row is in docs/CHECKS.md.

**Live (by hand, 2026-12-22):**
- On the lane host with the 7 lines, `scratch-check` reads ok (7 dirs) and `scratch-ignore` changes nothing (sha256 of
  the file the same before and after).
- Positive control there: a copy missing one line reads fail, naming it.
- The other hosts were read only:
  - two GPU hosts have 8 share-backed scratch symlinks each and no line;
  - two more have 1 each and no line;
  - no "traverses symlink" lines in either GPU host's recent syslog.
- Their lines are a deploy step after merge, not part of this PR.

**Not covered:**
- `install` under real sudo with `runuser` (the tests stub the runner and skip the root check).
- The timer on a host (deploy).
