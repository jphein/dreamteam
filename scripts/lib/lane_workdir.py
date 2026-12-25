#!/usr/bin/env python3
"""lane_workdir.py: the reader behind scripts/lane-workdir.sh (Flow 6d0bc531).

A lane's per-run working state (gate comments, PR bodies, ship stages, bundles, payloads) is rewritten every few
minutes. Written into a Syncthing'd tree, every rewrite is copied to every other host. This gives each lane and task
one directory outside every synced tree:

  lane-workdir.sh <lane> <task>   print <state>/lane-work/<lane>/<task> and make what is missing of it (0700), where
                                  <state> is the resolved ${XDG_STATE_HOME:-~/.local/state}; idempotent
  lane-workdir.sh --check PATH... 0 when no PATH is under a synced root; 22 naming the first that is

Names: a lower-case letter or digit, then up to 63 of a-z 0-9 . _ - (no slash, no leading dot or dash).

Paths are resolved the way the filesystem walks them (strict realpath of the path as given, so `link/..` goes through
the link), a path that does not exist yet by its nearest existing parent, then compared component-wise with each root.
Only a missing tail is allowed: an unsearchable dir, a symlink loop or a dangling symlink on the way refuses (22), for
a root and for a candidate alike, and for the state dir in every mode. XDG_STATE_HOME and XDG_CONFIG_HOME must be
absolute when set (else 22, every mode, whichever config is used). Needs Python 3.10+ (strict realpath). lane-workdir.sh checks
that before it loads this module, so any older python3 gets a clean 22. Run directly, this module refuses 3.7-3.9 with
a clean 22 itself; a Python older than that fails to parse it.

Synced roots: ~/Projects and ~/.claude always, plus every folder path in the Syncthing config:
  LANE_WORKDIR_SYNCTHING_CONFIG when set (missing or unusable: 22, named), else each of
  ${XDG_STATE_HOME:-~/.local/state}/syncthing/config.xml and ${XDG_CONFIG_HOME:-~/.config}/syncthing/config.xml that
  exists. Fails closed (22, named): a set but empty override; a config whose existence cannot be told (a stat error
  other than not-found, e.g. an unreadable dir on the way); one that cannot be read, does not parse, or whose root is
  not <configuration>; a <folder> whose path is missing, empty, relative or an unexpanded ~user. A synced root it may
  list cannot be ruled out. No config at all: one warning line, built-in roots only.

Threat model: a single-user host where no other user can write the state dir. This stops our own tools from writing
per-run state into a synced tree by accident; it is not a defence against an attacker who already controls $HOME.

Making the dir: refused (22, nothing made) when the result is under a synced root, or when <state> is not the caller's
or is group- or world-writable. Below <state>, each of lane-work,
<lane>, <task> is opened relative to its parent's descriptor with O_NOFOLLOW, so a symlink there (to a synced tree
or anywhere else) is refused, and a component swapped for a symlink during the walk is refused too. A dir this call
makes is 0700. A dir that already exists must be a plain dir owned by the caller with no group or other bits: else 22
(it is never chmodded). After the walk the returned path must be the very dir that was walked (st_dev and st_ino of the
path against the walked descriptor, not the path string), and resolve to itself outside every synced root. That is a
snapshot check: it narrows the race, it does not close it (a swap after the stat, or after the path is printed, is not
seen), which the threat model below accepts.

Not covered: case folding (Linux file systems here are case-sensitive; a case-insensitive mount could alias a root under
another spelling); a swap of <state> itself or of a dir above it during the run; a pid namespace or host of another
user writing into the same state dir.
Exit 0 ok · 22 a bad argument, a bad name, a refused or unusable path or config (nothing made below the refusal) ·
3 a dir could not be made.
"""
from __future__ import annotations

import os
import re
import stat
import sys
import time
import xml.etree.ElementTree as ET

NAME = re.compile(r"[a-z0-9][a-z0-9._-]{0,63}")


class Refuse(Exception):
    pass


def home() -> str:
    return os.path.expanduser("~")


def xdg(var: str, default: str) -> str:
    """$var, or ~/<default> when unset or empty. A value that is not absolute is refused (22) in every mode: a config
    location is never silently dropped, and --check never accepts what creation refuses."""
    v = os.environ.get(var, "")
    if not v:
        return os.path.join(home(), default)
    if not os.path.isabs(v):
        raise Refuse(f"{var}={v!r} is not an absolute path")
    return v


def resolve(p: str) -> str:
    """The path the filesystem walks: symlinks resolved in order, '..' applied after them (strict realpath on the path
    as given, never abspath first). Only a missing tail is allowed: the longest existing prefix resolves strictly and
    the missing names are kept as written. Refused (22): any other resolution error (an unsearchable dir, a symlink
    loop), a dangling symlink on the way, and a '..' after a missing name (it cannot be resolved)."""
    cur = p if os.path.isabs(p) else os.path.join(os.getcwd(), p)
    tail: list[str] = []
    while True:
        try:
            r = os.path.realpath(cur, strict=True)
            break
        except FileNotFoundError:
            try:
                os.lstat(cur)
            except FileNotFoundError:
                pass
            except OSError as e:
                raise Refuse(f"cannot resolve {p}: {cur}: {e.strerror}")
            else:
                raise Refuse(f"cannot resolve {p}: {cur} is or holds a dangling symlink")
            head, last = os.path.split(cur.rstrip("/") or "/")
            if head == cur or not last:
                raise Refuse(f"cannot resolve {p}")
            tail.insert(0, last)
            cur = head
        except OSError as e:
            raise Refuse(f"cannot resolve {p}: {e.strerror}")
    tail = [t for t in tail if t != "."]
    if ".." in tail:
        raise Refuse(f"cannot resolve {p}: '..' after a name that does not exist")
    return os.path.join(r, *tail)


def read_config(c: str) -> list[str]:
    try:
        root = ET.parse(c).getroot()
    except (OSError, ET.ParseError) as e:
        raise Refuse(f"the Syncthing config {c} cannot be read ({e.__class__.__name__}): a synced root it lists cannot "
                     "be ruled out")
    if root.tag != "configuration":
        raise Refuse(f"the Syncthing config {c} has the root <{root.tag}>, not <configuration>: treated as unreadable")
    out = []
    for f in root.findall("folder"):
        p = f.get("path") or ""
        if p.startswith("~"):
            p = os.path.expanduser(p)
        if not os.path.isabs(p):            # missing, empty, relative, or a ~user that did not expand: never dropped
            raise Refuse(f"the Syncthing config {c} has a folder (id {f.get('id')!r}) whose path "
                         f"{f.get('path')!r} cannot be read as an absolute path: a synced root cannot be ruled out")
        out.append(p)
    return out


def config_present(c: str) -> bool:
    """True when the config file c is there, False when it is truly absent. Absent means a component of the path does
    not exist at all (lstat: ENOENT), or one is a plain file where a dir goes (ENOTDIR). A dangling symlink, the file
    itself or any dir on the way, is refused: it names a config that should be there (a broken link is never "no
    config"), as is anything that cannot be told (an unreadable dir, a loop). Walks from / with lstat, so every link
    on the way is seen and checked to resolve."""
    cur = "/"
    for comp in [x for x in c.split("/") if x not in ("", ".")]:
        nxt = os.path.join(cur, comp)
        try:
            st = os.lstat(nxt)
        except (FileNotFoundError, NotADirectoryError):
            return False                        # truly absent (everything before it resolved)
        except OSError as e:
            raise Refuse(f"cannot tell whether the Syncthing config {c} exists ({e.strerror})")
        if stat.S_ISLNK(st.st_mode):
            try:
                os.stat(nxt)
            except (FileNotFoundError, NotADirectoryError):
                raise Refuse(f"the Syncthing config {c} is behind a dangling symlink ({nxt}): "
                             "a broken link is not 'no config'")
            except OSError as e:
                raise Refuse(f"cannot tell whether the Syncthing config {c} exists ({nxt}: {e.strerror})")
        cur = nxt
    return True


def synced_roots(state_home: str) -> list[str]:
    roots = [os.path.join(home(), "Projects"), os.path.join(home(), ".claude")]
    if "LANE_WORKDIR_SYNCTHING_CONFIG" in os.environ:   # set means set: an empty value is refused, not "unset"
        override = os.environ["LANE_WORKDIR_SYNCTHING_CONFIG"]
        if not override:
            raise Refuse("LANE_WORKDIR_SYNCTHING_CONFIG is set but empty")
        roots += read_config(override)          # missing or unusable: refused (read_config names it)
    else:
        cfgs = []
        cfgs.append(os.path.join(state_home, "syncthing", "config.xml"))
        cfgs.append(os.path.join(xdg("XDG_CONFIG_HOME", ".config"), "syncthing", "config.xml"))
        found = []
        for c in cfgs:
            if config_present(c):               # absent vs dangling vs cannot tell: see config_present
                found.append(c)
        if not found:
            print("lane-workdir: no Syncthing config found; the synced roots are ~/Projects and ~/.claude only",
                  file=sys.stderr)
        for c in found:
            roots += read_config(c)
    return [resolve(r) for r in roots]


def under(p: str, roots: list[str]):
    rp = resolve(p)
    for r in roots:
        if rp == r or rp.startswith(r.rstrip("/") + "/"):
            return r
    return None


def _hold_after_walk():
    """Test seam (LANE_WORKDIR_TEST_MODE=1 only): touch $LANE_WORKDIR_HOLD_AFTER_WALK.waiting, then wait until
    $LANE_WORKDIR_HOLD_AFTER_WALK exists (10 s at most)."""
    f = os.environ.get("LANE_WORKDIR_HOLD_AFTER_WALK") if os.environ.get("LANE_WORKDIR_TEST_MODE") == "1" else None
    if not f:
        return
    open(f + ".waiting", "w").close()
    end = time.monotonic() + 10
    while not os.path.exists(f) and time.monotonic() < end:
        time.sleep(0.02)


def make(state_home: str, lane: str, task: str) -> str:
    base = resolve(state_home)
    want = os.path.join(base, "lane-work", lane, task)
    roots = synced_roots(state_home)
    r = under(want, roots)
    if r:
        raise Refuse(f"{want} would be under the synced root {r}: nothing made")
    old = os.umask(0o077)
    try:
        os.makedirs(base, exist_ok=True)
        if resolve(state_home) != base:
            raise Refuse(f"{state_home} changed while it was made")
        fd = os.open(base, os.O_RDONLY | os.O_DIRECTORY)
        try:
            st = os.fstat(fd)
            if st.st_uid != os.getuid() or stat.S_IMODE(st.st_mode) & 0o022:
                raise Refuse(f"the state dir {base} is not this user's, or is group- or world-writable "
                             f"(uid {st.st_uid}, mode {stat.S_IMODE(st.st_mode):o})")
            for name in ("lane-work", lane, task):
                try:
                    os.mkdir(name, 0o700, dir_fd=fd)
                except FileExistsError:
                    pass
                try:
                    nfd = os.open(name, os.O_RDONLY | os.O_DIRECTORY | os.O_NOFOLLOW, dir_fd=fd)
                except OSError as e:
                    raise Refuse(f"{name} under {base} is not a plain directory (a symlink or a file: {e.strerror})")
                os.close(fd)
                fd = nfd
                st = os.fstat(fd)                   # a dir made here is 0700 already (mode 0700, umask 077)
                if st.st_uid != os.getuid():
                    raise Refuse(f"{name} under {base} belongs to uid {st.st_uid}, not to this user")
                if stat.S_IMODE(st.st_mode) & 0o077:
                    raise Refuse(f"{name} under {base} has mode {stat.S_IMODE(st.st_mode):o}: a work dir is 0700 "
                                 "(an existing dir is never chmodded here)")
            walked = (st.st_dev, st.st_ino)
        finally:
            os.close(fd)
    finally:
        os.umask(old)
    _hold_after_walk()
    try:
        now = os.stat(want)
    except OSError as e:
        raise Refuse(f"{want} is gone after it was made ({e.strerror})")
    if (now.st_dev, now.st_ino) != walked:
        raise Refuse(f"{want} is not the dir that was made and checked (swapped after the walk): refused")
    got = resolve(want)
    if got != want:
        raise Refuse(f"{want} resolves to {got} after it was made: refused")
    r = under(got, roots)
    if r:
        raise Refuse(f"{got} is under the synced root {r} after it was made: refused")
    return want


def main(argv: list[str]) -> int:
    if argv and argv[0] in ("-h", "--help"):
        print(__doc__.strip())
        return 0
    try:
        ver = sys.version_info[:2]
        if os.environ.get("LANE_WORKDIR_TEST_MODE") == "1" and os.environ.get("LANE_WORKDIR_TEST_PYVER"):
            ver = tuple(int(x) for x in os.environ["LANE_WORKDIR_TEST_PYVER"].split(".")[:2])   # test seam
        if ver < (3, 10):
            raise Refuse("needs Python 3.10+ (strict path resolution), this is %d.%d" % ver)
        state_home = xdg("XDG_STATE_HOME", os.path.join(".local", "state"))
        xdg("XDG_CONFIG_HOME", ".config")       # validated in every mode, whichever config is used
        resolve(state_home)                     # as strict in --check as in creation (a dangling one refuses)
        if argv and argv[0] == "--check":
            paths = argv[1:]
            if not paths:
                raise Refuse("--check needs at least one path")
            roots = synced_roots(state_home)
            for p in paths:
                r = under(p, roots)
                if r:
                    raise Refuse(f"{p} is under the synced root {r}: per-run working state goes in "
                                 "lane-workdir.sh <lane> <task>")
            return 0
        if len(argv) != 2:
            raise Refuse("usage: lane-workdir.sh <lane> <task> | --check PATH...")
        for n in argv:
            if not NAME.fullmatch(n):
                raise Refuse(f"{n!r} is not a lane or task name (a-z or 0-9 first, then a-z 0-9 . _ -, 64 at most)")
        print(make(state_home, argv[0], argv[1]))
        return 0
    except Refuse as e:
        print(f"lane-workdir: {e}", file=sys.stderr)
        return 22
    except OSError as e:
        print(f"lane-workdir: cannot make the work dir ({e.strerror})", file=sys.stderr)
        return 3


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
