- **tests/test-gate-stage.sh** (22 checks, new): `scripts/gate-stage.sh` stages a gate job dir on a lane host from a git
  bundle and reads it back; it never submits. Friction row 2026-12-15 11:33 (a suite cloned from GitHub on a gate host
  with no read path timed out; every lane has since staged by hand).
  - Stubs: ssh runs the remote command here in a fake home; scp copies HOST:PATH into it. Two knobs: ssh down, and a
    job.sh altered in transit.
  - Pinned:
    - a clean stage: mode 700; exactly the bundle (`--bundle-as`), job.sh and sha; the far bundle clones to the head and
      carries the base ref; the local temp dir is gone; no heavy-run or systemd-run in any ssh command;
    - an existing far dir is never reused (exit 3, its files untouched);
    - refused input, with no far dir made (exit 5): a job that does not name the head, no `--ref` tipped at the head,
      bash -n failing, a short sha;
    - a read-back miss (exit 4): the diff is said, and the dir this run made is removed;
    - ssh down (exit 6);
    - bad `--name`, `--bundle-as job.sh` and a `--host` with a `;` (22).
  - Red first: with no script, 3 passed (the vacuous negatives) and 19 failed.
  - Mutants, one per rule, each on a copy: dir reused, job head unchecked, ref tip unchecked, no bash -n, read-back
    ignored, no undo on a miss, dir not 700, short sha accepted. 8 applied, 8 red.
  - Not covered: a real ssh/scp to a lane host (stubbed here). The rsync-or-refuse rule for `heavy-run --detach --host`
    (row 2026-12-21 08:01) stays open, but a dir staged by this script is always fresh, so it cannot hold an older
    run's files.
