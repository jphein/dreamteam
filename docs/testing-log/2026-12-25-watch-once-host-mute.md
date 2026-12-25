# watch-once.sh: a dated per-host mute for the squire host-down line (2026-12-25)

**Order:** friction row e92c82e (Sen 12-25 04:06, ordered 04:10); xreview #678 round 1 MERGE-AFTER-FIXES (six findings,
all taken). While a host sleeps, the squire loop of `sen-watch.sh` prints `[squire] squire-watch: ssh <host> failed HH:MM`
every ~90 s. The time makes each line new, so the dedupe never holds it, and the muted list (`scripts/watch-once.muted`)
takes only `[check-fail] CHECK <name>` lines: the lead's watch ended on a known state every time. PR #678.

**Suite:** `tests/test-watch-once-host-mute.sh` (new, 41 checks: cases 1-20 and 22-42; 21 is retired), the harness shape of
`test-watch-once-dedupe.sh`: the script runs whole from a copy of the tree under test, `sen-watch.sh` is a stub printing
`$STUB_LINES` (`SLEEP n` sleeps, `CLOCK e` moves a fake clock that `WATCH_ONCE_DATE` reads), a private `SEN_WATCH_STATE`
per case, fixture hosts `hostA` to `hostD`. It pins:
- a muted host's down lines do not end the watch; they go to stderr with ` (muted)` and the exit summary counts them per
  host (1, 2); a mute that holds leaves its file alone (3); with no mute the line ends the watch (4, control).
- the date: yesterday's mute alerts, tomorrow's holds (5, 6; env 18); it is checked at every down line by the clock, so a
  watch started before midnight with that day's mute alerts on the first down line after midnight (25), and holds while
  the clock stays before it (26, control); per host the latest date wins, also across midnight (35).
- calendar dates with an exact round trip, file and env forms: month 13, day 32 and 2026-02-29 mute nothing, 2028-02-29
  mutes (27-34; the fake clock is 2026-01-01, so a shape-only check would take all four).
- per host and exact: another host alerts (7), `hostAB` is not muted by `hostA` (8), a line quoting a down line prints (9).
- conservative invalidation (not proof that the host answered): any other `[squire]` line drops every host mute and is
  itself the event (10), the next down line alerts (11), a squire line the watch skips drops them too (24); more than
  `WATCH_ONCE_HOST_GAP_SECS` of a run with no down line from a muted host drops its mute at its next down line, which
  alerts (12; within the gap it holds, 13), a quiet start counts (14), at the end of a run too (15; a short run keeps it,
  16), per host, from each host's own last down line (23).
- the file after a drop: only the dropped hosts' UNDERSTOOD records go; comments, other hosts, an unknown record, an
  impossible date and a valid date followed by words are kept byte for byte (36, exact content).
- the rewrite: a symlinked mute file is read and never rewritten, and so is a file in a symlinked state dir, each named
  on stderr (37, 38); the temp file is an exclusive `mktemp` in the same dir, so a symlink pre-placed at the old fixed temp
  name (`<file>.tmp.<pid>`; `exec` keeps the pid) and its target are untouched (39); flock on the directory: a held lock
  is waited for `WATCH_ONCE_HOST_LOCK_SECS`, then the rewrite is given up and named (40, deterministic as root too), and a
  record appended while the rewrite waits is kept, since the file is re-read under the lock (41); a rewrite that fails (a
  250-character file name leaves mktemp's template over NAME_MAX, root or not) is named and leaves the file as it was (42).
- the forms: env `host:date` comma list (17), a malformed entry mutes nothing (19), `SEN_WATCH_MUTED_HOSTS_FILE` (20); the
  script's other mode loads no host mute, so a long run there never drops one (22).

**Red first:** against main's script 16 passed, 25 failed (main has no host mute and no clock seam); against the round-0
head a5ac385, 30 passed, 11 failed (10 for the wording, 25, 27, 28, 31, 32, 36-40). With the change, 41/41;
`test-watch-once-dedupe.sh` 56/56.

**Mutants:** `tests/mutants-watch-once-host-mute.py` (33, one per rule; one may carry two edits), run by
`tests/perturb-watch-once-host-mute.sh` (NOT APPLIED, no change, BUILD ERROR and SURVIVED fail it). Named equivalent, no
mutant: the date's shape check, since the exact round trip refuses everything it refuses. Counts are on the PR.

**NOT covered:** the live squire loop (`sen-watch.sh`, unchanged) prints nothing when the host answers, so the mute is
dropped on evidence that is conservative, not proof: another squire line (it shows that the squire host's ssh worked, and
drops the other hosts' mutes too), or silence past the gap (which a stalled or dead loop also gives); either way the cost
is an extra alert, never a hidden one. A watch killed by a signal skips the end-of-run check (the date is then the
backstop). An env mute is the caller's: a drop clears it for the rest of that run only. Writers that do not take the
directory lock (a plain `echo >>`) can still race the rename in its last moment.
