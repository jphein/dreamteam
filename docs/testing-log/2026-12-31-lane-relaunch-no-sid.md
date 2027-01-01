# lane-relaunch.sh: a record with no session id is started fresh (2026-12-31)

**Suite:** `tests/test-lane-relaunch-no-sid.sh` (22 rows, new). Friction row 2026-12-30 16:46: after a cold boot two registered, unparked lanes were skipped with "no session id recorded" and stayed down for two hours.

**What it pins:** such a lane starts with no `--resume`, in its directory and on its model; its line and its brief say nothing was resumed; the note never reaches the next lane; a second run starts nothing; `--dry-run`, `--as-if-down` and the `--only` cron dump work as for a resumed lane. Never fresh: a session id that cannot be resumed, a missing directory, a parked lane, a tmux session of that name without Claude; and, since the review of PR 894, a lane whose directory already holds an interactive Claude that no other record's session id explains (`lane-registry.sh indir`): it may be the lane itself, running in a tmux session its record does not name.

**Red first:** 1 passed, 11 failed on the old script; of the 10 rows added after the review, 5 failed before the directory check, the other 5 pin what it must leave alone and the order of the model and host refusals. `tests/test-lane-registry.sh` had one row that pinned the old skip; the lane with no id moved from there to this suite.

**Mutants:** eleven `nosid:` and six `indir:` mutants in `tests/perturb-lane-registry.sh`, which now runs this suite too (first, it is the shortest). Two older mutants were repointed at the changed lines.

**By hand:** `tests/probe-lane-relaunch.sh` (a real tmux on a private socket) was red on main, 11 bad: its stand-in drew no input frame and was not a program named `claude`, which the box reader and `alive` have asked for since. Repaired, with a no-session-id case: 26 ok, 0 bad.

**Not covered:** the row also says CHECK lane-liveness did not report the two lanes. The check does name a registered lane that is down, session id or not (`test-lane-registry.sh`, and the red run here), so that part is about whether its timer runs on that host, not about this code. Nine other mutants in the perturb file no longer find their text on main; they are left as they are. A lane with no session id that runs where its record does not say, in the tmux session AND in the directory, is still not seen.
