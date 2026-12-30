# A remote run ends with the ssh caller that holds it (2026-12-30)

**Suite:** `tests/test-heavy-run-caller.sh` (new). Flow ed636f91.

**Fault:** sshd does not signal a command without a terminal when its client goes away. A run started by `--host`, or typed as
`ssh HOST heavy-run.sh --attached`, stayed in the far host's queue after its caller was stopped, and ran a stale head later.

**Now** the far run watches its caller and ends with it, queued or running (THE CALLER in `scripts/heavy-run.sh`): when sshd's
process for the connection has ended, or, for `--host`, when the connection has brought nothing for 15 minutes, which is what
a caller's host that sleeps or lost its power looks like. A waiter is recorded as `exit=143`, its CMD not run.

**Review round 1** found two gaps, both measured through a real sshd:
- With connection sharing in the caller's ssh config, the master owned the connection: a healthy job that printed nothing was ended
  at the limit, and a killed caller was not noticed. The run's ssh now never shares (`ControlMaster=no`, `ControlPath=none`).
- `--detach LOG --host X` is a unit on the caller's host that holds the far run by ssh, so it was held too. Silence no longer ends
  it (the limit goes with the run now, 0 for a unit unless one is set); stopping the unit does. `HEAVY_RUN_CALLER=none` has a run held by
  nobody. A run that needs nothing of the caller's host is `ssh X heavy-run.sh --detach LOG`.
A caller that wakes up is also told why its job was ended. Red first: 10 of 32 checks.

**Unchanged:** `--detach` on the same host, a run without `--attached`, a run under nohup or in a tmux pane, and an older copy on either side.

**Red first:** 12 of the first 22 checks. **Mutants:** `tests/perturb-heavy-run-caller.sh`, 28, all red.

**Real sshd** (a private one on the loopback): sshd's process ends at once when the client is killed and the command is adopted;
a frozen client leaves it running, and only the silence shows. Through `--host`: the killed client's job ended within 1 s, the
frozen one's at a 35 s limit set for the run, and the job of a client that stayed ran its 75 s and returned 0. With a shared
connection open: a healthy caller's job, silent for 52 s with the limit at 35 s, returned 0; a killed caller's job was gone 8 s later.
With real user units: a frozen ssh left the job running past the limit, a stopped unit ended it, and with `HEAVY_RUN_CALLER=none` it ran on.

**Not covered:** a job that ignores the TERM and has left its process group. A host whose sshd is not named `sshd*`, for a run
typed by hand. A caller's host that sleeps for more than 15 minutes loses a run that is not detached. A detached run on another host
still ends when its ssh connection breaks.
