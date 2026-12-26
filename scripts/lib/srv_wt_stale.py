#!/usr/bin/env python3
"""dreamteam — the measurer behind CHECK srv-wt-stale (Flow row f68b1730, Sen 2026-12-22 13:3x).

    srv_wt_stale.py            (settings by environment, below; prints ONE line: "<ok|warn|fail>\t<fact>")

A gate clone or bundle extract under ~/srv/wt that is over a size floor, quiet for a while, has no process working
in it and holds no registered lane's working directory is a REVIEW CANDIDATE: its owner looks at it and removes it
only after checking it holds no uncommitted, unpushed or untracked work (none of that is checked here, and a listed
dir need not be a git clone at all). This lists such directories PER OWNER and never deletes, moves or writes
anything under the base. It only reads. Its own files (the list, the stderr file) and the wrapper's checks dir are
each refused when their dir resolves to the base or below it: at the start, and again by each writer right before it
writes (the wrapper checks the checks dir before the measurer and again before publishing). A link swapped in between
such a check and the write it guards is the residual race, as for the list itself (xreview #640 r2-r5). The same
checks refuse the base reached through ANOTHER MOUNT of it (a bind of <base>/sub onto an alias, which realpath cannot
fold): the mount table (/proc/self/mountinfo) gives the mount each dir is reached through, by the mount tree (from the
root mount, at each leading part of the path, the mount whose parent is the current one, followed while one is
stacked on it: a mount hidden under a bind laid over its parent is never chosen); a destination dir on the base's
device whose place there (the mount's root joined with the path under its mount point) is at or under the base's
place there is refused (#648 r1). A dir on an overlay mount is never written, and a base on one refuses every write
(#648 r2): an overlay's writes land in upper and work dirs the kernel holds as mount objects, which the paths in its
options cannot be tied to. A dir on a loop device, or a device stacked on one, is never written (its backing file may be under the base). The
base is never stat'ed for this check (a base whose parent
cannot be searched is checked by its resolved path like any other). A table that cannot be read, is empty, over
4 MiB or cut short, or holds one line that is not exactly the kernel's shape refuses every write (fail closed). A
mount made between that read and the write is the same residual race. Not seen (the stated limit): a filesystem that
stores its files in another path by a daemon or a network export (FUSE such as bindfs or mergerfs, NFS or SMB of this
host). The wrapper asks the same question through
`srv_wt_stale.py --mount-check <base> <dir>` (exit 0 and silent: not an alias; anything else is refused). Proof on a
host without unprivileged mount namespaces: tests/probe-srv-wt-stale-bind.sh, by hand, under sudo (#642 post-merge r1).

A directory directly under the base is LISTED when all of this holds:
  1. it is a real directory (not a symlink) and its name does not start with "." (a trash or quarantine dir);
  2. its size (`du -skx`, this filesystem only) is at least DREAMTEAM_SRVWT_MIN_MB (default 1024 MiB);
  3. it is quiet: no MODIFICATION time (mtime) among the directory itself, its direct entries and its git state
     (.git, .git/HEAD, .git/index, .git/logs/HEAD, .git/refs/heads) is within the last DREAMTEAM_SRVWT_QUIET_HOURS
     (default 72); a deeper change alone is not seen (a full walk of every tree would be the cost; the size pass
     already walks it through du, which reports no times), and neither is a change of metadata only (a chmod, a
     chown, a new hard link: the ctime moves, the mtime does not; ctime is not read, since no fixture or restore can
     set it back) (xreview #640 r1);
  4. no process of THIS user has its working directory, its root or an open file's PATH at or below it (read from
     <proc>/*/cwd, root and fd link targets, the whole table each time; a process whose leader exited is read through
     <proc>/<pid>/task/*). A running heavy-run job is such a process: its cwd is in the tree. NOT seen: a process of
     another user, a non-dumpable one (its entries are root's) or one holding a capability this process lacks
     (the kernel refuses its cwd to this user; each is skipped), a process in another mount
     namespace or one that reached the dir through a bind mount (its paths name another spelling), a file of the dir
     held open through a hard link outside it (the fd names the other link; matching every open file by inode is not
     done), a kernel reference with no path in the fd table (a UNIX socket bound in the dir reads socket:[n], an
     inotify watch and an io_uring fixed file read anon_inode:…, an fd in flight over SCM_RIGHTS is in no table), a
     memory-mapped file with no open fd, and a process that starts after the final pass. An inspectable process of
     this user that cannot be read is unknown, but only after it was read once more (DREAMTEAM_SRVWT_RETRY_SECS, default
     0.2 s later) and is still there and still unreadable: a view that vanished between a refusal and the follow-up
     read is gone, and so is a process that exited or exec'd in between (the first live run failed on one that was
     gone minutes later, Flow row e00d5dbf). The fail line names up to three such processes as `pid comm step errno`;
     a dir held by a live, readable process is dropped from the list (never a fail);
  5. no registered lane's cwd is at or below it, and it is not inside a lane's cwd (`lane-registry.sh list`, its
     fifth column, made canonical with realpath like the base; a lane cwd of "/" holds every dir; a record that is
     not exactly six tab-separated fields is a fail, since a tab or a newline inside a cwd splits it). A cwd is
     resolved strictly: one that cannot be resolved is a fail; one that no longer exists protects nothing. A lane
     reaching a dir through a bind mount or another alias that realpath does not fold is not seen.
The list is a SAMPLE, never a lock: after every size is read, a final pass reads the lane registry again and, for each
listed dir, its type and identity (device and inode, as first read: a dir replaced since by another dir or a symlink
is dropped), its times and its users. What changes after that pass is not seen, and "quiet" is the times of rule 3,
not proof that nothing changed deeper down.
Unknown is never ok: a base, process table or lane list that cannot be read is a fail, and so is a run in which a
candidate's size (du's exit status not 0, or no total) or its times could not be measured. Only a base that does not
exist (ENOENT) is ok, and the base as given is also walked by the kernel: a spelling it refuses ("file/..", a dir
it cannot search, then "..") is a fail, never the dir realpath folds it to. A failing reader's stderr is never
published: the fact names the reader and its exit status, and the stderr itself (its first 4 KiB) goes to
DREAMTEAM_SRVWT_ERR (default ~/.local/state/dreamteam/srv-wt-stale.err, mode 0600).

Owner: the repo named by `remote "origin"` url in .git/config (read as text, git is not run; the last path part,
".git" dropped, then "<owner>/<name>"; a config that exists but cannot be read is unknown for a dir that would
otherwise be listed: one that is recent, under the size floor or protected by a lane is dropped before its owner is
read, so its config is never read), looked up in the owner
map (`owner-map.sh list`: key TAB lane, an optional TAB note; any other record is a fail); else the
longest owner-map key that the directory name starts with, followed by "-", "_", "." or the end; else "unresolved".

The full list goes to DREAMTEAM_SRVWT_OUT (default ~/.local/state/dreamteam/srv-wt-stale.tsv): owner, MiB, name, why
(quiet hours), written to a temp file and renamed over the old one. The list is the record; the published line's
per-owner sums are a summary of it, with names escaped for display, not meant to be parsed back. The name is escaped reversibly (`\\\\` for a
backslash, `\\xNN` for a control character, tab and newline among them, and for a byte that is not UTF-8), so a name
can neither add a field or a row nor stop the write.

Settings (each also a test seam): DREAMTEAM_SRVWT_BASE (~/srv/wt), DREAMTEAM_SRVWT_MIN_MB, DREAMTEAM_SRVWT_QUIET_HOURS,
DREAMTEAM_SRVWT_LANES (a file holding `lane-registry.sh list` output; default: run it), DREAMTEAM_SRVWT_OWNERS (a file
holding `owner-map.sh list` output; default: run it), DREAMTEAM_SRVWT_PROC (/proc), DREAMTEAM_SRVWT_NOW (epoch
seconds), DREAMTEAM_SRVWT_OUT, DREAMTEAM_SRVWT_ERR, DREAMTEAM_SRVWT_LIST_SECS (1 to 600, default 60: how long a
reader may take), DREAMTEAM_SRVWT_RETRY_SECS (0 to 10, default 0.2: the pause before an unknown process is read again).
Memory: the measurer's own is small (`du -skx` held 10 MB over 600k hard-linked files); the unit's 2.4 G peak is page cache and
slab charged to its cgroup, bounded by MemoryHigh=1G / MemoryMax=3G in systemd/dreamteam-srv-wt-stale.service. DREAMTEAM_SRVWT_MOUNTINFO (/proc/self/mountinfo) and DREAMTEAM_SRVWT_SYSBLOCK (/sys/dev/block) are
test seams: the fail-closed refusals and the overlay and loop cases; a real bind is the probe's."""
import errno
import os
import re
import signal
import stat
import subprocess
import sys
import tempfile
import threading
import time
import unicodedata

ROOT = os.path.dirname(os.path.dirname(os.path.dirname(os.path.abspath(__file__))))
GIT_STATE = (".git", ".git/HEAD", ".git/index", ".git/logs/HEAD", ".git/refs/heads")


def setting(name, default, lo, hi):
    raw = os.environ.get(name, "")
    if raw == "":
        return default
    if not re.fullmatch(r"[0-9]{1,9}", raw) or not lo <= int(raw) <= hi:
        raise ValueError(f"{name} must be a whole number from {lo} to {hi}")
    return int(raw)


WHY = {}   # env name -> why the last read_list of it failed, for the fail fact: built ONLY from fixed text, the
           # script's name, an integer exit status and libc's strerror text (xreview #602 r1: no stderr, no path)
ERR_CAP = 4096
OUT_CAP = 16 * 1024 * 1024   # a reader's stdout past this is a broken reader, never a list (xreview #602 r5)
# the forms lane-registry.sh itself holds a record to (its RX_NAME and RX_CWD; ".." is left to realpath here)
RX_LANE_NAME = re.compile(r"[A-Za-z0-9][A-Za-z0-9_.-]{0,62}")
RX_LANE_CWD = re.compile(r"/[A-Za-z0-9_./ +@-]*")


BASE = []      # the resolved base, set by main(); each writer checks its own dir against it again (xreview #640 r5)
RAW_BASE = []  # the base as given: resolved again at each write, so a base moved and linked is seen (xreview #640 r6)
BASE_ID = []   # the base dir's (device, inode) once stat'ed: that dir is never written in, wherever it has moved (r6)


MOUNTINFO_CAP = 4 * 1024 * 1024   # a mount table past this is not read: refused, like one that cannot be read
UNDER = "its dir is now under the base"
MOUNTED = "its dir is the base through another mount of it"
ON_OVERLAY = "its dir is on an overlay mount, whose writes land in dirs the mount table cannot tie to the base"
BASE_OVERLAY = "the base is on an overlay mount, whose backing dirs the mount table cannot tie to its dir"
ON_LOOP = "its dir is on a loop device, whose backing file the mount table does not show"
ON_VIRTUAL = ("its dir is on a device that is not a disk on a PCI bus (a loop, nbd, ublk, zram or SCSI-target device,"
              " or one stacked on such, may store its writes in a file the mount table does not show)")
ON_SHARED = ("its dir is on a device that shares storage with the base's device (two device-mapper or md views of one"
             " disk), so its place there cannot be compared with the base's")
ON_EXT_JOURNAL = "its dir is on an ext2/3/4 mount with an external journal, which the check does not follow"
ON_TMPFS_SWAP = ("its dir is on a tmpfs mounted without noswap, whose pages can be swapped to a swap file the check does"
                 " not follow")
PCI_ROOT = re.compile(r"pci[0-9a-f]{4}:[0-9a-f]{2}")   # a PCI root bus in /sys/devices: every physical disk hangs off one
LOOP_MAJOR = "7"   # the block major of every loop device (Linux's LOOP_MAJOR)
EXT_FS = ("ext2", "ext3", "ext4")
BLOCK_FS = EXT_FS + ("xfs",)   # one block device in the table holds all of it (xfs: no logdev/rtdev)
FS_OK = BLOCK_FS + ("tmpfs",)   # #648 r3: the only types written, and the only types a base may be on
ON_OTHER_FS = ("its dir is on a filesystem type the check cannot tie to one block device (it writes only on ext2, "
               "ext3, ext4, xfs and tmpfs)")
BASE_OTHER_FS = ("the base is on a filesystem type the check cannot tie to one block device (it writes only beside a "
                 "base on ext2, ext3, ext4, xfs or tmpfs)")
ON_XFS_DEV = "its dir is on an xfs mount with a separate log or realtime device, which the check does not follow"
NO_DEV = "the devices under its dir could not be read, so its dir could not be checked against the base"
NO_TABLE = "the mount table could not be read, so its dir could not be checked against the base"


def unesc(s):
    """A mount table field as the kernel escaped it (\040 space, \011 tab, \012 newline, \134 backslash, \054 comma)."""
    return re.sub(r"\\([0-7]{3})", lambda m: chr(int(m.group(1), 8)), s)


def mount_table():
    """One row per line of the mount table, in its order: (id, parent id, device, root on its device, mount point,
    fs type, super options, source); None when it cannot be read, is empty or too big, or ANY line is not exactly the kernel's
    shape (fail closed, #642 post-merge r1; #648 r1 point 4): numeric ids, major:minor, a mount point that is a path,
    options, any number of optional fields, the "-" separator, then exactly fs type, source and super options. The root
    is not always a path (an nsfs mount's is "net:[4026531840]"). A " - " inside a path is escaped (\040-\040), so the
    first "-" field from the seventh on is the separator. DREAMTEAM_SRVWT_MOUNTINFO is a test seam (fail-closed
    refusals, overlay and loop cases); a real bind is the live probe's."""
    try:
        with open(os.environ.get("DREAMTEAM_SRVWT_MOUNTINFO") or "/proc/self/mountinfo", "rb") as fh:
            data = fh.read(MOUNTINFO_CAP + 1)
    except OSError:
        return None
    if not data or len(data) > MOUNTINFO_CAP or not data.endswith(b"\n"):
        return None
    rows = []
    for line in os.fsdecode(data).split("\n")[:-1]:
        f = line.split(" ")
        try:
            sep = f.index("-", 6)
        except ValueError:
            return None
        if (len(f) != sep + 4 or not f[0].isdigit() or not f[1].isdigit() or not re.fullmatch(r"\d+:\d+", f[2])
                or not f[3] or f[4][:1] != "/" or not f[5] or not f[sep + 1]):
            return None
        rows.append((f[0], f[1], f[2], unesc(f[3]), unesc(f[4]), f[sep + 1], f[sep + 3], unesc(f[sep + 2])))
    return rows


def walk_dev(path, nodes, bottoms, depth=0):
    """Walk the sysfs block device at `path` down its stack: each device met (its resolved sysfs dir) goes into
    `nodes`, each device at the bottom (no slaves) into `bottoms`. A partition is a node, and its storage is its parent
    device's: the parent's slaves are walked, and the parent is a bottom when it has none, never a node (two partitions
    of one disk share no node). False when a level is missing or cannot be read (unknown, refused), or past depth 16."""
    if depth > 16 or not os.path.lexists(path):
        return False
    rp = os.path.realpath(path)
    nodes.add(rp)
    if os.path.lexists(os.path.join(rp, "partition")):
        rp = os.path.dirname(rp)
    try:
        names = sorted(os.listdir(os.path.join(rp, "slaves")))
    except FileNotFoundError:
        names = []
    except OSError:
        return False
    if not names:
        bottoms.add(rp)
        return True
    return all(walk_dev(os.path.join(rp, "slaves", n), nodes, bottoms, depth + 1) for n in names)


def block_nodes(m, dest):
    """For a mount of a block filesystem (BLOCK_FS): (why it must not be written, or "", the sysfs nodes of its
    storage). Every filesystem type else: ("", None), nothing to walk. Its device is walked in sysfs (walk_dev); a
    device that is anonymous (major 0), unknown to sysfs or not readable at some level is NO_DEV (unknown is never
    safe). For the DESTINATION (`dest`), a loop (block major 7) is ON_LOOP, and every bottom of its stack must be a disk
    on a PCI bus (#648 r4): a loop, nbd, ublk or zram device, a same-host SCSI target (tcm_loop, iSCSI) and any other
    virtual device can store its writes in a FILE, which may sit under the base and which the table does not show.
    DREAMTEAM_SRVWT_SYSBLOCK (/sys/dev/block; the devices are read in its ../../devices) is a test seam."""
    if m[5] not in BLOCK_FS:
        return "", None
    major = m[2].split(":")[0]
    if dest and major == LOOP_MAJOR:
        return ON_LOOP, None
    if major == "0":
        return NO_DEV, None
    sb = os.environ.get("DREAMTEAM_SRVWT_SYSBLOCK") or "/sys/dev/block"
    nodes, bottoms = set(), set()
    if not walk_dev(os.path.join(sb, m[2]), nodes, bottoms):
        return NO_DEV, None
    if dest:
        devroot = os.path.realpath(os.path.join(os.path.dirname(os.path.dirname(sb)), "devices"))
        for b in bottoms:
            rel = os.path.relpath(b, devroot).split(os.sep)
            if not PCI_ROOT.fullmatch(rel[0]):
                return ON_VIRTUAL, None
    return "", nodes


def shares(a, b):
    """True when two sets of sysfs nodes (block_nodes) share storage: a node in both, or a partition in one whose whole
    disk is in the other."""
    return bool(a & b) or any(os.path.dirname(x) in b for x in a) or any(os.path.dirname(x) in a for x in b)


def mount_of(path, table):
    """The mount `path` (resolved) is reached through, by the mount TREE (#648 r1 point 1: the longest mount point
    alone picked a mount hidden under a bind laid over its parent). From the namespace's root mount (mount point "/",
    its parent not in the table), at each leading part of the path ("/", "/a", "/a/b" …) a mount whose PARENT is the
    current one and whose mount point is that part replaces it, again and again while one is stacked on it (the later
    line when two qualify). A mount whose parent is not on the visible chain is hidden and never chosen. None when no
    root mount is found or the parents loop: the caller refuses."""
    ids = {r[0] for r in table}
    cur = None
    for r in table:
        if r[4] == "/" and (r[1] not in ids or r[1] == r[0]):
            cur = r
    if cur is None:
        return None
    parts = [p for p in path.split("/") if p]
    seen = {cur[0]}
    for i in range(len(parts) + 1):
        point = "/" + "/".join(parts[:i])
        while True:
            nxt = None
            for r in table:
                if r[1] == cur[0] and r[4] == point and r[0] != cur[0]:
                    nxt = r
            if nxt is None:
                break
            if nxt[0] in seen:
                return None
            seen.add(nxt[0])
            cur = nxt
    return cur


def on_device(path, m):
    """Where `path` is on its device: the mount's root joined with the path under the mount point."""
    rel = "" if path == m[4] else path[len(m[4]):].lstrip("/")
    return os.path.normpath(os.path.join(m[3], rel)) if rel else m[3]


def mount_alias(d, table=None):
    """Why the dir `d` (resolved) must not be written ("" when it may be): it is the base, or under it, reached
    through ANOTHER mount of the base's device (a bind of <base>/sub onto an alias: realpath and the identity walk of
    d's ancestors both miss it, #642 post-merge r1). An overlay is never written through, and a base on an overlay
    refuses every write (#648 r2): an overlay's writes land in its upper AND work dirs, which the kernel holds as the
    mount objects it was given, so the paths in its options can name other storage (a mount laid over the upper dir
    after it was mounted) and cannot prove where a write lands; and a base on an overlay is backed by dirs that a
    destination off the overlay reaches directly. A dir on a loop device, or on a device stacked on one, is never written
    either (block_nodes()): its writes are stored in a backing FILE, which may sit under the base and which the table
    does not show; a device whose sysfs levels cannot be read is refused. Only filesystems whose storage the table ties
    to ONE block device are written, and only beside a base on one (FS_OK, #648 r3): btrfs (a subvolume of the base's
    filesystem mounted elsewhere has its own anonymous device; several devices), FUSE (bindfs, fuse-overlayfs), NFS or
    SMB of this host, and every other type are refused, as is xfs with a separate log or realtime device. #648 r4: an
    ext2/3/4 with an external journal (journal_dev=, journal_path=) is refused like xfs logdev; a tmpfs is written only
    when mounted noswap (its pages could be swapped to a swap file under the base); a block device is written only
    when every device at the bottom of its stack is a disk on a PCI bus (block_nodes); and a destination on ANOTHER
    device than the base's is refused when the two stacks share storage (two device-mapper views of one partition map
    the same sectors under two device numbers). The mount table that cannot be read refuses, and so does a base that
    cannot be stat'ed: the check never depends on stat'ing the base (r1 point 2: an unsearchable parent made the guard
    pass), only on its resolved path and the table. Not refused: two partitions of one disk whose ranges overlap (a
    corrupt partition table); a disk on a PCI bus that is itself a file (an emulated disk inside a VM: the VM's host is
    outside the check)."""
    if not BASE:
        return ""
    if table is None:
        table = mount_table()
        if table is None:
            return NO_TABLE
    mb, md = mount_of(BASE[0], table), mount_of(d, table)
    if mb is None or md is None:
        return NO_TABLE
    if mb[5] == "overlay":
        return BASE_OVERLAY
    if md[5] == "overlay":
        return ON_OVERLAY
    if mb[5] not in FS_OK:
        return BASE_OTHER_FS
    if md[5] not in FS_OK:
        return ON_OTHER_FS
    keys = [o.split("=", 1)[0] for o in md[6].split(",")]
    if md[5] == "xfs" and any(k in ("logdev", "rtdev") for k in keys):
        return ON_XFS_DEV
    if md[5] in EXT_FS and any(k in ("journal_dev", "journal_path") for k in keys):
        return ON_EXT_JOURNAL
    if md[5] == "tmpfs" and "noswap" not in keys:
        return ON_TMPFS_SWAP
    why, nd = block_nodes(md, True)
    if why:
        return why
    if md[2] == mb[2]:
        return MOUNTED if under(on_device(d, md), on_device(BASE[0], mb)) else ""
    if nd is not None:
        why, nb = block_nodes(mb, False)
        if why:
            return why
        if nb is not None and shares(nd, nb):
            return ON_SHARED
    return ""


def under_base(path):
    """Why the dir `path` is written in must not be written ("" when it may be): it resolves to the base or below it;
    the base as given no longer resolves where it did (moved during the run); or the dir or one of its ancestors is
    the base's own dir by identity (renamed during the run). An ancestor that cannot be stat'ed for a reason other than
    being absent is unknown, and refused."""
    # realpath alone, never abspath first: abspath folds ".." by text, so "<link into the base>/../x" read as outside
    # the base while the kernel, following the link first, wrote in it (xreview #641 r2)
    d = os.path.realpath(os.path.dirname(path) or ".")
    if any(under(d, b) for b in BASE):
        return UNDER
    why = mount_alias(d)
    if why:
        return why
    for r in RAW_BASE:
        if os.path.realpath(r) not in BASE:
            return "the base moved during the run"
    p = d
    while BASE_ID:
        try:
            st = os.stat(p)
            if (st.st_dev, st.st_ino) in BASE_ID:
                return UNDER
        except FileNotFoundError:
            pass
        except OSError:
            return "its dir could not be checked against the base"
        if os.path.dirname(p) == p:
            break
        p = os.path.dirname(p)
    return ""


def physical(path):
    """The path the kernel reaches, its dir resolved (links first, then ..) and its own name kept: a writer creates and
    writes through this, never through the spelling, so "<base>/new/../../x" makes nothing in the base on the way
    (xreview #641 r3). The name is not followed: the temp file is renamed over it."""
    return os.path.join(os.path.realpath(os.path.dirname(path) or "."), os.path.basename(path))


def keep_stderr(err_path, script, data):
    """The reader's stderr (run_reader already held only its first ERR_CAP bytes) to a private file (0600, a temp
    file renamed over the old one). True when it was written; the fact points at it only then. Its dir is checked
    against the base again first: a link put there during the run is never written through (xreview #640 r5), and
    neither is a base moved, linked or renamed during the run (r6)."""
    dest = physical(err_path)
    if under_base(dest):
        return False
    try:
        os.makedirs(os.path.dirname(dest), exist_ok=True)
        fd, tmp = tempfile.mkstemp(dir=os.path.dirname(dest), prefix=".srv-wt-stale-err.")
        with os.fdopen(fd, "wb") as fh:
            fh.write(f"{time.strftime('%Y-%m-%dT%H:%M:%S%z')} {script} list stderr:\n".encode() + data)
        os.replace(tmp, dest)
        return True
    except OSError:
        return False


def run_reader(cmd, secs):
    """(exit status, or None when it ran past `secs`; stdout; the first ERR_CAP bytes of stderr; whether stderr held
    anything but whitespace; why a stdout read broke (the error's class name, or the output over OUT_CAP), else None). stderr is drained as it comes and only that prefix is held, so a noisy reader cannot
    fill memory (xreview #602 r2); the reader runs in its own session and on a timeout its whole group is killed."""
    p = subprocess.Popen(cmd, stdin=subprocess.DEVNULL, stdout=subprocess.PIPE, stderr=subprocess.PIPE,
                         start_new_session=True)
    out, kept, seen, broke = [], bytearray(), [False], []

    def drain_out():
        try:
            size = 0
            for b in iter(lambda: p.stdout.read1(65536), b""):
                size += len(b)
                if size > OUT_CAP:   # stop holding and stop the reader now, not at the timeout
                    broke.append(f"over {OUT_CAP // (1024 * 1024)} MiB of output")
                    try:
                        os.killpg(p.pid, signal.SIGKILL)
                    except OSError:
                        pass
                    return
                out.append(b)
        except Exception as e:   # a read that fails leaves the output incomplete: never a list (xreview #602 r3)
            broke.append(type(e).__name__)

    def drain_err():
        try:
            for b in iter(lambda: p.stderr.read1(65536), b""):
                if b.strip():
                    seen[0] = True
                room = ERR_CAP - len(kept)
                if room > 0:
                    kept.extend(b[:room])
        except Exception as e:
            broke.append(type(e).__name__)

    threads = [threading.Thread(target=f, daemon=True) for f in (drain_out, drain_err)]
    for t in threads:
        t.start()
    deadline = time.monotonic() + secs
    try:
        rc = p.wait(timeout=secs)
    except subprocess.TimeoutExpired:
        rc = None
    for t in threads:   # a child left holding a pipe is a reader still running
        t.join(timeout=max(0.0, deadline - time.monotonic()))
    if rc is None or broke or any(t.is_alive() for t in threads):
        if not broke:
            rc = None
        try:
            os.killpg(p.pid, signal.SIGKILL)
        except OSError:
            pass
        p.wait()
        for t in threads:
            t.join(timeout=2)
    return rc, b"".join(out), bytes(kept), seen[0], (broke[0] if broke else None)


def lf_lines(text):
    """Records split on LF only, the lists' one delimiter (xreview #602 r7): str.splitlines() also breaks at \\r,
    \\x1c-\\x1e, \\x85 and \\u2028, cutting a control off a record before the form check could see it. The empty
    string after the final LF is dropped by the callers, which skip empty lines."""
    return text.split("\n")


def read_list(env, script, secs=60, err_path=None):
    """Lines of a seam file, else of `<script> list`. None when it cannot be read; WHY[env] then says why in
    allowlisted words (Flow 57001bd7: a fail with no reason on 12-22 19:59 could not be traced afterwards). The
    reader's stderr is kept in err_path, never in WHY, on a timeout as on an exit (xreview #602 r2)."""
    path = os.environ.get(env, "")
    WHY.pop(env, None)
    try:
        if path:   # a seam file is held to the reader's limits (xreview #631 r1): a regular file, at most OUT_CAP
            fd = os.open(path, os.O_RDONLY | os.O_NONBLOCK)   # a FIFO or a device never blocks the open
            with os.fdopen(fd, "rb") as fh:
                if not stat.S_ISREG(os.fstat(fh.fileno()).st_mode):
                    WHY[env] = f"{env} file: not a regular file"
                    return None
                data = fh.read(OUT_CAP + 1)
            if len(data) > OUT_CAP:
                WHY[env] = f"{env} file: over {OUT_CAP // (1024 * 1024)} MiB"
                return None
            return lf_lines(data.decode("utf-8", "surrogateescape"))   # bytes: no newline translation
        rc, out, err, seen, broke = run_reader(["bash", os.path.join(ROOT, "scripts", script), "list"], secs)
        if rc == 0 and broke is None:
            return lf_lines(out.decode("utf-8", "surrogateescape"))
        if broke is not None:   # the class name only: fixed text, never the error's message
            why = f"{script} list: its output could not be read ({broke})"
        elif rc is None:
            why = f"{script} list took over {int(secs)} s"
        else:
            why = f"{script} list exit {int(rc)}"
        if not seen:
            why += ", no stderr"
        elif err_path and keep_stderr(err_path, script, err):
            why += f" (its stderr is in {field(physical(err_path))})"   # where it was written (xreview #641 r4)
        WHY[env] = why
    except OSError as e:
        WHY[env] = f"{env + ' file' if path else script}: {e.strerror or 'error ' + str(e.errno)}"
    return None


def under(path, top):
    """path is top or inside it; "/" holds every path (xreview #602 r4: "/" + "/" was never a prefix)."""
    return top == "/" or path == top or path.startswith(top + "/")


def protected(path, lane_cwds):
    """A lane's cwd inside the dir, or the dir inside a lane's cwd, keeps it off the list."""
    return any(under(c, path) or under(path, c) for c in lane_cwds)


def field(name):
    """A name, owner or path as one field, reversibly: a backslash doubled; an ASCII control character (a tab and a
    newline among them) and a byte that is not UTF-8 as \\xNN; the line's delimiter "·" and any other non-ASCII
    control, format or separator character (C1, U+2028 …) as \\uNNNN (\\UNNNNNNNN above U+FFFF). The list's consumer
    splits on newline and tab (xreview #602 r4); the CHECK line rewrites "·" and newlines, so nothing it would rewrite
    may reach it unescaped (xreview #631 r1)."""
    out = []
    for ch in name:   # os.listdir gives a non-UTF-8 byte as a surrogate (surrogateescape)
        o = ord(ch)
        if ch == "\\":
            out.append("\\\\")
        elif 0xDC80 <= o <= 0xDCFF:
            out.append(f"\\x{o - 0xDC00:02x}")
        elif o < 0x20 or o == 0x7F:
            out.append(f"\\x{o:02x}")
        elif o >= 0x80 and (ch == "·" or unicodedata.category(ch) in ("Cc", "Cf", "Cs", "Zl", "Zp")):
            out.append(f"\\u{o:04x}" if o <= 0xFFFF else f"\\U{o:08x}")
        else:
            out.append(ch)
    return "".join(out)


GONE = (FileNotFoundError, ProcessLookupError)   # a process, or one of its fds, that ended since the listing


def views(proc, pid):
    """Where a process's cwd and fds can be read: <proc>/<pid> itself and every thread's <proc>/<pid>/task/<tid>, even
    while the leader lives (xreview #631 r3: a thread that unshared its fs or fd table can work in a dir its leader is
    not in; r2: ENOENT on the leader is no proof the process ended). A view that reads as gone is skipped by the caller.
    No task list (a process that ended) gives the leader alone. Any other error raises: the caller counts it unknown."""
    base = f"{proc}/{pid}"
    try:
        tids = sorted(os.listdir(f"{base}/task"))
    except GONE:
        tids = []
    return [base] + [f"{base}/task/{t}" for t in tids]


def cap_set(status_path, key):
    """A capability set ("CapPrm", "CapEff" …) from a status file, None when it cannot be read or has no such line."""
    try:
        with open(status_path, encoding="ascii", errors="replace") as fh:
            for line in fh:
                if line.startswith(key + ":"):
                    return int(line.split()[1], 16)
    except (OSError, ValueError, IndexError):
        return None
    return None


def refused_by_design(view, me, err):
    """True when the kernel refuses this view's cwd to this user by design, the stated limit (12-24, the first live run
    of the installed unit: sshd, gpg-agent, ssh-agent and the systemd user manager made every run "incomplete"). Only
    an access refusal (EACCES, EPERM) qualifies (#648 r1 point 7: an I/O error is unknown), and only when the process is
    non-dumpable (its dir is this user's, but its cwd entry is root's) or holds a permitted capability this process
    does not hold EFFECTIVELY: /proc/<pid>/cwd is checked with PTRACE_MODE_READ_FSCREDS, which compares the target's
    permitted set with the caller's effective one (r1 point 6). Anything else refused stays unknown. The same rule is
    asked of a refused root, fd dir or fd entry (12-24 08:26 live run: a cwd read, then the fds refused, a process that
    turned non-dumpable or exec'd a setuid program between the reads): the kernel guards them as it guards the cwd."""
    if err.errno not in (errno.EACCES, errno.EPERM):
        return False
    try:
        if os.lstat(f"{view}/cwd").st_uid != me:
            return True
    except GONE:
        return True   # the process or view ended since the refusal: gone, which the caller skips (not unknown)
    except OSError:
        return False
    theirs, mine = cap_set(f"{view}/status", "CapPrm"), cap_set("/proc/self/status", "CapEff")
    return theirs is not None and mine is not None and theirs & ~mine != 0


UNKNOWN_SEEN = []   # up to 3 (pid, comm, step, errno name) of this user's processes that stayed unknown, for the fail line
SEEN_CAP = 3
SAFE_COMM = re.compile(r"[^A-Za-z0-9_.+-]")


def retry_secs():
    """The pause before an unknown process is read once more (DREAMTEAM_SRVWT_RETRY_SECS, 0 to 10; default 0.2)."""
    raw = os.environ.get("DREAMTEAM_SRVWT_RETRY_SECS", "")
    try:
        v = float(raw) if raw != "" else 0.2
    except ValueError:
        return 0.2
    return v if 0 <= v <= 10 else 0.2


def comm_of(proc, pid):
    """The process's name for the fail line: its own comm file (this user's process), cut to a safe alphabet and 15
    characters (the kernel's limit); "?" when it cannot be read. Never a path."""
    try:
        with open(f"{proc}/{pid}/comm", encoding="utf-8", errors="replace") as fh:
            name = fh.readline(64).strip()
    except OSError:
        return "?"
    return SAFE_COMM.sub("_", name)[:15] or "?"


def note_unknown(proc, pid, step, err):
    """Remember the first SEEN_CAP distinct unknown processes (one pid is named once, whatever the pass)."""
    if len(UNKNOWN_SEEN) >= SEEN_CAP or any(s[0] == pid for s in UNKNOWN_SEEN):
        return
    UNKNOWN_SEEN.append((pid, comm_of(proc, pid), step, errno.errorcode.get(err.errno, "E?") if err.errno else "E?"))


def unknown_names():
    """The remembered unknowns as "pid comm step errno", joined by "; " (empty when none)."""
    return "; ".join(" ".join(s) for s in UNKNOWN_SEEN)


def inspect(proc, pid, me, real):
    """(a hit under `real` among this process's cwd, root and fds; None, or (step, error) of the first thing about it
    that stayed unknown). A process or view that ended is gone, never unknown."""
    found = False

    def hit(target):
        return real is not None and under(target, real)

    try:
        if os.stat(f"{proc}/{pid}").st_uid != me:
            return False, None
    except GONE:
        return False, None
    except OSError as e:
        return False, ("stat", e)
    try:
        places = views(proc, pid)
    except GONE:
        return False, None
    except OSError as e:
        return False, ("task", e)
    for v in places:
        try:
            cwd = os.readlink(f"{v}/cwd")
        except GONE:   # this view ended (an exited leader, a thread gone): its fds went with it
            continue
        except OSError as e:
            if refused_by_design(v, me, e):
                continue   # this view only: another thread of the process may still be read (#648 r1 point 5)
            return found, ("cwd", e)
        if hit(cwd):
            found = True
        try:   # its root too: a process chrooted into the dir holds it whatever its cwd (xreview #631 r5)
            root = os.readlink(f"{v}/root")
        except GONE:   # the view ended (its fds go with it below), or a fixture with no root: no hit
            root = None
        except OSError as e:
            if refused_by_design(v, me, e):
                continue   # the cwd read, then the view turned unreadable by design (non-dumpable, a setuid exec)
            return found, ("root", e)
        if root is not None and hit(root):
            found = True
        try:
            fds = os.listdir(f"{v}/fd")
        except GONE:
            continue
        except OSError as e:
            if refused_by_design(v, me, e):
                continue   # the kernel guards the fd dir as it guards the cwd: the same stated limit
            return found, ("fd", e)
        for fd in fds:
            try:
                target = os.readlink(f"{v}/fd/{fd}")
            except GONE:
                continue
            except OSError as e:
                if refused_by_design(v, me, e):
                    break   # this view only, as above
                return found, ("fdlink", e)
            if hit(target):
                found = True
    return found, None


def users(proc, real):
    """(pid of a process of this user with its cwd or an open file at or below `real`, else None; how many of this
    user's processes could not be inspected). Every process, every view, its cwd and every fd are read, even after a
    holder is found: an unknown anywhere still counts (xreview #631 r2, r3). `real` None reads the table for unknowns
    only. A process that ended since the listing is skipped. A process whose <proc>/<pid> is not this user's (another
    user's), and one whose cwd the kernel refuses by design (refused_by_design: non-dumpable, or holding a capability
    this process lacks), is skipped: it cannot be read (the stated limit); so is a view whose root, fd dir or an fd
    is refused that way after its cwd was read. A view that vanished between a refusal and the follow-up read is gone
    (refused_by_design). Any other error on one of this user's processes is unknown, never "not in use"; the caller
    fails the run (xreview #631 r1), but only after the process was read ONCE MORE after retry_secs() (the lead host
    runs many short-lived processes: a first live run failed on one that was gone minutes later). It counts only when
    the second read is also unknown and the process still exists; the first FEW such processes are kept in
    UNKNOWN_SEEN for the fail line. An unreadable process table raises."""
    me, unknown, found = os.getuid(), 0, None
    for pid in os.listdir(proc):
        if not pid.isdigit():
            continue
        hit, bad = inspect(proc, pid, me, real)
        if bad:
            time.sleep(retry_secs())
            hit2, bad = inspect(proc, pid, me, real)
            hit = hit or hit2
            if bad:
                try:
                    os.stat(f"{proc}/{pid}")
                except GONE:
                    bad = None   # it ended between the two reads: gone
                except OSError:
                    pass
        if hit:
            found = found or pid
        if bad:
            unknown += 1
            note_unknown(proc, pid, bad[0], bad[1])
    return found, unknown


def newest(path):
    """The newest mtime of the dir, its direct entries and its git state. Only absence is skipped (an entry removed
    since the listing; no .git, or .git a file); any other error raises, and the caller counts the dir unmeasured
    (xreview #602 r2: an unreadable time is unknown, never old)."""
    t = os.lstat(path).st_mtime
    names = os.listdir(path)   # unreadable is unknown (the caller counts it), never "no entries"
    for n in names:
        try:
            t = max(t, os.lstat(os.path.join(path, n)).st_mtime)
        except FileNotFoundError:
            continue
    for rel in GIT_STATE:
        try:
            t = max(t, os.lstat(os.path.join(path, rel)).st_mtime)
        except (FileNotFoundError, NotADirectoryError):
            continue
    return t


def origin_repo(path):
    """("name", "owner/name") of remote "origin"'s url in .git/config, else None. Read as text; git is not run."""
    cfg = os.path.join(path, ".git", "config")
    try:
        st = os.lstat(cfg)
    except (FileNotFoundError, NotADirectoryError):   # no .git, or .git a file (a worktree's): no config of its own
        return None
    if not stat.S_ISREG(st.st_mode):   # a symlink, a dir or anything else is not read: unknown, never "no origin" (r3)
        raise OSError(f"{cfg}: not a regular file")
    # an unreadable config (or a refused lstat above) raises: unknown, never "no origin" (xreview #631 r2)
    with open(cfg, encoding="utf-8", errors="replace") as fh:
        text = fh.read(65536)
    m = re.search(r'^\[remote "origin"\][^\[]*?^\s*url\s*=\s*(\S+)', text, re.M | re.S)
    if not m:
        return None
    parts = [p for p in re.split(r"[/:]", m.group(1)) if p]
    if not parts:
        return None
    name = parts[-1][:-4] if parts[-1].endswith(".git") else parts[-1]
    return name, (f"{parts[-2]}/{name}" if len(parts) >= 2 else name)


def owner_of(path, name, owners):
    repo = origin_repo(path)
    if repo:
        for k in (repo[1], repo[0]):
            if k in owners:
                return owners[k]
    best = ""
    for k in owners:
        if len(k) > len(best) and (name == k or (name.startswith(k) and name[len(k)] in "-_.")):
            best = k
    return owners[best] if best else "unresolved"


def write_list(out_path, rows):
    """owner, MiB, name, why per row, largest first within an owner; a temp file renamed over the old list. Its dir is
    checked against the base again first, like the stderr file's (xreview #640 r5, r6). Returns the path written: the
    fact names that, resolved when the write is made (xreview #641 r5: a link in its dir changed while du ran)."""
    dest = physical(out_path)
    why = under_base(dest)
    if why:
        raise OSError(1, why)
    os.makedirs(os.path.dirname(dest), exist_ok=True)
    fd, tmp = tempfile.mkstemp(dir=os.path.dirname(dest), prefix=".srv-wt-stale.")
    with os.fdopen(fd, "w") as fh:
        for r in sorted(rows, key=lambda r: (r[0], -r[1])):
            fh.write("\t".join(str(x) for x in r) + "\n")
    os.replace(tmp, dest)
    return dest


def size_kb(path):
    """KiB by `du -skx`, else None: a non-zero exit (a partial total is not a size), no total, a timeout or no du.
    None is UNKNOWN, never small: the caller fails the run (xreview #602 r1)."""
    try:
        out = subprocess.run(["du", "-skx", "--", path], stdout=subprocess.PIPE, stderr=subprocess.DEVNULL,
                             timeout=3600)
    except (subprocess.TimeoutExpired, OSError):
        return None
    if out.returncode != 0:
        return None
    field = out.stdout.split(b"\t")[0].strip()
    return int(field) if field.isdigit() else None


def lane_cwds_or_fail(list_secs, err_path):
    """(canonical lane cwds, None) or (None, (status, fact)) when the registry cannot be trusted."""
    lanes = read_list("DREAMTEAM_SRVWT_LANES", "lane-registry.sh", list_secs, err_path)
    if lanes is None:
        return None, ("fail", "the lane registry could not be read (a lane's cwd would not be protected): "
                      + WHY.get("DREAMTEAM_SRVWT_LANES", "unknown reason"))
    # canonical like the base, so a symlink alias or a ".." spelling of a lane's cwd still protects it (xreview #602 r4)
    # `lane-registry.sh list` prints exactly six tab-separated fields per lane; any other count is a record split or
    # joined by a tab or a newline inside a field, whose cwd cannot be trusted: unknown, so a fail (xreview #602 r5).
    # A count alone misses a cwd holding tabs AND a newline (two six-field halves), so each record must also have the
    # registry's own form: a lane name, parked yes or no, an absolute cwd of the registry's characters (xreview #602 r6).
    # The registry itself refuses a cwd with a tab or a newline (RX_CWD in lane-registry.sh; tests/test-lane-registry.sh).
    recs = [l.split("\t") for l in lanes if l]
    bad = [i for i, f in enumerate(recs, 1)
           if len(f) != 6 or not RX_LANE_NAME.fullmatch(f[0]) or f[2] not in ("yes", "no")
           or not RX_LANE_CWD.fullmatch(f[4])]
    if bad:
        return None, ("fail", f"the lane registry has {len(bad)} malformed record(s), not six tab-separated fields of "
                              f"the registry's form (first at record {bad[0]}): a lane's cwd would not be protected")
    # resolved strictly: a cwd that cannot be resolved (a refused component, a loop) is unknown, never kept as an
    # unresolved spelling that matches nothing (xreview #631 r2); one that no longer exists holds nothing
    # The cwd as recorded is walked by the kernel FIRST, like the base: realpath folds "<dir it cannot search>/.." and
    # "file/.." by text, so a spelling the kernel refuses would protect the dir it folds to (xreview #631 r7). Nothing
    # at the spelling and nothing at the resolved path holds nothing; any other refusal is unknown; both must be one dir.
    cwds = []
    for f in recs:
        try:
            st_raw = os.stat(f[4])
        except (FileNotFoundError, NotADirectoryError):
            st_raw = None
        except OSError as e:
            return None, ("fail", f"a lane's cwd could not be resolved ({e.strerror}): it would not be protected")
        try:
            real = os.path.realpath(f[4], strict=True)
            st = os.stat(real)
        except (FileNotFoundError, NotADirectoryError):
            if st_raw is None:
                # a strict refusal is not "nothing there": 3.14 refuses "file/../dir" that 3.12 folds, and a dangling
                # link before ".." is refused by both; the text fold is what would be protected, so look there too
                try:
                    os.lstat(os.path.realpath(f[4]))
                except (FileNotFoundError, NotADirectoryError):
                    continue
                except OSError as e:
                    return None, ("fail", f"a lane's cwd could not be resolved ({e.strerror}): "
                                          "it would not be protected")
            return None, ("fail", "a lane's cwd as recorded and its resolved path are not the same dir: "
                                  "it would not be protected")
        except OSError as e:
            return None, ("fail", f"a lane's cwd could not be resolved ({e.strerror}): it would not be protected")
        if st_raw is None or (st_raw.st_dev, st_raw.st_ino) != (st.st_dev, st.st_ino):
            return None, ("fail", "a lane's cwd as recorded and its resolved path are not the same dir: "
                                  "it would not be protected")
        cwds.append(real)
    return cwds, None


def main():
    try:
        min_mb = setting("DREAMTEAM_SRVWT_MIN_MB", 1024, 0, 10**7)
        quiet_h = setting("DREAMTEAM_SRVWT_QUIET_HOURS", 72, 1, 24 * 365)
        now = setting("DREAMTEAM_SRVWT_NOW", int(time.time()), 0, 10**10)
        list_secs = setting("DREAMTEAM_SRVWT_LIST_SECS", 60, 1, 600)
    except ValueError as e:
        return "fail", f"bad setting: {e}"
    raw_base = os.environ.get("DREAMTEAM_SRVWT_BASE") or os.path.expanduser("~/srv/wt")
    base = os.path.realpath(raw_base)
    proc = os.environ.get("DREAMTEAM_SRVWT_PROC") or "/proc"
    out_path = os.environ.get("DREAMTEAM_SRVWT_OUT") or os.path.expanduser("~/.local/state/dreamteam/srv-wt-stale.tsv")
    err_path = os.environ.get("DREAMTEAM_SRVWT_ERR") or os.path.expanduser("~/.local/state/dreamteam/srv-wt-stale.err")
    # every path in a fact is escaped like a name (xreview #631 r1); the list is named by the path its writer used, so
    # the path a reader is given opens (xreview #641 r4, r5)
    fbase = field(base)
    # Nothing this run writes goes under the base, checked FIRST: before the base is stat'ed (an absent base would
    # otherwise be created by the empty list's write) and before any reader can write its stderr (xreview #640 r2, r3).
    # Each destination's dir is resolved, so an alias of the base counts. The publisher's checks dir is the wrapper's
    # to check, before this runs at all (r4): a fail line published there would be a write under the base too.
    BASE[:], RAW_BASE[:], BASE_ID[:] = [base], [raw_base], []
    for what, p in (("list file", out_path), ("stderr file", err_path)):
        why = under_base(p)
        if why == UNDER:
            return "fail", f"the {what} {field(p)} is under {fbase}: the check never writes there"
        if why:
            return "fail", f"the {what} {field(p)}: {why}: the check never writes there"
    # the base as given, walked by the kernel FIRST: realpath folds "file/.." and "<dir it cannot search>/.." by text,
    # so a spelling the kernel refuses would read as the dir it folds to, or as an absent base (xreview #631 r4, r5).
    # Only absence of both is ok; a stat refused (EACCES, ELOOP, ENOTDIR …) is unknown (xreview #602 r1).
    try:
        st_raw = os.stat(raw_base)
    except FileNotFoundError:
        st_raw = None
    except OSError as e:
        return "fail", f"could not stat {field(raw_base)}: {e.strerror}"
    try:
        st = os.stat(base)
    except FileNotFoundError:
        if st_raw is not None:
            return "fail", f"{field(raw_base)} and its resolved path {fbase} are not the same dir"
        try:
            write_list(out_path, [])
        except OSError as e:
            return "fail", f"the list could not be written ({e.strerror})"
        return "ok", f"no {fbase} on this host"
    except OSError as e:
        return "fail", f"could not stat {fbase}: {e.strerror}"
    if not stat.S_ISDIR(st.st_mode):
        return "fail", f"{fbase} is not a directory"
    if st_raw is None or (st_raw.st_dev, st_raw.st_ino) != (st.st_dev, st.st_ino):
        return "fail", f"{field(raw_base)} and its resolved path {fbase} are not the same dir"
    BASE_ID[:] = [(st.st_dev, st.st_ino)]
    try:
        names = sorted(os.listdir(base))
        os.listdir(proc)
    except OSError as e:
        return "fail", f"could not read {field(str(e.filename))}: {e.strerror}"
    lane_cwds, failed = lane_cwds_or_fail(list_secs, err_path)
    if failed:
        return failed
    owner_lines = read_list("DREAMTEAM_SRVWT_OWNERS", "owner-map.sh", list_secs, err_path)
    if owner_lines is None:   # a reader that failed is a fail, as for the lanes (xreview #631 r1)
        return "fail", ("the owner map could not be read (every owner would be unresolved): "
                        + WHY.get("DREAMTEAM_SRVWT_OWNERS", "unknown reason"))
    owners, bad_owner = {}, 0
    for l in owner_lines:   # `owner-map.sh list` prints key, lane and an optional note, tab-separated
        if not l:   # the end of the last line, or a blank line: no record
            continue
        f = l.split("\t")
        if len(f) not in (2, 3) or not f[0] or not f[1]:
            bad_owner += 1
            continue
        owners[f[0]] = f[1]
    if bad_owner:   # a record that is not the map's form is unknown, never skipped or cut (xreview #631 r2)
        return "fail", f"the owner map has {bad_owner} malformed record(s), not a key, a lane and an optional note"

    def free(path):
        """None while the dir is quiet and no process of this user holds it; else "busy", "gone", "stat" (a time
        could not be read) or "proc" (a process of this user could not be inspected, or the table could not be read)."""
        try:
            if now - newest(path) < quiet_h * 3600:
                return "busy"
        except FileNotFoundError:   # removed since the listing: gone, not unknown
            return "gone"
        except OSError:
            return "stat"
        try:
            pid, unknown = users(proc, path)
        except OSError:
            return "proc"
        if unknown:   # before busy: an uninspectable process is unknown even when another holds the dir (r2)
            return "proc"
        return "busy" if pid else None

    rows = []
    # candidates whose type, times, size or users could not be read: unknown, so the run cannot be ok
    by_stat = by_du = by_proc = 0
    for name in names:
        if name.startswith("."):
            continue
        path = os.path.join(base, name)
        try:   # isdir() would read a refused stat as "not a dir" (xreview #602 r2)
            st0 = os.lstat(path)
        except FileNotFoundError:   # removed since the listing: gone, not unknown
            continue
        except OSError:
            by_stat += 1
            continue
        if not stat.S_ISDIR(st0.st_mode):   # a symlink (lstat), a file, a socket …
            continue
        if protected(path, lane_cwds):
            continue
        why = free(path)
        if why is None:
            kb = size_kb(path)
            if kb is None:
                by_du += 1
                continue
            if kb < min_mb * 1024:
                continue
        if why == "stat":
            by_stat += 1
        elif why == "proc":
            by_proc += 1
        elif why is None:
            try:   # an unreadable .git/config is unknown, never "no origin" (xreview #631 r2)
                owner = owner_of(path, name, owners)
            except OSError:
                by_stat += 1
                continue
            rows.append(((path, st0.st_dev, st0.st_ino), field(owner), kb // 1024, field(name), f"quiet > {quiet_h} h"))
    # The final pass runs whatever the rows: a lane list or base spelling that went bad while sizes were read fails
    # the run even when no dir was listed (xreview #631 r5).
    # The final pass, after every size was read (du may run for a long time, and another dir's du is no fence for
    # this one; it replaces round 1's re-read after each dir's own du): the lane registry
    # again, then each listed dir's type and identity, its times and its users again (xreview #631 r2). What
    # changes after this pass is not seen: the list is a sample, never a lock (the stated limit).
    lane_cwds, failed = lane_cwds_or_fail(list_secs, err_path)
    if failed:
        return failed
    # the base itself again: an ancestor renamed and a symlink left in its place keeps every candidate's identity
    # while processes and lane cwds name the new spelling, which the cached one would not match (xreview #631 r3)
    try:
        stb = os.stat(base)
        os.stat(raw_base)   # the spelling as given must still walk: a component turned into a file is a fail (r4)
        moved = os.path.realpath(raw_base) != base or (stb.st_dev, stb.st_ino) != (st.st_dev, st.st_ino)
    except OSError:
        moved = True
    if moved:
        return "fail", f"{fbase} moved or changed during the run: its dirs cannot be matched to processes or lanes"
    try:   # and still readable: a base made unreadable while sizes were read is unknown, rows or none (xreview #631 r6)
        os.listdir(base)
    except OSError as e:
        return "fail", f"could not read {fbase}: {e.strerror}"
    kept = []
    for r in rows:
        path, dev, ino = r[0]
        if protected(path, lane_cwds):
            continue
        try:
            st1 = os.lstat(path)
        except FileNotFoundError:
            continue
        except OSError:
            by_stat += 1
            continue
        if not stat.S_ISDIR(st1.st_mode) or (st1.st_dev, st1.st_ino) != (dev, ino):
            continue   # replaced since it was measured (by a symlink, a file, another dir): not this candidate
        why = free(path)
        if why == "stat":
            by_stat += 1
        elif why == "proc":
            by_proc += 1
        elif why is None:
            try:   # the owner again: a config made unreadable after its first read is unknown too (r3)
                owner = owner_of(path, os.path.basename(path), owners)
            except OSError:
                by_stat += 1
                continue
            kept.append((r[0], field(owner)) + r[2:])
    rows = kept
    rows = [r[1:] for r in rows]
    # the whole table once more for unknowns, whatever the candidates: a run with no candidate, or one where every
    # candidate was recent or held before its users were read, still never reports ok past a process it could not
    # inspect (xreview #631 r3)
    try:
        _, unread = users(proc, None)
    except OSError as e:
        unread, why_table = -1, e.strerror
    try:
        fout = field(write_list(out_path, rows))
    except OSError as e:
        return "fail", f"the list could not be written ({e.strerror})"
    if by_stat or by_du or by_proc:
        return "fail", (f"incomplete: {by_stat + by_du + by_proc} dir(s) under {fbase} could not be measured "
                        f"({by_stat} by stat: the dir, an entry or its git state; {by_du} by du: no exit 0 or no "
                        f"total; {by_proc} by the process table: a process of this user could not be inspected); "
                        f"{len(rows)} listed in {fout} so far{named()}")
    if unread < 0:
        return "fail", f"could not read the process table: {why_table}"
    if unread:
        return "fail", (f"incomplete: {unread} process(es) of this user could not be inspected, so a dir in use "
                        f"could be listed; {len(rows)} listed in {fout} so far{named()}")
    if not rows:
        return "ok", f"no dir under {fbase} is over {min_mb} MiB and quiet > {quiet_h} h"
    per = {}
    for o, mb, _, _ in rows:
        n, s = per.get(o, (0, 0))
        per[o] = (n + 1, s + mb)
    parts = ", ".join(f"{o} {s / 1024:.1f} G ({n})" for o, (n, s) in sorted(per.items(), key=lambda kv: -kv[1][1]))
    total = sum(s for _, s in per.values()) / 1024
    return "warn", (f"{len(rows)} dirs under {fbase} over {min_mb} MiB, quiet > {quiet_h} h, no process cwd, root or open path, no lane cwd: "
                    f"{total:.1f} G: {parts}; list {fout}; review candidates: the owner checks each for "
                    f"uncommitted, unpushed or untracked work before removing it")


def named():
    """The fail line's tail naming up to three unknown processes (pid comm step errno), or nothing."""
    names = unknown_names()
    return f"; unknown: {names}" if names else ""


def mount_check(base, d):
    """The wrapper's checks-dir guard: exit 0 and print nothing when `d` (resolved) is not the base through another
    mount, else exit 1 and print why (an unreadable table too); any other failure is a non-zero exit, refused."""
    BASE[:] = [os.path.realpath(base)]
    why = mount_alias(os.path.realpath(d))
    if why:
        print(why)
        return 1
    return 0


if __name__ == "__main__":
    if sys.argv[1:2] == ["--mount-check"] and len(sys.argv) == 4:
        sys.exit(mount_check(sys.argv[2], sys.argv[3]))
    st, fact = main()
    print(f"{st}\t{fact}")
