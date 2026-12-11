#!/usr/bin/env python3
"""dreamteam — the local-only allowlist of CHECK unpushed-commits (issue 372), read by the CHECK and the weekly
bundle timer, edited one line at a time by scripts/unpushed-local-only.sh.

The list: ${DREAMTEAM_UNPUSHED_LOCAL_ONLY:-~/.config/dreamteam/unpushed-local-only.tsv}
    <absolute path> TAB <reason> TAB <YYYY-MM-DD decided> TAB <who> [TAB <kind>]   (# comment lines and blank lines are ignored)
kind: `no-remote` (default when absent) excuses only the no-remote finding; `ahead` excuses only the ahead finding of a repo
that HAS a remote (a third-party fork with no push right). A listed no-remote repo that gains a remote and an unpushed
commit is still an ahead finding. Any other kind is refused. Every listed repo is bundled, whatever its kind.
A path must be absolute and, after realpath, lie under one of the roots ($DREAMTEAM_UNPUSHED_ROOTS, default
~/Projects:~/srv). A line with no reason, a date that is not a real date, a path outside the roots, or a path the list
already names is REFUSED: it is never used, and the CHECK line says `allowlist line N refused: <why>`.
A missing file is an empty list.

    unpushed_allowlist.py add [--kind no-remote|ahead] <path> <reason> [who]    one line, under a lock, from the live file (exit 0 · 3 already listed ·
                                                        4 refused · 22 usage · 75 lock held)
    unpushed_allowlist.py list                          print the file
    unpushed_allowlist.py remove <path>                 drop the path's line; every other byte stays (exit 1 not listed)
    unpushed_allowlist.py entries                       valid entries as NUL-terminated `<realpath> <reason> <kind> <stem>` (no byte of a path is a delimiter); refusals on stderr
    unpushed_allowlist.py status <bundle-dir> <held-file> <list-file>
                                                        what the CHECK needs: SUPPRESS <kind> <path> (a finding row of the
                                                        list excuses), LISTED n, LOCALONLY n,
                                                        BUNDLED <YYYY-MM-DD>, WARN <text>
Read-only except add/remove, which write only the list's own directory (temp file + rename, lock file beside it).
"""
import datetime
import fcntl
import os
import hashlib
import re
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
KINDS = ("no-remote", "ahead")
NAME_RE = re.compile(r"^[A-Za-z0-9_+][A-Za-z0-9._+-]*\Z")   # \Z, not $: a trailing newline is not a name
STEM_DIGITS = 32
DATE_RE = re.compile(r"^\d{4}-\d{2}-\d{2}$")


def stem_of(real):
    """the bundle name's stem: <directory name>-<32 hex = 128 bits of sha256 of the canonical path>; stable for one repo, distinct for two"""
    return os.path.basename(real) + "-" + hashlib.sha256(real.encode("utf-8", "surrogateescape")).hexdigest()[:STEM_DIGITS]


def roots_real():
    return [os.path.realpath(r) for r in ROOTS if os.path.isabs(r)]


def check_line(fields, seen):
    """→ (realpath, reason, None) for a good line, or (None, None, why)."""
    if any(ord(c) < 32 or ord(c) == 127 for f in fields for c in f):
        return None, None, "a field holds a control character (NUL, CR ...)"
    if len(fields) < 2 or not fields[1].strip():
        return None, None, "no reason"
    path, reason = fields[0], fields[1].strip()
    if len(fields) > 4 and fields[4] and fields[4] not in KINDS:
        return None, None, "bad kind (want no-remote or ahead)"
    if len(fields) < 3 or not DATE_RE.match(fields[2]):
        return None, None, "bad date (want YYYY-MM-DD)"
    try:
        datetime.date.fromisoformat(fields[2])
    except ValueError:
        return None, None, "bad date (not a real date)"
    if not os.path.isabs(path):
        return None, None, "path is not absolute"
    real = os.path.realpath(path)
    if any(ord(c) < 32 or ord(c) == 127 for c in real):
        return None, None, "resolved path holds a control character (tab, newline, CR ...)"
    if not NAME_RE.match(os.path.basename(real)):
        return None, None, "directory name must match [A-Za-z0-9._+-] and not start with a dot or dash"
    if not any(real.startswith(r.rstrip("/") + "/") for r in roots_real()):
        return None, None, "path is not under a root (~/Projects, ~/srv)"
    if real in seen:
        return None, None, "duplicate path"
    return real, reason, None


def read_list():
    """→ (entries [(realpath, reason, kind)], refusals [(lineno, why)], note) of the live file."""
    if os.path.islink(LIST):
        return [], [], "allowlist is a symlink: ignored"
    try:
        with open(LIST, "rb") as f:
            data = f.read().decode("utf-8", "surrogateescape")
    except FileNotFoundError:
        return [], [], None
    except OSError:
        return [], [], "allowlist unreadable"
    entries, refused, seen = [], [], set()
    for n, line in enumerate(data.split("\n"), 1):
        if not line.strip() or line.lstrip().startswith("#"):
            continue
        fields = line.rstrip("\r").split("\t")
        real, reason, why = check_line(fields, seen)
        if why:
            refused.append((n, why))
        else:
            seen.add(real)
            entries.append((real, reason, (fields[4] if len(fields) > 4 and fields[4] else "no-remote")))
    return entries, refused, None


def git(repo, *args):
    try:
        p = subprocess.run(["git", "-c", "core.fsmonitor=false", "-C", repo] + list(args), env=ENV,
                           stdin=subprocess.DEVNULL, stdout=subprocess.PIPE, stderr=subprocess.DEVNULL, timeout=120)
    except (OSError, subprocess.TimeoutExpired):
        return None
    return p.stdout.decode("utf-8", "replace") if p.returncode == 0 else None


def bundles_of(bdir, name):
    """the repo's bundles, newest first: only files named exactly <name>-<8 digits>.bundle"""
    rx = re.compile("^" + re.escape(name) + r"-(\d{8})\.bundle$")
    try:
        found = sorted((m.group(1) for m in map(rx.match, os.listdir(bdir)) if m), reverse=True)
    except OSError:
        found = []
    return found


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
        for line in open(listf, "rb").read().decode("utf-8", "surrogateescape").split("\n"):
            p = line.split("\t")
            if len(p) == 4 and p[0] in KINDS:
                rows.append((p[0], p[1]))
    except OSError:
        pass
    by_real = {os.path.realpath(p): (k, p) for k, p in rows}
    kinds = {real: k for real, _, k in entries}
    sup = [(by_real[r][0], by_real[r]) for r, k in kinds.items() if r in by_real and by_real[r][0] == k]
    for k, p in sup:
        print(f"SUPPRESS\t{k}\t{p[1]}")
    newest = ""
    for real, _, _ in entries:
        if not os.path.isdir(real):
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
        if have and have[0] > newest:                 # only a bundle whose owner record names this repo counts
            newest = have[0]
        if stem in held:
            print(f"WARN\theld (size): {name}")
        elif not have:
            if git(real, "rev-parse", "--verify", "-q", "HEAD^{commit}") is not None:
                print(f"WARN\tnot bundled: {name}")
        else:
            head = git(real, "rev-parse", "--verify", "-q", "HEAD^{commit}")
            heads = git(real, "bundle", "list-heads", os.path.join(bdir, f"{stem}-{have[0]}.bundle"))
            if head is not None and (heads is None or head.strip() not in heads):
                print(f"WARN\tstale bundle: {name}")
    print(f"LISTED\t{len(entries)}")
    print(f"LOCALONLY\t{len(sup)}")
    if newest:
        print(f"BUNDLED\t{newest[:4]}-{newest[4:6]}-{newest[6:]}")
    return 0


def plain(s):
    return not any(ord(c) < 32 or ord(c) == 127 for c in s)


def locked_edit(mutate):
    """one change, from the live file read inside the lock; temp file in the same directory, then rename."""
    d = os.path.dirname(os.path.abspath(LIST))
    if os.path.islink(LIST):
        print("unpushed-local-only: the list is a symlink: refused", file=sys.stderr)
        return 1
    try:
        os.makedirs(d, exist_ok=True)
        lockfd = os.open(LIST + ".lock", os.O_WRONLY | os.O_CREAT | os.O_NOFOLLOW, 0o600)
    except OSError as e:
        print(f"unpushed-local-only: cannot open the lock: {e}", file=sys.stderr)
        return 1
    import time
    deadline = time.monotonic() + float(os.environ.get("DREAMTEAM_UNPUSHED_LOCK_WAIT", "10"))
    while True:
        try:
            fcntl.flock(lockfd, fcntl.LOCK_EX | fcntl.LOCK_NB)
            break
        except OSError:
            if time.monotonic() > deadline:
                print("unpushed-local-only: the lock is held (another change is being made)", file=sys.stderr)
                return 75
            time.sleep(0.05)
    try:
        try:
            with open(LIST, "rb") as f:
                old = f.read()
        except FileNotFoundError:
            old = b""
        new, rc = mutate(old)
        if new is None:
            return rc
        # a fresh, exclusively created temp file (never a predictable name: that one could be a planted symlink),
        # removed again if anything fails before the rename
        fd, tmp = tempfile.mkstemp(prefix=".unpushed-local-only.", suffix=".tmp", dir=d)
        try:
            with os.fdopen(fd, "wb") as f:
                f.write(new)
                f.flush()
                os.fsync(f.fileno())
            os.replace(tmp, LIST)
        except BaseException:
            try:
                os.unlink(tmp)
            except OSError:
                pass
            raise
        return rc
    finally:
        os.close(lockfd)


def listed_reals(old):
    seen = set()
    for line in old.decode("utf-8", "surrogateescape").split("\n"):
        if line.strip() and not line.lstrip().startswith("#"):
            p = line.rstrip("\r").split("\t")
            seen.add(os.path.realpath(p[0]) if p[0].startswith("/") else p[0])
    return seen


def cmd_add(path, reason, who, kind=""):
    if kind and kind not in KINDS:
        print("unpushed-local-only: bad kind (want no-remote or ahead): refused", file=sys.stderr)
        return 4
    if not (plain(path) and plain(reason) and plain(who)):
        print("unpushed-local-only: a tab or newline in a field: refused", file=sys.stderr)
        return 4
    today = os.environ.get("DREAMTEAM_TODAY") or datetime.date.today().isoformat()

    def mutate(old):
        real, rsn, why = check_line([path, reason, today, who, kind], set())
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
    target = os.path.realpath(path) if path.startswith("/") else path

    def mutate(old):
        out, hit = [], False
        for line in old.split(b"\n"):
            txt = line.decode("utf-8", "surrogateescape")
            first = txt.split("\t")[0]
            if txt.strip() and not txt.lstrip().startswith("#") and first.startswith("/") \
                    and os.path.realpath(first) == target:
                hit = True
                continue
            out.append(line)
        if not hit:
            print(f"unpushed-local-only: {path} is not listed", file=sys.stderr)
            return None, 1
        return b"\n".join(out), 0
    return locked_edit(mutate)


def main(a):
    verb = a[1] if len(a) > 1 else ""
    kind = ""
    if verb == "add" and len(a) > 3 and a[2] == "--kind":
        kind, a = a[3], a[:2] + a[4:]
    if verb == "add" and len(a) in (4, 5):
        return cmd_add(a[2], a[3], a[4] if len(a) == 5 else os.environ.get("USER", "unknown"), kind)
    if verb == "list" and len(a) == 2:
        try:
            sys.stdout.write(open(LIST).read())
        except FileNotFoundError:
            pass
        return 0
    if verb == "remove" and len(a) == 3:
        return cmd_remove(a[2])
    if verb == "entries" and len(a) == 2:
        entries, refused, note = read_list()
        for n, why in refused:
            print(f"allowlist line {n} refused: {why}", file=sys.stderr)
        if note:
            print(note, file=sys.stderr)
        for real, reason, kind in entries:
            sys.stdout.buffer.write(b"\0".join(x.encode("utf-8", "surrogateescape") for x in (real, reason, kind, stem_of(real))) + b"\0")
        return 0
    if verb == "status" and len(a) == 5:
        return cmd_status(a[2], a[3], a[4])
    print("usage: unpushed-local-only.sh add <path> <reason> [who] | list | remove <path>", file=sys.stderr)
    return 22


if __name__ == "__main__":
    sys.exit(main(sys.argv))
