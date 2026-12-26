# watch-once.sh: a dated per-host mute for the squire host-down line (2026-12-25)

**Order:** friction row e92c82e (Sen 12-25 04:06, ordered 04:10); xreview #678 rounds 1 to 3, MERGE-AFTER-FIXES each time,
every finding taken. While a host sleeps, the squire loop of `sen-watch.sh` prints `[squire] squire-watch: ssh <host> failed
HH:MM` every ~90 s. The time makes each line new, so the dedupe never holds it, and the muted list
(`scripts/watch-once.muted`) takes only `[check-fail] CHECK <name>` lines: the lead's watch ended on a known state every
time. PR #678.

**Suite:** `tests/test-watch-once-host-mute.sh` (new, 55 checks: cases 1-20 and 22-56; 21 is retired), the harness shape of
`test-watch-once-dedupe.sh`: the script runs whole from a copy of the tree under test, `sen-watch.sh` is a stub printing
`$STUB_LINES` (`SLEEP n` sleeps, `CLOCK e` moves a fake clock that `WATCH_ONCE_DATE` reads), a private `SEN_WATCH_STATE`
per case, fixture hosts `hostA` to `hostD`. Lock cases use handshakes, not fixed sleeps, and a handshake that fails fails
the case: a holder takes the directory lock and touches a ready marker; the test then looks for `flock -w N <fd>` among the
DESCENDANTS of that run's own process (never another watch's waiter) before it releases the holder with a go marker; holder
and run are released and reaped whatever happened. It pins:
- a muted host's down lines do not end the watch; they go to stderr with ` (muted)` and the exit summary counts them per
  host (1, 2); a mute that holds leaves its file alone (3); with no mute the line ends the watch (4, control).
- the date: an expired record is never loaded (its line alerts with no "expired" note: 5, env 18), tomorrow's holds (6);
  it is checked at every down line by the clock, so a watch started before midnight with that day's mute alerts on the
  first down line after midnight (25; before midnight it holds, 26); per host the latest date wins, across midnight (35).
- calendar dates with an exact round trip, file and env forms: month 13, day 32 and 2026-02-29 mute nothing, 2028-02-29
  mutes (27-34; the fake clock is 2026-01-01, so a shape-only check would take all four); the four-digit-year shape: an
  expanded year mutes nothing with this host's date (52) and with a `date` that round-trips it unsigned (53, a PATH stub).
- per host and exact: another host alerts (7), `hostAB` is not muted by `hostA` (8), a line quoting a down line prints (9).
- conservative invalidation (not proof that the host answered): any other `[squire]` line drops every host mute and is
  itself the event (10), the next down line alerts (11), a squire line the watch skips drops them too (24); more than
  `WATCH_ONCE_HOST_GAP_SECS` of a run with no down line from a muted host drops its mute at its next down line, which
  alerts (12; within the gap it holds, 13), a quiet start counts (14), at the end of a run too (15; a short run keeps it,
  16), per host, from each host's own last down line (23).
- the file after a drop: only the dropped hosts' UNDERSTOOD records go; comments, other hosts, an unknown record, an
  impossible date and a valid date followed by words are kept byte for byte (36), an unterminated last line stays
  unterminated and an empty line stays (49); when the unterminated last line is the record removed, every kept line keeps
  its newline (54), and a file of only that record (55) or an empty file (56) ends empty; each compared with `cmp`.
- the rewrite: a symlinked mute file or state dir is read and never rewritten (37, 38), also when the link is swapped in
  while the rewrite waits for the lock (43, 44: the check is made again under it); the temp file is an exclusive `mktemp`
  in the same dir, so a symlink pre-placed at the old fixed temp name and its target are untouched (39); a held lock is
  waited for `WATCH_ONCE_HOST_LOCK_SECS`, then the rewrite is given up and named (40); a record added under the lock while
  the rewrite waits survives, since the file is re-read under it (41: the supported procedure); a temp file that cannot be
  made (a 250-character name) is named (42); a failure after the read, at the mode copy, at the write and at the rename
  (`WATCH_ONCE_HOST_FAULT`) keeps the original bytes, is named on stderr by THAT step's own message (one failure line) and
  leaves no temp file (45-48; "no temp file" holds when the unchecked `rm -f` succeeds). Case 43's bytes would hold
  without the under-lock check too (the re-read refuses a link by itself), so only its diagnostic shows that check; case
  44 (a swapped directory) is the rewrite only that check stops.
- a NUL byte is out of contract: such a file is not read, so its records mute nothing (51), and is never rewritten when an
  env mute is dropped (50).
- the forms: env `host:date` comma list (17), a malformed entry mutes nothing (19), `SEN_WATCH_MUTED_HOSTS_FILE` (20); the
  script's other mode loads no host mute, so a long run there never drops one (22).

**Red first:** against main's script 16 passed, 25 failed of the round-1 suite (main has no host mute and no clock seam);
against the round-0 head a5ac385, 30 passed, 11 failed of it. The round-2 suite against the round-1 head 53ae437b: 41 passed,
11 failed (40 and 42 on the new wording only, 43-51); 52 and 53 pass there, since the shape check was already in place
(they are there for the H15 mutant). The round-3 suite against the round-2 head 0ac34345: 54 passed, 1 failed (54); 55 and
56 are boundaries that already held, and the handshake and step-message checks tighten cases that passed there. With the
change, 55/55; `test-watch-once-dedupe.sh` 56/56.

**Mutants:** `tests/mutants-watch-once-host-mute.py` (49, one per rule; two carry two edits), run by
`tests/perturb-watch-once-host-mute.sh` (NOT APPLIED, no change, BUILD ERROR and SURVIVED fail it). Its docstring states
which kills are on a diagnostic rather than the named destruction (H32, H35 at case 43) and adds H49, both file-symlink
refusals removed, which case 37 kills on bytes. Counts are on the PR.

**NOT covered, and the contract's limits:** the live squire loop (`sen-watch.sh`, unchanged) prints nothing when the host
answers, so the mute is dropped on conservative evidence, not proof: another squire line (it shows that the squire host's
ssh worked, and drops the other hosts' mutes too), or silence past the gap (which a stalled or dead loop also gives);
either way the cost is an extra alert, never a hidden one. Only writers that take the directory lock are protected: a
plain `echo >>` that lands after the re-read can be lost at the rename (the supported procedure is in the script header:
`flock "$SEN_WATCH_STATE" sh -c '... >> .../watch-once-host-muted'`). No fsync: the rename is atomic, not crash-durable.
The trusted boundary: the state dir's ancestors are the user's; the dir and the file are checked before and after the
lock, but bash has no directory-relative operations, so a same-user swap between the second check and the rename is out
of scope. A watch killed by a signal skips the end-of-run check (the date is then the backstop). An env mute is the
caller's: a drop clears it for the rest of that run only.
