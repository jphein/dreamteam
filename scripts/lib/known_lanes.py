#!/usr/bin/env python3
"""dreamteam — the lane names owner-map.sh accepts as an owner (Sen 2026-12-22 14:3x: a retired lane cannot hold an owner).

    known_lanes.py <plugin root>        prints one name per line, sorted; exit 0 when at least one name was read,
                                        1 when NO source could be read (unknown: the caller refuses, never accepts)

Three sources, unioned:
  1. this host's lane registry (`scripts/lane-registry.sh list`, first column): the lanes registered HERE;
  2. the agents catalog (lexicon's agents.yaml, found as org_lookup.catalog_path() finds it): `id`,
     `current_name` and every string in the `aliases` list (a lane the agent runs as, such as luna-deadlines;
     Flow 5550c573) of every agent whose status is active (or has no status); an `aliases` that is not a list
     adds nothing;
  3. `.ownerMap.knownLanes` in config.json merged with this host's overlay (config_merge.load): the lanes that run on
     ANOTHER host, since every host's registry lists only its own lanes. A host names them in its overlay.
A source that cannot be read adds nothing; a name is a plain lane name ([a-z0-9][a-z0-9-]{0,62}) or it is skipped.
A lane that is in none of the three is not a lane any more, whatever an old line of the map says."""
import os
import re
import subprocess
import sys

NAME = re.compile(r"[a-z0-9][a-z0-9-]{0,62}")


def main(root):
    import sys as _nobc; _nobc.dont_write_bytecode = True; sys.path.insert(0, os.path.join(root, "scripts", "lib"))
    names, read = set(), 0
    try:
        out = subprocess.run(["bash", os.path.join(root, "scripts", "lane-registry.sh"), "list"], stdout=subprocess.PIPE,
                             stderr=subprocess.DEVNULL, timeout=30, check=True)
        names |= {l.split("\t")[0] for l in out.stdout.decode("utf-8", "replace").splitlines()}
        read += 1
    except (OSError, subprocess.SubprocessError):
        pass
    try:
        import org_lookup
        path = org_lookup.catalog_path()
        if path and os.path.isfile(path):
            agents = org_lookup.load(path)
            if agents:
                read += 1
                for a in agents:
                    if str(a.get("status", "active")).lower() == "active":
                        names |= {str(a.get(k, "")).lower() for k in ("id", "current_name")}
                        al = a.get("aliases")
                        if isinstance(al, list):
                            names |= {x.lower() for x in al if isinstance(x, str)}
    except Exception:
        pass
    try:
        import config_merge
        cfg, err = config_merge.load(os.path.join(root, "config.json"))
        extra = (cfg.get("ownerMap") or {}).get("knownLanes")
        if isinstance(extra, list) and not err:
            read += 1
            names |= {x for x in extra if isinstance(x, str)}
    except Exception:
        pass
    good = sorted(n for n in names if NAME.fullmatch(n))
    for n in good:
        print(n)
    return 0 if read and good else 1


if __name__ == "__main__":
    if len(sys.argv) != 2:
        print("usage: known_lanes.py <plugin root>", file=sys.stderr)
        sys.exit(22)
    sys.exit(main(sys.argv[1]))
