# lane-relaunch: --dry-run --as-if-down and a persistent run log

**Suite:** `tests/test-lane-registry.sh` (a new block after the lock test) and `tests/perturb-lane-registry.sh` (+11 mutants).

**Why:** the boot relaunch unit is enabled on the fleet host, but its last journal run is weeks old and the host has not booted
since. A plain `--dry-run` stops at "already running" for every live lane, so with the lanes up it proves nothing about what a
boot would do. And a boot run leaves its lines only in the journal, which rotates.

**Change:** `scripts/lane-relaunch.sh --dry-run --as-if-down` runs every check except "alive" and prints, per lane, would-relaunch
or skipped-why, followed by what is there now (`[now: running|session without Claude|down]`). `--as-if-down` without `--dry-run`
is refused (exit 22). Every run appends its lines to `LANE_RELAUNCH_LOG` (default `~/.claude/state/dreamteam/lane-relaunch.log`),
each stamped with the host and the mode (`boot`, `hand`, `dry`, `dry-as-if-down`), with a start line, an end line carrying the
exit, and the refusals (bad arguments, the lock held). A log that is a symlink or not ours is never written through (the run
goes on). Over 1 MiB the log is renamed to `.prev` (one generation) before the next line.

**Pins:** the control (lanes up, plain dry run: already running); as-if-down output per lane with the now-note, nothing started
or typed, exit as the real run's; a session of the lane's name with no Claude in it; as-if-down alone 22; the run log's boot
run (start, lane line, end with exit), mode names, a refusal before the loop, a locked-out run (one refused line, no start
line), a symlinked log not written through, rotation at 1 MiB.

**Red first:** the new block against main's script: 8 failed (`r1-suite-old.log`); against this one: 182 passed, 0 failed. The 11
new mutants (`ONLY='^(as-if-down|run log):'`) each turn the suite red; counts are in the PR's gate comment.

**Not covered:** a boot run of the real unit (the proof is a dry run on the fleet host after merge); concurrent writers to the
run log beyond the relaunch lock; a log on a full disk.

**Order:** Flow row 86d17e27 (Sen 2026-12-22 06:0x: the PR as proposed, xreview once, proof run on the fleet host).
