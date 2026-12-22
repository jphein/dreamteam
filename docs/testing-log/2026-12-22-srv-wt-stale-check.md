# 2026-12-22 — CHECK srv-wt-stale (Flow row f68b1730, Sen 13:3x)

**Suite:** `tests/test-srv-wt-stale.sh` (new) for `scripts/srv-wt-stale-check.sh` and `scripts/lib/srv_wt_stale.py`;
mutants in `tests/perturb-srv-wt-stale.sh` (by hand).

**Why:** a lane host's root reached 96 % with 76 GB of gate clones and bundle extracts under `~/srv/wt`. prune-nights
may not touch most of them (no remote, no `.git`), and they belong to the lanes that made them. The CHECK lists the
big, quiet, regenerable ones per owner each week; it never deletes.

**What it pins** (a fixture base, a made-up `/proc`, a fixture lane list and owner map, a private checks dir):
- listed: a dir over the floor, quiet for the period, no process in it, no lane cwd in or around it, with its owner
  from the origin repo first (even when a name prefix names another lane), then the longest owner-map key at a word
  boundary (`site-…` yes, `sitex-…` no), else `unresolved`; the count per owner is in the line;
- not listed: under the floor, a recent change of the dir or of a direct entry, a process cwd in it, an open file in
  it, a lane cwd inside it, a lane cwd that holds the whole base, a dot dir, a symlink;
- the lane cwd is the record's FIFTH column, never the whole line (the bug of the 12-22 dry-run script);
- unknown is never ok: no lane list and no process table are fails, a bad setting is a fail, and a measurer that prints
  nothing is a fail; no owner map still lists (everything unresolved, said in the line); no base is ok with an empty list;
- nothing under the base changes across every run (a listing of names, types, sizes, times and link targets);
- the line has three segments and the host's name (none on familiar); the JSON sidecar carries this run's list as
  items, and none on a fail (not last week's);
- the units verify and the timer is weekly; `docs/CHECKS.md` has the row.

**Red first:** without the scripts the suite is red (no script). Mutants: 22, every one red, 0 not applied. One
mutant was retired as equivalent: dropping the symlink rule alone stays green because `du -skx <link>` measures the link
(0 KiB) and the size floor keeps it out; the note is in the perturb file.

**On the lane host (12-22 15:5x):** suite 43/0 and the 22 mutants red through the queue. Live and read-only against
the real tree (831 entries, list to a scratch path, no check line): `warn`, 5 dirs, 5.6 G, in 5 s. Owners from the
real map: a site clone by its origin's owner-map row, a prefix match, and two "unresolved" (one dir with no origin, one
worktree whose `.git` pointer leads into a tree that does not sync `.git`).

**Not covered:** a change deeper than the direct entries of a dir is not seen as recent (no full walk for times; the
size pass already walks every tree with `du`); a process of another user is not seen (its `/proc` entries cannot be
read); a lane registered only on another host is not seen as a lane here (registries are per host).
