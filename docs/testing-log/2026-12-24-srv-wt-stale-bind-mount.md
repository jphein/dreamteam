# 2026-12-24 — CHECK srv-wt-stale: the base through another mount, and a list file directly in / (post-merge r1 of #642)

**Suite:** `tests/test-srv-wt-stale.sh` (extended) for `scripts/srv-wt-stale-check.sh` and `scripts/lib/srv_wt_stale.py`;
hermetic mutants in `tests/perturb-srv-wt-stale.sh`; the live probe `tests/probe-srv-wt-stale-bind.sh` (by hand, sudo) and
its mutants in `tests/perturb-srv-wt-stale-bind.sh` (by hand, sudo).

**Why:** the cross-model review of the merged #642 head found (1) a bind of `<base>/sub` onto another path is a second
path to the base's own dir that `realpath` cannot fold and the identity walk of a destination's ancestors misses, so
the list, the stderr file or the checks dir could be written in the base through it; (2) a list file directly in `/`
left the JSON sidecar's items empty (the wrapper took `realpath` of an empty dir part). Ruled: ENFORCE, never narrow;
the mount table read fails closed; the red test uses a REAL bind mount, in the test's own namespace or skipped with a
named reason, never a stub of the mount table; (2) red first in the same PR (lead, 12-24 00:0x and 00:3x).

**What it pins:**
- hermetic, any host: the measurer alone refuses the write when the mount table cannot be read, is empty, holds a line
  it cannot parse, or holds one such line among good ones (never skipped); the real table with no alias measures
  (control); the wrapper publishes nothing (rc 1, one stderr line) when the table cannot be read or parsed; a `python3`
  that fails outright publishes nothing (the guard cannot ask), and one that answers the mount check but fails as the
  measurer is still the old "measurer failed" fail line;
- hermetic, where an unprivileged mount namespace can be made (`unshare -Urm`): six cases with a real bind of
  `<base>/sub` onto an alias (list file, stderr file, checks dir each refused, nothing written in `<base>/sub`; a bind of
  a dir outside the base is written). Where it cannot (`kernel.apparmor_restrict_unprivileged_userns=1`, both lane
  hosts), the suite prints `SKIP: … : apparmor_restrict_unprivileged_userns=1` and the six cases are not counted;
- (2) a copy of the tree whose measurer prints a fixed `ok` and writes nothing, and whose `check-line.sh` prints the items
  path it is handed: a list file `/srv-wt-stale-items.tsv` gives that path (red before: `realpath: '': No such file or
  directory` and no items); a `x/../` spelling gives its resolved path and a bare name the cwd (controls). No file is
  made in `/`.
- live, by the probe (root, `unshare -m --propagation private`; the check itself runs as the calling user through
  `setpriv`): a tmpfs in the namespace holds the alias, so it exists only there; `<base>/sub` bound onto it; the list
  file, the stderr file and the checks dir in the alias are each refused (the checks dir: not published, rc 1) and
  `<base>/sub` stays empty; controls: the list on the tmpfs, on a tmpfs dir whose place on THAT device is the base's
  path (the device tells them apart), and on a tmpfs mounted over a bind of the base (the top mount is written). The
  host's mount table is counted with `findmnt` before and after: equal. Runs only on a host named in
  `SRVWT_PROBE_HOSTS`.

**Red first:** the new suite cases against the old code: 7 failed (the six fail-closed and items cases; the bind cases
skipped). The probe against main's code: 5 failed (every alias case `ok`, and 4 entries written in `<base>/sub` through
the bind). Hermetic mutants (7 new, 1 repointed): the writers do not ask the table; an unreadable table is fine; a bad
line is skipped; main's first check drops the mount reason; the guard does not ask; the guard passes a failed mount
check; the items dir is `realpath` of its text; repointed: the items read through the list's spelling. Probe mutants
(5): the device not compared, the mount root not joined, the first mount point holding it, the earlier line on a tie,
only the mount point compared; each red through the probe.

**(3) Found by the first live run of the installed weekly unit (12-24, one lane host):** the line was `fail ·
incomplete: … dir(s) could not be measured (… by the process table: a process of this user could not be inspected)`.
The unit has not yet run on the other three hosts it is installed on, but the same scan finds processes refused the
same way on each of them.
The processes were this user's sshd sessions, gpg-agent and ssh-agent, which are non-dumpable (the `/proc/<pid>` dir is
the user's but its `cwd`, `root` and `fd` entries are root's). The systemd user manager was another: it holds
CAP_WAKE_ALARM, which the ptrace access check refuses to a process without it. The header already named non-dumpable
processes as the stated limit, but the code counted them as unknown. Now a refused `cwd` is skipped only when its entry
is not this user's, or when the process holds a permitted capability this one lacks. Any other refusal stays unknown.
Cases: a non-dumpable child of the test's own (made with `prctl(PR_SET_DUMPABLE, 0)`) linked into a fixture `/proc`:
warn, not incomplete (red before). The user manager linked the same way, where one is refused by capability (else
skipped with the reason). Controls: a process dir that cannot be searched, and a `cwd` that is no link (EINVAL), both
still unknown. Mutants (3): a non-dumpable process is unknown; a process with a capability is unknown; every refused cwd
is skipped. All red. Two older mutants were repointed to the new text: the guard skips an absent base, and the run's
files may go under the base. Two were retired. "Another user's process is read" is now equivalent, because without the
uid gate that process's cwd is refused and its entry is not this user's, so `refused_by_design` skips it too; the gate
stays as the cheaper first guard. "An uninspectable cwd is no use" was the same mutation as "every refused cwd is
skipped". The whole harness at 20952b31 gave 175 red, 1 still green and 2 not applied: those are the three named here.
After the fixes, the repointed mutant and the one it folds into are red.

**Review round 1 (#648, CHANGES, 7 points), each fixed red first:**
1. A tmpfs hidden under a bind of `<base>/sub` laid over its parent was still in the table, and the longest mount point
   picked it. `mount_of()` now walks the mount tree: from the root mount, at each leading part of the path, the child
   of the current mount at that point, followed while one is stacked on it. Probe case "hidden".
2. A base whose parent the user cannot search skipped the mount check: it returned before reading the table. The
   base is no longer stat'ed for this check. Hermetic: such a base with an unreadable table publishes nothing (rc 1);
   with the real table the measurer's own stat fail is published (control). Probe case "locked": `<locked>/wt/sub`
   bound onto the checks dir is refused.
3. An overlay whose upper dir is `<base>/sub` has its own device, so the device check passed it, and its writes land
   in the base. The overlay's upper dir (from its super options) is now followed: refused when it is at or under the
   base, or reaches it through another mount or overlay (up to 8 deep). Probe case "overlay", plus a control overlay
   whose upper dir is outside the base (its list lands there).
4. The parser accepted malformed lines. Every line must now be exactly the kernel's shape: numeric ids, major:minor,
   a path mount point, options, optional fields, `-`, then exactly fs type, source and super options. A table cut
   short also refuses. Hermetic: six malformed lines (three were red before), a two-line table missing its final
   newline, and a control with optional fields and an escaped ` - ` in a path.
5. A view refused by design stopped the scan of the process's other views. Now only that view is skipped. Probe case
   "thread": a leader holding CAP_WAKE_ALARM (ambient, via `setpriv`) and a worker thread with no capabilities working
   in a candidate (`tests/lib/probe_thread_holder.py`). The candidate is held; an unheld old dir in the same run is
   listed (control).
6. `/proc/<pid>/cwd` is checked with PTRACE_MODE_READ_FSCREDS, which compares the target's permitted set with the
   caller's EFFECTIVE set; `refused_by_design()` now reads CapEff. No case or mutant: the suite runs without
   capabilities, so the two sets are equal there.
7. Any OSError was classified; now only EACCES and EPERM are. Hermetic: a cwd that is no link (EINVAL) with every
   capability bit in its status is still unknown (red before).

Probe at the r1 fix: 20 passed, 0 failed. Against the head before it (836fc71c): 7 failed, with 2 entries written in
`<base>/sub` and 3 in `<locked>/wt/sub`. The probe's mount count now waits up to 30 s after the namespace command for
sudo's own PAM session to unmount root's runtime dir (`/run/user/0` and a portal on it). That session once made the
count 57 against 56, and it was back to 56 twenty seconds later. Any line that still differs is printed. Probe mutants
(7): the device not compared, the mount root not joined, only the mount point compared, the parent not followed, one
mount per point (no stacking), an overlay's upper dir not followed, a refused view stops the process; all red.
Hermetic mutants (5): a line with extra fields parses, the ids need not be numbers, a table cut short parses, a base
that cannot be stat'ed skips the mount check, any cwd error is by design.

The whole harness at the r1 fix: 178 red, 1 still green, 2 not applied. The two not applied are repointed to the
new text ("an unreadable mount table is fine", "every refused cwd is skipped"); both red. The still green one ("a
checks dir under the base is still published", the wrapper's text check without its `return 1`) is equivalent now:
the mount check right after it refuses every dir the text check refuses. It is retired, and `m()` takes a second
old/new pair so ONE mutant drops both checks ("neither the text nor the mount check refuses a checks dir"); red.
The full suite on a second lane host failed the parse control: its extra line had the fixed id 1, and that host's
root mount has parent 1, so the table had no root and refused. The extra line is now a child of the host's root line
with an id 900000 above it (the suite alone there: 353/1 before, 354/0 after).

## Review round 2 (CHANGES, four overlay points, two probe points)

1-3. An overlay's writes land in its upper dir AND its work dir (a copy-up of a lower-only dir is staged there), and the
   kernel holds both as the mount objects it was given: a tmpfs laid over the upper dir's path after the overlay was
   mounted hides the real one from the table's option path, and an escaped comma was named as a parse risk (the super
   options were in fact kept escaped until after the split; moot now). Following the upper dir cannot prove where a
   write lands, so it is no longer modelled: a dir on an overlay mount is never written ("its dir is on an overlay
   mount"). Hermetic: a list file and a checks dir on an overlay whose upper and work dirs are outside the base (red
   before: both written); control, a list file off the overlay in the same table. Probe: "overlay2", an overlay with
   upper and work dirs outside the base, refused and nothing in its upper dir (before: written there).
4. A base on an overlay is backed by an upper tree a destination off the overlay reaches directly (another device, so
   the device check passed it). A base on an overlay now refuses every write ("the base is on an overlay mount").
   Hermetic: the measurer refuses a list file off the overlay, the wrapper publishes nothing (both red before). Probe:
   "base-overlay", the list file in the base overlay's upper `<wt>/sub`: the wrapper's guard refuses first, rc 1,
   nothing written (before: written).
5. No defect found in the wrapper (the reviewer's read).
6. The probe compared the host's mount table by line count; it now compares the whole sorted table (target, source,
   type), waiting up to 30 s for sudo's session mounts to go. The "before" table is taken only once root's session
   mounts from an earlier sudo are gone (up to 45 s): the probe-mutant harness's baseline, started straight after a
   probe run, once failed one assertion (the line was not kept; a dirty "before" is the inferred cause), and two runs
   back to back pass with the wait. A red baseline now prints its FAIL lines. The thread holder now records unshare's result and the
   probe needs it 0, and needs the worker's cwd (`<base>/held`) to differ from the leader's.

Probe at the r2 fix: 25 passed, 0 failed; against cec50987 with the new probe: 5 failed (four real, one the changed
message). Each of the base and state dirs is ext4 on every lane host and on the fleet host, so the new refusals
refuse nothing that runs today. Mutants: "an overlay destination is allowed" (repointed from "an overlay's upper dir is
not followed") and "a base on an overlay is allowed", in both harnesses.

Found while writing the round 3 question: a loop device stores its writes in a backing FILE, which may sit under the
base, on a device of its own (block major 7), so the device check passed it. So may a device STACKED on a loop
(device-mapper, md, LVM: a major of their own), and a btrfs on one (the table shows an anonymous 0:N). A dir on a loop
device or a device stacked on one is now never written: `loop_backed()` asks the table's device and the mount's source
(when a block device), and walks each one's `slaves` in sysfs; a level that cannot be read is refused. Hermetic, red
before (5 failed in two steps): a list file and a checks dir on a loop-backed mount; a dm device on a loop; a dm device
whose slaves cannot be listed; a btrfs-like 0:N mount whose source is /dev/loop0 (skipped, named, without
/dev/loop0); controls off the loop and a dm device on a disk. Live: `--mount-check` on the real checks dir passes on
the four hosts that run the check, and a real snap mount (squashfs on a loop) is refused (positive control). Mutants (6):
the refusal dropped, the major not asked, the slaves not walked, the source not asked, unreadable slaves fine, an
unknown device fine; all red. No probe case (a loop device is host-global state).

**Not covered:** a live loop device in the probe (hermetic and the snap control only); two sibling mounts with one parent at one point (made by propagation; the later line is taken); a host
whose root is an overlay (a container) refuses every write by the new rule, and no case shows that; the effective-set
rule (point 6 of round 1); a mount made between the table's read and the write (the stated residual race, as for links); a
mount namespace other than the check's own (the table is the reader's view); the probe proves one host's kernel and
filesystems (ext4 root, tmpfs); the six hermetic bind cases run on no lane host while the sysctl is 1.

## A private HOME for the suite (found by the fleet checks, not a review)

A whole run of `tests/perturb-srv-wt-stale.sh` published the REAL `srv-wt-stale-<host>.line` and err file on the lane
host (07:13, "lane-registry.sh list exit 127", the reader path inside the harness's copy). The case "an argument is 22"
runs the check with no seams, so the mutant "an argument is accepted" (on main since #642) ran the whole check on its
defaults: `$HOME/.local/state/checks`, the list and the err file, `~/srv/wt`. The suite now exports `HOME="$T/home"` at
the top, so every default the check and its lib fall back to (the shell's `$HOME/...` and Python's `expanduser`) is under
`$T`; and pins "an argument publishes nothing, even at its defaults" (no `srv-wt-stale*` under the private
`~/.local/state`). Red: under that mutant the new case FAILS (3 files, all under `$T`) and the real line, err file and
list keep their mtimes; green: 369/0. The real `/proc` is still read when a case drops `DREAMTEAM_SRVWT_PROC` (read-only).

## The by-design rule for the root and the fds too (found by the live line, not a review)

The installed unit (main, #642) read "incomplete: 109 dir(s) … by the process table" on a lane host: sshd, gpg-agent,
ssh-agent, sd-pam and the user manager, which this PR's `refused_by_design` already skips. With this PR's code the same
host still read "incomplete: 3 dir(s)": a process whose cwd read and whose fd dir was then refused (EACCES), gone a
moment later (one that turned non-dumpable or exec'd a setuid program between the two reads; lanes ssh in all day).
`users()` now asks `refused_by_design` of a refused root, fd dir and fd entry as it does of the cwd: the kernel guards
them with the same check. Cases (red at the earlier code: 2 failed): a fixture view whose cwd reads and whose fd dir is
mode 000 with a CapPrm this process lacks is the stated limit; the same with an fd dir of mode 0400 (listed, its entry
refused, the per-fd branch); controls: both with CapPrm 0 stay unknown, and a root that is no link (EINVAL) with every
capability stays unknown. Mutants: every refused root / fd dir / fd entry skipped, and a refused fd dir / fd entry never
by design; "every refused cwd is skipped" repointed (its text now occurs three times). Live, two runs back to back:
warn, 5 dirs listed, 0 incomplete. **Not covered:** a root refused BY DESIGN after its cwd read (no fixture makes
readlink of root alone refuse; its control is the EINVAL case), and the real transition itself (a live race, seen once).

## Review round 3 (CHANGES: three escapes and the probe's claim)

Round 3 judged the round-2 fixes, the thread setup and the root/fd by-design rule sound, and found three ways a write
could still reach the base: a btrfs subvolume of the base's filesystem mounted elsewhere (its own anonymous device, so
the device comparison misses it); loop escapes past the source check (a hidden `/dev/loopN`, a loop node outside
`/dev`, a multi-device btrfs with one loop member); and FUSE (bindfs), NFS or SMB of this host, which the docstring had
called a stated limit against a requirement that says NEVER. One rule answers all three: only filesystems whose storage
the table ties to ONE block device are written, and only beside a base on one (`FS_OK`: ext2, ext3, ext4, xfs, tmpfs);
every other type, destination or base, is refused with its reason, and so is xfs with a `logdev=` or `rtdev=`. For a
block type the device must be a real block device sysfs knows (an anonymous 0:N or a device with no
`/sys/dev/block` entry refuses: unknown is never safe); the source path is no longer asked. The probe's table is read
with the options too (a remount read-only changes them), a failed `findmnt` is never compared, and the assertion now
says what it shows: the two reads are equal, not that nothing was mounted and removed in between.

Cases (red at the round-2 code: 9 failed): a list file on btrfs, FUSE, NFS; xfs with a log device, with a realtime
device; ext4 on a device sysfs does not know, on an anonymous device; a base on FUSE (measurer and wrapper, rc 1).
Controls: xfs with neither, tmpfs. The btrfs-with-a-loop-source case is replaced (btrfs is refused by type), and the
loop case now reads an empty sysfs stand-in, so only the major can refuse it. Mutants: btrfs written, tmpfs not written,
any destination type written, any base type fine, xfs log devices not asked, the realtime device not asked, a device
unknown to sysfs fine, an anonymous block device fine; "the loop major is not asked" repointed; "the mount's source is
not asked" retired with its code. Live probe 25/0. **Not covered:** an ext3/ext4 external journal on a loop device
(the table does not name it; its writes are journal blocks, never the list's files); a host whose temp dir is on a type
outside `FS_OK` now fails the suite's controls (every lane host is ext4); the probe's options compare and its failed
read have no mutant (either would need the host's table to change, or findmnt to fail, during a run).

Found while writing the round-4 question: a partition has no `slaves` of its own. sysfs puts it under its parent
device (with a `partition` file), so `md0p1` on an md0 built on a loop read as no loop. `sysfs_loopy` now walks a
partition's parent. Case (red before: 1 failed): a partition of an md device on a loop is refused; control: a partition
of a plain disk measures. Mutant: a partition's parent is not walked. Read on the real table of one host: its root, an
NVMe partition, walks up to the disk (empty `slaves`) and is not a loop, so it is still written.

Also before round 4: nbd and ublk devices are loops by another name (a userspace server stores the writes in any file,
one under the base too) and have no slaves. `SERVED_DEVS` (loop, nbd, ublkb) is matched on each sysfs level's name.
Cases (red before: 3 failed): ext4 on nbd0, on ublkb0, on a partition of nbd1. Mutants: nbd written, ublk written.
**Not covered:** a SCSI disk that is really a file (an iSCSI or tcm_loop target on this host serving a file): it reads as
a plain `sd` leaf.

## Review round 4 (CHANGES: storage below the filesystem, the journal, swap, the probe's failed read)

Round 4 found that a device-name list cannot prove a device is real storage: a same-host SCSI target (tcm_loop, or
iSCSI to this host) and zram with a writeback device look like plain leaves and can store the writes in a file under
the base; a tmpfs can be swapped to a swap file under the base; an ext3/ext4 external journal IS shown
(`journal_dev=`), so the round-3 "the table does not name it" was wrong; two device-mapper views of one partition map
the same sectors under two device numbers, which the device compare skipped; and the probe still diffed an emptied
file after a failed read. The answer is an allowlist at the bottom of the stack instead of a name list:
`block_nodes()` walks a block filesystem's device (slaves; a partition through its parent's) and, for a destination,
every device at the bottom must hang off a PCI root bus in sysfs (`pciDDDD:BB`); loop, nbd, ublk, zram, md/dm with
such bottoms, SCSI targets and every other virtual device are refused. ext2/3/4 with `journal_dev=` or
`journal_path=` is refused like xfs `logdev=`; a tmpfs is written only when mounted `noswap`; a destination on another
device than the base's is refused when the two stacks share a node (or a partition's whole disk); a base whose device
cannot be read refuses a destination on another device. The suite's stand-in sysfs is now shaped like the real one
(`sys/dev/block`, `sys/devices/pci0000:00`, `sys/devices/virtual/block`), and the base's mount in those fixtures is
the real root line with its device set to 8:240, so no host's root number can collide with the stand-in's.

Cases (red at 5702fe64: 14 failed; 9 new refusals and 5 cases whose message is now the PCI-bus one): SCSI target,
iSCSI, zram; ext4 journal_dev, journal_path; tmpfs without noswap; dm over the base's partition, the base's whole
disk, dm over that disk; a base on a device sysfs does not know. Controls: ext4 on a PCI disk's partition, dm over
another partition of the base's disk, a partition of an md array on PCI disks (the parent walk), tmpfs with noswap,
dm over a PCI disk, xfs plain. 403/0 after. Live: the probe's tmpfs mounts are noswap and a new case mounts one
without it (refused): 26/0, table equal. Read on four hosts' real tables: the checks dir, the state dir and /var/tmp
still written; /boot on another partition of the base's disk (two hosts) still written; /run/user and /dev/shm
(tmpfs, no noswap) now refused. Mutants: the loop major (repointed), the partition's parent, the slaves walk,
unlistable slaves, an unknown device, a missing level, an anonymous device (repointed to `walk_dev`/`block_nodes`),
any bus, the ext journal, journal_path, tmpfs swap, shared storage, the whole-disk clause, the base's unreadable
device; the nbd/ublk name mutants retired with the name list. **Not covered:** a PCI disk that is itself a file (a
VM's emulated disk: the VM host is outside the check); two partitions whose ranges overlap (a corrupt table); two
LVs on one PV are refused when base and destination sit on different LVs (fail closed; no host runs that); the
probe's options compare and failed read still have no mutant; no live dm, md or SCSI-target case.
