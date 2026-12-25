#!/usr/bin/env python3
"""lane_workdir.py: the reader behind scripts/lane-workdir.sh (Flow 6d0bc531).

A lane's per-run working state (gate comments, PR bodies, ship stages, bundles, payloads) is rewritten every few
minutes. Written into a Syncthing'd tree, every rewrite is copied to every other host. This gives each lane and task
one directory outside every synced tree:

  lane-workdir.sh <lane> <task>   print <state>/lane-work/<lane>/<task> and make what is missing of it (0700), where
                                  <state> is the resolved ${XDG_STATE_HOME:-~/.local/state}; idempotent
  lane-workdir.sh --check PATH... 0 when no PATH is under a synced root; 22 naming the first that is

Names: a lower-case letter or digit, then up to 63 of a-z 0-9 . _ - (no slash, no leading dot or dash).

Paths are resolved the way the filesystem walks them (realpath of the path as given, so `link/..` goes through the
link), a path that does not exist yet by its nearest existing parent, then compared component-wise with each root.

Synced roots: ~/Projects and ~/.claude always, plus every folder path in the Syncthing config:
  LANE_WORKDIR_SYNCTHING_CONFIG when set (missing or unusable: 22, named), else each of
  ${XDG_STATE_HOME:-~/.local/state}/syncthing/config.xml and ${XDG_CONFIG_HOME:-~/.config}/syncthing/config.xml that
  exists. A config that exists but cannot be read, does not parse, or whose root is not <configuration> fails closed
  (22, named): a synced root it may list cannot be ruled out. No config at all: one warning line, built-in roots only.

Making the dir: refused (22, nothing made) when the result is under a synced root. Below <state>, each of lane-work,
<lane>, <task> is opened relative to its parent's descriptor with O_NOFOLLOW, so a symlink there (to a synced tree
or anywhere else) is refused, and a component swapped for a symlink during the walk is refused too. A dir this call
makes is 0700. A dir that already exists must be a plain dir owned by the caller with no group or other bits: else 22
(it is never chmodded). After the walk the result is resolved again and must still be <state>/lane-work/<lane>/<task>
and outside every synced root.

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
import xml.etree.ElementTree as ET

NAME = re.compile(r"[a-z0-9][a-z0-9._-]{0,63}")


class Refuse(Exception):
    pass


def home() -> str:
    return os.path.expanduser("~")


def xdg(var: str, default: str):
    v = os.environ.get(var, "")
    if not v:
        return os.path.join(home(), default)
    if not os.path.isabs(v):
        return None
    return v


def resolve(p: str) -> str:
    """The path the filesystem walks: symlinks resolved in order, '..' applied after them (os.path.realpath on the
    path as given, never abspath first), a missing tail kept as written."""
    return os.path.realpath(p)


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
        if os.path.isabs(p):
            out.append(p)
    return out


def synced_roots(state_home: str | None) -> list[str]:
    roots = [os.path.join(home(), "Projects"), os.path.join(home(), ".claude")]
    override = os.environ.get("LANE_WORKDIR_SYNCTHING_CONFIG")
    if override:
        roots += read_config(override)          # missing or unusable: refused (read_config names it)
    else:
        cfgs = []
        if state_home:
            cfgs.append(os.path.join(state_home, "syncthing", "config.xml"))
        conf_home = xdg("XDG_CONFIG_HOME", ".config")
        if conf_home:
            cfgs.append(os.path.join(conf_home, "syncthing", "config.xml"))
        found = [c for c in cfgs if os.path.lexists(c)]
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
        finally:
            os.close(fd)
    finally:
        os.umask(old)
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
    state_home = xdg("XDG_STATE_HOME", os.path.join(".local", "state"))
    try:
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
        if state_home is None:
            raise Refuse("XDG_STATE_HOME is not an absolute path")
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
