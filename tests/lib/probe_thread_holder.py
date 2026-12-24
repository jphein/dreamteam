"""For tests/probe-srv-wt-stale-bind.sh only: a process whose LEADER holds a permitted capability (started with it as an
ambient capability) while one worker thread drops every capability, unshares its fs context and works in a dir
(#648 r1 point 5). Its cwd as the leader is refused to an unprivileged reader; the worker's is not.

    python3 -I probe_thread_holder.py <dir to work in> <ready file>

The ready file gets "ready <unshare rc> <capset rc> <thread id>" once the worker is in place (the probe needs both 0:
an unshare that failed would leave the worker sharing the leader's cwd, #648 r2); the process ends after 120 s."""
import ctypes
import os
import sys
import threading
import time

libc = ctypes.CDLL(None, use_errno=True)
libc.prctl(4, 1, 0, 0, 0)   # PR_SET_DUMPABLE 1: the exec with a raised capability cleared it


class Header(ctypes.Structure):
    _fields_ = [("version", ctypes.c_uint32), ("pid", ctypes.c_int)]


class Data(ctypes.Structure):
    _fields_ = [("effective", ctypes.c_uint32), ("permitted", ctypes.c_uint32), ("inheritable", ctypes.c_uint32)]


def worker():
    urc = libc.unshare(0x200)   # CLONE_FS: this thread's cwd is its own
    os.chdir(sys.argv[1])
    rc = libc.capset(ctypes.byref(Header(0x20080522, 0)), (Data * 2)())   # this thread only: every set empty
    with open(sys.argv[2], "w") as fh:
        fh.write(f"ready {urc} {rc} {threading.get_native_id()}\n")
    time.sleep(120)


threading.Thread(target=worker, daemon=True).start()
time.sleep(120)
