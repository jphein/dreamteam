#!/usr/bin/env python3
"""dreamteam — the local-only allowlist of CHECK unpushed-commits (issue 372), read by the CHECK and the weekly
bundle timer, edited one line at a time by scripts/unpushed-local-only.sh.

The list: ${DREAMTEAM_UNPUSHED_LOCAL_ONLY:-~/.config/dreamteam/unpushed-local-only.tsv}
    <absolute path> TAB <reason> TAB <YYYY-MM-DD decided> TAB <who> [TAB <kind>]   (# comment lines and blank lines are ignored)
kind: `no-remote` (default when absent) excuses only the no-remote finding; `ahead` excuses only the ahead finding of a repo
that HAS a remote (a third-party fork with no push right). A listed no-remote repo that gains a remote and an unpushed
commit is still an ahead finding. `no-bundle` (issue 377) excuses only the ahead finding, like `ahead`, and the repo is
NEVER bundled (and so never held or warned about as not bundled or stale): for a clone of someone else's history with no
local work, e.g. a shallow upstream clone whose bundle is large and useless. A no-remote finding is never excused by it
(that history would have no copy at all). Any other kind is refused. Every other listed repo is bundled, whatever its kind.
A path must be absolute, CANONICAL (equal to its own realpath: no symlink, `.`, `..` or doubled slash on the way; issue 377
F8: a listed path that later became a symlink would otherwise excuse whatever it now points to) and lie under one of the
roots ($DREAMTEAM_UNPUSHED_ROOTS, default ~/Projects:~/srv). `add` resolves the path it is given and records the canonical
one. A line with no reason, no who, a field count other than 4 (or 5 with a valid kind), a date that is not a real date, a
path that is not canonical, a path outside the roots, or a path the list already names is REFUSED: it is never used and
never suppresses a finding, and the CHECK line says `allowlist line N refused: <why>`.
Only "\n" ends a record and NOTHING is trimmed from a record before it is validated: a CR (CRLF files too) or any other
control character anywhere in it refuses the line. The live list is opened with O_NOFOLLOW (a symlink or a non-regular file
is refused, by the reader and by the editor) and the editor opens it only after it holds the lock; before the replace the
name must still be the file that was read, or the edit is refused and nothing is written.
The lock covers cooperating invocations of this helper only: an external same-user swap of the list, or a writer that does not
take the lock, in the window between the last lstat and the replace is outside the contract (the identity check narrows that
window and cannot close it); the replace then wins and the swapped-in content is overwritten, never merged.
Records are judged in order by ONE function (parse_records) used by the reader, add's duplicate check and remove: the first
valid record for a resolved path is the accepted one, a later one is refused; a refused record is never counted as listed.
remove judges and deletes from ONE reading, deletes only the accepted record and rebuilds the file by concatenation of the raw
bytes, so every other byte (an unterminated last record, refused lines, comments, bytes that are not UTF-8) is unchanged.
A missing file is an empty list.
Durability and metadata: an edit writes a fresh temp file in the list's directory (fsync), renames it over the list, then
fsyncs the directory; success is reported only after that. A failed write, rename or temp creation leaves the original as it
was and removes the temp file; a failed directory sync after the rename is a failure too (the edit is in place, unconfirmed on
disk). The replacement is a NEW file, mode 0600 whatever the umask, owned by the invoking user: the old file's mode, group,
ACLs and extended attributes are not preserved.

    unpushed_allowlist.py add [--kind no-remote|ahead|no-bundle] <path> <reason> [who]    one line, under a lock, from the live file (exit 0 · 3 already listed ·
                                                        4 refused · 22 usage · 75 lock held · 1 the list or lock file
                                                        refused or unreadable, the list changed during the edit, or a failed
                                                        write or sync: unchanged since Part 1, no other add outcome is 1)
    unpushed_allowlist.py list                          print the file
    unpushed_allowlist.py bundle-ok <repo> <bundle>     exit 0 ok · 1 INVALID (measured) · 2 could not be MEASURED (the verifier timed out or could not run); ok only when the bundle's pack payload is complete (its trailing checksum) and `git bundle verify` accepts it
    unpushed_allowlist.py entries                       valid entries as NUL-terminated `<realpath> <reason> <kind> <stem>` (no byte of a path is a delimiter); refusals on stderr
    unpushed_allowlist.py remove <path>                 drop the path's line; every other byte stays (exit 0 removed · 1 not
                                                        listed · 22 usage, or the list or lock file refused or unreadable, the
                                                        list changed during the edit, or a failed write or sync · 75 lock held)
    unpushed_allowlist.py status <bundle-dir> <held-file> <list-file>
                                                        what the CHECK needs: SUPPRESS <kind> <path> (a finding row of the
                                                        list excuses), LISTED n, LOCALONLY n,
                                                        BUNDLED <YYYY-MM-DD>, WARN <text>
Read-only except add/remove, which write only the list's own directory (a fresh exclusive temp file + rename + directory fsync,
lock file beside it).
"""
import datetime
import errno
import fcntl
import hashlib
import os
import re
import stat
import subprocess
import sys
import tempfile

LIST = os.environ.get("DREAMTEAM_UNPUSHED_LOCAL_ONLY") or os.path.join(
    os.path.expanduser("~"), ".config", "dreamteam", "unpushed-local-only.tsv")
ROOTS = [r for r in (os.environ.get("DREAMTEAM_UNPUSHED_ROOTS") or
                     os.path.expanduser("~/Projects") + ":" + os.path.expanduser("~/srv")).split(":") if r]
ENV = dict(os.environ, GIT_OPTIONAL_LOCKS="0", GIT_TERMINAL_PROMPT="0", LC_ALL="C")
for _k in ("GIT_DIR", "GIT_WORK_TREE", "GIT_INDEX_FILE", "GIT_COMMON_DIR", "GIT_OBJECT_DIRECTORY",
           "GIT_ALTERNATE_OBJECT_DIRECTORIES", "GIT_NAMESPACE"):
    ENV.pop(_k, None)
KINDS = ("no-remote", "ahead", "no-bundle")
FINDING_KINDS = ("no-remote", "ahead")          # what the measurer reports
EXCUSES = {"no-remote": "no-remote", "ahead": "ahead", "no-bundle": "ahead"}   # list kind -> the one finding kind it excuses
NAME_RE = re.compile(r"^[A-Za-z0-9_+][A-Za-z0-9._+-]*\Z")   # \Z, not $: a trailing newline is not a name
STEM_DIGITS = 32
DATE_RE = re.compile(r"^\d{4}-\d{2}-\d{2}$")


def stem_of(real):
    """the bundle name's stem: <directory name>-<32 hex = 128 bits of sha256 of the canonical path>; stable for one repo, distinct for two"""
    return os.path.basename(real) + "-" + hashlib.sha256(real.encode("utf-8", "surrogateescape")).hexdigest()[:STEM_DIGITS]


def roots_real():
    return [os.path.realpath(r) for r in ROOTS if os.path.isabs(r)]


def check_line(fields, seen, canonical=True):
    """→ (realpath, reason, None) for a good line, or (None, None, why). A listed path must be canonical; `add` passes
    canonical=False for the path it was GIVEN (it records the resolved one)."""
    if any(ord(c) < 32 or ord(c) == 127 for f in fields for c in f):
        return None, None, "a field holds a control character (NUL, CR ...)"
    if len(fields) < 2 or not fields[1].strip():
        return None, None, "no reason"
    # the documented shape, before any field is interpreted: path, reason, date, who, and optionally a valid kind
    if len(fields) not in (4, 5):
        return None, None, "wrong number of fields (want path, reason, date, who[, kind])"
    if not fields[3].strip():
        return None, None, "no who"
    path, reason = fields[0], fields[1].strip()
    if len(fields) == 5 and fields[4] not in KINDS:
        return None, None, "bad kind (want no-remote, ahead or no-bundle)"
    if not DATE_RE.match(fields[2]):
        return None, None, "bad date (want YYYY-MM-DD)"
    try:
        datetime.date.fromisoformat(fields[2])
    except ValueError:
        return None, None, "bad date (not a real date)"
    if not os.path.isabs(path):
        return None, None, "path is not absolute"
    try:
        real = os.path.realpath(path)
    except (ValueError, OSError):
        return None, None, "path cannot be resolved"
    if any(ord(c) < 32 or ord(c) == 127 for c in real):
        return None, None, "resolved path holds a control character (tab, newline, CR ...)"
    if not NAME_RE.match(os.path.basename(real)):
        return None, None, "directory name must match [A-Za-z0-9._+-] and not start with a dot or dash"
    if not any(real.startswith(r.rstrip("/") + "/") for r in roots_real()):
        return None, None, "path is not under a root (~/Projects, ~/srv)"
    if canonical and real != path:
        return None, None, "path is not canonical (a symlink, `.`, `..` or a doubled slash on the way): list the resolved path"
    if real in seen:
        return None, None, "duplicate path"
    return real, reason, None


class NotRegular(Exception):
    """the list is a symlink or some other non-regular file: never read through"""


def read_live(path):
    """→ (bytes, (st_dev, st_ino)) of the live file, opened with O_NOFOLLOW; (b"", None) when it is absent. A symlink or a
    non-regular file raises NotRegular. The descriptor is the one fstat'ed and read: nothing is checked by name first."""
    try:
        fd = os.open(path, os.O_RDONLY | os.O_NOFOLLOW | os.O_NONBLOCK)
    except FileNotFoundError:
        return b"", None
    except OSError as e:
        import errno
        if e.errno == errno.ELOOP:
            raise NotRegular("a symlink")
        raise
    try:
        st = os.fstat(fd)
        if not stat.S_ISREG(st.st_mode):
            raise NotRegular("not a regular file")
        if st.st_uid != os.getuid():
            raise NotRegular("owned by someone else")
        with os.fdopen(fd, "rb", closefd=False) as f:
            return f.read(), (st.st_dev, st.st_ino)
    finally:
        os.close(fd)


def split_keepends(data):
    """the file's lines with their terminators: only b"\n" ends a line (never \r, \x0b, ...); the last line may have none.
    b"".join(result) == data, always."""
    parts = data.split(b"\n")
    lines = [p + b"\n" for p in parts[:-1]]
    if parts[-1]:
        lines.append(parts[-1])
    return lines


def parse_records(data):
    """THE one reading of the list, used by the reader, by add's duplicate check and by remove: → [(lineno, raw line bytes WITH
    its terminator, rec)] where rec is None for a blank line or a comment, else (fields, realpath, reason, why). `why` is None
    for an ACCEPTED record. Records are judged in order with one shared duplicate rule: the first valid record for a resolved
    path is the accepted one, a later one is refused ("duplicate path"). Only "\n" ends a record and a CR is a control character
    like any other: a record ending in one (CRLF files included) is REFUSED, never trimmed: nothing is stripped from a record
    before it is validated."""
    out, seen = [], set()
    for n, raw in enumerate(split_keepends(data), 1):
        line = raw.decode("utf-8", "surrogateescape")
        if line.endswith("\n"):
            line = line[:-1]
        if not line.strip() or line.lstrip().startswith("#"):
            out.append((n, raw, None))
            continue
        fields = line.split("\t")
        real, reason, why = check_line(fields, seen)
        if not why:
            seen.add(real)
        out.append((n, raw, (fields, real, reason, why)))
    return out


def read_list():
    """→ (entries [(realpath, reason, kind)], refusals [(lineno, why)], note) of the live file."""
    try:
        raw, _ident = read_live(LIST)
    except NotRegular as e:
        return [], [], f"allowlist is {e}: ignored"
    except OSError:
        return [], [], "allowlist unreadable"
    entries, refused = [], []
    for n, _raw, rec in parse_records(raw):
        if rec is None:
            continue
        fields, real, reason, why = rec
        if why:
            refused.append((n, why))
        else:
            entries.append((real, reason, (fields[4] if len(fields) == 5 else "no-remote")))
    return entries, refused, None


try:
    GIT_TIMEOUT = float(os.environ.get("DREAMTEAM_GIT_TIMEOUT", "120"))   # a test seam: how long one git call may take
except ValueError:
    GIT_TIMEOUT = 120.0


def git(repo, *args):
    """the stdout of a git call, or None when it FAILED or timed out: an empty string is a real, empty answer. Callers must not
    treat None as "nothing" (an empty list of branches is not a failed listing)."""
    try:
        p = subprocess.run(["git", "-c", "core.fsmonitor=false", "-C", repo] + list(args), env=ENV,
                           stdin=subprocess.DEVNULL, stdout=subprocess.PIPE, stderr=subprocess.DEVNULL, timeout=GIT_TIMEOUT)
    except (OSError, subprocess.TimeoutExpired):
        return None
    return p.stdout.decode("utf-8", "replace") if p.returncode == 0 else None


def bundles_of(bdir, name):
    """the repo's bundles, newest first: only files named exactly <name>-<8 digits>.bundle"""
    rx = re.compile("^" + re.escape(name) + r"-(\d{8})\.bundle\Z")   # \Z, not $: a name ending in a newline is not a bundle
    try:
        found = sorted((m.group(1) for m in map(rx.match, os.listdir(bdir)) if m), reverse=True)
    except OSError:
        found = []
    return found


def bundle_pack_state(path):
    """BUNDLE_OK, BUNDLE_INVALID or BUNDLE_UNMEASURED for the file's PACK payload. OK: a git bundle whose header ends with an empty
    line, whose payload starts with PACK and whose pack trailing checksum (the hash of everything before it) matches. `git bundle
    verify` and `list-heads` read the header and prerequisites only: a bundle cut off right after its header passes neither check.
    INVALID is a MEASURED verdict: a refused FILE TYPE (a symlink, a FIFO or anything not regular, decided by lstat/fstat, never by
    an errno alone) or a payload that is malformed, cut off or damaged. UNMEASURED: any OSError while looking at or reading a regular
    file (EACCES, EIO, a vanished file ...) is no verdict about the payload and must never be read as corruption."""
    try:
        st0 = os.lstat(path)
    except OSError:
        return BUNDLE_UNMEASURED
    if not stat.S_ISREG(st0.st_mode):                 # a symlink, a FIFO, a directory ...: not ours to read, invalid at once
        return BUNDLE_INVALID
    try:
        # O_NOFOLLOW (a symlink is not ours), O_NONBLOCK (a FIFO with no writer must not hang the open)
        fd = os.open(path, os.O_RDONLY | os.O_NOFOLLOW | os.O_NONBLOCK)
    except OSError:
        try:                                          # replaced since the lstat? then it is a refused type, otherwise it is just unreadable
            if not stat.S_ISREG(os.lstat(path).st_mode):
                return BUNDLE_INVALID
        except OSError:
            pass
        return BUNDLE_UNMEASURED
    try:
        if not stat.S_ISREG(os.fstat(fd).st_mode):
            os.close(fd)
            return BUNDLE_INVALID
    except OSError:
        os.close(fd)
        return BUNDLE_UNMEASURED
    try:
        with os.fdopen(fd, "rb") as f:
            first = f.readline()
            if first not in (b"# v2 git bundle\n", b"# v3 git bundle\n"):
                return BUNDLE_INVALID
            algo = hashlib.sha1
            while True:
                line = f.readline()
                if not line:
                    return BUNDLE_INVALID
                if line == b"\n":
                    break
                if line.startswith(b"@object-format=") and line.strip() == b"@object-format=sha256":
                    algo = hashlib.sha256
            start = f.tell()
            size = os.fstat(f.fileno()).st_size
            dlen = algo().digest_size
            total = size - start - dlen
            if total < 12 or f.read(4) != b"PACK":
                return BUNDLE_INVALID
            f.seek(start)
            h = algo()
            left = total
            while left > 0:
                chunk = f.read(min(1 << 20, left))
                if not chunk:
                    return BUNDLE_INVALID
                h.update(chunk)
                left -= len(chunk)
            return BUNDLE_OK if f.read(dlen) == h.digest() and f.read(1) == b"" else BUNDLE_INVALID
    except OSError:
        return BUNDLE_UNMEASURED                       # the read itself failed: no verdict about the payload


BUNDLE_OK, BUNDLE_INVALID, BUNDLE_UNMEASURED = "ok", "invalid", "unmeasured"


def bundle_state(repo, path):
    """BUNDLE_OK, BUNDLE_INVALID or BUNDLE_UNMEASURED. INVALID is a MEASURED verdict: the pack payload is incomplete or damaged
    (bundle_pack_state), or `git bundle verify` ran and rejected the file. UNMEASURED means the verdict could not be reached: the
    verifier timed out or could not be run at all. An unmeasured bundle is NOT evidence of corruption and must never be treated
    as invalid (quarantined, deleted, called corrupt): the caller reports a measurement failure and leaves the file alone."""
    ps = bundle_pack_state(path)
    if ps != BUNDLE_OK:
        return ps                                      # INVALID (a measured bad payload / refused type) or UNMEASURED (could not read it)
    try:
        p = subprocess.run(["git", "-c", "core.fsmonitor=false", "-C", repo, "bundle", "verify", path], env=ENV,
                           stdin=subprocess.DEVNULL, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL, timeout=GIT_TIMEOUT)
    except (OSError, subprocess.TimeoutExpired):
        return BUNDLE_UNMEASURED
    return BUNDLE_OK if p.returncode == 0 else BUNDLE_INVALID


def bundle_ok(repo, path):
    """a bundle that can be trusted as a backup of <repo>: its pack payload is complete (bundle_pack_state) AND `git bundle verify` accepts it"""
    return bundle_state(repo, path) == BUNDLE_OK


def cmd_status(bdir, heldf, listf):
    entries, refused, note = read_list()
    for n, why in refused:
        print(f"WARN\tallowlist line {n} refused: {why}")
    if note:
        print(f"WARN\t{note}")
    try:
        held = set(open(heldf).read().split("\n")) if not os.path.islink(heldf) else set()
    except OSError:
        held = set()
    rows = []
    try:
        raw_rows, _ident = read_live(listf)   # opened like the list: no FIFO to hang on, no symlink followed
        for line in raw_rows.decode("utf-8", "surrogateescape").split("\n"):
            p = line.split("\t")
            if len(p) == 4 and p[0] in FINDING_KINDS:
                rows.append((p[0], p[1]))
    except (OSError, NotRegular):
        pass
    by_real = {os.path.realpath(p): (k, p) for k, p in rows}
    kinds = {real: k for real, _, k in entries}
    sup = [(by_real[r][0], by_real[r]) for r, k in kinds.items() if r in by_real and by_real[r][0] == EXCUSES[k]]
    for k, p in sup:
        print(f"SUPPRESS\t{k}\t{p[1]}")
    newest = ""
    for real, _, kind in entries:
        if not os.path.isdir(real):             # moved or deleted since it was listed: said, never skipped silently
            print(f"WARN\tallowlisted repository missing (moved or deleted): {real}")
            continue
        if kind == "no-bundle":                 # never bundled by decision: no bundle to judge, nothing to warn about
            continue
        name = os.path.basename(real)
        stem = stem_of(real)
        have = bundles_of(bdir, stem)
        own = os.path.join(bdir, stem + ".path")
        owner = None
        try:
            if os.path.isfile(own) and not os.path.islink(own):
                owner = open(own, "rb").read().decode("utf-8", "surrogateescape").rstrip("\n")
        except OSError:
            owner = None
        if owner is not None and owner != real:       # the stem's recorded owner is another path: never read its bundles as ours
            print(f"WARN\tbundle owner differs: {name}")
            continue
        if owner is None:                             # no readable owner record (or a symlink): its bundles are nobody's we can name
            have = []
        # only a VERIFIED bundle counts: the newest one that is complete (its pack checksum) and that `git bundle verify` accepts;
        # a truncated, empty or corrupt file is nobody's backup, however new its name says it is
        usable = None
        bad, unmeasured = [], []                      # newest first: measured-invalid files, and files whose verdict could not be reached
        for d in have:
            st_ = bundle_state(real, os.path.join(bdir, f"{stem}-{d}.bundle"))
            if st_ == BUNDLE_OK:
                usable = d
                break
            (unmeasured if st_ == BUNDLE_UNMEASURED else bad).append(d)
        if usable is not None and usable > newest:    # only a bundle whose owner record names this repo counts
            newest = usable
        # A measurement failure is said WHATEVER else is true of the repo (held over the size cap, no usable bundle, a good older one):
        # it is not a verdict, never "invalid", and never hidden behind the held / missing / usable summary below.
        if unmeasured:
            print(f"WARN\tmeasurement failed (a bundle could not be verified, so it is neither usable nor proven bad): {name} ({', '.join(f'{stem}-{d}.bundle' for d in unmeasured)})")
        if stem in held:
            print(f"WARN\theld (size): {name}")
        elif not have:
            if git(real, "rev-parse", "--verify", "-q", "HEAD^{commit}") is not None:
                print(f"WARN\tnot bundled: {name}")
        elif usable is None:
            if bad:
                print(f"WARN\tinvalid bundle (truncated or corrupt, no usable backup): {name}")
        else:
            newer_bad = ", ".join(f"{stem}-{d}.bundle" for d in bad if d > usable)
            if newer_bad:
                print(f"WARN\tinvalid bundle newer than the last good one: {name} ({newer_bad})")
            head = git(real, "rev-parse", "--verify", "-q", "HEAD^{commit}")
            heads = git(real, "bundle", "list-heads", os.path.join(bdir, f"{stem}-{usable}.bundle"))
            adv = {}
            for ln in (heads or "").split("\n"):
                if " " in ln:
                    sha, ref = ln.split(" ", 1)
                    adv[ref] = sha
            stale = head is not None and (heads is None or head.strip() not in adv.values())
            if not stale and heads is not None:
                # the tips of every local branch, not only HEAD's: a branch the bundle does not carry, or carries at another
                # commit, leaves local-only commits unprotected (a detached HEAD is covered by the HEAD test above)
                tips = git(real, "for-each-ref", "--format=%(objectname) %(refname)", "refs/heads")
                if tips is None:
                    # the listing FAILED or timed out: that is not "zero branches". Protection of every local branch is unproven.
                    print(f"WARN\tmeasurement failed (the branch tips could not be read, so protection of every local branch is unproven): {name}")
                else:
                    for ln in tips.split("\n"):
                        if " " in ln:
                            sha, ref = ln.split(" ", 1)
                            if adv.get(ref) != sha:
                                stale = True
                                break
            if stale:
                print(f"WARN\tstale bundle: {name}")
    print(f"LISTED\t{len(entries)}")
    print(f"LOCALONLY\t{len(sup)}")
    if newest:
        print(f"BUNDLED\t{newest[:4]}-{newest[4:6]}-{newest[6:]}")
    return 0


def plain(s):
    return not any(ord(c) < 32 or ord(c) == 127 for c in s)


def open_lock(path):
    """the lock file, opened so that nothing another party pre-created can hang or mislead us: O_NONBLOCK (a FIFO with no reader
    is an error, not a wait), O_NOFOLLOW, then fstat on the descriptor: a regular file, ours, with ONE link. Anything else raises
    NotRegular (or OSError from the open itself). O_NONBLOCK is cleared again before the descriptor is returned."""
    fd = os.open(path, os.O_WRONLY | os.O_CREAT | os.O_NOFOLLOW | os.O_NONBLOCK, 0o600)
    try:
        st = os.fstat(fd)
        if not stat.S_ISREG(st.st_mode):
            raise NotRegular("not a regular file")
        if st.st_uid != os.getuid():
            raise NotRegular("owned by someone else")
        if st.st_nlink != 1:
            raise NotRegular("a hard link (more than one name)")
        fcntl.fcntl(fd, fcntl.F_SETFL, fcntl.fcntl(fd, fcntl.F_GETFL) & ~os.O_NONBLOCK)
    except BaseException:
        os.close(fd)
        raise
    return fd


def _unlink_quiet(path):
    try:
        os.unlink(path)
    except OSError:
        pass


def _take_lock(lockfd, fail_rc):
    """None once the lock is held; else the exit code. Only contention (EWOULDBLOCK, EAGAIN) is waited out, up to
    DREAMTEAM_UNPUSHED_LOCK_WAIT seconds (default 10) and then 75; any other lock error, or an unreadable wait value, is the verb's
    failure code. The caller closes the descriptor on every return."""
    import time
    try:
        deadline = time.monotonic() + float(os.environ.get("DREAMTEAM_UNPUSHED_LOCK_WAIT", "10"))
    except ValueError:
        print("unpushed-local-only: DREAMTEAM_UNPUSHED_LOCK_WAIT is not a number", file=sys.stderr)
        return fail_rc
    while True:
        try:
            fcntl.flock(lockfd, fcntl.LOCK_EX | fcntl.LOCK_NB)
            return None
        except OSError as e:
            if e.errno not in (errno.EWOULDBLOCK, errno.EAGAIN):   # contention is waited out; any other failure is not "held"
                print(f"unpushed-local-only: cannot take the lock: {e}", file=sys.stderr)
                return fail_rc
            if time.monotonic() > deadline:
                print("unpushed-local-only: the lock is held (another change is being made)", file=sys.stderr)
                return 75
            time.sleep(0.05)


def locked_edit(mutate, fail_rc=1):
    """one change, from the live file read inside the lock; temp file in the same directory, then rename, then an fsync of the
    directory. `fail_rc` is the verb's code for a refused or failed edit (the list or the lock file refused or unreadable, the
    list changed during the edit, a failed write, rename or sync): 1 for add, 22 for remove (whose 1 means "not listed").
    The replacement is a NEW file: mode 0600 (set on the descriptor, whatever the umask), owned by the invoking user. The old
    file's mode, group, ACLs and extended attributes are NOT preserved."""
    d = os.path.dirname(os.path.abspath(LIST))
    try:
        os.makedirs(d, exist_ok=True)
        lockfd = open_lock(LIST + ".lock")
    except NotRegular as e:
        print(f"unpushed-local-only: the lock file is {e}: refused", file=sys.stderr)
        return fail_rc
    except OSError as e:
        print(f"unpushed-local-only: cannot open the lock: {e}", file=sys.stderr)
        return fail_rc
    try:
        rc_ = _take_lock(lockfd, fail_rc)
        if rc_ is not None:
            return rc_
        # The live list is opened HERE, under the lock, with O_NOFOLLOW (a symlink or a non-regular file is a refusal):
        # nothing about it was decided before the lock was held.
        try:
            old, ident = read_live(LIST)
        except NotRegular as e:
            print(f"unpushed-local-only: the list is {e}: refused", file=sys.stderr)
            return fail_rc
        except OSError as e:
            print(f"unpushed-local-only: cannot read the list: {e}", file=sys.stderr)
            return fail_rc
        try:
            new, rc = mutate(old)
        except (ValueError, OSError) as e:   # e.g. a configured root that cannot be resolved: a failure of the verb, never "not listed"
            print(f"unpushed-local-only: the list could not be judged: {e}", file=sys.stderr)
            return fail_rc
        if new is None:
            return rc
        # a fresh, exclusively created temp file (never a predictable name: that one could be a planted symlink),
        # removed again if anything fails before the rename
        try:
            fd, tmp = tempfile.mkstemp(prefix=".unpushed-local-only.", suffix=".tmp", dir=d)
        except OSError as e:
            print(f"unpushed-local-only: cannot create a temp file: {e}; the list is unchanged", file=sys.stderr)
            return fail_rc
        try:
            with os.fdopen(fd, "wb") as f:
                os.fchmod(f.fileno(), 0o600)   # the policy, not the umask's: a new file of ours, 0600
                f.write(new)
                f.flush()
                os.fsync(f.fileno())
            # CONTRACT: the lock covers cooperating invocations of this helper. The name must still be the file that was read (or
            # still absent): a swap since is a refusal, nothing replaced. That check NARROWS the window and cannot close it: a
            # rename protocol in one directory has no compare-and-swap, so an external same-user swap, or a writer that does not
            # take the lock, between this lstat and the os.replace below is OUT of the contract. What happens then is defined:
            # the replace wins, the swapped-in content is overwritten (never merged into ours), and no temp file is left.
            try:
                now = os.lstat(LIST)
                same = ident is not None and stat.S_ISREG(now.st_mode) and (now.st_dev, now.st_ino) == ident
            except FileNotFoundError:
                same = ident is None
            if not same:
                print("unpushed-local-only: the list changed while it was being edited: refused", file=sys.stderr)
                os.unlink(tmp)
                return fail_rc
            os.replace(tmp, LIST)
        except OSError as e:
            # a failed write (ENOSPC partway, EIO ...), lstat or rename: nothing was replaced, the original is as it was
            _unlink_quiet(tmp)
            print(f"unpushed-local-only: the list could not be written: {e}; it is unchanged", file=sys.stderr)
            return fail_rc
        except BaseException:
            _unlink_quiet(tmp)
            raise
        # the rename is durable only once the directory entry is: fsync the list's directory before reporting success
        try:
            dfd = os.open(d, os.O_RDONLY | os.O_DIRECTORY)
            try:
                os.fsync(dfd)
            finally:
                os.close(dfd)
        except OSError as e:
            print(f"unpushed-local-only: the list was replaced but its directory could not be synced ({e}): "
                  "the change is not confirmed on disk", file=sys.stderr)
            return fail_rc
        return rc
    finally:
        os.close(lockfd)


def accepted_in(recs):
    """→ [(index in recs, realpath)] of the ACCEPTED records of ONE reading (parse_records). A refused record (malformed, bad
    date, a NUL in its path, a later duplicate...) is never counted as listed and never touched by an edit."""
    return [(i, rec[1]) for i, (_n, _raw, rec) in enumerate(recs) if rec is not None and rec[3] is None]


def accepted_records(old):
    """the accepted records of the bytes `old`, by the reader's own ordered rule"""
    return accepted_in(parse_records(old))


def listed_reals(old):
    return {real for _i, real in accepted_records(old)}


def cmd_add(path, reason, who, kind=""):
    if kind and kind not in KINDS:
        print("unpushed-local-only: bad kind (want no-remote, ahead or no-bundle): refused", file=sys.stderr)
        return 4
    if not (plain(path) and plain(reason) and plain(who)):
        print("unpushed-local-only: a tab or newline in a field: refused", file=sys.stderr)
        return 4
    today = os.environ.get("DREAMTEAM_TODAY") or datetime.date.today().isoformat()

    def mutate(old):
        real, rsn, why = check_line([path, reason, today, who] + ([kind] if kind else []), set(), canonical=False)
        if why:
            print(f"unpushed-local-only: refused: {why}", file=sys.stderr)
            return None, 4
        if real in listed_reals(old):
            print(f"unpushed-local-only: {real} is already listed", file=sys.stderr)
            return None, 3
        line = f"{real}\t{rsn}\t{today}\t{who}" + (f"\t{kind}" if kind else "") + "\n"
        line = line.encode("utf-8", "surrogateescape")
        if old and not old.endswith(b"\n"):
            old += b"\n"
        return old + line, 0
    return locked_edit(mutate)


def cmd_remove(path):
    def mutate(old):
        try:
            target = os.path.realpath(path) if path.startswith("/") else path   # resolved under the lock, with the list
        except (ValueError, OSError):
            print(f"unpushed-local-only: {path} cannot be resolved", file=sys.stderr)
            return None, 22
        # only the ACCEPTED record for this path can be removed (the first valid one, the reader's rule): a refused record,
        # a later duplicate included, is left byte for byte. The file is rebuilt by concatenating the kept lines WITH their
        # own terminators, so every other byte stays exactly where it was (an unterminated last record included).
        # ONE reading: the record judged accepted is the record deleted (a path resolving differently in a second parse
        # could otherwise delete a record the first one refused).
        recs = parse_records(old)
        hit = next((i for i, real in accepted_in(recs) if real == target), None)
        if hit is None:
            print(f"unpushed-local-only: {path} is not listed", file=sys.stderr)
            return None, 1
        return b"".join(raw for i, (_n, raw, _rec) in enumerate(recs) if i != hit), 0
    return locked_edit(mutate, fail_rc=22)


def main(a):
    verb = a[1] if len(a) > 1 else ""
    kind = ""
    if verb == "add" and len(a) > 3 and a[2] == "--kind":
        kind, a = a[3], a[:2] + a[4:]
    if verb == "add" and len(a) in (4, 5):
        return cmd_add(a[2], a[3], a[4] if len(a) == 5 else os.environ.get("USER", "unknown"), kind)
    if verb == "list" and len(a) == 2:
        try:
            raw, _ident = read_live(LIST)
        except NotRegular as e:
            print(f"unpushed-local-only: the list is {e}: refused", file=sys.stderr)
            return 1
        sys.stdout.write(raw.decode("utf-8", "surrogateescape"))
        return 0
    if verb == "entries" and len(a) == 2:
        entries, refused, note = read_list()
        for n, why in refused:
            print(f"allowlist line {n} refused: {why}", file=sys.stderr)
        if note:
            print(note, file=sys.stderr)
        for real, reason, kind in entries:
            sys.stdout.buffer.write(b"\0".join(x.encode("utf-8", "surrogateescape") for x in (real, reason, kind, stem_of(real))) + b"\0")
        return 0
    if verb == "bundle-ok" and len(a) == 4:      # bundle-ok <repo> <bundle file>: exit 0 only for a trustworthy bundle (bundle_ok)
        try:
            return {BUNDLE_OK: 0, BUNDLE_INVALID: 1}.get(bundle_state(a[2], a[3]), 2)   # 0 ok, 1 invalid (measured), 2 could not be measured
        except Exception:                                                                 # a crash is no verdict about the bundle either
            return 2
    if verb == "remove" and len(a) == 3:
        return cmd_remove(a[2])
    if verb == "status" and len(a) == 5:
        return cmd_status(a[2], a[3], a[4])
    print("usage: unpushed-local-only.sh add [--kind no-remote|ahead|no-bundle] <path> <reason> [who] | list | remove <path>", file=sys.stderr)
    return 22


if __name__ == "__main__":
    sys.exit(main(sys.argv))
