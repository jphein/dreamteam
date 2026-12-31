# heavy-run.sh: a job held by its lane cap no longer reads "waiting for memory" (2026-12-30)

**Suite:** `tests/test-heavy-run-lane-cap.sh`, case 11b. Mutants: `tests/perturb-heavy-run-lane-cap.sh` (L24-L30 are new).

**What was wrong:** a ticket set aside by its lane cap was written with the memory mark, so every waiting line, `--probe` and `--queue` listed it as "waiting for memory: ... floor=6144MB". A host with 21 GB available looked short of memory while its small slot was held by the load limit, and the first fix proposed was for a memory check that was right.

**Change:** the mark says why the ticket is set aside. A lane-cap waiter is listed as "N waiting for its lane cap: who=... since=...", and `--queue --json` has `lane_cap` beside `memory`. The mark's first word is the same as before, because an older copy of the script still running on the host reads only that word.

**Not covered:** a waiter started by an older copy keeps the old label until it ends. A job that holds a slot while the host is over the load limit is still listed as the holder; its own log says `admission: ... over the cap`.
