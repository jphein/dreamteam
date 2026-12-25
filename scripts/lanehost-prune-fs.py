#!/usr/bin/env python3
# dreamteam — lanehost-prune-fs.py: the filesystem half of the lane-host prune, run AS THE USER (never root, no
# capability) by the root orchestrator scripts/host/lanehost-prune (xreview r2 of #667, finding 4: a removal bound to
# the directory that was checked, never another lookup of its path name).
#
#   lanehost-prune-fs.py ensure-lock <path>                         make the clones lock file (0600) if it is missing
#   lanehost-prune-fs.py stage   <dir> <dev:ino> <parent dev:ino>   rename <dir> to .prune-<rand> beside it; prints
#                                                                   the new name
#   lanehost-prune-fs.py restore <parent> <staged> <name> <dev:ino> <parent dev:ino>   put a staged dir back
#   lanehost-prune-fs.py delete  <parent> <staged> <dev:ino> <parent dev:ino>          remove a staged dir
#
# Every step walks from / one component at a time with O_NOFOLLOW|O_DIRECTORY at the parent's descriptor, so no
# symlinked component is ever followed, and holds the parent open by descriptor from then on. The parent must be the
# dev:ino the evaluation read, and the dir itself the dev:ino the evaluation pinned, both before and after the rename
# (renameat2 with RENAME_NOREPLACE at the parent's descriptor: an existing name is never replaced).
# delete removes the tree through descriptors only (each directory opened O_NOFOLLOW at its parent's descriptor and
# checked against what lstat said), never leaves the clone's filesystem (a directory on another device is refused and
# nothing under it is touched), and refuses outright when a mount point lies at or under the staged dir
# (/proc/self/mountinfo; LANEHOST_PRUNE_MOUNTINFO is a test seam, honoured only when not root).
# This is deliberately not shutil.rmtree(dir_fd=…): rmtree descends into a mount inside the tree.
# Exit: 0 done · 1 refused (said on stderr; nothing removed, a staged dir can be put back) · 3 a removal that stopped
# part way (the rest stays at its staged name) · 22 usage.
import ctypes
import errno
import os
import secrets
import stat
import sys

O_DIR = os.O_RDONLY | os.O_DIRECTORY | os.O_NOFOLLOW | os.O_CLOEXEC
RENAME_NOREPLACE = 1
AT_FDCWD = -100


class Refused(Exception):
    pass


class Partial(Exception):
    """the removal started and stopped: part of the tree is gone, the rest stays at its staged name (exit 3)"""


def die(msg, rc=1):
    print("lanehost-prune-fs: " + msg, file=sys.stderr)
    sys.exit(rc)


def ident(s):
    try:
        d, i = s.split(":")
        return int(d), int(i)
    except ValueError:
        die("not a dev:ino: %r" % s, 22)


def plain_name(n):
    if not n or n in (".", "..") or "/" in n or "\0" in n:
        die("not a plain name: %r" % n, 22)
    return n


def walk(path):
    """A descriptor for absolute path, every component opened O_NOFOLLOW at its parent's descriptor."""
    if not path.startswith("/"):
        raise Refused("not an absolute path: %s" % path)
    fd = os.open("/", O_DIR)
    try:
        for c in [c for c in path.split("/") if c]:
            if c in (".", ".."):
                raise Refused("a . or .. component in %s" % path)
            try:
                nfd = os.open(c, O_DIR, dir_fd=fd)
            except OSError as e:
                raise Refused("%s: component %r is not a real directory (%s)" % (path, c, os.strerror(e.errno)))
            os.close(fd)
            fd = nfd
        return fd
    except BaseException:
        os.close(fd)
        raise


def same(st, want):
    return (st.st_dev, st.st_ino) == want


_libc = None


def renameat2_noreplace(dfd, old, new):
    global _libc
    if _libc is None:
        _libc = ctypes.CDLL(None, use_errno=True)
        if not hasattr(_libc, "renameat2"):
            raise Refused("this libc has no renameat2: no rename without replace")
    r = _libc.renameat2(dfd, old.encode(), dfd, new.encode(), RENAME_NOREPLACE)
    if r != 0:
        e = ctypes.get_errno()
        raise OSError(e, os.strerror(e))


def open_parent(parent, pid):
    pfd = walk(parent)
    if not same(os.fstat(pfd), pid):
        os.close(pfd)
        raise Refused("%s is no longer the directory that was checked (dev:ino changed)" % parent)
    return pfd


def open_child(pfd, name, want, where):
    try:
        cfd = os.open(name, O_DIR, dir_fd=pfd)
    except OSError as e:
        raise Refused("%s: not a real directory now (%s)" % (where, os.strerror(e.errno)))
    if not same(os.fstat(cfd), want):
        os.close(cfd)
        raise Refused("%s is no longer the directory that was checked (dev:ino changed)" % where)
    return cfd


def mounts_under(path):
    src = "/proc/self/mountinfo"
    if os.getuid() != 0 and os.environ.get("LANEHOST_PRUNE_MOUNTINFO"):
        src = os.environ["LANEHOST_PRUNE_MOUNTINFO"]
    try:
        lines = open(src, encoding="utf-8", errors="surrogateescape").read().splitlines()
    except OSError as e:
        raise Refused("cannot read %s (%s): a mount inside the tree would not be seen" % (src, os.strerror(e.errno)))
    hits = []
    for ln in lines:
        f = ln.split(" ")
        if len(f) < 5:
            raise Refused("%s has a line not of its form" % src)
        mp = f[4].replace("\\040", " ").replace("\\011", "\t").replace("\\012", "\n").replace("\\134", "\\")
        if mp == path or mp.startswith(path + "/"):
            hits.append(mp)
    return hits


def cmd_ensure_lock(path):
    d, n = os.path.split(path)
    n = plain_name(n)
    try:
        os.makedirs(d, mode=0o700, exist_ok=True)
    except OSError as e:
        raise Refused("cannot make %s (%s)" % (d, os.strerror(e.errno)))
    dfd = walk(d)
    try:
        fd = os.open(n, os.O_WRONLY | os.O_CREAT | os.O_NOFOLLOW | os.O_NONBLOCK | os.O_CLOEXEC, 0o600, dir_fd=dfd)
    except OSError as e:
        raise Refused("cannot open %s (%s)" % (path, os.strerror(e.errno)))
    st = os.fstat(fd)
    os.close(fd)
    os.close(dfd)
    if not stat.S_ISREG(st.st_mode) or st.st_uid != os.getuid():
        raise Refused("%s is not a regular file of this user" % path)


def cmd_stage(path, want, pid):
    parent, name = os.path.split(path.rstrip("/"))
    name = plain_name(name)
    pfd = open_parent(parent, pid)
    try:
        cfd = open_child(pfd, name, want, path)
        try:
            new = ".prune-" + secrets.token_hex(8)
            try:
                renameat2_noreplace(pfd, name, new)
            except OSError as e:
                raise Refused("rename of %s failed (%s)" % (path, os.strerror(e.errno)))
            st = os.stat(new, dir_fd=pfd, follow_symlinks=False)
            if not (same(os.fstat(cfd), want) and same(st, want) and stat.S_ISDIR(st.st_mode)):
                # what was renamed is not what was checked: put it back, refuse
                try:
                    renameat2_noreplace(pfd, new, name)
                except OSError:
                    pass
                raise Refused("%s changed during the rename: put back, nothing removed" % path)
            print(new)
        finally:
            os.close(cfd)
    finally:
        os.close(pfd)


def cmd_restore(parent, staged, name, want, pid):
    staged, name = plain_name(staged), plain_name(name)
    pfd = open_parent(parent, pid)
    try:
        cfd = open_child(pfd, staged, want, parent + "/" + staged)
        os.close(cfd)
        try:
            renameat2_noreplace(pfd, staged, name)
        except OSError as e:
            raise Refused("cannot put %s back as %s (%s); it stays at %s" % (staged, name, os.strerror(e.errno), staged))
    finally:
        os.close(pfd)


def rm_tree(pfd, name, dev):
    """Remove name (a directory, checked by the caller) at pfd through descriptors, never leaving device dev."""
    stack = []  # (dir fd, iterator of names, name in its parent, parent fd)
    top = os.open(name, O_DIR, dir_fd=pfd)
    stack.append([top, iter(sorted(os.listdir(top))), name, pfd])
    while stack:
        fr = stack[-1]
        fd, it = fr[0], fr[1]
        nxt = next(it, None)
        if nxt is None:
            stack.pop()
            os.close(fd)
            os.rmdir(fr[2], dir_fd=fr[3])
            continue
        st = os.stat(nxt, dir_fd=fd, follow_symlinks=False)
        if stat.S_ISDIR(st.st_mode):
            if st.st_dev != dev:
                raise Refused("a directory on another filesystem inside the tree (%s): not entered, removal stopped" % nxt)
            cfd = os.open(nxt, O_DIR, dir_fd=fd)
            if not same(os.fstat(cfd), (st.st_dev, st.st_ino)):
                os.close(cfd)
                raise Refused("a directory changed while it was removed (%s): stopped" % nxt)
            stack.append([cfd, iter(sorted(os.listdir(cfd))), nxt, fd])
        else:
            os.unlink(nxt, dir_fd=fd)


def cmd_delete(parent, staged, want, pid):
    staged = plain_name(staged)
    if not staged.startswith(".prune-"):
        raise Refused("only a staged dir (.prune-*) is ever deleted: %s" % staged)
    pfd = open_parent(parent, pid)
    try:
        cfd = open_child(pfd, staged, want, parent + "/" + staged)
        os.close(cfd)
        hits = mounts_under(os.path.join(parent, staged))
        if hits:
            raise Refused("a mount point lies inside %s/%s (%s): nothing removed" % (parent, staged, hits[0]))
        try:
            rm_tree(pfd, staged, want[0])
        except (Refused, OSError) as e:
            raise Partial(str(e) if isinstance(e, Refused) else "%s (%s)" % (os.strerror(e.errno or errno.EIO), e.filename or ""))
    finally:
        os.close(pfd)


def main(a):
    if os.getuid() == 0 or os.geteuid() == 0:
        die("refusing to run as root: the orchestrator runs this as the user", 22)
    try:
        if len(a) == 2 and a[0] == "ensure-lock":
            cmd_ensure_lock(a[1])
        elif len(a) == 4 and a[0] == "stage":
            cmd_stage(a[1], ident(a[2]), ident(a[3]))
        elif len(a) == 6 and a[0] == "restore":
            cmd_restore(a[1], a[2], a[3], ident(a[4]), ident(a[5]))
        elif len(a) == 5 and a[0] == "delete":
            cmd_delete(a[1], a[2], ident(a[3]), ident(a[4]))
        else:
            die("usage: ensure-lock <path> | stage <dir> <dev:ino> <parent dev:ino> | "
                "restore <parent> <staged> <name> <dev:ino> <parent dev:ino> | delete <parent> <staged> <dev:ino> <parent dev:ino>", 22)
    except Refused as e:
        die(str(e))
    except Partial as e:
        die("removal stopped part way: " + str(e), 3)
    except OSError as e:
        die("%s (%s)" % (os.strerror(e.errno or errno.EIO), getattr(e, "filename", "") or ""))


if __name__ == "__main__":
    main(sys.argv[1:])
