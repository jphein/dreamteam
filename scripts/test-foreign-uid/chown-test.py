"""test-foreign-uid chown-test: gives the caller's own regular file to nobody, or to root with mode 0644 or 0600.
Run only by the tool, as root: python3 -I -S chown-test.py CALLER_UID CALLER_HOME TARGET_UID MODE PATH, where MODE is
'-' (TARGET_UID 65534) or '644' or '600' (TARGET_UID 0). Every check is made again here. PATH is walked one part at a time from /
and no part is followed through a symbolic link, so the file changed is the one the string names. The file's directory
must be the caller's own and writable by no one else (so never /tmp or /var/tmp themselves)."""
import os
import re
import stat
import sys


def no(msg):
    sys.stderr.write(f"test-foreign-uid: refused: {msg}\n")
    sys.exit(2)


def main(argv):
    if len(argv) != 5:
        no("chown-test: wrong arguments")
    caller, home, target, mode, path = argv
    if not re.fullmatch(r"[1-9][0-9]{0,9}", caller):
        no("chown-test: bad caller uid")
    caller = int(caller)
    if (target, mode) not in (("65534", "-"), ("0", "644"), ("0", "600")):
        no("chown-test: the target is nobody, or root with mode 644 or 600 (no group or other write)")
    target = int(target)
    if not home.startswith("/") or "\0" in home or "\0" in path:
        no("chown-test: bad home or PATH")
    if not path.startswith("/"):
        no("PATH must be absolute")
    parts = path.split("/")[1:]
    if any(p in ("", ".", "..") for p in parts):
        no("PATH has an empty, . or .. part")
    roots = ["/tmp/", "/var/tmp/", f"/run/user/{caller}/", home.rstrip("/") + "/.cache/"]
    if not any(path.startswith(r) and len(path) > len(r) for r in roots):
        no("PATH is not under /tmp/, /var/tmp/, /run/user/<caller uid>/ or <caller home>/.cache/")
    fd = os.open("/", os.O_RDONLY | os.O_DIRECTORY | os.O_CLOEXEC)
    try:
        for p in parts[:-1]:
            nfd = os.open(p, os.O_RDONLY | os.O_DIRECTORY | os.O_NOFOLLOW | os.O_CLOEXEC, dir_fd=fd)
            os.close(fd)
            fd = nfd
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
    # the file's directory is the caller's own and no one else can write it: a file given to root or nobody directly in
    # /tmp or /var/tmp (root's sticky dirs) would pass fs.protected_regular for that owner's O_CREAT open of the name
    if dst.st_uid != caller or dst.st_mode & 0o022:
        no("PATH's directory is not the caller's own, or others can write it: the file must sit in a private directory "
           "(never directly in /tmp or /var/tmp, where anyone can plant a name)")
    # no group or other write once given away: with fs.protected_hardlinks=1 a user links only a file they own or can
    # read and write, so no one else can link a file given to nobody (its mode kept) or to root (mode 644 or 600)
    if target == 65534 and st.st_mode & 0o022:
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
