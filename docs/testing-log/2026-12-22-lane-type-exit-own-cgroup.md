# lane-type --exit: an unreadable process counts only in the Claude's own cgroup (2026-12-22)

**Suite:** `tests/test-lane-type-exit.sh`; mutants `tests/perturb-lane-type-exit.sh`. Order: Flow row 5adf9561 (owner Sen),
from the full runs of PRs 562 and 598, where the case "plain" went red.

## The defect

`lane-type.sh --exit` proves a session ended by scanning this user's processes for one holding its transcript open. A
process whose open files cannot be read is a gap: if it started after the Claude, it was counted against "clean"
(exit 3). An ssh login of the same user during the settle is an sshd session: non-dumpable (its `/proc/<pid>/fd` is
root's), younger than the Claude, so every such exit read "NOT clean". The same happens to the real command on a lane
host whenever any ssh login (a job, a sweep, the transcripts mux) starts in that window.

## The rule now

The Claude's cgroup is read before `/exit`, while it runs (its start time is checked again after). A younger unreadable
process is counted only when it is in that cgroup or its cgroup cannot be read; when the Claude's own cgroup cannot be
read, every younger unreadable process counts, as before. A younger one in another cgroup is named in the clean line
("not read, younger but outside the cgroup of this Claude"). A leftover is the Claude's descendant, so it stays in its
cgroup; an sshd session is in its own logind scope. Readable holders are counted in every cgroup, unchanged.

`LANE_TYPE_CGROUP_DIR/<pid>` stands in for `/proc/<pid>/cgroup` of that one pid (a test cannot move a process between
real cgroups); every other pid is read from `/proc`.

## Cases

- RED at main: a non-dumpable process renamed sshd, younger, outside the Claude's cgroup: exit 0, named. Main: exit 3.
- Controls (green at main and here): the same process in the Claude's cgroup, exit 3; its cgroup unreadable, exit 3; the
  Claude's own cgroup unreadable, exit 3; the stand-in really is unreadable.
- The old case "a younger unreadable process" now uses a real leftover: the stub Claude starts it on `/exit` (tmux gives
  each pane its own scope, so a process the test starts directly is outside it). Still exit 3.
- Suite 33/0. Mutants: E16 repointed to the new line; E24 every younger unreadable process read as outside; E25 an
  unknown cgroup read as outside; E26 the Claude's unknown cgroup read as a match for nothing; E27 the cgroup never
  consulted (the old rule).

## Not covered

- A leftover that moves itself to another cgroup AND makes itself non-dumpable is not counted (stated in the script).
- The re-read of the start time after the cgroup read (a pid reused in between) has no case.
- The live path (a real ssh login during a real exit) is not run here.
