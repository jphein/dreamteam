# tests/test-sen-watch-lineatomic.sh: a deterministic control (2026-12-20)

**Order:** Flow 0e477bee (teamclaude, Sen 12-20 11:21), drafted by the backlog worker as PR #564; finished by drain-gpu1 under
Flow 4654ce01 (Sen 12-28 07:54). The control raced two real `sed -u` writers and counted on the race losing lines; the row
reports it sometimes read `bad=0`, which fails the suite with nothing wrong.

**Change (test only):** the control now writes the old writer's two halves of one line itself (`[p] `, then the text) with
writer B's whole line between them. Two handshake files fix the order of the three writes, so no timing is left to chance.
Every run must read `whole=0 bad=2`; the control checks five runs. The `sed_pfx` helper is gone. sen-watch.sh is unchanged.

**Checks (gpu1, main f22a2ab0 merged in):** the file passes 47/0 in 5 of 5 runs (19–22 s each) and 47/0 in 2 runs pinned to one
CPU (`taskset -c 0`).
**Mutants** (each a copy of the test, run in tests/; each must turn the CONTROL line red): writer A writes its whole line in
one write: red. The classifier counts every line whole: red. A does not wait for B's line: red.

**Not covered:** the flaky `bad=0` was not reproduced on gpu1. Main's control lost lines in all 6 runs on all CPUs (bad
60–116) and in all 4 runs on one CPU (bad 1532–1894). So the "red first" here is the mutants, not a captured flake. The new
control models `sed -u`'s two writes rather than running `sed` itself. The line-atomicity rows that follow it still race
real writers through `lineout`.
