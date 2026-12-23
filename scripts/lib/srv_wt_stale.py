#!/usr/bin/env python3
"""dreamteam — the measurer behind CHECK srv-wt-stale (Flow row f68b1730, Sen 2026-12-22 13:3x).

    srv_wt_stale.py            (settings by environment, below; prints ONE line: "<ok|warn|fail>\t<fact>")

A gate clone or bundle extract under ~/srv/wt that is over a size floor, quiet for a while, has no process working
in it and holds no registered lane's working directory is a REVIEW CANDIDATE: its owner looks at it and removes it
only after checking it holds no uncommitted, unpushed or untracked work (none of that is checked here, and a listed
dir need not be a git clone at all). This lists such directories PER OWNER and never deletes, moves or writes
anything under the base. It only reads.

A directory directly under the base is LISTED when all of this holds:
  1. it is a real directory (not a symlink) and its name does not start with "." (a trash or quarantine dir);
  2. its size (`du -skx`, this filesystem only) is at least DREAMTEAM_SRVWT_MIN_MB (default 1024 MiB);
  3. it is quiet: nothing among the directory itself, its direct entries and its git state (.git, .git/HEAD,
     .git/index, .git/logs/HEAD, .git/refs/heads) changed in the last DREAMTEAM_SRVWT_QUIET_HOURS (default 72);
     a deeper change alone is not seen (a full walk of every tree would be the cost; the size pass already walks it
     through du, which reports no times);
  4. no process has its working directory or an open file at or below it (read from <proc>/*/cwd and fd; an entry
     that cannot be read is skipped, so a process of another user is not seen). A running heavy-run job is such a
     process: its cwd is in the tree;
  5. no registered lane's cwd is at or below it, and it is not inside a lane's cwd (`lane-registry.sh list`, its
     fifth column, made canonical with realpath like the base; a lane cwd of "/" holds every dir; a record that is
     not exactly six tab-separated fields is a fail, since a tab or a newline inside a cwd splits it).
Unknown is never ok: a base, process table or lane list that cannot be read is a fail, and so is a run in which a
candidate's size (du's exit status not 0, or no total) or its times could not be measured. Only a base that does not
exist (ENOENT) is ok. A failing reader's stderr is never published: the fact names the reader and its exit status,
and the stderr itself (its first 4 KiB) goes to DREAMTEAM_SRVWT_ERR (default ~/.local/state/dreamteam/
srv-wt-stale.err, mode 0600).

Owner: the repo named by `remote "origin"` url in .git/config (read as text, git is not run; the last path part,
".git" dropped, then "<owner>/<name>"), looked up in the owner map (`owner-map.sh list`: key TAB lane); else the
longest owner-map key that the directory name starts with, followed by "-", "_", "." or the end; else "unresolved".

The full list goes to DREAMTEAM_SRVWT_OUT (default ~/.local/state/dreamteam/srv-wt-stale.tsv): owner, MiB, name, why
(quiet hours), written to a temp file and renamed over the old one. The name is escaped reversibly (`\\\\` for a
backslash, `\\xNN` for a control character, tab and newline among them, and for a byte that is not UTF-8), so a name
can neither add a field or a row nor stop the write.

Settings (each also a test seam): DREAMTEAM_SRVWT_BASE (~/srv/wt), DREAMTEAM_SRVWT_MIN_MB, DREAMTEAM_SRVWT_QUIET_HOURS,
DREAMTEAM_SRVWT_LANES (a file holding `lane-registry.sh list` output; default: run it), DREAMTEAM_SRVWT_OWNERS (a file
holding `owner-map.sh list` output; default: run it), DREAMTEAM_SRVWT_PROC (/proc), DREAMTEAM_SRVWT_NOW (epoch
seconds), DREAMTEAM_SRVWT_OUT, DREAMTEAM_SRVWT_ERR, DREAMTEAM_SRVWT_LIST_SECS (1 to 600, default 60: how long a
reader may take)."""
import os
import re
import signal
import stat
import subprocess
import sys
import tempfile
import threading
import time

ROOT = os.path.dirname(os.path.dirname(os.path.dirname(os.path.abspath(__file__))))
GIT_STATE = (".git", ".git/HEAD", ".git/index", ".git/logs/HEAD", ".git/refs/heads")


def setting(name, default, lo, hi):
    raw = os.environ.get(name, "")
    if raw == "":
        return default
    if not re.fullmatch(r"[0-9]{1,9}", raw) or not lo <= int(raw) <= hi:
        raise ValueError(f"{name} must be a whole number from {lo} to {hi}")
    return int(raw)


WHY = {}   # env name -> why the last read_list of it failed, for the fail fact: built ONLY from fixed text, the
           # script's name, an integer exit status and libc's strerror text (xreview #602 r1: no stderr, no path)
ERR_CAP = 4096
OUT_CAP = 16 * 1024 * 1024   # a reader's stdout past this is a broken reader, never a list (xreview #602 r5)
# the forms lane-registry.sh itself holds a record to (its RX_NAME and RX_CWD; ".." is left to realpath here)
RX_LANE_NAME = re.compile(r"[A-Za-z0-9][A-Za-z0-9_.-]{0,62}")
RX_LANE_CWD = re.compile(r"/[A-Za-z0-9_./ +@-]*")


def keep_stderr(err_path, script, data):
    """The reader's stderr (run_reader already held only its first ERR_CAP bytes) to a private file (0600, a temp
    file renamed over the old one). True when it was written; the fact points at it only then."""
    try:
        os.makedirs(os.path.dirname(err_path), exist_ok=True)
        fd, tmp = tempfile.mkstemp(dir=os.path.dirname(err_path), prefix=".srv-wt-stale-err.")
        with os.fdopen(fd, "wb") as fh:
            fh.write(f"{time.strftime('%Y-%m-%dT%H:%M:%S%z')} {script} list stderr:\n".encode() + data)
        os.replace(tmp, err_path)
        return True
    except OSError:
        return False


def run_reader(cmd, secs):
    """(exit status, or None when it ran past `secs`; stdout; the first ERR_CAP bytes of stderr; whether stderr held
    anything but whitespace; why a stdout read broke (the error's class name, or the output over OUT_CAP), else None). stderr is drained as it comes and only that prefix is held, so a noisy reader cannot
    fill memory (xreview #602 r2); the reader runs in its own session and on a timeout its whole group is killed."""
    p = subprocess.Popen(cmd, stdin=subprocess.DEVNULL, stdout=subprocess.PIPE, stderr=subprocess.PIPE,
                         start_new_session=True)
    out, kept, seen, broke = [], bytearray(), [False], []

    def drain_out():
        try:
            size = 0
            for b in iter(lambda: p.stdout.read1(65536), b""):
                size += len(b)
                if size > OUT_CAP:   # stop holding and stop the reader now, not at the timeout
                    broke.append(f"over {OUT_CAP // (1024 * 1024)} MiB of output")
                    try:
                        os.killpg(p.pid, signal.SIGKILL)
                    except OSError:
                        pass
                    return
                out.append(b)
        except Exception as e:   # a read that fails leaves the output incomplete: never a list (xreview #602 r3)
            broke.append(type(e).__name__)

    def drain_err():
        try:
            for b in iter(lambda: p.stderr.read1(65536), b""):
                if b.strip():
                    seen[0] = True
                room = ERR_CAP - len(kept)
                if room > 0:
                    kept.extend(b[:room])
        except Exception as e:
            broke.append(type(e).__name__)

    threads = [threading.Thread(target=f, daemon=True) for f in (drain_out, drain_err)]
    for t in threads:
        t.start()
    deadline = time.monotonic() + secs
    try:
        rc = p.wait(timeout=secs)
    except subprocess.TimeoutExpired:
        rc = None
    for t in threads:   # a child left holding a pipe is a reader still running
        t.join(timeout=max(0.0, deadline - time.monotonic()))
    if rc is None or broke or any(t.is_alive() for t in threads):
        if not broke:
            rc = None
        try:
            os.killpg(p.pid, signal.SIGKILL)
        except OSError:
            pass
        p.wait()
        for t in threads:
            t.join(timeout=2)
    return rc, b"".join(out), bytes(kept), seen[0], (broke[0] if broke else None)


def lf_lines(text):
    """Records split on LF only, the lists' one delimiter (xreview #602 r7): str.splitlines() also breaks at \\r,
    \\x1c-\\x1e, \\x85 and \\u2028, cutting a control off a record before the form check could see it. The empty
    string after the final LF is dropped by the callers, which skip empty lines."""
    return text.split("\n")


def read_list(env, script, secs=60, err_path=None):
    """Lines of a seam file, else of `<script> list`. None when it cannot be read; WHY[env] then says why in
    allowlisted words (Flow 57001bd7: a fail with no reason on 12-22 19:59 could not be traced afterwards). The
    reader's stderr is kept in err_path, never in WHY, on a timeout as on an exit (xreview #602 r2)."""
    path = os.environ.get(env, "")
    WHY.pop(env, None)
    try:
        if path:   # newline="": no universal-newline translation, so a CR in a field stays in it
            with open(path, encoding="utf-8", errors="surrogateescape", newline="") as fh:
                return lf_lines(fh.read())
        rc, out, err, seen, broke = run_reader(["bash", os.path.join(ROOT, "scripts", script), "list"], secs)
        if rc == 0 and broke is None:
            return lf_lines(out.decode("utf-8", "surrogateescape"))
        if broke is not None:   # the class name only: fixed text, never the error's message
            why = f"{script} list: its output could not be read ({broke})"
        elif rc is None:
            why = f"{script} list took over {int(secs)} s"
        else:
            why = f"{script} list exit {int(rc)}"
        if not seen:
            why += ", no stderr"
        elif err_path and keep_stderr(err_path, script, err):
            why += f" (its stderr is in {err_path})"
        WHY[env] = why
    except OSError as e:
        WHY[env] = f"{env + ' file' if path else script}: {e.strerror or 'error ' + str(e.errno)}"
    return None


def under(path, top):
    """path is top or inside it; "/" holds every path (xreview #602 r4: "/" + "/" was never a prefix)."""
    return top == "/" or path == top or path.startswith(top + "/")


def field(name):
    """A dir name as one TSV field, reversibly: a backslash doubled; a control character (a tab and a newline among
    them) and a byte that is not UTF-8 as \\xNN. The list's consumer splits on newline and tab (xreview #602 r4)."""
    out = []
    for ch in name:   # os.listdir gives a non-UTF-8 byte as a surrogate (surrogateescape)
        o = ord(ch)
        if ch == "\\":
            out.append("\\\\")
        elif 0xDC80 <= o <= 0xDCFF:
            out.append(f"\\x{o - 0xDC00:02x}")
        elif o < 0x20 or o == 0x7F:
            out.append(f"\\x{o:02x}")
        else:
            out.append(ch)
    return "".join(out)


def users(proc, real):
    """pid of a process with its cwd or an open file at or below `real`, else None; None too when nothing is readable."""
    for pid in os.listdir(proc):
        if not pid.isdigit():
            continue
        try:
            if under(os.readlink(f"{proc}/{pid}/cwd"), real):
                return pid
        except OSError:
            pass
        try:
            fds = os.listdir(f"{proc}/{pid}/fd")
        except OSError:
            continue
        for fd in fds:
            try:
                if under(os.readlink(f"{proc}/{pid}/fd/{fd}"), real):
                    return pid
            except OSError:
                continue
    return None


def newest(path):
    """The newest mtime of the dir, its direct entries and its git state. Only absence is skipped (an entry removed
    since the listing; no .git, or .git a file); any other error raises, and the caller counts the dir unmeasured
    (xreview #602 r2: an unreadable time is unknown, never old)."""
    t = os.lstat(path).st_mtime
    names = os.listdir(path)   # unreadable is unknown (the caller counts it), never "no entries"
    for n in names:
        try:
            t = max(t, os.lstat(os.path.join(path, n)).st_mtime)
        except FileNotFoundError:
            continue
    for rel in GIT_STATE:
        try:
            t = max(t, os.lstat(os.path.join(path, rel)).st_mtime)
        except (FileNotFoundError, NotADirectoryError):
            continue
    return t


def origin_repo(path):
    """("name", "owner/name") of remote "origin"'s url in .git/config, else None. Read as text; git is not run."""
    cfg = os.path.join(path, ".git", "config")
    try:
        if os.path.islink(cfg) or not os.path.isfile(cfg):
            return None
        with open(cfg, encoding="utf-8", errors="replace") as fh:
            text = fh.read(65536)
    except OSError:
        return None
    m = re.search(r'^\[remote "origin"\][^\[]*?^\s*url\s*=\s*(\S+)', text, re.M | re.S)
    if not m:
        return None
    parts = [p for p in re.split(r"[/:]", m.group(1)) if p]
    if not parts:
        return None
    name = parts[-1][:-4] if parts[-1].endswith(".git") else parts[-1]
    return name, (f"{parts[-2]}/{name}" if len(parts) >= 2 else name)


def owner_of(path, name, owners):
    repo = origin_repo(path)
    if repo:
        for k in (repo[1], repo[0]):
            if k in owners:
                return owners[k]
    best = ""
    for k in owners:
        if len(k) > len(best) and (name == k or (name.startswith(k) and name[len(k)] in "-_.")):
            best = k
    return owners[best] if best else "unresolved"


def write_list(out_path, rows):
    """owner, MiB, name, why per row, largest first within an owner; a temp file renamed over the old list."""
    os.makedirs(os.path.dirname(out_path), exist_ok=True)
    fd, tmp = tempfile.mkstemp(dir=os.path.dirname(out_path), prefix=".srv-wt-stale.")
    with os.fdopen(fd, "w") as fh:
        for r in sorted(rows, key=lambda r: (r[0], -r[1])):
            fh.write("\t".join(str(x) for x in r) + "\n")
    os.replace(tmp, out_path)


def size_kb(path):
    """KiB by `du -skx`, else None: a non-zero exit (a partial total is not a size), no total, a timeout or no du.
    None is UNKNOWN, never small: the caller fails the run (xreview #602 r1)."""
    try:
        out = subprocess.run(["du", "-skx", "--", path], stdout=subprocess.PIPE, stderr=subprocess.DEVNULL,
                             timeout=3600)
    except (subprocess.TimeoutExpired, OSError):
        return None
    if out.returncode != 0:
        return None
    field = out.stdout.split(b"\t")[0].strip()
    return int(field) if field.isdigit() else None


def main():
    try:
        min_mb = setting("DREAMTEAM_SRVWT_MIN_MB", 1024, 0, 10**7)
        quiet_h = setting("DREAMTEAM_SRVWT_QUIET_HOURS", 72, 1, 24 * 365)
        now = setting("DREAMTEAM_SRVWT_NOW", int(time.time()), 0, 10**10)
        list_secs = setting("DREAMTEAM_SRVWT_LIST_SECS", 60, 1, 600)
    except ValueError as e:
        return "fail", f"bad setting: {e}"
    base = os.path.realpath(os.environ.get("DREAMTEAM_SRVWT_BASE") or os.path.expanduser("~/srv/wt"))
    proc = os.environ.get("DREAMTEAM_SRVWT_PROC") or "/proc"
    out_path = os.environ.get("DREAMTEAM_SRVWT_OUT") or os.path.expanduser("~/.local/state/dreamteam/srv-wt-stale.tsv")
    err_path = os.environ.get("DREAMTEAM_SRVWT_ERR") or os.path.expanduser("~/.local/state/dreamteam/srv-wt-stale.err")
    try:   # only absence is ok: a stat refused (EACCES, ELOOP, ENOTDIR …) is unknown (xreview #602 r1)
        st = os.stat(base)
    except FileNotFoundError:
        write_list(out_path, [])
        return "ok", f"no {base} on this host"
    except OSError as e:
        return "fail", f"could not stat {base}: {e.strerror}"
    if not stat.S_ISDIR(st.st_mode):
        return "fail", f"{base} is not a directory"
    try:
        names = sorted(os.listdir(base))
        os.listdir(proc)
    except OSError as e:
        return "fail", f"could not read {e.filename}: {e.strerror}"
    lanes = read_list("DREAMTEAM_SRVWT_LANES", "lane-registry.sh", list_secs, err_path)
    if lanes is None:
        return "fail", ("the lane registry could not be read (a lane's cwd would not be protected): "
                        + WHY.get("DREAMTEAM_SRVWT_LANES", "unknown reason"))
    # canonical like the base, so a symlink alias or a ".." spelling of a lane's cwd still protects it (xreview #602 r4)
    # `lane-registry.sh list` prints exactly six tab-separated fields per lane; any other count is a record split or
    # joined by a tab or a newline inside a field, whose cwd cannot be trusted: unknown, so a fail (xreview #602 r5).
    # A count alone misses a cwd holding tabs AND a newline (two six-field halves), so each record must also have the
    # registry's own form: a lane name, parked yes or no, an absolute cwd of the registry's characters (xreview #602 r6).
    # The registry itself refuses a cwd with a tab or a newline (RX_CWD in lane-registry.sh; tests/test-lane-registry.sh).
    recs = [l.split("\t") for l in lanes if l]
    bad = [i for i, f in enumerate(recs, 1)
           if len(f) != 6 or not RX_LANE_NAME.fullmatch(f[0]) or f[2] not in ("yes", "no")
           or not RX_LANE_CWD.fullmatch(f[4])]
    if bad:
        return "fail", (f"the lane registry has {len(bad)} malformed record(s), not six tab-separated fields of the "
                        f"registry's form (first at record {bad[0]}): a lane's cwd would not be protected")
    lane_cwds = [os.path.realpath(f[4]) for f in recs if f[4].startswith("/")]
    owner_lines = read_list("DREAMTEAM_SRVWT_OWNERS", "owner-map.sh", list_secs, err_path)
    owners = {}
    for l in owner_lines or []:
        f = l.split("\t")
        if len(f) >= 2 and f[0] and f[1]:
            owners[f[0]] = f[1]
    rows = []
    by_stat = by_du = 0   # candidates whose type, times or size could not be read: unknown, so the run cannot be ok
    for name in names:
        if name.startswith("."):
            continue
        path = os.path.join(base, name)
        try:   # isdir() would read a refused stat as "not a dir" (xreview #602 r2)
            mode = os.lstat(path).st_mode
        except FileNotFoundError:   # removed since the listing: gone, not unknown
            continue
        except OSError:
            by_stat += 1
            continue
        if not stat.S_ISDIR(mode):   # a symlink (lstat), a file, a socket …
            continue
        if any(under(c, path) or under(path, c) for c in lane_cwds):
            continue
        try:
            if now - newest(path) < quiet_h * 3600:
                continue
        except FileNotFoundError:   # removed since the listing: gone, not unknown
            continue
        except OSError:
            by_stat += 1
            continue
        if users(proc, path):
            continue
        kb = size_kb(path)
        if kb is None:
            by_du += 1
            continue
        if kb < min_mb * 1024:
            continue
        rows.append((field(owner_of(path, name, owners)), kb // 1024, field(name), f"quiet > {quiet_h} h"))
    try:
        write_list(out_path, rows)
    except OSError as e:
        return "fail", f"the list could not be written ({e.strerror})"
    if by_stat or by_du:
        return "fail", (f"incomplete: {by_stat + by_du} dir(s) under {base} could not be measured ({by_stat} by stat: "
                        f"the dir, an entry or its git state; {by_du} by du: no exit 0 or no total); {len(rows)} "
                        f"listed in {out_path} so far")
    note = "" if owner_lines is not None else " (owner map unreadable: every owner unresolved)"
    if not rows:
        return "ok", f"no dir under {base} is over {min_mb} MiB and quiet > {quiet_h} h{note}"
    per = {}
    for o, mb, _, _ in rows:
        n, s = per.get(o, (0, 0))
        per[o] = (n + 1, s + mb)
    parts = ", ".join(f"{o} {s / 1024:.1f} G ({n})" for o, (n, s) in sorted(per.items(), key=lambda kv: -kv[1][1]))
    total = sum(s for _, s in per.values()) / 1024
    return "warn", (f"{len(rows)} dirs under {base} over {min_mb} MiB, quiet > {quiet_h} h, no process, no lane cwd: "
                    f"{total:.1f} G: {parts}; list {out_path}{note}; review candidates: the owner checks each for "
                    f"uncommitted, unpushed or untracked work before removing it")


if __name__ == "__main__":
    st, fact = main()
    print(f"{st}\t{fact}")
