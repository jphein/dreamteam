#!/usr/bin/env python3
"""dreamteam — the measurer behind CHECK srv-wt-stale (Flow row f68b1730, Sen 2026-12-22 13:3x).

    srv_wt_stale.py            (settings by environment, below; prints ONE line: "<ok|warn|fail>\t<fact>")

A gate clone or bundle extract under ~/srv/wt that is over a size floor, quiet for a while, has no process working
in it and holds no registered lane's working directory is regenerable from its repo: its owner should remove it.
This lists such directories PER OWNER and never deletes, moves or writes anything under the base. It only reads.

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
     fifth column).
Unknown is never ok: a base, process table or lane list that cannot be read is a fail.

Owner: the repo named by `remote "origin"` url in .git/config (read as text, git is not run; the last path part,
".git" dropped, then "<owner>/<name>"), looked up in the owner map (`owner-map.sh list`: key TAB lane); else the
longest owner-map key that the directory name starts with, followed by "-", "_", "." or the end; else "unresolved".

The full list goes to DREAMTEAM_SRVWT_OUT (default ~/.local/state/dreamteam/srv-wt-stale.tsv): owner, MiB, name, why
(quiet hours), written to a temp file and renamed over the old one.

Settings (each also a test seam): DREAMTEAM_SRVWT_BASE (~/srv/wt), DREAMTEAM_SRVWT_MIN_MB, DREAMTEAM_SRVWT_QUIET_HOURS,
DREAMTEAM_SRVWT_LANES (a file holding `lane-registry.sh list` output; default: run it), DREAMTEAM_SRVWT_OWNERS (a file
holding `owner-map.sh list` output; default: run it), DREAMTEAM_SRVWT_PROC (/proc), DREAMTEAM_SRVWT_NOW (epoch
seconds), DREAMTEAM_SRVWT_OUT."""
import os
import re
import subprocess
import sys
import tempfile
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


WHY = {}   # env name -> why the last read_list of it failed (one line), for the fail fact


def read_list(env, script):
    """Lines of a seam file, else of `<script> list`. None when it cannot be read; WHY[env] then says why (the
    reader's exit status and the first line it wrote to stderr), so a fail line can be acted on (Flow 57001bd7: a
    fail with no reason on 12-22 19:59 could not be traced afterwards)."""
    path = os.environ.get(env, "")
    WHY.pop(env, None)
    try:
        if path:
            with open(path, encoding="utf-8", errors="surrogateescape") as fh:
                return fh.read().splitlines()
        out = subprocess.run(["bash", os.path.join(ROOT, "scripts", script), "list"], stdout=subprocess.PIPE,
                             stderr=subprocess.PIPE, timeout=60)
        if out.returncode != 0:
            err = out.stderr.decode("utf-8", "replace").strip().splitlines()
            first = " ".join(err[0].split())[:160] if err else "no message"
            WHY[env] = f"{script} list exit {out.returncode}: {first}"
            return None
        return out.stdout.decode("utf-8", "surrogateescape").splitlines()
    except subprocess.TimeoutExpired:
        WHY[env] = f"{script} list took over 60 s"
    except OSError as e:
        WHY[env] = " ".join(f"{e.filename or script}: {e.strerror}".split())[:160]
    return None


def under(path, top):
    return path == top or path.startswith(top + "/")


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
    t = os.lstat(path).st_mtime
    try:
        names = os.listdir(path)
    except OSError:
        names = []
    for n in names:
        try:
            t = max(t, os.lstat(os.path.join(path, n)).st_mtime)
        except OSError:
            continue
    for rel in GIT_STATE:
        try:
            t = max(t, os.lstat(os.path.join(path, rel)).st_mtime)
        except OSError:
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
    out = subprocess.run(["du", "-skx", "--", path], stdout=subprocess.PIPE, stderr=subprocess.DEVNULL, timeout=3600)
    field = out.stdout.split(b"\t")[0].strip()
    return int(field) if field.isdigit() else None


def main():
    try:
        min_mb = setting("DREAMTEAM_SRVWT_MIN_MB", 1024, 0, 10**7)
        quiet_h = setting("DREAMTEAM_SRVWT_QUIET_HOURS", 72, 1, 24 * 365)
        now = setting("DREAMTEAM_SRVWT_NOW", int(time.time()), 0, 10**10)
    except ValueError as e:
        return "fail", f"bad setting: {e}"
    base = os.path.realpath(os.environ.get("DREAMTEAM_SRVWT_BASE") or os.path.expanduser("~/srv/wt"))
    proc = os.environ.get("DREAMTEAM_SRVWT_PROC") or "/proc"
    out_path = os.environ.get("DREAMTEAM_SRVWT_OUT") or os.path.expanduser("~/.local/state/dreamteam/srv-wt-stale.tsv")
    if not os.path.isdir(base):
        write_list(out_path, [])
        return "ok", f"no {base} on this host"
    try:
        names = sorted(os.listdir(base))
        os.listdir(proc)
    except OSError as e:
        return "fail", f"could not read {e.filename}: {e.strerror}"
    lanes = read_list("DREAMTEAM_SRVWT_LANES", "lane-registry.sh")
    if lanes is None:
        return "fail", ("the lane registry could not be read (a lane's cwd would not be protected): "
                        + WHY.get("DREAMTEAM_SRVWT_LANES", "unknown reason"))
    lane_cwds = [f[4] for f in (l.split("\t") for l in lanes) if len(f) >= 5 and f[4].startswith("/")]
    owner_lines = read_list("DREAMTEAM_SRVWT_OWNERS", "owner-map.sh")
    owners = {}
    for l in owner_lines or []:
        f = l.split("\t")
        if len(f) >= 2 and f[0] and f[1]:
            owners[f[0]] = f[1]
    rows = []
    for name in names:
        if name.startswith("."):
            continue
        path = os.path.join(base, name)
        if os.path.islink(path) or not os.path.isdir(path):
            continue
        if any(under(c, path) or under(path, c) for c in lane_cwds):
            continue
        try:
            if now - newest(path) < quiet_h * 3600:
                continue
        except OSError:
            continue
        if users(proc, path):
            continue
        kb = size_kb(path)
        if kb is None or kb < min_mb * 1024:
            continue
        rows.append((owner_of(path, name, owners), kb // 1024, name, f"quiet > {quiet_h} h"))
    try:
        write_list(out_path, rows)
    except OSError as e:
        return "fail", f"the list could not be written ({e.strerror})"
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
                    f"{total:.1f} G: {parts}; list {out_path}{note}; regenerable: each owner removes theirs")


if __name__ == "__main__":
    st, fact = main()
    print(f"{st}\t{fact}")
