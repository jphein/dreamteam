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
"""
import os
import pwd
import stat
import subprocess
import sys


def private_group(gid, uid):
    """True only when getent, asked now, shows gid as uid's own one-person group."""
    try:
        me = pwd.getpwuid(uid)
        if me.pw_gid != gid:
            return False
        r = subprocess.run(["getent", "group", str(gid)], stdin=subprocess.DEVNULL, stdout=subprocess.PIPE,
                           stderr=subprocess.DEVNULL, timeout=3)
        if r.returncode != 0:
            return False
        lines = r.stdout.decode("utf-8", "strict").split("\n")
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


def refusal(path, uid, lstat=os.lstat, private=private_group, existing_only=False):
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
