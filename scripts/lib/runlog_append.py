#!/usr/bin/env python3
"""runlog_append.py — append ONE line to a run log, and never take the caller down with it.

    runlog_append.py <absolute log path> <text>

Exit 0 written · 1 not written (one reason on stderr) · 22 bad arguments. The caller (scripts/lane-relaunch.sh) ignores
the status: a log that cannot be written never stops a relaunch, and this runs as its own process, so not even a signal
from the write (SIGXFSZ under a small `ulimit -f`, which this process also ignores) reaches the caller.

What is believed (xreview round 1 on PR 587):
  - the directory chain, from / down to the log's directory, is only ours to change: scripts/lib/trusted_path.py's rule
    (real directories, never a symlink anywhere on the path, this user's or root's, writable by nobody else). A path
    test before an open is only sound when nobody else can change the path in between; this makes that so.
  - the log is opened once, without following a symlink (O_NOFOLLOW, relative to the opened directory), and the OPENED
    file must be a regular file of ours with one link, writable by nobody else (no group or other write bit, no
    extended ACL); anything else is not written.
  - rotation and the append happen under one lock (<log>.lock beside it, at most 2 s wait, else nothing is written), so
    two runs never both rotate: one generation of history (<log>.prev) is kept.
  - over 1 MiB the log is renamed to <log>.prev only when <log>.prev is absent or a regular file of ours: rename never
    follows a symlink at its target and never moves into a directory; a directory or a link there means not rotated
    and not written. The name must still be the file that was opened; the new log is created with O_EXCL.
  - the text becomes one line of valid UTF-8 (xreview round 2): every control character is dropped (Unicode Cc: C0,
    DEL and C1, U+0085 NEXT LINE among them), and so are the line and paragraph separators (U+2028, U+2029); a byte of
    the argument that was not UTF-8 becomes U+FFFD; the line is cut to 4096 bytes without splitting a character.
  - one line, one write, and never a part of one: a short write (a file size limit or a full disk met mid-line) is
    truncated back to the size the file had before it, and the line counts as not written.
"""
import errno
import fcntl
import importlib.util
import os
import signal
import stat
import sys
import time
import unicodedata

CAP = 1048576
LOCK_S = 2.0
MAXLINE = 4096
LOG_FLAGS = os.O_WRONLY | os.O_APPEND | os.O_NOFOLLOW | os.O_NONBLOCK | os.O_CLOEXEC | getattr(os, "O_NOCTTY", 0)


def trusted():
    sys.dont_write_bytecode = True              # -I ignores PYTHONDONTWRITEBYTECODE: never leave a __pycache__ in scripts/lib
    here = os.path.dirname(os.path.abspath(__file__))
    spec = importlib.util.spec_from_file_location("trusted_path", os.path.join(here, "trusted_path.py"))
    mod = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(mod)
    return mod


def ours(st, uid):
    # writable by nobody else (xreview r3 on PR 587): a group- or other-writable file is open to lines nobody cleaned
    # and to writes the short-write rollback would cut away
    return stat.S_ISREG(st.st_mode) and st.st_uid == uid and st.st_nlink == 1 and st.st_mode & 0o022 == 0


def fd_acl(fd, getxattr=os.getxattr):
    """True when the open file carries an extended access ACL, or when that cannot be told."""
    try:
        getxattr(fd, "system.posix_acl_access")
        return True
    except OSError as e:
        return e.errno not in (errno.ENODATA, errno.ENOTSUP, errno.EOPNOTSUPP)


def open_ours(dfd, name, uid, create_excl=False):
    flags = LOG_FLAGS | os.O_CREAT | (os.O_EXCL if create_excl else 0)
    try:
        fd = os.open(name, flags, 0o600, dir_fd=dfd)
    except OSError:
        return None
    if not ours(os.fstat(fd), uid) or fd_acl(fd):
        os.close(fd)
        return None
    return fd


def lstat_at(dfd, name):
    try:
        return os.stat(name, dir_fd=dfd, follow_symlinks=False)
    except FileNotFoundError:
        return None


def clean_line(text):
    out = []
    for c in text:
        cat = unicodedata.category(c)
        if cat in ("Cc", "Zl", "Zp"):
            continue
        out.append("\ufffd" if cat == "Cs" else c)    # a lone surrogate is a non-UTF-8 byte of argv (surrogateescape)
    b = "".join(out).encode("utf-8")
    if len(b) > MAXLINE:
        b = b[:MAXLINE].decode("utf-8", "ignore").encode("utf-8")   # drops only a character the cut split
    return b + b"\n"


def say(msg):
    sys.stderr.write("runlog_append: %s\n" % msg)
    return 1


def main(argv):
    if len(argv) != 2:
        return 22
    path, text = argv
    if not path.startswith("/") or path.endswith("/") or "\n" in path:
        return 22
    signal.signal(signal.SIGXFSZ, signal.SIG_IGN)
    uid = os.geteuid()
    d, name = os.path.split(path)
    if name in ("", ".", ".."):
        return 22
    why = trusted().refusal(d or "/", uid)
    if why is not None:
        return say("not written: %s" % why)
    dfd = os.open(d or "/", os.O_RDONLY | os.O_DIRECTORY | os.O_NOFOLLOW | os.O_CLOEXEC)
    try:
        lfd = open_ours(dfd, name + ".lock", uid)
        if lfd is None:
            return say("not written: the lock file is not a regular file of ours (or others can write it)")
        deadline = time.monotonic() + LOCK_S
        while True:
            try:
                fcntl.flock(lfd, fcntl.LOCK_EX | fcntl.LOCK_NB)
                break
            except BlockingIOError:
                if time.monotonic() >= deadline:
                    return say("not written: the log lock is held")
                time.sleep(0.05)
        fd = open_ours(dfd, name, uid)
        if fd is None:
            return say("not written: the log is not a regular file of ours (a symlink, or others can write it)")
        st = os.fstat(fd)
        if st.st_size > CAP:
            prev = lstat_at(dfd, name + ".prev")
            if prev is not None and not ours(prev, uid):
                os.close(fd)
                return say("not rotated, not written: %s.prev is not a regular file of ours" % name)
            cur = lstat_at(dfd, name)
            if cur is None or (cur.st_dev, cur.st_ino) != (st.st_dev, st.st_ino):
                os.close(fd)
                return say("not written: the log changed while it was opened")
            os.rename(name, name + ".prev", src_dir_fd=dfd, dst_dir_fd=dfd)
            os.close(fd)
            fd = open_ours(dfd, name, uid, create_excl=True)
            if fd is None:
                return say("rotated, not written: the new log could not be made")
        data = clean_line(text)
        try:
            before = os.fstat(fd).st_size
            try:
                n = os.write(fd, data)
            except OSError as e:
                return say("not written: %s" % e.strerror)
            if n == len(data):
                return 0
            try:
                os.ftruncate(fd, before)                 # never leave a part of a line for the next one to join
            except OSError as e:
                return say("not written: %d of %d bytes went in and could not be taken back (%s)" % (n, len(data), e.strerror))
            return say("not written: only %d of %d bytes went in (a file size limit or a full disk); taken back" % (n, len(data)))
        finally:
            os.close(fd)
    finally:
        os.close(dfd)


if __name__ == "__main__":
    try:
        sys.exit(main(sys.argv[1:]))
    except Exception as e:                       # never a traceback; the caller goes on either way
        sys.stderr.write("runlog_append: not written (%s)\n" % type(e).__name__)
        sys.exit(1)
