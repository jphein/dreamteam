# 2026-12-29 — lane registry: sid_of's own guards, a lane's /clear; pr-merge: two stamp nits

Order: ORD-W2-1218 (teamclaude lead), four Flow rows: da151ab1 and cc41c02a (dt#695 Oracle r2, comment 8132862628),
fde5df37 and 0817fe8f (dt#837 Oracle r1, comment 8180208609).

## tests/test-lane-registry.sh

- **sid_of alone (da151ab1).** The reviewer removed four guards in `sid_of` (the open descriptor's owner, that it is a
  regular file, the 64 KiB cap, the session id's shape) and each one left the suite green: the reader
  (`lib/session_meta.py`) refuses most of the same things after them. The new block runs `sid_of` by itself (the function
  as the script defines it), with the reader replaced by one that prints any id it is given. Each guard is then the only
  thing that refuses:
  - a descriptor that reads as another user's (a `stat` stub, since a test cannot chown);
  - a directory in the file's place;
  - a FIFO (refused before the open, which would block; 5 s limit);
  - a file over 64 KiB, with exactly 64 KiB as the control;
  - five id shapes that are not a lowercase uuid.

  The control shows the answer comes from the stand-in reader.

  The regular-file guard could not be reached before: a path test (`[ -f ]`) came first. Now only a symlink and a FIFO are
  refused by name, and the open descriptor decides.
- **/clear (cc41c02a).** /clear gives the same Claude process a new session id, and the record kept the old one. So
  `alive` read a guest lane down, and the relaunch resumed the old session as a second Claude.
  - New SessionEnd half: `record --hook-end`. On reason `clear` from the lane's own interactive Claude, it writes a marker
    `$XDG_RUNTIME_DIR/dreamteam-lane-clear/<pid>` holding the start time, the lane and the old id, for the one record of
    this host that names the old id.
  - `record --hook` at source `clear` takes the marker when the pid AND its start time are its own Claude's, and the
    record still names the old id. It then records the new id, the pane and the directory. A new session with no
    transcript yet is accepted at source `clear`, as at `startup`.
  - Rows: the record follows, `alive` reads it alive, the relaunch says already running, and the marker is taken.
  - Controls, each leaving the record as it was:
    - another Claude process with the same start time but another pid;
    - the pid reused, with another start time;
    - a SessionEnd for `logout`;
    - a headless run;
    - a record changed between the two hooks.
  - Wiring: hooks.json runs `record --hook` at `startup|resume|clear` and `record --hook-end` once at SessionEnd.

## tests/test-pr-merge-stamp.sh

- **fde5df37.** An allowed_signers file that is not the repo's own (by realpath) is named on every run:
  "stamp gate: the allowed_signers file is NOT the default one: …". The control is the repo's own file spelled another
  way, which gets no such line.
- **0817fe8f.**
  - `sig_ok`'s temp dir is made in `$XDG_RUNTIME_DIR`. With TMPDIR unset, every signature check's directory (an
    ssh-keygen spy logs `-s`) is under it, and it is removed.
  - No XDG_RUNTIME_DIR fails closed with exit 3, naming it, and makes no temp dir anywhere.
  - `run()` now gives every run its own XDG_RUNTIME_DIR, and checks it is left empty.

## Red first

The red commit holds only the tests and runs against main's scripts:
- test-lane-registry: 316 passed, 4 failed (the three /clear rows and the wiring row);
- test-pr-merge-stamp: 3 FAILED.

The sid_of rows pass at base by design (the guards are there); removing any guard is what turns them red, which is the
mutants' job.

Mutants:
- `tests/perturb-lane-registry.sh` gains 15: the five sid_of guards, eight /clear rules, and two hooks.json lines.
- `tests/perturb-pr-merge.sh` gains M70–M73.

## Not covered

- Real Claude Code was not run. That SessionEnd(clear) runs before SessionStart(clear) in the same process, and that the
  sessions file names the new id after /clear, are the design's premises, not measured here.
- Without XDG_RUNTIME_DIR, or `DREAMTEAM_LANE_CLEAR_DIR`, there is no marker, and a /clear keeps the old id as before.
- A lane's own-session /clear with no marker is still recorded by the old path (pane check), now that `clear` is in the
  matcher.
