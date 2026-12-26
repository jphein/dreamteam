#!/usr/bin/env python3
"""dreamteam - scripts/lib/die-with-parent.py: run CMD so that it, and everything it starts, dies with this wrapper's parent.

    die-with-parent.py [--grace SECONDS] -- CMD [ARG...]

Why (Sen 2026-12-17, fix/watch-orphans): a killed or disowned watch-once.sh left sen-watch's children alive under
systemd --user (the check-fail follower, the plan-chat watch); one was 42 h old and still held the follower lock, so
every later watch exited at once. A bash EXIT trap does not run on SIGKILL, and a pipeline's members are not its
shell's to kill, so the parent's own cleanup can never be the only line.

How: the wrapper is a small supervisor.
  * PR_SET_PDEATHSIG(SIGTERM) on the wrapper: the kernel sends it TERM the moment its parent dies, by ANY signal,
    SIGKILL included. Then the parent is compared with the one expected (DIE_WITH_PARENT_PPID, default the parent at
    start): a parent that died before the prctl took effect is caught there, and CMD is never run (exit 125).
  * PR_SET_CHILD_SUBREAPER on the wrapper: a descendant orphaned inside the subtree is re-parented to the wrapper, not
    to systemd, so the wrapper can see and reap every descendant, even one that made its own session.
  * CMD runs in a new session (its own process group) and gets PDEATHSIG(SIGTERM) too, so it is told even if the
    wrapper itself is SIGKILLed.
  * The sweep: when CMD exits, or the wrapper gets TERM, INT or HUP (its parent's death included), CMD's process group
    and every descendant get TERM, then KILL after --grace seconds (default 1). The wrapper exits once it has no child
    left at all, which (as subreaper) means no descendant is left. Exit: CMD's status (128+n for a signal), 128+n when
    the wrapper was signalled, 125 parent already gone, 127 CMD cannot run, 22 bad arguments.
  * The wrapper holds nothing of its parent's: after the fork its stdin and stdout are /dev/null and every other
    descriptor above 2 is closed (a lock or pipe end the parent passed belongs to CMD alone).
  * CMD starts with SIGPIPE and SIGXFSZ at their defaults (Python ignores both; an ignored disposition survives exec).

Choice over a bash parent-pid polling loop: the kernel signal arrives at the death itself (no tick, no fork per tick,
no pid-reuse "still alive"), it covers SIGKILL of the parent, and the own session plus the subreaper reach a pipeline's
members and grandchildren, which a loop watching one pid does not.
Known limits: PDEATHSIG fires on the death of the parent THREAD that forked the wrapper (every parent here is a
single-threaded bash); it is cleared by a setuid or file-capability exec (nothing here is one); SIGKILL of the wrapper
itself leaves only CMD's own PDEATHSIG (CMD's descendants then depend on CMD's TERM handling).
"""
import ctypes
import os
import signal
import sys
import time

PR_SET_PDEATHSIG = 1
PR_SET_CHILD_SUBREAPER = 36
SIGS = (signal.SIGTERM, signal.SIGINT, signal.SIGHUP)
_libc = ctypes.CDLL(None, use_errno=True)


class Stop(Exception):
    pass


def prctl(opt, arg):
    if _libc.prctl(ctypes.c_int(opt), ctypes.c_ulong(arg), ctypes.c_ulong(0), ctypes.c_ulong(0), ctypes.c_ulong(0)) != 0:
        e = ctypes.get_errno()
        raise OSError(e, os.strerror(e))


def say(msg):
    try:
        os.write(2, ("die-with-parent: %s\n" % msg).encode("utf-8", "replace"))
    except OSError:
        pass


def descendants(root):
    out, todo = [], [root]
    while todo:
        p = todo.pop()
        try:
            tids = os.listdir("/proc/%d/task" % p)
        except OSError:
            continue
        for t in tids:
            try:
                with open("/proc/%d/task/%s/children" % (p, t)) as f:
                    kids = [int(x) for x in f.read().split()]
            except (OSError, ValueError):
                continue
            out.extend(kids)
            todo.extend(kids)
    return out


def reap():
    """reap every child that has ended; False once the wrapper has no child left at all"""
    while True:
        try:
            p, _ = os.waitpid(-1, os.WNOHANG)
        except ChildProcessError:
            return False
        if p == 0:
            return True


def sweep(pgid, grace):
    me = os.getpid()
    sig, t0, last = signal.SIGTERM, time.monotonic(), -1.0
    while reap():
        now = time.monotonic() - t0
        if sig == signal.SIGTERM and now >= grace:
            sig, last = signal.SIGKILL, -1.0
        if now - last >= 0.2:       # (re)send: a dying process may have started another
            last = now
            try:
                os.killpg(pgid, sig)
            except OSError:
                pass
            for p in descendants(me):
                try:
                    os.kill(p, sig)
                except OSError:
                    pass
        if now > grace + 3:
            say("descendants still present %.1f s after KILL; leaving them" % (now - grace))
            return
        time.sleep(0.02)


def main(argv):
    grace = 1.0
    if argv[:1] == ["--grace"] and len(argv) >= 2:
        try:
            grace = max(0.0, min(float(argv[1]), 30.0))
        except ValueError:
            say("--grace takes seconds"); return 22
        argv = argv[2:]
    if argv[:1] != ["--"] or len(argv) < 2:
        say("usage: die-with-parent.py [--grace SECONDS] -- CMD [ARG...]"); return 22
    cmd = argv[1:]
    want = os.environ.pop("DIE_WITH_PARENT_PPID", "")   # never inherited by CMD: a nested wrapper sees its own parent
    try:
        want = int(want) if want else os.getppid()
    except ValueError:
        say("DIE_WITH_PARENT_PPID is not a pid"); return 22
    prctl(PR_SET_PDEATHSIG, signal.SIGTERM)
    if want <= 1 or os.getppid() != want:
        say("the parent (pid %d) is already gone; %s not started" % (want, cmd[0])); return 125
    prctl(PR_SET_CHILD_SUBREAPER, 1)
    caught = []

    def on_sig(n, _f):
        caught.append(n)
        raise Stop()

    signal.pthread_sigmask(signal.SIG_BLOCK, SIGS)
    for s in SIGS:
        signal.signal(s, on_sig)
    me = os.getpid()
    pid = os.fork()
    if pid == 0:
        try:
            os.setsid()
            prctl(PR_SET_PDEATHSIG, signal.SIGTERM)
            if os.getppid() != me:
                os._exit(125)
            for s in SIGS + (signal.SIGPIPE, signal.SIGXFSZ):
                signal.signal(s, signal.SIG_DFL)
            signal.pthread_sigmask(signal.SIG_UNBLOCK, SIGS)
            os.execvp(cmd[0], cmd)
        except BaseException as e:   # noqa: BLE001 - the child must never return into the supervisor
            say("cannot run %s: %s" % (cmd[0], e))
        os._exit(127)
    # the supervisor keeps none of its parent's descriptors but stderr
    try:
        nul = os.open(os.devnull, os.O_RDWR)
        os.dup2(nul, 0); os.dup2(nul, 1)
        os.closerange(3, 1 << 16)
    except OSError:
        pass
    status = None
    try:
        signal.pthread_sigmask(signal.SIG_UNBLOCK, SIGS)
        while status is None:
            try:
                p, st = os.waitpid(-1, 0)   # adopted orphans are reaped here too
            except ChildProcessError:
                break
            if p == pid:
                status = st
    except Stop:
        pass
    signal.pthread_sigmask(signal.SIG_BLOCK, SIGS)   # the sweep itself is not interrupted
    sweep(pid, grace)
    if caught:
        return 128 + caught[0]
    if status is None:
        return 125
    code = os.waitstatus_to_exitcode(status)
    return 128 - code if code < 0 else code


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
