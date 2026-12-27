"""test-foreign-uid chown-test: gives the caller's own regular file to nobody, or to root with mode 0644 or 0600.
Run only by the tool, as root: python3 -I -S chown-test.py CALLER_UID RUNTIME HARDLINKS TARGET_UID MODE PATH, where RUNTIME is
the directory of the per-user runtime dirs (/run/user), HARDLINKS the fs.protected_hardlinks file, which must read 1, and MODE is '-' (TARGET_UID 65534) or '644' or '600' (TARGET_UID 0).
Every check is made again here. PATH is walked one part at a time from / and no part is followed through a symbolic link,
so the file changed is the one the string names. PATH must sit in the caller's runtime dir RUNTIME/<caller uid> (its own,
0700) and on that dir's filesystem, which must be none of /tmp's, /var/tmp's or /dev/shm's: a name the caller makes for
the file later (a link before the chown, a rename after it) then stays on that filesystem, where only the caller's own
directories are. The file's directory must be the caller's own and writable by no one else."""
import os
import re
import signal
import stat
import sys

SHARED = ("/tmp", "/var/tmp", "/dev/shm")   # world-writable: the file's filesystem must be none of theirs


def no(msg):
    sys.stderr.write(f"test-foreign-uid: refused: {msg}\n")
    sys.exit(2)


def main(argv):
    # no signal ends this between the change and its undo: sudo passes on the signals the caller sends it, and a tty sends
    # its own (r2 self-check, attack 3). Blocked from the start; SIGKILL and SIGSTOP, which cannot be, the caller cannot send
    # to this root process
    signal.pthread_sigmask(signal.SIG_BLOCK, signal.valid_signals() - {signal.SIGKILL, signal.SIGSTOP})
    if len(argv) != 6:
        no("chown-test: wrong arguments")
    caller, runtime, hardlinks, target, mode, path = argv
    if not re.fullmatch(r"[1-9][0-9]{0,9}", caller):
        no("chown-test: bad caller uid")
    caller = int(caller)
    if (target, mode) not in (("65534", "-"), ("0", "644"), ("0", "600")):
        no("chown-test: the target is nobody, or root with mode 644 or 600 (no group or other write)")
    target = int(target)
    if not runtime.startswith("/") or not hardlinks.startswith("/") or "\0" in runtime + hardlinks + path:
        no("chown-test: bad RUNTIME, HARDLINKS or PATH")
    # the tool checked this too: no one else can link a file given away with no group or other write only while it is 1
    try:
        with open(hardlinks) as h:
            hl = h.read().strip()
    except OSError:
        hl = ""
    if hl != "1":
        no("fs.protected_hardlinks is not 1 here: the guarantee that no one else can link the given-away file rests on it")
    if not path.startswith("/"):
        no("PATH must be absolute")
    parts = path.split("/")[1:]
    if any(p in ("", ".", "..") for p in parts):
        no("PATH has an empty, . or .. part")
    rundir = runtime.rstrip("/") + f"/{caller}"
    if not (path.startswith(rundir + "/") and len(path) > len(rundir) + 1):
        no(f"PATH is not under the caller's runtime dir {rundir}/")
    nrun = len(rundir.split("/")) - 1   # the walk has opened the runtime dir after this many parts
    fd = os.open("/", os.O_RDONLY | os.O_DIRECTORY | os.O_CLOEXEC)
    rd = None
    try:
        for i, p in enumerate(parts[:-1]):
            nfd = os.open(p, os.O_RDONLY | os.O_DIRECTORY | os.O_NOFOLLOW | os.O_CLOEXEC, dir_fd=fd)
            os.close(fd)
            fd = nfd
            if i + 1 == nrun:
                rd = os.fstat(fd)   # the runtime dir, by the descriptor the walk opened it with
        f = os.open(parts[-1], os.O_RDONLY | os.O_NOFOLLOW | os.O_NONBLOCK | os.O_NOCTTY | os.O_CLOEXEC, dir_fd=fd)
        dst = os.fstat(fd)  # the directory that holds the file, by the descriptor the walk opened it with
    except OSError as e:
        no(f"PATH cannot be opened without following a link: {e.strerror}")
    finally:
        os.close(fd)
    st = os.fstat(f)
    if not stat.S_ISREG(st.st_mode):
        no("PATH is not a regular file")
    if st.st_uid != caller:
        no("PATH is not the caller's own file")
    # one link when checked: a second name made before this check is refused. One made later (the caller still owns the
    # file until the fchown, and may link a 0666 file after it) is not prevented here: the owner check and the private
    # directory check below are the guards, not this one (r1 row 2)
    if st.st_nlink != 1:
        no("PATH has more than one link")
    # the runtime dir is the caller's own and private, and the file is on its filesystem, which is no shared one: a link or
    # rename the caller makes for the file stays there (r2 self-check, attack 2: a rename out of a private dir under /tmp)
    if rd is None or rd.st_uid != caller or rd.st_mode & 0o077:
        no(f"the runtime dir {rundir} is not the caller's own private (0700) directory")
    if st.st_dev != rd.st_dev:
        no(f"PATH is not on the filesystem of the runtime dir {rundir}")
    for d in SHARED:
        try:
            shared = os.stat(d).st_dev == st.st_dev
        except OSError:
            shared = False
        if shared:
            no(f"PATH is on the filesystem of {d}: a name made for the file there would be in a directory anyone can write")
    # the file's directory is the caller's own and no one else can write it: a file given to root or nobody directly in
    # /tmp or /var/tmp (root's sticky dirs) would pass fs.protected_regular for that owner's O_CREAT open of the name
    if dst.st_uid != caller or dst.st_mode & 0o022:
        no("PATH's directory is not the caller's own, or others can write it: the file must sit in a private directory "
           "(never directly in /tmp or /var/tmp, where anyone can plant a name)")
    # no group or other write once given away: with fs.protected_hardlinks=1 a user links only a file they own or can
    # read and write, so no one else can link a file given to nobody (its mode kept) or to root (mode 644 or 600). For root
    # too: between the fchown and the fchmod the original mode is a root-owned file's (r3)
    if st.st_mode & 0o022:
        no("PATH is writable by group or others: a file given away keeps no group or other write")
    orig = stat.S_IMODE(st.st_mode)
    try:
        # CHANGE: tests/test-test-foreign-uid.sh puts a stand-in for these lines in a copy (no root there), nothing else
        os.fchown(f, target, -1)
        if mode != "-":
            os.fchmod(f, int(mode, 8))
        # END CHANGE
    except OSError as e:
        sys.stderr.write(f"test-foreign-uid: chown-test failed: {e.strerror}\n")
        sys.exit(1)
    # one name after the change too: the caller owned the file until the fchown and could link it in between. Caught
    # here, the change is undone and refused; after it, no group or other write (above) leaves no one else able to link
    if os.fstat(f).st_nlink != 1:
        try:
            os.fchown(f, caller, -1)
            os.fchmod(f, orig)
        except OSError as e:
            sys.stderr.write(f"test-foreign-uid: chown-test: a second link appeared during the change, and the undo failed: {e.strerror}\n")
            sys.exit(3)
        sys.stderr.write("test-foreign-uid: refused: a second link appeared during the change: the file is given back to the caller with its mode\n")
        sys.exit(3)
    print(target)


if __name__ == "__main__":
    main(sys.argv[1:])
