# lane-relaunch: --dry-run --as-if-down and a persistent run log

**Suite:** `tests/test-lane-registry.sh` (a new block after the lock test) and `tests/perturb-lane-registry.sh` (+27 mutants).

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

**xreview round 1 (6 findings, fixed):** the append moved to `scripts/lib/runlog_append.py`, its own process: the directory chain
checked by `trusted_path.py`'s rule, one `O_NOFOLLOW` open and an fstat of what was opened, a `<log>.lock` around rotation and
append, `.prev` checked before the rename, SIGXFSZ ignored; the parked and `--only` lines carry the now-note. Pinned: a symlinked
ancestor, a directory others can write, `.prev` as a directory and as a link to one, a small `ulimit -f`, the lock held then free.

**xreview round 2 (4 findings, fixed):** a refused record's line carries the now-note (down, running, a session without Claude);
a short write is truncated back and counts as not written (pinned by a write that crosses `ulimit -f` mid-line, then a clean
next line); the 4096-byte cut never splits a character; C0, DEL, C1 (U+0085), U+2028 and U+2029 are dropped and a non-UTF-8 byte
of the argument becomes U+FFFD (pinned on the helper directly).

**xreview round 3 (3 findings, fixed):** `--only` with a name that is no lane of this host (a typo, another host's lane)
exits 1 and says so, never "no lane is registered"; a log or lock that others can write (a group or other write bit, or an
extended ACL on the opened file, or an ACL that cannot be read) is refused; the 8 mutants this PR had left stale (`echo` became
`say`, the alive and session checks moved under `--as-if-down`) are repointed. 14 mutants of the full runner were already
NOT APPLIED on main (hook, alive, env file, `--dry-run`, brief); they are not this PR's and stay as they are.

**Red first:** the new block against main's script is red and against this one green; 27 mutants (`ONLY='^(as-if-down|run log):'`)
each turn the suite red. Counts per run are in the PR's gate comments.

**Not covered:** a boot run of the real unit (the proof is a dry run on the fleet host after merge); a writer that does not
take `<log>.lock`; a log on a full disk (the short-write path is pinned with a file size limit instead).

**Order:** Flow row 86d17e27 (Sen 2026-12-22 06:0x: the PR as proposed, xreview once, proof run on the fleet host).
