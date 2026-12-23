# 2026-12-22 — CHECK srv-wt-stale (Flow row f68b1730, Sen 13:3x)

**Suite:** `tests/test-srv-wt-stale.sh` (new) for `scripts/srv-wt-stale-check.sh` and `scripts/lib/srv_wt_stale.py`;
mutants in `tests/perturb-srv-wt-stale.sh` (by hand).

**Why:** a lane host's root reached 96 % with 76 GB of gate clones and bundle extracts under `~/srv/wt`. prune-nights
may not touch most of them (no remote, no `.git`), and they belong to the lanes that made them. The CHECK lists the
big, quiet ones per owner each week as review candidates (the owner checks for uncommitted, unpushed or untracked work
before removing any); it never deletes.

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

**A fail says why (12-23, Flow 57001bd7).** On 12-22 19:59 a live run published `fail · the lane registry could not
be read` and nothing more: the reader's stderr went to /dev/null and its exit status was dropped, so on 12-23 the
cause could not be traced (perms, ACLs, `getent`, `getpwall`, a bare environment and `lane-registry.sh list`'s own
exit all read clean, and a new run gave `warn`). The fact now ends with the reader's exit status and the first line
of its stderr (`lane-registry.sh list exit 3: …`), a timeout, or the seam file's error. New cases: a failing reader
with two stderr lines (only the first shows), a silent one (`no message`), a seam file that is not there, and a
working reader as the control, on a copy of the tree with a stub `lane-registry.sh`. Suite 48/0 (45/3 against the
previous head); perturb 26 red, 0 still green, 0 not applied (four new: no reason, stderr dropped, every stderr line,
a failing reader's output used).

**Cross-model round 1 (12-23, CHANGES), fixed red-first.** (1) The stderr line was bounded, not safe: a secret, an
ESC sequence or the line's ` · ` delimiter in it reached the published fact. The fact now names only the reader, its
integer exit status and where its stderr went (`lane-registry.sh list exit 3 (its stderr is in …srv-wt-stale.err)`,
or `…, no stderr`); the stderr's first 4 KiB go to `DREAMTEAM_SRVWT_ERR` (0600, a temp file renamed over); a seam
file's error names the seam, not its path. (2) `isdir()` gave `ok` on a base that could not be stat'ed: only ENOENT is
ok now; EACCES and a base that is a file are fails. (3) du's exit status was ignored and an unknown size read as
"small": a non-zero exit, no total, a timeout or no du, and a candidate whose times or entries cannot be read now make
the run `fail · incomplete: N dir(s) … could not be measured`. (4) "regenerable: each owner removes theirs" became
"review candidates: the owner checks each for uncommitted, unpushed or untracked work before removing it", in the
header too. New cases: a stderr with a secret, ESC, ` · ` and a second line (none in the fact, all in the err file,
mode 600, still three segments); a 9000-byte stderr (4096 kept); a silent reader; a reader that hangs past
`DREAMTEAM_SRVWT_LIST_SECS=1`, and 0 refused; a fail then a success on one key in one process (the reason is
cleared); a base under a 000 dir and a base that is a file; a stub du with a partial total and exit 1, with no total,
and a working one as the control; a candidate dir at mode 000 and the same dir readable as the control. Suite 69/0
(49/20 against 14ac1152); perturb 40 red, 0 still green, 0 not applied (16 new mutants, one per change; two old ones
retired with the stderr line they mutated). No mutant for newest()'s listdir: a dir whose entries cannot be listed
also makes du exit non-zero, so the run fails either way (noted in the perturb file). Live and read-only on the lane
host (12-23 09:2x): `warn`, 5 dirs, 5.6 G; du exits 0 on every real candidate, so the new rule raises no false fail.

**Not covered:** a change deeper than the direct entries of a dir is not seen as recent (no full walk for times; the
size pass already walks every tree with `du`); a process of another user is not seen (its `/proc` entries cannot be
read); a lane registered only on another host is not seen as a lane here (registries are per host).
