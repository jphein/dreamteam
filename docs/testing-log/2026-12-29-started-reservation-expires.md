# A started reservation expires with its process (Flow 8b609761; Sen 2026-12-29 09:29)

Why: on 2026-12-29 serialhub's mem-gate refused every spawn over 18 STARTED reservations of 12-24/12-25 (13500 MiB).
A started record had no expiry, and the pid in its file name is the gate hook's own, gone at once.

- `tests/test-gates.sh` rows P1 to P10 (`DREAMTEAM_RESV_PROC` is the /proc seam; real `sleep` processes for live and
  dead): `start --pid` records the pid and its start time (/proc stat field 22) as fields 8 and 9; a live process is
  kept and counts; a gone process is reaped by the next gate read with ONE log line in `reaped.log` (a second read adds
  none) and its id goes into the seen-set; a pid reused by another process (another start time) is reaped, the reason
  named; the same pid and start time is kept; a comm holding `) ` cannot shift the field (P5b); an unreadable stat is
  kept, counted and reported in `kept.log`; legacy started records (5 and 7 fields, no pid) are read, kept, counted and
  reported once; a nine-field record works with `session` and `stop`; a pid without its start time, or a non-numeric
  one, is malformed; `start-hook` records the agent process (seam `DREAMTEAM_RESV_AGENT_PID`); the mem-gate run reaps a
  dead lane's record and admits that session's next spawn (P10).
- `tests/test-gpu.sh`: the shared record rule reads nine fields in both the helper and the GPU probe (a nine-field
  started record counts 500 in both; a pid alone, a non-numeric start time and a tenth field are errors for both).
- Red first: 369d1793 (the P rows) against the script at 120f0f5e. P3c, P5b and the test-gpu rows were added with the
  fix (P5b and P3c for the mutants `comm-first-paren` and `reap-id-not-seen`).
- Mutants: `tests/perturb-gpu-reservations.sh` gains 16 (one per rule: reap never, gone kept, reused kept, unreadable
  reaped, no pid reaped, kept not reported, reported every read, reap after the sum, reap unlogged, reap id not seen,
  start records no pid, wrong stat field, first paren, pid alone accepted, hook passes no pid, probe reads seven
  fields); four older ones re-anchored on the lines this change moved. Two more were already NOT APPLIED on main
  before this change (`gate-reserved-slots-uncounted`: the line now reads `10#$NAGENTS`; `tombstone-deleted-before-append`:
  the late-start line starts with `printf`, not `if printf`) and are re-anchored too. Run by hand on a non-gate host.
- NOT covered: the walk from the hook to its `claude` ancestor on a real session (the suites use the seam); whether
  SubagentStart for an out-of-process teammate fires in the teammate's process or the lead's (then the record lives as
  long as the lead); an in-process sub-agent that crashed inside a live session is still released by hand only.

## Round 1 (#857 Oracle, CHANGES)

- **P11, P11b: the real walk, no seam.** A copy of bash named `claude` runs `start-hook` through `/bin/sh -c`, with
  `DREAMTEAM_RESV_AGENT_PID` and `DREAMTEAM_RESV_PROC` unset. Field 8 is that process and field 9 its start time; when it
  ends, the next gate read reaps the record. Mutant `walk-never-matches`.
- **P12: inside a reap, the id goes into the seen-set before the `rm`.** The records directory is made read-only, so
  the reap's `rm` fails, and the id must already be in the seen-set. Mutant `reap-rm-before-seen`. Skipped as root, like P6.
- **P13 to P13e: `release-legacy <epoch> [--dry-run]`.** Records from before this change have no pid and are kept by the
  rule, so the 18 stuck records would not clear on deploy. The verb is run by hand once at the deploy. It releases the
  STARTED records with no pid that started before the time, each like a reap: one reaped.log line, the id into the
  seen-set, then the `rm`.
  - Rows: the dry run names them and changes nothing.
  - It never touches a record with a pid, an unstarted record, or one started after the time.
  - A second run releases nothing.
  - The gate then counts the three it kept.
  - A future, missing, malformed or negative time is refused with exit 2.
  - Mutants: `legacy-releases-pid-records`, `-releases-unstarted`, `-ignores-time`, `-future-time-accepted`,
    `-dry-run-releases`, `-release-unlogged`, `-id-not-seen`.
- Red at 5d91ae30 (tests only, script at f6b86122): 195 passed, 4 failed (P13, P13b, P13c, P13d). P11, P12 and the P13e
  refusals pass on the old script by design: the walk and the order were already right, and an unknown verb also exits
  2. Their proof is the mutants.
- `tests/perturb-gpu-reservations.sh` gains `PERTURB_ONLY=<ERE>`, which runs only the mutants whose names match.
