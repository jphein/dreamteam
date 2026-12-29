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
