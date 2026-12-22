# 2026-12-22 — owner-map.sh: a retired lane cannot hold an owner (Sen 14:3x)

**Suite:** `tests/test-owner-map.sh` (section 17 new; the rest now names its lanes through the seam
`DREAMTEAM_OWNER_MAP_LANES`), mutants in `tests/perturb-owner-map.sh` (`kl:` and `kl.py:` lines; `ONLY='<regex>'`
now runs a subset). New reader `scripts/lib/known_lanes.py`.

**Why:** a lane retired on 12-15 (palace-nemotron) still held five keys of the owner map a week later, and a project
was mapped to a lane that does not own it; routing by the map sent work to nobody.

**What it pins:**
- `add` and `set` refuse a lane that is not known (exit 6, nothing written, no backup, the message names the lane);
  a lane that is only part of a known name (`realm` beside `realmwatch`) is not known; `set` to a known lane works;
- no lane name readable from any source is exit 6, never a pass;
- `check` prints each `key<TAB>lane` whose lane is unknown and exits 1; a clean map exits 0 with no output; it takes
  no argument;
- the real sources, on a throwaway root (a fixture catalog, a fixture overlay, no registry): an active catalog id and a
  catalog id with no status are known, a retired catalog id is not, a name in the overlay's `.ownerMap.knownLanes` is
  known (a name that is not a plain lane name is skipped), and with the catalog off and no overlay nothing is known;
- a seam file of only non-names is exit 6 (each seam line must be a plain lane name);
- `known_lanes.py` itself: exit 1 and no output when no source is read; the good names, sorted, exit 0 otherwise.

**Red first:** at main's `owner-map.sh` the new cases fail 7 of 94 (unknown lanes accepted, `check` is not a verb, no
names read is not refused). Suite 98/0 at the head. Mutants: the `kl:` and `kl.py:` lines, 10 of 10 red on the lane
host. A first run left two green (a seam name taken unchecked; no source still exits 0): both were missing cases, not
equivalent mutants, and the last two bullets above close them.

**Not covered:** a lane registered only on another host is known only when that host's overlay lists it (the
registries are per host); the catalog is read only when PyYAML is present (absent: that source adds nothing).
