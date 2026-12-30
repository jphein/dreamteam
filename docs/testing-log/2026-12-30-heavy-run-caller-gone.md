# A remote run ends with the ssh caller that holds it (2026-12-30)

**Suite:** `tests/test-heavy-run-caller.sh` (new). Flow ed636f91.

**Fault:** sshd does not signal a command without a terminal when its client goes away. A run started by `--host`, or typed as
`ssh HOST heavy-run.sh --attached`, stayed in the far host's queue after its caller was stopped, and ran a stale head later.

**Now** the far run watches its caller and ends with it, queued or running (THE CALLER in `scripts/heavy-run.sh`): when sshd's
process for the connection has ended, or, for `--host`, when the connection has brought nothing for 15 minutes, which is what
a caller's host that sleeps or lost its power looks like. A waiter is recorded as `exit=143`, its CMD not run.

**Unchanged:** `--detach`, a run without `--attached`, a run under nohup or in a tmux pane, and an older copy on either side.

**Red first:** 12 of the first 22 checks. **Mutants:** `tests/perturb-heavy-run-caller.sh`, 18, all red.

**Real sshd** (a private one on the loopback): sshd's process ends at once when the client is killed and the command is adopted;
a frozen client leaves it running, and only the silence shows. Through `--host`: the killed client's job ended within 1 s, the
frozen one's at a 35 s limit set for the run, and the job of a client that stayed ran its 75 s and returned 0.

**Not covered:** a job that ignores the TERM and has left its process group. A host whose sshd is not named `sshd*`, for a run
typed by hand. A caller's host that sleeps for more than 15 minutes loses its run.
