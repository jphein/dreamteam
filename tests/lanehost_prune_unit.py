#!/usr/bin/env python3
# Unit checks of scripts/host/lanehost-prune (the root orchestrator) that the end-to-end suite cannot reach as a user:
# what it does when it IS root (getuid patched to 0), and the /proc scan's rules on a fake /proc.
# Run by tests/test-lanehost-prune-orchestrator.sh: python3 -I tests/lanehost_prune_unit.py <orchestrator> <tmpdir>
import importlib.machinery
import importlib.util
import os
import sys
import unittest

ORCH, TMP = sys.argv[1], sys.argv[2]
del sys.argv[1:]
loader = importlib.machinery.SourceFileLoader("lanehost_prune", ORCH)
spec = importlib.util.spec_from_loader("lanehost_prune", loader)
lp = importlib.util.module_from_spec(spec)
loader.exec_module(lp)
ME = os.getuid()
USER = __import__("pwd").getpwuid(ME).pw_name


class AsRoot:
    def __enter__(self):
        self.g = os.getuid
        lp.os.getuid = lambda: 0
        return self

    def __exit__(self, *a):
        lp.os.getuid = self.g


def fakeproc(name, entries):
    """entries: pid -> dict(state, name, cwd (target, or None = unreadable plain file), kthread, fds {n: target})"""
    root = os.path.join(TMP, name)
    os.makedirs(root, exist_ok=True)
    for pid, e in entries.items():
        d = os.path.join(root, str(pid))
        os.makedirs(os.path.join(d, "fd"), exist_ok=True)
        with open(os.path.join(d, "status"), "w") as f:
            f.write("Name:\t%s\nState:\t%s\nPPid:\t1\nUid:\t%d %d %d %d\n" % (e.get("name", "x"), e.get("state", "S (sleeping)"), ME, ME, ME, ME))
            if e.get("kthread"):
                f.write("Kthread:\t1\n")
        if "cwd" in e:
            if e["cwd"] is None:
                open(os.path.join(d, "cwd"), "w").close()
            else:
                os.symlink(e["cwd"], os.path.join(d, "cwd"))
        for n, t in e.get("fds", {}).items():
            if t is None:
                open(os.path.join(d, "fd", str(n)), "w").close()
            else:
                os.symlink(t, os.path.join(d, "fd", str(n)))
        if e.get("noread"):
            os.chmod(d, 0o600)
    return root


def ctx_for(proc):
    os.environ["PRUNE_PROC"] = proc
    c = lp.Ctx(USER, False)
    del os.environ["PRUNE_PROC"]
    return c


class RootMode(unittest.TestCase):
    def test_child_env_is_built_not_inherited(self):
        os.environ["DBUS_SESSION_BUS_ADDRESS"] = "unix:path=/x"
        os.environ["XDG_RUNTIME_DIR"] = "/x"
        os.environ["LCP_LEAK"] = "1"
        with AsRoot():
            c = lp.Ctx(USER, True)
            e = c.child_env()
        self.assertEqual(sorted(e), sorted(["HOME", "USER", "LOGNAME", "LC_ALL", "LANG", "PATH", "PRUNE_WT", "PRUNE_PYTEST", "SHELL"]))
        self.assertEqual(e["USER"], USER)
        self.assertNotIn("LCP_LEAK", e)

    def test_root_ignores_every_seam(self):
        os.environ["PRUNE_WT"] = "/elsewhere"
        os.environ["LANEHOST_PRUNE_REPO"] = "/elsewhere"
        os.environ["LANEHOST_PRUNE_ASSUME_ROOT"] = "1"
        os.environ["PRUNE_PROC"] = "/elsewhere"
        try:
            with AsRoot():
                c = lp.Ctx(USER, True)
            home = __import__("pwd").getpwuid(ME).pw_dir
            self.assertEqual(c.wt, os.path.join(home, "srv/wt"))
            self.assertEqual(c.repo, os.path.join(home, "Projects/dreamteam"))
            self.assertEqual(c.proc, "/proc")
            self.assertEqual(c.setpriv, "/usr/bin/setpriv")
            self.assertFalse(c.assume_root)
        finally:
            for k in ("PRUNE_WT", "LANEHOST_PRUNE_REPO", "LANEHOST_PRUNE_ASSUME_ROOT", "PRUNE_PROC"):
                del os.environ[k]

    def test_as_root_every_step_goes_through_setpriv_with_nothing_kept(self):
        with AsRoot():
            c = lp.Ctx(USER, True)
            argv = c.as_user(["/usr/bin/bash", "x"])
        pw = __import__("pwd").getpwuid(ME)
        self.assertEqual(argv, ["/usr/bin/setpriv", "--reuid=%d" % pw.pw_uid, "--regid=%d" % pw.pw_gid, "--init-groups",
                                "--inh-caps=-all", "--ambient-caps=-all", "--bounding-set=-all", "--", "/usr/bin/bash", "x"])

    def test_never_for_root(self):
        with self.assertRaises(SystemExit) as cm:
            lp.Ctx("root", True)
        self.assertEqual(cm.exception.code, 22)

    def test_accepted_needs_root_owned_flag_with_this_sha(self):
        f = os.path.join(TMP, "flag")
        with open(f, "w") as fh:
            fh.write("sha256=%s\n" % lp.self_sha())
        # mode 0644, so only the owner check can refuse it (perturb 12-25: at the umask's 0664 the group-write rule
        # refused it first, and a mutant dropping the root-owner rule stayed green)
        os.chmod(f, 0o644)
        self.assertFalse(lp.accepted(f))  # this user's, not root's: never a flag
        # the control: the same file, seen as root's, is a flag (so the refusal above is the owner rule's)
        real = lp.os.fstat
        lp.os.fstat = lambda fd: os.stat_result((lambda s: (s[0], s[1], s[2], s[3], 0) + tuple(s[5:10]))(real(fd)))
        try:
            self.assertTrue(lp.accepted(f))
        finally:
            lp.os.fstat = real
        self.assertFalse(lp.accepted(os.path.join(TMP, "no-flag")))
        os.symlink(f, f + ".lnk")
        self.assertFalse(lp.accepted(f + ".lnk"))


class TheScan(unittest.TestCase):
    def test_another_users_unreadable_process_is_blind_never_skipped(self):
        # perturb 12-25: a mutant skipping every process not of this uid stayed green, since a fake /proc is all ours.
        # A pid entry that is the real init's /proc dir: root's, its status readable, its cwd not (EACCES for a user).
        if ME == 0 or not os.path.exists("/proc/1/status"):
            self.skipTest("needs a non-root user and a real /proc/1")
        try:
            os.readlink("/proc/1/cwd")
            self.skipTest("/proc/1/cwd is readable here: no unreadable process to point at")
        except PermissionError:
            pass
        p = fakeproc("p-other", {10: {"cwd": "/w/a"}})
        os.symlink("/proc/1", os.path.join(p, "1"))
        sc = lp.scan(ctx_for(p))
        self.assertTrue(any("pid 1 " in b for b in sc.blind), sc.blind)
        self.assertTrue(lp.holds(sc, "/w/a"))  # the control: our own process is still read

    def test_readable_targets_and_holds(self):
        p = fakeproc("p1", {10: {"cwd": "/w/a/sub", "fds": {3: "/w/b/f", 4: "pipe:[1]"}}})
        sc = lp.scan(ctx_for(p))
        self.assertEqual(sc.blind, [])
        self.assertTrue(lp.holds(sc, "/w/a"))
        self.assertTrue(lp.holds(sc, "/w/b"))
        self.assertFalse(lp.holds(sc, "/w/c"))
        self.assertFalse(lp.holds(sc, "/w/a/s"))  # a prefix of a name is not the dir
        self.assertEqual(lp.under(sc, ["/w/a"]), ["/w/a/sub"])

    def test_unreadable_cwd_is_blind(self):
        p = fakeproc("p2", {10: {"cwd": "/", "name": "ok"}, 11: {"cwd": None, "name": "ssh-agent"}})
        sc = lp.scan(ctx_for(p))
        self.assertEqual(len(sc.blind), 1)
        self.assertIn("ssh-agent pid 11", sc.blind[0])

    def test_unreadable_fd_is_blind(self):
        p = fakeproc("p3", {10: {"cwd": "/", "fds": {5: None}}})
        self.assertEqual(len(lp.scan(ctx_for(p)).blind), 1)

    def test_zombie_is_not_blind(self):
        p = fakeproc("p4", {10: {"cwd": "/"}, 11: {"state": "Z (zombie)", "cwd": None}})
        self.assertEqual(lp.scan(ctx_for(p)).blind, [])

    def test_gone_is_not_blind(self):
        p = fakeproc("p5", {10: {"cwd": "/"}})
        os.makedirs(os.path.join(p, "12"))  # listed, but its status vanished (exited between the listing and the read)
        self.assertEqual(lp.scan(ctx_for(p)).blind, [])

    def test_kthread_exe_missing_is_not_blind(self):
        p = fakeproc("p6", {2: {"cwd": "/", "kthread": True}})
        self.assertEqual(lp.scan(ctx_for(p)).blind, [])

    def test_a_status_that_cannot_be_read_is_blind(self):
        p = fakeproc("p7", {10: {"cwd": "/"}, 13: {"cwd": "/", "noread": True}})
        sc = lp.scan(ctx_for(p))
        os.chmod(os.path.join(p, "13"), 0o700)
        self.assertEqual(len(sc.blind), 1)

    def test_nothing_seen_is_blind(self):
        p = fakeproc("p8", {})
        sc = lp.scan(ctx_for(p))
        self.assertIn("saw no process", sc.blind[0])

    def test_real_proc_must_see_itself(self):
        c = ctx_for("/proc")
        c.scan_under = os.getpid()
        sc = lp.scan(c)
        self.assertTrue(sc.saw_self)
        self.assertEqual(sc.blind, [])


class TheLock(unittest.TestCase):
    def test_symlink_component_or_fifo_is_refused(self):
        d = os.path.join(TMP, "lk")
        os.makedirs(os.path.join(d, "real/.cache/dreamteam"), exist_ok=True)
        os.symlink(os.path.join(d, "real"), os.path.join(d, "home"))
        c = lp.Ctx(USER, True)
        c.lock = os.path.join(d, "home/.cache/dreamteam/lanehost-clones.lock")
        open(os.path.join(d, "real/.cache/dreamteam/lanehost-clones.lock"), "w").close()
        with self.assertRaises(OSError):
            lp.open_lock(c)  # a symlinked component is never followed
        c.lock = os.path.join(d, "real/.cache/dreamteam/fifo")
        os.mkfifo(c.lock)
        with self.assertRaises(OSError):
            lp.open_lock(c)  # a fifo: refused, and the open never blocks
        c.lock = os.path.join(d, "real/.cache/dreamteam/lanehost-clones.lock")
        os.close(lp.open_lock(c))  # the positive control: a plain file of this user opens


if __name__ == "__main__":
    import contextlib
    import io
    import traceback
    failed = 0
    for case in unittest.defaultTestLoader.loadTestsFromModule(sys.modules[__name__]):
        for t in case:
            r = unittest.TestResult()
            with contextlib.redirect_stderr(io.StringIO()):
                t.run(r)
            name = t.id().rsplit(".", 1)[-1]
            if r.wasSuccessful():
                print("PASS: " + name)
            else:
                failed += 1
                print("FAIL: " + name)
                for _, tb in r.failures + r.errors:
                    print("  " + tb.strip().replace("\n", "\n  "))
    sys.exit(1 if failed else 0)
