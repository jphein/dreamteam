#!/usr/bin/env python3
"""lane_workdir.py: the reader behind scripts/lane-workdir.sh (Flow 6d0bc531).

A lane's per-run working state (gate comments, PR bodies, ship stages, bundles, payloads) is rewritten every few
minutes. Written into a Syncthing'd tree, every rewrite is copied to every other host. This gives each lane and task
one directory outside every synced tree:

  lane-workdir.sh <lane> <task>   print ${XDG_STATE_HOME:-~/.local/state}/lane-work/<lane>/<task> and make it (0700,
                                  the lane dir too); idempotent
  lane-workdir.sh --check PATH... 0 when no PATH is under a synced root; 22 naming the first that is

Names: a lower-case letter or digit, then up to 63 of a-z 0-9 . _ - (no slash, no leading dot or dash).
Synced roots: every folder path in the local Syncthing config (LANE_WORKDIR_SYNCTHING_CONFIG, else
${XDG_STATE_HOME:-~/.local/state}/syncthing/config.xml and ${XDG_CONFIG_HOME:-~/.config}/syncthing/config.xml), plus
~/Projects and ~/.claude always. A config that cannot be read is named once on stderr; the built-in roots still apply.
Paths are compared after resolving symlinks; a path that does not exist yet is judged by its nearest existing parent.
Exit 0 ok · 22 a bad argument, a bad name or a synced result (nothing made) · 3 the directory could not be made.
"""
from __future__ import annotations

import os
import re
import sys
import xml.etree.ElementTree as ET

NAME = re.compile(r"[a-z0-9][a-z0-9._-]{0,63}")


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
    """realpath of p, judged by its nearest existing parent when p does not exist yet."""
    p = os.path.abspath(p)
    rest = []
    while not os.path.lexists(p):
        parent = os.path.dirname(p)
        if parent == p:
            break
        rest.append(os.path.basename(p))
        p = parent
    return os.path.join(os.path.realpath(p), *reversed(rest))


def synced_roots(state_home: str | None) -> list[str]:
    roots = [os.path.join(home(), "Projects"), os.path.join(home(), ".claude")]
    cfgs = []
    if os.environ.get("LANE_WORKDIR_SYNCTHING_CONFIG"):
        cfgs.append(os.environ["LANE_WORKDIR_SYNCTHING_CONFIG"])
    else:
        if state_home:
            cfgs.append(os.path.join(state_home, "syncthing", "config.xml"))
        conf_home = xdg("XDG_CONFIG_HOME", ".config")
        if conf_home:
            cfgs.append(os.path.join(conf_home, "syncthing", "config.xml"))
    for c in cfgs:
        if not os.path.exists(c):
            continue
        try:
            folders = ET.parse(c).getroot().findall("folder")
        except (OSError, ET.ParseError) as e:
            print(f"lane-workdir: cannot read the Syncthing config {c} ({e.__class__.__name__}); "
                  "only ~/Projects and ~/.claude are known synced roots", file=sys.stderr)
            continue
        for f in folders:
            p = (f.get("path") or "").strip()
            if p.startswith("~"):
                p = os.path.expanduser(p)
            if os.path.isabs(p):
                roots.append(p)
    return [resolve(r) for r in roots]


def under(p: str, roots: list[str]):
    rp = resolve(p)
    for r in roots:
        if rp == r or rp.startswith(r.rstrip("/") + "/"):
            return r
    return None


def main(argv: list[str]) -> int:
    if argv and argv[0] in ("-h", "--help"):
        print(__doc__.strip())
        return 0
    state_home = xdg("XDG_STATE_HOME", os.path.join(".local", "state"))
    if argv and argv[0] == "--check":
        paths = argv[1:]
        if not paths:
            print("lane-workdir: --check needs at least one path", file=sys.stderr)
            return 22
        roots = synced_roots(state_home)
        for p in paths:
            r = under(p, roots)
            if r:
                print(f"lane-workdir: {p} is under the synced root {r}: per-run working state goes in "
                      "lane-workdir.sh <lane> <task>", file=sys.stderr)
                return 22
        return 0
    if len(argv) != 2:
        print("usage: lane-workdir.sh <lane> <task> | --check PATH...", file=sys.stderr)
        return 22
    for n in argv:
        if not NAME.fullmatch(n):
            print(f"lane-workdir: {n!r} is not a lane or task name (a-z or 0-9 first, then a-z 0-9 . _ -, 64 at most)",
                  file=sys.stderr)
            return 22
    if state_home is None:
        print("lane-workdir: XDG_STATE_HOME is not an absolute path", file=sys.stderr)
        return 22
    lane, task = argv
    d = os.path.join(state_home, "lane-work", lane, task)
    r = under(d, synced_roots(state_home))
    if r:
        print(f"lane-workdir: {d} would be under the synced root {r}: nothing made", file=sys.stderr)
        return 22
    try:
        old = os.umask(0o077)
        try:
            os.makedirs(d, exist_ok=True)
        finally:
            os.umask(old)
        for p in (os.path.dirname(d), d):
            os.chmod(p, 0o700)
    except OSError as e:
        print(f"lane-workdir: cannot make {d} ({e.strerror})", file=sys.stderr)
        return 3
    print(d)
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
