# heavy-run --detach LOG, and the attached cap inside a Claude Code session (2026-12-19)

**Order:** friction row ffbb05b, the lead's order of 2026-12-19 10:5x: Claude Code's memory reaper killed every gate that ran as a
session background task that day (the lead's watches, a lane's mutant run, two gpu0 ssh gates). Ship the rule in three parts: one
line in `output-styles/lane.md`; `scripts/heavy-run.sh` refuses an attached run longer than 60 s unless `--attached` is given, with a
red test; this entry. No guard path, so the guard round cap does not apply.

**Deviation, approved (the lead, 11:0x):** the order said "on a lane host". The cap keys on `CLAUDECODE` instead, the variable Claude
Code sets in a session's shells: the reaper belongs to the session, wherever it calls from, so a session on familiar or katana is
reaped the same as one on a lane host. Outside a session nothing changes.

**Suites:**
- `tests/test-heavy-run.sh`, section 17 (new), 114 checks in all. The suite now unsets `CLAUDECODE` at the top (it runs inside
  sessions too), and its stub ssh drops `CLAUDECODE` as real ssh does. A stub `systemd-run` (seam `HEAVY_RUN_SYSTEMD_RUN`) plays the
  user manager: it logs its arguments, keeps only the `-E` variables, appends stdout and stderr to the `StandardOutput=append:` file
  and returns at once with the job still running. It pins:
  - inside a session, an attached run past `HEAVY_RUN_ATTACHED_MAX` is stopped: 124, the stop names the cap and `--detach LOG`, the
    job does not run on, and the lock is free after;
  - `--attached` lifts the cap, and with no `CLAUDECODE` there is none (negative controls, each with CMD's own status);
  - under the cap a short job keeps its status and its arguments exactly, and the limit is said once;
  - a bad cap value is 60, never no cap; `--probe` is never capped;
  - this host picked by `--host` is capped once, never twice, and `--attached` reaches its inner run;
  - a run inside a capped run (`HEAVY_RUN_CAPPED`, set by the cap for what it starts) is not capped again;
  - `--detach`: back at once (0) with the unit named; the log's last line is `heavy-run: exit N at <time>` with the job's own N; the
    unit gets PATH and `HEAVY_RUN_*`, not `CLAUDECODE` or the rest of the caller's environment; a collected user unit whose inner run
    is `--attached`;
  - refusals (22, CMD never run): a relative log, a log whose directory does not exist, `--detach` with `--attached`, `--probe` with
    either; a unit that cannot start is 75 with CMD not run.
- `tests/test-lane-style.sh`: the whole style text is pinned byte for byte, and two phrases of the new "Long jobs" line must be there
  (`never as a session background task`, `heavy-run.sh --detach LOG`). Removing the line turns it red three ways.

**Mutants:** `tests/perturb-heavy-run.sh`, 17 new (65 in all); every one applies exactly once (checked with the test run stubbed). They
cover the cap (ignored, `--attached` ignored, a capped run capped again, the default not 60, the stop not 124, the status lost under
the cap, `--probe` capped, this host capped again by `--host`) and detach (the status line lost, the environment leaking, `HEAVY_RUN_*`
dropped, a relative or dir-less log allowed, `--detach` with `--attached` or with `--probe`, a unit start failure taken as 0, not a
user unit). The default bound per test run is now 150 s (the suite takes about 60 s since section 17). No mutant makes the cap ignore
`--attached` AND drops the `HEAVY_RUN_CAPPED` guard at once: that run caps itself again and again, each time in a new process group
the bound cannot reach. The guard is there so a single slip of that kind cannot do it. The counts at the PR head are on the PR.

**Live probes (by hand, serialhub, a private lock):** real `systemd-run --user`: the job ran in
`user@1000.service/app.slice/heavy-run-probe-….service`, outside the session's scope, without `CLAUDECODE`, and the log ended
`heavy-run: exit 3`; a capped run of `sleep 6` stopped at 2 s with 124. `--detach --host gpu0`: the unit's ssh reached gpu0 (its
answer was read back into the log).

**Not covered:** the reaper itself (no test can make Claude Code reap; the live probe shows only that the unit sits outside the
session's cgroup); a host without lingering, where a unit dies at logout; a remote host's ssh needing an agent socket the unit does
not get (only PATH and `HEAVY_RUN_*` pass); the reaper killing a FOREGROUND tool call, which the cap does not tell apart from a
background one (both are capped).
