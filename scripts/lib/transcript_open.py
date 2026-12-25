#!/usr/bin/env python3
"""transcript-size.sh's opener: the length of <projects>/<sub>/<name>, taken from the OPENED file.

    transcript_open.py <projects> <sub> <name>   → prints "ok <bytes>", or link | baddir | notreg | notmine

No symlink is followed at <sub> or <name>, and a FIFO never blocks the open. <sub> must be this user's alone to write:
never other-writable, and group-writable only when the group is this user's private group.
"""
import grp
import os
import pwd
import stat
import sys


def private_group(gid):
    """True only when gid is this user's primary group and no other account is in it."""
    try:
        me = pwd.getpwuid(os.getuid())
        if gid != me.pw_gid or not set(grp.getgrgid(gid).gr_mem) <= {me.pw_name}:
            return False
        return not any(u.pw_gid == gid and u.pw_uid != me.pw_uid for u in pwd.getpwall())
    except (KeyError, OSError):
        return False


def judge(root, sub, name):
    try:
        r = os.open(root, os.O_RDONLY | os.O_DIRECTORY)
        d = os.open(sub, os.O_RDONLY | os.O_DIRECTORY | os.O_NOFOLLOW, dir_fd=r)
        s = os.fstat(d)
        if s.st_uid != os.getuid() or s.st_mode & stat.S_IWOTH:
            return "baddir"
        if s.st_mode & stat.S_IWGRP and not private_group(s.st_gid):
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
