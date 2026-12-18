#!/usr/bin/env python3
"""dreamteam - scripts/lib/lock-holders.py: which of this user's processes have FILE open, and is each one's script gone?

    lock-holders.py FILE      one line per process with FILE open:  <pid>\t<gone|present>\t<script>\t<cwd>

flock(1) names no holder, so /proc/<pid>/fd/* is scanned for a link to FILE (only this user's processes are readable;
another user's holder is invisible and the caller must say so). <script> is the first argument after the interpreter
that is not an option (argv[0] when there is none), made absolute against the cwd. "gone" when the script path no
longer exists, the open script (bash keeps it on fd 255) is deleted, or the cwd is deleted (a removed worktree);
"present" otherwise. Text is escaped to printable ASCII (\\xNN), so one holder is one line. Read-only.
Exit 0 · 22 bad argument.
"""
import os
import sys


def esc(s):
    return "".join(c if 0x20 <= ord(c) < 0x7f and c != "\\" else "\\x%02x" % (ord(c) & 0xff) if ord(c) < 0x100
                   else "\\u%04x" % ord(c) for c in s)[:300]


def link(p):
    try:
        return os.readlink(p)
    except OSError:
        return None


def main(target):
    target = os.path.realpath(target)
    me = os.getpid()
    for d in os.listdir("/proc"):
        if not d.isdigit() or int(d) == me:
            continue
        try:
            fds = os.listdir("/proc/%s/fd" % d)
        except OSError:
            continue
        if not any(link("/proc/%s/fd/%s" % (d, fd)) == target for fd in fds):
            continue
        try:
            with open("/proc/%s/cmdline" % d, "rb") as f:
                argv = [a.decode("utf-8", "replace") for a in f.read().split(b"\0") if a]
        except OSError:
            argv = []
        cwd = link("/proc/%s/cwd" % d) or "?"
        cwd_gone = cwd.endswith(" (deleted)")
        base = cwd[:-len(" (deleted)")] if cwd_gone else cwd
        script = next((a for a in argv[1:] if not a.startswith("-")), argv[0] if argv else "?")
        if not os.path.isabs(script) and base != "?":
            script = os.path.join(base, script)
        fd255 = link("/proc/%s/fd/255" % d) or ""
        gone = cwd_gone or not os.path.exists(script) or (fd255.endswith(" (deleted)") and fd255[:-10] == script)
        print("%s\t%s\t%s\t%s" % (d, "gone" if gone else "present", esc(script), esc(cwd)))
    return 0


if __name__ == "__main__":
    if len(sys.argv) != 2:
        sys.stderr.write("usage: lock-holders.py FILE\n")
        sys.exit(22)
    sys.exit(main(sys.argv[1]))
