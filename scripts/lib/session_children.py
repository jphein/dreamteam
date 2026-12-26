"""How many processes on this host are sub-agents of ONE Claude Code session.

    python3 -I scripts/lib/session_children.py <session id>

Prints one decimal: the processes whose argument list holds `--parent-session-id` followed by exactly that session
id, as two separate arguments (the form Claude Code starts a teammate with; measured 2026-12-19 on 2.1.345/2.1.346:
`… --agent-id <name>@<team> --agent-name <name> --team-name <team> --parent-session-id <uuid> …`). The id is
matched whole: a prefix, the id under another flag, or `--parent-session-id=<id>` in one argument does not count.

Used by scripts/mem-gate.sh for the per-session sub-agent cap (`memory.maxPerSession`). Read-only.

Exit: 0 counted · 1 the process table, or one process's cmdline, could not be read (no number is printed: an unread
table is never zero) · 2 the session id is not a plain token. A process that ended between the listing and the read
(ENOENT, ESRCH) is skipped; any other error on one cmdline (EACCES, EIO, …) is exit 1: it is no proof the process is gone
(xreview r1 #529 F1).

The whole argument list is read (xreview r2 #529 #2: a 1 MiB read counted a longer list as complete). Linux caps
argv + envp at a few MiB, so MAX_CMDLINE (16 MiB) never binds on a real process table; one byte past it is exit 1
naming the pid, never a silent zero.

Known limit (r1 F5): any process whose argument list holds the two arguments is counted, Claude Code or not. That is an
over-count, so it blocks (fails closed), never admits.
Seam: DREAMTEAM_PROC_ROOT (default /proc), for tests.
"""
import os
import re
import sys

TOKEN = re.compile(r"^[A-Za-z0-9._:-]{1,128}$")
FLAG = b"--parent-session-id"
MAX_CMDLINE = 16 << 20


def main(argv):
    if len(argv) != 2 or not TOKEN.match(argv[1]):
        print("session_children: one plain session id is needed", file=sys.stderr)
        return 2
    want = argv[1].encode()
    root = os.environ.get("DREAMTEAM_PROC_ROOT", "/proc")
    try:
        names = os.listdir(root)
    except OSError as e:
        print(f"session_children: cannot list {root}: {e.strerror}", file=sys.stderr)
        return 1
    pids = [n for n in names if n.isdigit()]
    if not pids:
        print(f"session_children: no process in {root}", file=sys.stderr)
        return 1
    n = 0
    for pid in pids:
        try:
            with open(os.path.join(root, pid, "cmdline"), "rb") as f:
                raw = f.read(MAX_CMDLINE + 1)
        except (FileNotFoundError, ProcessLookupError):
            continue  # the process ended between the listing and the read
        except OSError as e:
            print(f"session_children: cannot read {pid}/cmdline: {e.strerror}", file=sys.stderr)
            return 1
        if len(raw) > MAX_CMDLINE:
            print(f"session_children: {pid}/cmdline is longer than {MAX_CMDLINE} bytes: not counted whole", file=sys.stderr)
            return 1
        args = raw.split(b"\0")
        for i, a in enumerate(args[:-1]):
            if a == FLAG and args[i + 1] == want:
                n += 1
                break
    print(n)
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv))
