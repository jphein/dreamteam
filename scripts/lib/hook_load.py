#!/usr/bin/env python3
"""CHECK hook-load's reader (scripts/hook-load-check.sh is the one caller; see its header for the rule).

hook_load.py <hooks.json> <sessions dir> <projects dir> <scan MB> [<margin s>]
Prints ONE line, "<ok|warn|fail>\t<fact>", and exits 0; any other exit is a failure of the reader itself, which the
caller publishes as fail. UNKNOWN IS NEVER OK (xreview #475 r1): a record that cannot be read or lacks a field the
judgement needs, a process that cannot be inspected, or a transcript that cannot be read makes the line warn, named.
Only CONFIRMED facts drop a record: the pid is gone, its comm is not Claude's, its start differs from the record's
(a reused pid), or the record says it is not interactive.
"""
import errno, json, os, re, stat, sys, time
from datetime import datetime

# MARGIN (argv 5, default 1 s): a process start is btime + ticks, about +-1 s; a start within it of the change is stale
SKEW = 60.0       # a reload stamped later than now + SKEW is not evidence (a clock that runs ahead proves nothing)
RELOAD = "<local-command-stdout>Reloaded: "
PROC = os.environ.get("DREAMTEAM_HOOK_LOAD_PROC", "/proc")   # a seam for tests


def when(t):
    return time.strftime("%m-%d %H:%M", time.localtime(t))


def ts_epoch(s):
    """The epoch of an ISO stamp that carries its offset ("Z" or +hh:mm); None for anything else. A stamp with no
    offset would be read as this host's local time, which says nothing about when it was written (xreview #475 r4)."""
    try:
        d = datetime.fromisoformat(s.replace("Z", "+00:00"))
    except (AttributeError, TypeError, ValueError):
        return None
    if d.utcoffset() is None:
        return None
    return d.timestamp()


BARRIER = object()               # the last reload candidate could not be parsed


def last_reload(path, scan_bytes, now):
    """(epoch or None, None) on a complete read; (None, why) when the transcript could not be read whole or its last
    reload's stamp cannot be trusted."""
    try:
        st = os.lstat(path)
    except FileNotFoundError:
        return None, "no transcript"
    except OSError:
        return None, "transcript unreadable"
    if not stat.S_ISREG(st.st_mode):
        return None, "transcript not a plain file"
    try:
        with open(path, "rb") as f:
            size = os.fstat(f.fileno()).st_size
            start = max(0, size - scan_bytes)
            f.seek(start)
            data = f.read(size - start)
    except OSError:
        return None, "transcript unreadable"
    if len(data) != size - start:
        return None, "transcript read short"
    lines = data.split(b"\n")
    if start > 0:
        lines = lines[1:]          # the first line was cut by the window
    last = None                    # the LAST reload event in transcript order (xreview #475 r2), never the greatest stamp
    for raw in lines:              # every record is parsed, then judged by its DECODED content: a raw-byte test would
        if not raw.strip():        # miss a reload written with JSON escapes, or one cut before its marker (r4)
            continue
        try:
            o = json.loads(raw)
        except ValueError:         # a record that cannot be parsed may be a reload: an unknown barrier (r3, r4);
            last = BARRIER         # a later readable reload supersedes it; an earlier one is never used in its place
            continue
        if not (isinstance(o, dict) and o.get("type") == "system" and o.get("subtype") == "local_command"):
            continue
        c = o.get("content")
        if not (isinstance(c, str) and c.startswith(RELOAD)):
            continue
        last = o
    if last is None:
        return None, None
    if last is BARRIER:
        return None, "last reload record unreadable"
    t = ts_epoch(last.get("timestamp"))
    if t is None or t > now + SKEW:  # an untrusted last stamp is said; an earlier reload is never used in its place
        return None, "last reload stamp unreadable or in the future"
    return t, None


def pid_gone(pid):
    """True only when signal 0 says there is no such process. EPERM, or any answer that it exists, is not gone."""
    try:
        os.kill(pid, 0)
    except ProcessLookupError:
        return True
    except OSError:
        return False
    return False


def main():
    hooks, sessdir, projdir, scan_mb = sys.argv[1:5]
    margin = float(sys.argv[5]) if len(sys.argv) > 5 else 1.0
    scan_bytes = int(scan_mb) * 1048576
    now = time.time()
    try:
        hst = os.lstat(hooks)
    except OSError:
        print("fail\thooks.json is missing, a symlink or unreadable (%s)" % hooks); return
    if not stat.S_ISREG(hst.st_mode) or not os.access(hooks, os.R_OK):
        print("fail\thooks.json is missing, a symlink or unreadable (%s)" % hooks); return
    changed = hst.st_ctime
    try:
        names = sorted(os.listdir(sessdir))
    except OSError:
        print("fail\tthe sessions dir is missing or unreadable (%s)" % sessdir); return
    try:
        with open(PROC + "/stat") as f:
            btime = int(next(l.split()[1] for l in f if l.startswith("btime ")))
        tck = os.sysconf("SC_CLK_TCK")
    except (OSError, StopIteration, ValueError):
        print("fail\tcould not read the boot time or clock tick"); return

    total, stale, unknown = 0, [], []
    for name in names:
        if not name.endswith(".json"):
            continue
        try:
            with open(os.path.join(sessdir, name), "rb") as f:
                rec = json.loads(f.read())
            if not isinstance(rec, dict):
                raise ValueError
        except (OSError, ValueError):
            unknown.append("record %s unreadable" % name); continue
        pid = rec.get("pid")
        if not isinstance(pid, int) or isinstance(pid, bool) or pid <= 0:
            unknown.append("record %s has no pid" % name); continue
        try:
            with open("%s/%d/comm" % (PROC, pid)) as f:
                comm = f.read().strip()
            with open("%s/%d/stat" % (PROC, pid), "rb") as f:
                pst = f.read()
        except FileNotFoundError:
            if pid_gone(pid):
                continue                                # gone: /proc and signal 0 agree
            unknown.append("pid %d alive but hidden from /proc" % pid); continue
        except OSError:
            unknown.append("pid %d not readable" % pid); continue
        if not (comm == "claude" or re.fullmatch(r"\d+\.\d+\.\d+", comm)):
            continue                                    # not a Claude process: confirmed
        try:
            tick = int(pst[pst.rindex(b")") + 2:].split()[19])
        except (ValueError, IndexError):
            unknown.append("pid %d stat unreadable" % pid); continue
        ps = rec.get("procStart")
        if not (isinstance(ps, str) and ps.isdigit()) and not (isinstance(ps, int) and not isinstance(ps, bool)):
            unknown.append("record %s has no procStart" % name); continue
        if int(ps) != tick:
            continue                                    # the pid was reused: confirmed not that session
        kind = rec.get("kind")
        if not isinstance(kind, str) or not kind:
            unknown.append("record %s has no kind" % name); continue
        if kind != "interactive":
            continue
        total += 1
        who = (rec.get("tmux") or "").split(":")[0] if isinstance(rec.get("tmux"), str) else ""
        who = who or (rec.get("name") if isinstance(rec.get("name"), str) else "") or "pid %d" % pid
        started = btime + tick / tck
        if started > changed + margin:
            continue                                    # started after the change: fresh
        sid, cwd = rec.get("sessionId"), rec.get("cwd")
        if not (isinstance(sid, str) and re.fullmatch(r"[0-9A-Za-z-]+", sid) and isinstance(cwd, str) and cwd):
            stale.append("%s (%s, no session id or cwd)" % (who, when(started))); continue
        path = os.path.join(projdir, re.sub(r"[^A-Za-z0-9]", "-", cwd), sid + ".jsonl")
        r, why = last_reload(path, scan_bytes, now)
        if why:
            stale.append("%s (%s, %s)" % (who, when(started), why)); continue
        if r is not None and r > changed:
            continue                                    # reloaded after the change
        stale.append("%s (%s)" % (who, when(r if r is not None and r > started else started)))

    if not stale and not unknown:
        print("ok\t%d live sessions, all loaded after hooks.json changed (%s)" % (total, when(changed))); return
    parts = []
    if stale:
        parts.append("%d of %d live sessions loaded before hooks.json changed (%s): %s; type /reload-plugins in each "
                     "(a reload older than the last %s MB of a transcript is not seen)"
                     % (len(stale), total, when(changed), ", ".join(stale), scan_mb))
    if unknown:
        parts.append("%d session record(s) could not be judged: %s" % (len(unknown), ", ".join(unknown)))
    print("warn\t" + "; ".join(parts))


if __name__ == "__main__":
    main()
