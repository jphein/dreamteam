# tests/test-install-units.sh: one step installs a CHECK timer pair from the tree (2026-12-25)

**Order:** friction row 2026-12-14 01:49 ("dreamteam user units (deployed infra, by hand per host)"); PR #700 (opened
12-25 PST). Finished by drain-gpu1 (Sen 12-27 17:15, finish register, oldest first). Infra class: one independent read
before the merge.

**Change:** new scripts/install-units.sh `[--dry-run] install <name>... | check`. Every name is checked before anything
changes, and one bad name installs nothing. Checks: both units exist in the tree as regular files, not symlinks; a timer
is present; each ExecStart script path, with %h expanded, exists on this host; `systemd-analyze --user verify` passes on
a staged copy. Then each file is copied and renamed into place (never linked into a synced tree), daemon-reload runs, and
the timer is enabled --now with its next fire read back. `check` lists the dreamteam-* units that differ from the tree.

**Suite:** tests/test-install-units.sh, 22 rows, hermetic: a fake tree (CLAUDE_PLUGIN_ROOT), a fake HOME and
XDG_CONFIG_HOME, and stub systemctl and systemd-analyze on PATH.

**Checks (gpu1, main merged in, ce441e55):** 22/0. With no script: 0/1. Mutants, each red: symlink allowed (21/1); a
missing ExecStart path allowed (21/1); verify skipped (20/2); linked, not copied (20/2). gpu1's real
~/.config/systemd/user was unchanged by the runs (nothing newer than the run's start).

**Not covered:** a real systemd user manager (stubbed); a unit whose ExecStart is not a .sh/.py path; a host whose
`systemd-analyze` is older than `--user verify`.

## 12-29: the Oracle rows (drain-gpu1)

An Oracle read of 4dd4f7ca (infra class) gave MERGE-WITH-ROWS. Every row is fixed at the next head:
- **A missing script got through the ExecStart check.** A quoted path, spaces around `=`, a `\` continuation, a last line with no newline, and ExecStartPre/Post were all missed. `exec_paths` now joins continuations and reads the last line. It reads every Exec* key, strips quotes and prefixes, and splits words without globbing. Over the 33 real services, the only new paths are the ExecStartPre/ExecStopPost scripts of three units, and all of them exist.
- **A stale `.new` symlink was written through and then installed.** The temp file now comes from mktemp and is moved with `mv -T`.
- **A directory in the unit's place took the file inside it.** It's now refused before anything is placed, and `mv -T` would also refuse it.
- **A failure after placement left a half-done install.** The old copies are kept in the staging dir. A failed placement or daemon-reload puts every unit placed so far back as it was (old file, old link or nothing) and exits 1.
- **The timer could reach past the pair.** A timer with `Unit=` naming another unit, or `Also=` in either file, is refused.

**Checks:** the suite grows 22 → 38 rows. Results: 38/0 at the head; 26/12 on 4dd4f7ca's script, where every new row is red. Fix mutants, each red: restore a no-op; a fixed temp name; only ExecStart read; quotes not stripped; continuation not joined; last line lost; Unit= unchecked; Also= unchecked. One survivor: dropping the up-front directory check alone stays green, because `mv -T` and the backup copy each still refuse it (by hand: with both the check and `-T` gone, the backup copy refuses, the service is restored, rc 1). gpu1's real ~/.config/systemd/user was unchanged by the runs.

**Not covered (still):** a real user manager; a symlinked `systemd/` dir in the tree (the tree is the repo or the plugin cache, trusted).

## 12-29: the second read (drain-gpu1)

An Oracle read of the fix at 63a9e2a5 gave DO-NOT-MERGE, on one confirmed bug: **a unit named twice** (`install x dreamteam-x.service`).
- On the second pass, the backup `cp -P` went through the first pass's backup of a linked unit and wrote the new unit into the link's target. That could be the synced tree, since timers-ctl links units there.
- On a failed reload, restore put the old copy back for the first entry, then found no backup for the second and removed it. Both old units were gone.

The read also named a signal during placement as untested; the EXIT trap only removed the staging dir.

**Fix:**
- A name given twice is taken once.
- A TERM, INT or HUP during placement puts the units placed so far back and exits 130.
- A unit is recorded before its move, so the one a signal catches mid-move is put back too.
- Restore removes a temp file the signal left.

**Checks:**
- Suite 38 → 41 rows: 41/0 at the head, 38/3 on 63a9e2a5.
- The red is the read's own: the victim file overwritten, the unit dir emptied, the new service left after a TERM.
- Mutants, each red: the name kept twice; no restore on a signal; the unit not recorded.
- gpu1's real ~/.config/systemd/user listing: md5 a07912a3… before and after.

**Still not covered:** a script with no .sh/.py extension (`bash %h/…/no-such-check` checks only /usr/bin/bash) and `Wants=`/`OnFailure=` in a timer, both noted by the read as low.

## 12-29: the third read (drain-gpu1)

An Oracle read of 1d8487f2 gave DO-NOT-MERGE, on three signal-path bugs:
- **A second signal during the put-back** re-ran restore. Its second pass found no backup for a unit it had just moved back, and removed it. A TERM while placing the timer, then a TERM while restore moved the old service back, left the old service deleted.
- **restore removed `$tmp`**, and `$tmp` could come from the environment before the first placement. A TERM at the first backup removed whatever file that named.
- **The trap was disarmed before daemon-reload.** A TERM during the reload left the new units placed and the backups deleted with the staging dir.

**Fix:**
- The trap ignores INT, TERM and HUP first thing, and restore does too, so the put-back runs once. restore also empties its list at the end.
- `tmp` is set empty before the trap is armed. Every removal in restore uses `${UD:?}` and `${tmp:?}`.
- The trap stays armed through daemon-reload, and is disarmed only after a successful reload. A signal during the reload puts the old units back and reloads again.
- The header now says the enable step is not covered: units placed and loaded but not enabled is a valid state, said on stderr, and a rerun finishes it.

**Checks:**
- Suite 41 → 44 rows: 44/0 at the head, 41/3 on 1d8487f2.
- The red is the read's own: the old service gone after a double TERM; the new service left after a TERM during the reload; the environment's file removed.
- Each TERM stub fires once, through a marker file.
- Mutants, each red: no signal ignore; no `tmp=` init; disarmed before the reload; no reload in the trap; `reloaded` never set.
- One survivor, equivalent: dropping the `placed=()` reset. Once restore starts, signals are ignored and restore is called at most once, so the reset is belt and braces.
- gpu1's real ~/.config/systemd/user: no entry changed since 12-27 08:12 (`ls -la --time-style=full-iso`). The listing md5 is 24c9a021… before and after these runs; the earlier a07912a3… used a different listing form.

## 12-29: the fourth read (drain-gpu1)

An Oracle read of 859bbc65 gave MERGE-WITH-ROWS. It confirmed all three round-3 bugs fixed (each fix removed gives 43/1 on its own test) and found two rows:
- **Test gap:** removing only one of the two signal ignores still passed. A second signal during a put-back that a failed step started, rather than a signal, was never tested.
- **Backup can be lost** (older than round 4): restore did not check whether moving the old copy back worked. If that move failed (a full disk, say), the EXIT trap deleted the staging dir, which held the only old copy.

**Fix:**
- A new test sends a TERM during the put-back that follows a failed daemon-reload.
- When an old copy cannot be moved back, restore says so, naming where the copy is kept, and the staging dir is not removed (`keep=1`). The EXIT trap removes it with `${stage:?}` otherwise.

**Checks:**
- Suite 44 → 46 rows: 46/0 at the head; 45/1 on 859bbc65 (the copy deleted, nothing named).
- Mutants, each red: restore's own ignore removed; keep never set; the EXIT trap ignoring keep; the move's result unchecked; no `tmp=` init; `reloaded` never set.
- One survivor: removing the handler's own ignore. restore ignores signals on its first line, so that leaves only the handler's single echo uncovered. Both ignores are kept as defence in depth.
- gpu1's real ~/.config/systemd/user listing: md5 24c9a021… before and after.

**The reader's delta confirmation (12-29, 859bbc65 → 3b5dd543): CONFIRMED,** both r4 rows closed. One low row, fixed in the next commit: deleting `keep=0` stayed green (under `set -u` the EXIT trap then fails and the stage is never removed), because no test checked that the stage goes, and the suite staged in the real runtime dir. The suite now stages under `$T/rt` and asserts it is empty after a good install: 47/0, and the keep=0 mutant goes red (46/1). The reader's mutant run had left 34 fake-unit staging dirs in /run/user/1000 (07:28–07:29); they were removed by that time window, and the suite no longer writes there.
