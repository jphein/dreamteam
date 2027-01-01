#!/usr/bin/env python3
"""trusted_path.py — is this directory, and everything above it, only ours to change?

    trusted_path.py dir <absolute path>              every component from / down to the path
    trusted_path.py dir --existing <absolute path>   the same, stopping at the first component that is not there yet

Exit 0 trusted · 1 refused (ONE reason on stderr) · 22 bad arguments. Any internal error is a refusal.

The rule (the lane registry, dreamteam issue 336; the same class as scripts/host/io-shield's ledger): a record is
only as trustworthy as the directory chain that holds it, because whoever can rename a component can put another
registry in its place. So EVERY component must be
  - a real directory, never a symlink (the path is taken as written: nothing is resolved);
  - owned by this user or by root;
  - writable by its owner only, with two exceptions: a sticky directory (/tmp: others can add entries, but cannot
    rename or remove ours), and group write when the group is PROVEN, at this run, to be the owner's private group:
    `getent group <gid>` answers ONE line `<name>:<x>:<gid>:<members>` whose name is the user's own name, whose gid
    is that gid and the user's primary gid, and whose member list is empty or exactly the user (the owner of a
    primary group is not listed among its members), and no other account has that primary group. A getent that
    is missing, fails, hangs, or answers anything else means NOT private: refused. (Home directories on the fleet
    are made 775 with such a group; write access for it is write access for the same one person.)
Other-writable without sticky is never accepted.
  - with no extended POSIX ACL that lets anyone but the owner write: the attribute system.posix_acl_access, when
    present, is read entry by entry, and every entry but the owner's (user::) must lack the write bit: named users
    and groups, the owning group, the mask and everyone. A home a VM must traverse (user:libvirt-qemu:--x, mask r-x)
    passes. An ACL that cannot be read, or is not exactly version 2 with whole 8-byte entries of known tags and rwx
    bits, each base entry (user::, group::, other::) once and a mask whenever a named entry is there, is refused.
    Note: on a 775 home (the private-group case above), setfacl gives a named entry a mask of rwx, and the mask's w
    refuses the chain; run `chmod g-w` on that directory first (the private-group exception does not reach an ACL).
The getent answer is read with a cap: at most 4 KiB from the pipe and at most 3 s; on more, or later, the child's
whole process group is killed and reaped and the group is not private.
"""
import errno
import os
import pwd
import select
import signal
import stat
import struct
import subprocess
import sys
import time

GETENT_BYTES, GETENT_S = 4096, 3.0


def capped_output(argv, limit=GETENT_BYTES, seconds=GETENT_S):
    """The command's stdout (bytes) when it exits 0 within the time and the size; None otherwise. The child runs in
    a process group of its own, which is killed and reaped on overflow, on the timeout and on any error."""
    try:
        p = subprocess.Popen(argv, stdin=subprocess.DEVNULL, stdout=subprocess.PIPE, stderr=subprocess.DEVNULL,
                             start_new_session=True)
    except OSError:
        return None
    buf, ok, end = b"", False, time.monotonic() + seconds
    try:
        fd = p.stdout.fileno()
        while True:
            left = end - time.monotonic()
            if left <= 0:
                break
            r, _, _ = select.select([fd], [], [], left)
            if not r:
                break
            chunk = os.read(fd, limit + 1 - len(buf))
            if not chunk:
                ok = p.wait(timeout=max(0.0, end - time.monotonic())) == 0
                break
            buf += chunk
            if len(buf) > limit:
                break
    except Exception:
        ok = False
    finally:
        if p.poll() is None or not ok:
            try:
                os.killpg(p.pid, signal.SIGKILL)
            except OSError:
                pass
        try:
            p.wait(timeout=5)
        except Exception:
            pass
        p.stdout.close()
    return buf if ok else None


ACL_VERSION = 2
ACL_USER_OBJ, ACL_USER, ACL_GROUP_OBJ, ACL_GROUP, ACL_MASK, ACL_OTHER = 0x01, 0x02, 0x04, 0x08, 0x10, 0x20
ACL_BASE = (ACL_USER_OBJ, ACL_GROUP_OBJ, ACL_OTHER)
ACL_WRITE = 0x2


def acl_nowrite(raw):
    """True only when raw is a well-formed access ACL (the kernel's little-endian xattr form) in which no entry but
    the owner's carries the write bit."""
    if len(raw) < 4 or (len(raw) - 4) % 8 or struct.unpack_from("<I", raw, 0)[0] != ACL_VERSION:
        return False
    tags = []
    for off in range(4, len(raw), 8):
        tag, perm, _ = struct.unpack_from("<HHI", raw, off)
        if tag not in (ACL_USER_OBJ, ACL_USER, ACL_GROUP_OBJ, ACL_GROUP, ACL_MASK, ACL_OTHER) or perm & ~0o7:
            return False
        if tag != ACL_USER_OBJ and perm & ACL_WRITE:
            return False
        tags.append(tag)
    if any(tags.count(t) != 1 for t in ACL_BASE) or tags.count(ACL_MASK) > 1:
        return False
    return ACL_MASK in tags or not any(t in (ACL_USER, ACL_GROUP) for t in tags)


def acl_grants_write(path, getxattr=os.getxattr):
    """True when the directory's extended access ACL lets anyone but the owner write, or when that cannot be told
    (unreadable, malformed). No ACL at all is False: the mode bits are then the whole story."""
    try:
        raw = getxattr(path, "system.posix_acl_access", follow_symlinks=False)
    except OSError as e:
        return e.errno not in (errno.ENODATA, errno.ENOTSUP, errno.EOPNOTSUPP)
    try:
        return not acl_nowrite(bytes(raw))
    except Exception:
        return True


def private_group(gid, uid):
    """True only when getent, asked now, shows gid as uid's own one-person group."""
    try:
        me = pwd.getpwuid(uid)
        if me.pw_gid != gid:
            return False
        out = capped_output(["getent", "group", str(gid)])
        if out is None:
            return False
        lines = out.decode("utf-8", "strict").split("\n")
        if len(lines) != 2 or lines[1] != "":
            return False
        f = lines[0].split(":")
        if len(f) != 4 or f[0] != me.pw_name or f[2] != str(gid):
            return False
        if f[3] not in ("", me.pw_name):
            return False
        return not any(p.pw_gid == gid and p.pw_uid != uid for p in pwd.getpwall())
    except Exception:
        return False


def refusal(path, uid, lstat=os.lstat, private=private_group, existing_only=False, acl=acl_grants_write):
    """None when the chain is trusted, else the reason."""
    if not path.startswith("/") or "\n" in path:
        return "%r is not an absolute path" % path
    parts = [p for p in path.split("/") if p]
    if any(p in (".", "..") for p in parts):
        return "%s holds a . or .. component" % path
    cur = "/"
    for i in range(len(parts) + 1):
        if i:
            cur = os.path.join(cur, parts[i - 1])
        try:
            st = lstat(cur)
        except FileNotFoundError:
            if existing_only:
                return None
            return "%s is not there" % cur
        except OSError as e:
            return "%s cannot be read (%s)" % (cur, e.strerror)
        if stat.S_ISLNK(st.st_mode):
            return "%s is a symlink" % cur
        if not stat.S_ISDIR(st.st_mode):
            return "%s is not a directory" % cur
        if st.st_uid not in (uid, 0):
            return "%s belongs to uid %d, not to this user or root" % (cur, st.st_uid)
        if acl(cur):
            return "%s carries an extended ACL that lets someone besides its owner write (or one that cannot be read)" % cur
        if st.st_mode & stat.S_ISVTX:
            continue
        if st.st_mode & stat.S_IWOTH:
            return "%s is writable by everyone" % cur
        if st.st_mode & stat.S_IWGRP and not (st.st_uid == uid and private(st.st_gid, uid)):
            return "%s is writable by group %d, which is not this user's private group" % (cur, st.st_gid)
    return None


def main(argv):
    if len(argv) >= 2 and argv[0] == "dir":
        existing = argv[1] == "--existing"
        rest = argv[2:] if existing else argv[1:]
        if len(rest) != 1:
            return 22
        why = refusal(rest[0], os.geteuid(), existing_only=existing)
        if why is None:
            return 0
        sys.stderr.write("not trusted: %s\n" % why)
        return 1
    return 22


if __name__ == "__main__":
    try:
        sys.exit(main(sys.argv[1:]))
    except Exception as e:                                  # never a traceback that reads as "fine"
        sys.stderr.write("not trusted: the check itself failed (%s)\n" % type(e).__name__)
        sys.exit(1)
