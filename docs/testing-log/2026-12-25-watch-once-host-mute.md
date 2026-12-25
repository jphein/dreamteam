# watch-once.sh: a dated per-host mute for the squire host-down line (2026-12-25)

**Order:** friction row e92c82e (Sen 12-25 04:06, ordered 04:10). While a host sleeps, the squire loop of `sen-watch.sh`
prints `[squire] squire-watch: ssh <host> failed HH:MM` every ~90 s. The time makes each line new, so the dedupe never
holds it, and the muted list (`scripts/watch-once.muted`) takes only `[check-fail] CHECK <name>` lines: the lead's watch
ended on a known state every time. PR: branch `fix/watch-once-host-mute` (draft).

**Suite:** `tests/test-watch-once-host-mute.sh` (new, 24 cases), the harness shape of `test-watch-once-dedupe.sh`: the
script runs whole from a copy of the tree under test, `sen-watch.sh` is a stub printing `$STUB_LINES` (`SLEEP n` lines
sleep instead), a private `SEN_WATCH_STATE` per case, fixture hosts `hostA` and `hostB`. It pins:
- a muted host's down lines do not end the watch; they go to stderr with ` (muted)` and the exit summary counts them per
  host (1, 2); a mute that holds leaves its file alone (3); with no mute the line ends the watch (4, control).
- the date: yesterday's mute alerts, tomorrow's holds (5, 6); the env form too (18).
- per host and exact: another host alerts (7), `hostAB` is not muted by `hostA` (8), a line quoting a down line prints (9).
- the host answering clears the mute: any other `[squire]` line (only a squire ssh that worked prints one) clears every
  host mute, drops their lines from the file and keeps its comments (10), and the next down line alerts (11); a squire
  line the watch skips (Steward bookkeeping) clears too, and a down line later in that run alerts (24).
- the gap: a down line after a quiet spell longer than `WATCH_ONCE_HOST_GAP_SECS` in this run alerts and clears (12),
  within the gap it holds (13, control); a quiet start counts (14); a run quiet past the gap clears at its end (15), a
  short run keeps it (16, control); per host, from each host's own last down line (23).
- the forms: env `host:date` comma list (17), a malformed entry mutes nothing (19), `SEN_WATCH_MUTED_HOSTS_FILE` (20); an
  unwritable mute file is named on stderr and the answer still stands for the run (21); the script's other mode loads no
  host mute, so a long run there never clears one (22).

**Red first:** on main's script 12 of 24 fail (1, 2, 6, 7, 10, 12, 13, 15, 17, 20, 21, 23); the rest pass vacuously there
(nothing is muted). With the change, 24/24.

**Mutants:** `tests/mutants-watch-once-host-mute.py` (23, one per rule), run by `tests/perturb-watch-once-host-mute.sh`
(NOT APPLIED, no change, BUILD ERROR and SURVIVED fail it). Counts are on the PR.

**NOT covered:** the live squire loop (`sen-watch.sh`, unchanged): it prints nothing when the host answers, so the answer
is read from another squire line or from a quiet spell longer than the gap while the loop runs; a watch killed by a
signal skips the end-of-run check (the date is then the backstop). The gap assumes one squire loop turn is well under
`WATCH_ONCE_HOST_GAP_SECS` (default 300 s; a turn is ~70-90 s); a squire loop that died reads as an answer, which alerts
(the safe side). An env mute is the caller's: an answer clears it for the rest of that run only. `test-watch-once-dedupe.sh`
was not rerun for this PR.
