#!/usr/bin/env python3
"""handoff_rotate.py: keep a lane's HANDOFF to its RESUME block and move the rest to a dated archive beside it.

Why (Flow row 45b17c44): a lane resumes after a compaction by reading its HANDOFF whole. Lane HANDOFFs were measured at
1.96 MB, 722 KB and 213 KB on 2026-12-20, because each new block was written above the old ones and nothing ever
moved the old ones out.

    handoff_rotate.py hook        PreCompact, run by compact-guard.sh: the hook payload on stdin. Always exits 0.
    handoff_rotate.py measure     for CHECK handoff-size: line 1 `warnKB<TAB><n>`, then one line per listed HANDOFF
                                  of this host: lane, path, state (ok|missing|symlink|not-a-file|not-yours|unreadable),
                                  bytes, top (resume|none|-). Exit 0, or 3 when the config cannot be used (reason on
                                  stderr).

WHICH FILES (explicit, never guessed). `.handoffRotation.lanes` in the host's overlay (config.<host>.json; paths are
host data and this repo is public) maps a lane name to the absolute paths of its HANDOFF files. The session being
compacted is that lane only when the lane registry of this host (scripts/lane-registry.sh list) is read whole (a
record it refuses may hold the id: then nothing rotates) and has exactly one record whose session id is the
payload's session_id (records are counted, not lane names). A file nobody listed for THAT lane is never opened for
writing; a session that is not a registered lane rotates nothing. The list IS the authorization: a listed path need
not lie inside the lane's project (a lane's scratch dir may sit elsewhere, or behind a directory symlink), and no
path from the hook payload is ever used. The overlay is host data its owner writes.

THE RESUME BLOCK. The file's first level-2 heading (`## `, outside a fenced code block) must be a `## RESUME`
heading. Kept: everything before it (a title, say) plus that heading through the line before the next level-2
heading outside a fence, or the end of the file. Level-3 and deeper headings stay inside the block. Everything after
the block goes to the archive. No `## ` heading at all, or a first `## ` heading that is not RESUME: the file is
untouched and one line is logged (the newest block is at the top by this convention; anything else is a guess).
A kept part over `maxResumeLines` (default 200) is kept whole, never cut, and a warning is logged.

SAFETY (non-regenerable data). The archive is `<stem>-archive-<YYYYMMDD>.md` in the same directory
(HANDOFF-x.md -> HANDOFF-x-archive-20261220.md). In order: both files are opened without following a final symlink
(a symlink refuses), must be regular files of this user, and are locked (flock, non-blocking: a held lock skips the
file); the moved text is APPENDED to the archive after one marker line carrying its sha256, the archive is fsynced
and the appended bytes are read back and compared; the HANDOFF is read again and must be byte-identical to what was
split; only then is the kept part written to a temp file in the same directory and fsynced. The archive's NAME must
still be the file that was written and read back; then the temp file and the HANDOFF are SWAPPED in one atomic step
(renameat2 RENAME_EXCHANGE; a filesystem without it never rotates). What the swap took out must be the very file that
was split, byte for byte: a writer that replaced or changed the HANDOFF after the second read gets its file swapped
back and the run stops (the archive keeps a copy, which a later run does not append twice). The old file is then kept
as `.<name>.prev` beside it, so a writer still holding it open writes into a named file; it is compared with what was
split only after that rename, so a write before the rename puts it back as above.

NOTHING A WRITER MAY HOLD IS EVER REPLACED OR REMOVED (xreview #556 r2 items 1, 2). Whatever is at `.<name>.prev`
when a rotation needs that name (the earlier old file, which a writer may still hold open or may have written, a
directory, a symlink) is first renamed to `.<name>.prev-<time>-<hex>`, whatever its type or timestamps say, and the
old file then takes the name with a rename that never replaces (renameat2 RENAME_NOREPLACE). A swap back leaves at
`.<name>.prev` the file the HANDOFF name held at that instant: our trimmed copy, which a writer may have opened as the
HANDOFF in between and may still write to, or another writer's file. It is renamed (never replacing) to
`.<name>.rollback-<pid>-<hex>` and kept. If the archive name was replaced between its check and the swap, the moved
text (still held open) is written to `<archive>.recovered-*`. If the archive already ends with this exact text under
its marker (a run stopped after the archive step), it is not appended twice, and it is fsynced again before the
HANDOFF is trimmed (xreview #556 r1). The only file ever unlinked is our own temp copy of the kept part, and only
BEFORE the swap (it was created O_EXCL under a random name and has never been the HANDOFF). A filesystem with
RENAME_EXCHANGE but not RENAME_NOREPLACE stops after the swap with the old file still named `.<name>.rotate-*`.
Accepted cost: the `.prev-*` and `.rollback-*` files are kept forever (one `.prev-*` per rotation that moves text,
after the first); nothing here removes them, and CHECK handoff-size measures only the listed HANDOFFs, not these.

Not covered: a writer that replaces or truncates the archive after its last check (the moved text is then in
`.prev` and, when the replacement fell before the swap's check, in `<archive>.recovered-*`, but older archive text
another process removed is not restored); writers that coordinate through anything but this file's name and
contents. Same-user processes are not a boundary here. A symlink in a DIRECTORY component of a listed path is
followed (a lane's scratch dir may be a link); the final component never is.

Log: one line per file per run in $DREAMTEAM_HANDOFF_ROTATE_LOG (default ~/.claude/state/dreamteam/handoff-rotation.log);
anything that is not a clean rotation or a clean no-op also goes to stderr, which compact-guard.sh squeezes to one line.
"""
import errno
import fcntl
import hashlib
import json
import os
import re
import secrets
import stat
import subprocess
import sys
import time

sys.dont_write_bytecode = True
ROOT = os.environ.get("CLAUDE_PLUGIN_ROOT") or os.path.dirname(os.path.dirname(os.path.dirname(os.path.abspath(__file__))))
sys.path.insert(0, os.path.join(ROOT, "scripts", "lib"))
import config_merge  # noqa: E402

RX_LANE = re.compile(r"[A-Za-z0-9][A-Za-z0-9_.-]{0,62}")
RX_SID = re.compile(r"[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}")
RX_BASE = re.compile(r"HANDOFF[A-Za-z0-9._-]*\.md")
RX_ARCHIVE = re.compile(r"-archive-[0-9]{8}\.md$")
H2 = re.compile(rb"##(?!#)(?:[ \t]|\r?$)")
RESUME = re.compile(rb"## RESUME(?:[ \t:]|\r?$)")
FENCE = re.compile(rb" {0,3}(`{3,}|~{3,})")
MAX_BYTES = 64 * 1000 * 1000
DEFAULT_LINES = 200
DEFAULT_KB = 150


class ConfigError(Exception):
    pass


def now():
    v = os.environ.get("DREAMTEAM_HANDOFF_NOW", "")
    return int(v) if v.isdigit() else time.time()


def clean(s, cap=300):
    return re.sub(r"[\x00-\x1f\x7f]", "?", str(s))[:cap]


def log(msg, loud=False):
    line = f"{time.strftime('%Y-%m-%dT%H:%M:%S%z', time.localtime(now()))} {clean(msg, 600)}"
    path = os.environ.get("DREAMTEAM_HANDOFF_ROTATE_LOG") or os.path.join(
        os.path.expanduser("~"), ".claude", "state", "dreamteam", "handoff-rotation.log")
    try:
        os.makedirs(os.path.dirname(path), exist_ok=True)
        with open(path, "a", encoding="utf-8") as f:
            f.write(line + "\n")
    except OSError:
        loud = True
    if loud:
        print(f"handoff rotation: {clean(msg, 300)}", file=sys.stderr)


def section():
    """(enabled, max_lines, warn_kb, {lane: [paths]}) from the config and this host's overlay, or ConfigError."""
    cfg, err = config_merge.load(os.environ.get("DREAMTEAM_CONFIG") or os.path.join(ROOT, "config.json"))
    if err:
        raise ConfigError(err)
    sec = cfg.get("handoffRotation", {})
    if not isinstance(sec, dict):
        raise ConfigError("handoffRotation is not an object")
    enabled = sec.get("enabled", True)
    if not isinstance(enabled, bool):
        raise ConfigError("handoffRotation.enabled is not true or false")
    lines = sec.get("maxResumeLines", DEFAULT_LINES)
    kb = sec.get("warnKB", DEFAULT_KB)
    for k, v in (("maxResumeLines", lines), ("warnKB", kb)):
        if type(v) is not int or not 0 < v <= 10_000_000:
            raise ConfigError(f"handoffRotation.{k} is not a whole number above zero")
    lanes = sec.get("lanes", {})
    if not isinstance(lanes, dict):
        raise ConfigError("handoffRotation.lanes is not an object")
    for lane, paths in lanes.items():
        if not RX_LANE.fullmatch(lane):
            raise ConfigError(f"lane name {clean(lane, 70)!r} is not a lane name")
        if not isinstance(paths, list) or not all(isinstance(p, str) for p in paths):
            raise ConfigError(f"handoffRotation.lanes.{lane} is not a list of paths")
        for p in paths:
            base = os.path.basename(p)
            if not os.path.isabs(p) or "\n" in p or "\0" in p or os.path.normpath(p) != p:
                raise ConfigError(f"{clean(p, 120)!r} ({lane}) is not a plain absolute path")
            if not RX_BASE.fullmatch(base) or RX_ARCHIVE.search(base):
                raise ConfigError(f"{clean(base, 80)!r} ({lane}) is not a HANDOFF*.md name (an archive is never listed)")
    return enabled, lines, kb, lanes


def lane_for_session(sid):
    """The ONE lane of this host whose registry record holds this session id, or (None, why)."""
    reg = os.path.join(ROOT, "scripts", "lane-registry.sh")
    try:
        r = subprocess.run(["bash", reg, "list"], stdin=subprocess.DEVNULL, capture_output=True, timeout=2)
    except (OSError, subprocess.SubprocessError) as e:
        return None, f"the lane registry could not be read ({type(e).__name__})"
    if r.returncode != 0:   # a record it refused may hold this very session id: "exactly one" cannot be known
        return None, f"the lane registry could not be read whole (rc {r.returncode}); session {sid[:8]} not matched"
    hits = sorted(f[0] for f in (ln.split("\t") for ln in r.stdout.decode("utf-8", "replace").splitlines())
                  if len(f) >= 4 and f[3] == sid)   # records, not distinct lane names (xreview #556 r1 item 4)
    if len(hits) > 1:
        return None, f"session {sid[:8]} is on {len(hits)} lane records ({', '.join(hits)}): ambiguous"
    if not hits:
        return None, f"session {sid[:8]} is not a registered lane of this host"
    return hits[0], ""


def split(data):
    """(keep, rest, why). why is "" when the file starts with a RESUME block; then keep + rest == data."""
    parts = data.split(b"\n")
    lines = [p + b"\n" for p in parts[:-1]] + ([parts[-1]] if parts[-1] else [])
    fence = None
    first = end = None
    for i, ln in enumerate(lines):
        m = FENCE.match(ln)
        if m:
            mark = m.group(1)
            if fence is None:
                fence = mark
                continue
            if mark[:1] == fence[:1] and len(mark) >= len(fence):
                fence = None
            continue
        if fence is not None or not H2.match(ln):
            continue
        if first is None:
            first = i
            if not RESUME.match(ln):
                return b"", b"", f"the first ## heading (line {i + 1}) is not a RESUME heading"
        else:
            end = i
            break
    if first is None:
        return b"", b"", "no RESUME heading (no ## heading at all)"
    if end is None:
        end = len(lines)
    return b"".join(lines[:end]), b"".join(lines[end:]), ""


def nlines(b):
    return b.count(b"\n") + (1 if b and not b.endswith(b"\n") else 0)


def read_all(fd):
    out = []
    while True:
        b = os.read(fd, 1 << 20)
        if not b:
            return b"".join(out)
        out.append(b)


def write_all(fd, b):
    v = memoryview(b)
    while v:
        n = os.write(fd, v)
        v = v[n:]


def pread_all(fd, n, off):
    out = b""
    while len(out) < n:
        b = os.pread(fd, n - len(out), off + len(out))
        if not b:
            break
        out += b
    return out


def marker_for(base, rest, when):
    sha = hashlib.sha256(rest).hexdigest()
    return sha, (f"<!-- handoff-rotation {time.strftime('%Y-%m-%dT%H:%M:%S%z', time.localtime(when))}: "
                 f"{nlines(rest)} lines ({len(rest)} bytes) from {base}, sha256 {sha} -->\n").encode()


def already_archived(rfd, size, rest, sha):
    """True when the archive ends with `rest` right after a marker line naming its sha256."""
    if size < len(rest) or pread_all(rfd, len(rest), size - len(rest)) != rest:
        return False
    start = max(0, size - len(rest) - 600)
    before = pread_all(rfd, size - len(rest) - start, start)
    if not before.endswith(b"-->\n"):
        return False
    last = before[:-1].rsplit(b"\n", 1)[-1]
    return last.startswith(b"<!-- handoff-rotation ") and f"sha256 {sha} -->".encode() in last


def durable(fd, what):
    """fsync, and (tests only) one line naming `what` in $DREAMTEAM_HANDOFF_ROTATE_TRACE, so a test can see it ran."""
    os.fsync(fd)
    trace = os.environ.get("DREAMTEAM_HANDOFF_ROTATE_TRACE", "")
    if trace:
        with open(trace, "a") as f:
            f.write(f"fsync {what}\n")


def names(name, dfd, st):
    """True when `name` in dfd is, right now, the very file `st` describes (no symlink followed)."""
    try:
        cur = os.stat(name, dir_fd=dfd, follow_symlinks=False)
    except OSError:
        return False
    return (cur.st_dev, cur.st_ino) == (st.st_dev, st.st_ino)


def set_aside(prev, dfd):
    """Before the old file takes the name `prev` (.<name>.prev): whatever is there now is renamed to
    <prev>-<time>-<hex> and kept, never replaced or removed, whatever its type or timestamps (xreview #556 r2 item 1:
    a timestamp cannot prove that nobody wrote it). Returns that name, or "" when nothing was there."""
    name = f"{prev}-{time.strftime('%Y%m%dT%H%M%S', time.localtime(now()))}-{secrets.token_hex(4)}"
    try:
        move_new(prev, name, dfd)
    except FileNotFoundError:
        return ""
    return name


_RENAME_NOREPLACE = 1
_RENAME_EXCHANGE = 2


def renameat2(a, b, dfd, flags):
    """renameat2(2) on two names in dfd (Linux; a filesystem without the flag raises OSError, and nothing has moved)."""
    import ctypes
    libc = ctypes.CDLL(None, use_errno=True)
    fn = getattr(libc, "renameat2", None)
    if fn is None:
        raise OSError(errno.ENOSYS, "renameat2 not available")
    if fn(dfd, os.fsencode(a), dfd, os.fsencode(b), flags) != 0:
        e = ctypes.get_errno()
        raise OSError(e, os.strerror(e))


def exchange(a, b, dfd):
    """RENAME_EXCHANGE: swap two names in dfd atomically."""
    renameat2(a, b, dfd, _RENAME_EXCHANGE)


def move_new(a, b, dfd):
    """RENAME_NOREPLACE: name `a` as `b` only when `b` does not exist (FileExistsError otherwise): never replaces."""
    renameat2(a, b, dfd, _RENAME_NOREPLACE)


def test_pause(var="DREAMTEAM_HANDOFF_ROTATE_PAUSE"):
    """Tests only: with DREAMTEAM_HANDOFF_ROTATE_PAUSE=<file> set, create <file> after the archive write and wait (at
    most 5 s) until the test removes it, so a test can change the archive or the HANDOFF at that point;
    DREAMTEAM_HANDOFF_ROTATE_PAUSE_COMMIT does the same just before the swap. It only
    waits: it writes nothing but its own flag file, and the hook's deadline still ends it."""
    flag = os.environ.get(var, "")
    if not flag:
        return
    with open(flag, "w"):
        pass
    end = time.monotonic() + 5
    while os.path.lexists(flag) and time.monotonic() < end:
        time.sleep(0.05)


def open_plain(name, dfd, flags, mode=0o600):
    """Open name in dfd, never through a symlink; must be a regular file of this user. (fd, stat) or OSError."""
    fd = os.open(name, flags | os.O_NOFOLLOW | os.O_CLOEXEC | os.O_NONBLOCK, mode, dir_fd=dfd)
    try:
        st = os.fstat(fd)
        if not stat.S_ISREG(st.st_mode):
            raise OSError(errno.EINVAL, "not a regular file")
        if st.st_uid != os.geteuid():
            raise OSError(errno.EPERM, "not this user's file")
        return fd, st
    except BaseException:
        os.close(fd)
        raise


def why_os(e):
    if isinstance(e, OSError) and e.errno == errno.ELOOP:
        return "a symlink (refused)"
    return clean(getattr(e, "strerror", None) or e, 120)


def rotate(path, max_lines, when):
    """Rotate one listed HANDOFF. Returns (message, loud)."""
    d, base = os.path.split(path)
    if not os.path.isabs(path) or not RX_BASE.fullmatch(base) or RX_ARCHIVE.search(base):
        return f"{path}: refused (not an absolute HANDOFF*.md path)", True
    fds = []
    tmp = None
    left = None
    rolled = False
    dfd = None
    try:
        try:
            dfd = os.open(d, os.O_RDONLY | os.O_DIRECTORY | os.O_CLOEXEC)
        except OSError as e:
            return f"{path}: directory not opened ({why_os(e)}); untouched", True
        if os.fstat(dfd).st_uid != os.geteuid():
            return f"{path}: the directory is not this user's; untouched", True
        try:
            fd, st = open_plain(base, dfd, os.O_RDONLY)
        except FileNotFoundError:
            return f"{path}: missing; nothing to rotate", False
        except OSError as e:
            return f"{path}: {why_os(e)}; untouched", True
        fds.append(fd)
        if st.st_size > MAX_BYTES:
            return f"{path}: {st.st_size} bytes, over the {MAX_BYTES}-byte read cap; untouched", True
        try:
            fcntl.flock(fd, fcntl.LOCK_EX | fcntl.LOCK_NB)
        except OSError:
            return f"{path}: locked by another process; skipped", True
        data = read_all(fd)
        keep, rest, why = split(data)
        if why:
            return f"{path}: {why}; untouched", True
        kept = nlines(keep)
        over = (f"; the RESUME block is {kept} lines, over the {max_lines}-line limit: kept whole, never cut"
                if kept > max_lines else "")
        if not rest:
            return f"{path}: only the RESUME block ({kept} lines); nothing to archive{over}", bool(over)

        aname = f"{base[:-3]}-archive-{time.strftime('%Y%m%d', time.localtime(when))}.md"
        mode = stat.S_IMODE(st.st_mode) & 0o666
        created = False
        try:
            try:
                afd, ast = open_plain(aname, dfd, os.O_WRONLY | os.O_APPEND | os.O_CREAT | os.O_EXCL, mode)
                created = True
            except FileExistsError:
                afd, ast = open_plain(aname, dfd, os.O_WRONLY | os.O_APPEND)
        except OSError as e:
            return f"{path}: archive {aname} not opened ({why_os(e)}); untouched", True
        fds.append(afd)
        if created:
            os.fchmod(afd, mode)
        try:
            fcntl.flock(afd, fcntl.LOCK_EX | fcntl.LOCK_NB)
        except OSError:
            return f"{path}: archive {aname} locked by another process; skipped", True
        rfd, rst = open_plain(aname, dfd, os.O_RDONLY)
        fds.append(rfd)
        if (rst.st_dev, rst.st_ino) != (ast.st_dev, ast.st_ino):
            return f"{path}: archive {aname} changed under us; untouched", True
        size0 = os.fstat(afd).st_size
        sha, marker = marker_for(base, rest, when)
        dup = already_archived(rfd, size0, rest, sha)
        if not dup:
            sep = b"" if size0 == 0 or pread_all(rfd, 1, size0 - 1) == b"\n" else b"\n"
            payload = sep + marker + rest
            try:
                write_all(afd, payload)
                os.fsync(afd)
                if created:
                    os.fsync(dfd)
            except OSError as e:
                return f"{path}: archive write failed ({why_os(e)}); HANDOFF untouched", True
            test_pause()
            if os.fstat(rfd).st_size != size0 + len(payload) or pread_all(rfd, len(payload), size0) != payload:
                return f"{path}: archive {aname} does not hold the moved text after the write; HANDOFF untouched", True
        else:
            try:                     # an earlier run may have died after its write and before its fsync: read-back
                durable(afd, "archive")   # proves visibility, not durability (xreview #556 r1 item 3)
                durable(dfd, "archive dir")
            except OSError as e:
                return f"{path}: archive not made durable ({why_os(e)}); HANDOFF untouched", True

        try:
            fd2, st2 = open_plain(base, dfd, os.O_RDONLY)
        except OSError as e:
            return f"{path}: not re-read ({why_os(e)}); archive holds a copy, HANDOFF untouched", True
        fds.append(fd2)
        if (st2.st_dev, st2.st_ino) != (st.st_dev, st.st_ino) or read_all(fd2) != data:
            return f"{path}: changed while rotating; archive holds a copy, HANDOFF untouched", True

        tname = f".{base}.rotate-{os.getpid()}-{secrets.token_hex(4)}"
        tfd = os.open(tname, os.O_WRONLY | os.O_CREAT | os.O_EXCL | os.O_NOFOLLOW | os.O_CLOEXEC, 0o600, dir_fd=dfd)
        tmp = tname                  # set only once THIS run created it: a taken name (an earlier run's leftover, which
        fds.append(tfd)              # may once have been the HANDOFF) is never unlinked below (xreview #556 r3 item 1)
        write_all(tfd, keep)
        os.fchmod(tfd, stat.S_IMODE(st.st_mode))
        os.fsync(tfd)
        tst = os.fstat(tfd)
        if not names(aname, dfd, ast):   # the archive NAME must still be the file we wrote and read back (item 1)
            return f"{path}: archive {aname} replaced or removed while rotating; HANDOFF untouched", True
        test_pause("DREAMTEAM_HANDOFF_ROTATE_PAUSE_COMMIT")
        exchange(tmp, base, dfd)     # one atomic swap: base is now the trimmed file, tmp whatever base was AT THAT INSTANT
        left, tmp = tmp, None        # that name holds the file taken out (or a writer's): from here it is never unlinked
        prev = f".{base}.prev"
        asides = []
        for _ in range(3):           # whatever holds .prev is kept under a new name; the rename never replaces (r2 item 1)
            a = set_aside(prev, dfd)
            if a:
                asides.append(a)
            try:
                move_new(left, prev, dfd)   # the old file stays reachable by name, kept until a person removes it.
                left = prev                 # It is compared AFTER this rename: a write before it is seen below, and
                break                       # a write after it lands in a file nothing ever removes
            except FileExistsError:
                continue
        else:
            raise OSError(errno.EEXIST, f".{base}.prev kept reappearing")
        try:
            ofd, ost = open_plain(prev, dfd, os.O_RDONLY)
            fds.append(ofd)
            same = (ost.st_dev, ost.st_ino) == (st.st_dev, st.st_ino) and read_all(ofd) == data
        except OSError:
            same = False
        if not same:                 # a writer replaced or changed the HANDOFF after the re-read (item 2): put its file back
            exchange(prev, base, dfd)
            left, rolled = None, True
            # .prev now holds what the HANDOFF name held at that instant: our trimmed copy (a writer may have opened it
            # as the HANDOFF since the first swap and may still write to it) or yet another writer's file. Either way
            # it is kept under a new name, never unlinked (xreview #556 r2 item 2)
            what = "the trimmed copy" if names(prev, dfd, tst) else "another writer's file"
            kept_as = f".{base}.rollback-{os.getpid()}-{secrets.token_hex(4)}"
            move_new(prev, kept_as, dfd)
            rolled = kept_as             # where the rest is from here on, for the report below (r3 item 4)
            os.fsync(dfd)
            return (f"{path}: changed while rotating (after the re-read); its new text is back in place, archive holds "
                    f"a copy, {what} is kept as {kept_as}"), True
        os.fsync(dfd)
        aside = f"; the earlier .{base}.prev is kept as {', '.join(asides)}" if asides else ""
        if not names(aname, dfd, ast):   # replaced between the check and the swap: the moved text is still in rfd
            rec = f"{aname}.recovered-{os.getpid()}-{secrets.token_hex(4)}"
            cfd = os.open(rec, os.O_WRONLY | os.O_CREAT | os.O_EXCL | os.O_NOFOLLOW | os.O_CLOEXEC, 0o600, dir_fd=dfd)
            fds.append(cfd)
            write_all(cfd, marker + rest)
            os.fsync(cfd)
            os.fsync(dfd)
            return (f"{path}: rotated, but archive {aname} was replaced during the swap: the moved text is in {rec} "
                    f"and in .{base}.prev{aside}"), True
        note = " (already in the archive from an earlier run; not appended twice)" if dup else ""
        return (f"{path}: rotated, kept {kept} lines ({len(keep)} bytes), moved {nlines(rest)} lines "
                f"({len(rest)} bytes) to {aname}{note}{over}{aside}"), bool(over)
    except OSError as e:
        if left is not None:         # after the swap: the HANDOFF is the kept part, and the old file is still named
            return f"{path}: {why_os(e)} after the swap; the HANDOFF holds the RESUME block, the old file is {left}", True
        if rolled:                   # after the swap back: the writer's file is the HANDOFF, nothing was unlinked
            held = rolled if isinstance(rolled, str) else f".{base}.prev"
            return f"{path}: {why_os(e)} after the swap back; the HANDOFF is the writer's file, {held} holds the rest", True
        return f"{path}: {why_os(e)}; HANDOFF untouched", True
    finally:
        if tmp is not None and dfd is not None:   # set only BEFORE the swap (never after it): our own O_EXCL temp
            try:                                  # copy of the kept part, which has never been the HANDOFF
                os.unlink(tmp, dir_fd=dfd)
            except OSError:
                pass
        for f in fds:
            try:
                os.close(f)
            except OSError:
                pass
        if dfd is not None:
            os.close(dfd)


def hook():
    try:
        payload = json.loads(sys.stdin.read(1 << 20) or "{}")
    except ValueError:
        log("the hook payload is not JSON; nothing rotated", True)
        return
    sid = payload.get("session_id") if isinstance(payload, dict) else None
    try:
        enabled, max_lines, _kb, lanes = section()
    except ConfigError as e:
        log(f"config not usable ({e}); nothing rotated", True)
        return
    if not enabled or not lanes:
        return
    if not isinstance(sid, str) or not RX_SID.fullmatch(sid):
        log("the hook payload has no session id; nothing rotated")
        return
    lane, why = lane_for_session(sid)
    if lane is None:
        log(f"{why}; nothing rotated")
        return
    if lane not in lanes:
        log(f"lane {lane} has no HANDOFF listed; nothing rotated")
        return
    when = now()
    for p in lanes[lane]:
        msg, loud = rotate(p, max_lines, when)
        log(f"{lane} {msg}", loud)


def measure():
    try:
        _enabled, _lines, kb, lanes = section()
    except ConfigError as e:
        print(clean(e, 200), file=sys.stderr)
        return 3
    print(f"warnKB\t{kb}")
    for lane, paths in lanes.items():
        for p in paths:
            state, size, top = "ok", 0, "-"
            try:
                fd = os.open(p, os.O_RDONLY | os.O_NOFOLLOW | os.O_CLOEXEC | os.O_NONBLOCK)
            except FileNotFoundError:
                state = "missing"
            except OSError as e:
                state = "symlink" if e.errno == errno.ELOOP else "unreadable"
            else:
                try:
                    st = os.fstat(fd)
                    if not stat.S_ISREG(st.st_mode):
                        state = "not-a-file"
                    elif st.st_uid != os.geteuid():
                        state = "not-yours"
                    else:
                        data = read_all(fd)
                        size = len(data)
                        top = "none" if split(data)[2] else "resume"
                except OSError:
                    state = "unreadable"
                finally:
                    os.close(fd)
            print(f"{lane}\t{p}\t{state}\t{size}\t{top}")
    return 0


def own():
    """compact-guard.sh's line 5 (dt#849 Oracle r1 F1, ORD-W3-1308): '<mtime> <path>' NUL-terminated for each HANDOFF listed
    for the ONE lane whose registry record holds the payload's session id, that is a regular file (lstat: a symlink is not
    named). Nothing for any other session, an unusable config or registry. Always 0; read-only."""
    try:
        payload = json.loads(sys.stdin.read(1 << 20) or "{}")
        sid = payload.get("session_id") if isinstance(payload, dict) else None
        if not isinstance(sid, str) or not RX_SID.fullmatch(sid):
            return 0
        _enabled, _lines, _kb, lanes = section()
        if not lanes:
            return 0
        lane, _why = lane_for_session(sid)
        for p in lanes.get(lane, []) if lane else []:
            try:
                st = os.lstat(p)
            except OSError:
                continue
            if stat.S_ISREG(st.st_mode):
                sys.stdout.write(f"{st.st_mtime:.6f} {p}\0")
    except Exception:
        pass
    return 0


def main(argv):
    if argv == ["own"]:
        return own()
    if argv == ["hook"]:
        try:
            hook()
        except Exception as e:   # a compaction is never blocked: one line, exit 0
            log(f"failed ({type(e).__name__}: {clean(e, 160)}); nothing more rotated", True)
        return 0
    if argv == ["measure"]:
        return measure()
    print("usage: handoff_rotate.py hook | measure | own", file=sys.stderr)
    return 22


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
