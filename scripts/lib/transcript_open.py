#!/usr/bin/env python3
"""transcript-size.sh's opener: the length of <projects>/<sub>/<name>, taken from the OPENED file.

    transcript_open.py <projects> <sub> <name>   → prints "ok <bytes>", or link | baddir | notreg | notmine

THREAT MODEL: a single-user lane host. This measures a size, and guards against our own tools' mistakes (a symlinked
or swapped transcript, a FIFO, the wrong file). It is NOT a security boundary against a hostile local user.
No symlink is followed at <sub> or <name>, and a FIFO never blocks the open. <sub> must be this user's, not
other-writable, without an access ACL (a default ACL alone is fine), and group-writable only when the group looks like
this user's private group. Limits: an ACL is refused, not read; the private-group test asks NSS, whose enumeration can
be incomplete, and is a heuristic, not proof; the projects dir and everything above it are not judged.
"""
import errno
import grp
import os
import pwd
import stat
import sys


def private_group(gid):
    """A heuristic, not proof: gid is this user's primary group and NSS lists no other account in it."""
    try:
        me = pwd.getpwuid(os.getuid())
        if gid != me.pw_gid or not set(grp.getgrgid(gid).gr_mem) <= {me.pw_name}:
            return False
        return not any(u.pw_gid == gid and u.pw_uid != me.pw_uid for u in pwd.getpwall())
    except (KeyError, OSError):
        return False


def has_access_acl(fd):
    """By design, a filesystem with no extended attributes (ENOTSUP) counts as no ACL; any other error refuses."""
    try:
        return "system.posix_acl_access" in os.listxattr(fd)
    except OSError as e:
        if e.errno == errno.ENOTSUP:   # no extended attributes here, so no ACL
            return False
        raise


def judge(root, sub, name):
    try:
        r = os.open(root, os.O_RDONLY | os.O_DIRECTORY)
        d = os.open(sub, os.O_RDONLY | os.O_DIRECTORY | os.O_NOFOLLOW, dir_fd=r)
        s = os.fstat(d)
        if s.st_uid != os.getuid() or s.st_mode & stat.S_IWOTH:
            return "baddir"
        if has_access_acl(d) or s.st_mode & stat.S_IWGRP and not private_group(s.st_gid):
            return "baddir"
        s = os.fstat(os.open(name, os.O_RDONLY | os.O_NOFOLLOW | os.O_NONBLOCK, dir_fd=d))
    except OSError:
        return "link"
    if not stat.S_ISREG(s.st_mode):
        return "notreg"
    if s.st_uid != os.getuid():
        return "notmine"
    return "ok %d" % s.st_size


if __name__ == "__main__":
    print(judge(*sys.argv[1:4]))
