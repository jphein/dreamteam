#!/usr/bin/env python3
"""claude-mem.py — measure what each Claude Code process on this host holds, by kind, so the memory budget
(config.json .memory: perAgentMB, hostReserveMB, balloonReserveMB) is derived from numbers, not remembered ones.

    claude-mem.py [--json] [--list]

A process counts when its executable is the Claude Code binary (a path holding /claude/versions/, or one ending
in /claude) and it is not a helper: the binary also runs ugrep/rg as itself (argv[0] says so), and the browser
bridge runs it with --chrome-native-host. What is left is one of two kinds:
  teammate  a sub-agent a lead or lane spawned (argv holds --agent-id): what mem-gate admits, at perAgentMB each
  session   everything else: a lead or a lane, started fresh or resumed (mem-gate never admits these)
Size = VmRSS + VmSwap from /proc/<pid>/status, in MiB: on a host that swaps, RSS alone hides what a process
holds (measured 2026-12-19: one session at 259 MiB RSS held 560 MiB more in swap).

Text output: one line per kind, `<kind> n=<N> total=<MiB> mean=<MiB> p50=<MiB> max=<MiB>` (a kind with no
process prints n=0 and dashes); --list adds one line per process before them: pid, kind, rss, swap, size, age in
hours. --json prints {"kinds": {kind: {n,total,mean,p50,max}}, "procs": [...]} instead.
p50 is the lower median. Mean is the integer mean. A process that exits between the listing and the read is skipped.
Seam: DREAMTEAM_PROC_ROOT (default /proc) for tests.
Exit 0 measured (zero processes is a measurement) · 1 the process table cannot be listed · 22 bad arguments.
"""
import json
import os
import sys

KINDS = ("session", "teammate")
HELPERS = ("ugrep", "rg")


def usage(msg):
    sys.stderr.write("claude-mem.py: %s\nusage: claude-mem.py [--json] [--list]\n" % msg)
    sys.exit(22)


def is_claude_exe(path):
    return "/claude/versions/" in path or path.endswith("/claude")


def status_mib(text, key):
    for line in text.splitlines():
        if line.startswith(key + ":"):
            parts = line.split()
            if len(parts) >= 2 and parts[1].isdigit():
                return int(parts[1]) // 1024
    return 0


def boot_age_hours(root, pid):
    """Age from /proc/<pid>/stat starttime and /proc/uptime; None when either is unreadable."""
    try:
        with open(os.path.join(root, "uptime")) as f:
            uptime = float(f.read().split()[0])
        with open(os.path.join(root, pid, "stat")) as f:
            stat = f.read()
        fields = stat[stat.rindex(")") + 2:].split()
        start_ticks = int(fields[19])
        hz = os.sysconf("SC_CLK_TCK")
        return max(0, int((uptime - start_ticks / hz) // 3600))
    except (OSError, ValueError, IndexError):
        return None


def read_proc(root, pid):
    base = os.path.join(root, pid)
    try:
        exe = os.readlink(os.path.join(base, "exe"))
        with open(os.path.join(base, "cmdline"), "rb") as f:
            argv = [a.decode("utf-8", "replace") for a in f.read().split(b"\0") if a]
        with open(os.path.join(base, "status")) as f:
            status = f.read()
    except OSError:
        return None
    if not is_claude_exe(exe) or not argv:
        return None
    if os.path.basename(argv[0]) in HELPERS or "--chrome-native-host" in argv:
        return None
    kind = "teammate" if "--agent-id" in argv else "session"
    rss = status_mib(status, "VmRSS")
    swap = status_mib(status, "VmSwap")
    return {"pid": int(pid), "kind": kind, "rss": rss, "swap": swap, "size": rss + swap,
            "age_h": boot_age_hours(root, pid)}


def summarize(procs):
    out = {}
    for kind in KINDS:
        sizes = sorted(p["size"] for p in procs if p["kind"] == kind)
        if not sizes:
            out[kind] = {"n": 0, "total": 0, "mean": None, "p50": None, "max": None}
            continue
        total = sum(sizes)
        out[kind] = {"n": len(sizes), "total": total, "mean": total // len(sizes),
                     "p50": sizes[(len(sizes) - 1) // 2], "max": sizes[-1]}
    return out


def main(args):
    as_json = as_list = False
    for a in args:
        if a == "--json":
            as_json = True
        elif a == "--list":
            as_list = True
        else:
            usage("unknown argument '%s'" % a)
    root = os.environ.get("DREAMTEAM_PROC_ROOT", "/proc")
    try:
        pids = [e for e in os.listdir(root) if e.isdigit()]
    except OSError as e:
        sys.stderr.write("claude-mem.py: cannot list the process table %s (%s)\n" % (root, e.strerror))
        return 1
    procs = [p for p in (read_proc(root, pid) for pid in pids) if p]
    procs.sort(key=lambda p: (-p["size"], p["pid"]))
    kinds = summarize(procs)
    if as_json:
        print(json.dumps({"kinds": kinds, "procs": procs}, sort_keys=True))
        return 0
    if as_list:
        for p in procs:
            age = "-" if p["age_h"] is None else str(p["age_h"])
            print("%d\t%s\t%d\t%d\t%d\t%s" % (p["pid"], p["kind"], p["rss"], p["swap"], p["size"], age))
    for kind in KINDS:
        k = kinds[kind]
        if k["n"] == 0:
            print("%s n=0 total=0 mean=- p50=- max=-" % kind)
        else:
            print("%s n=%d total=%d mean=%d p50=%d max=%d" % (kind, k["n"], k["total"], k["mean"], k["p50"], k["max"]))
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
