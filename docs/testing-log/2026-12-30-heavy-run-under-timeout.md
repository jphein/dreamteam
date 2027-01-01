# heavy-run under timeout(1)

Source: friction row 2026-12-29 12:20 (two submissions wrapped in `timeout`: the queue wait ate the limit); Sen 12-29 12:21, bound the
job, never the wait.

- Suite: `tests/test-heavy-run-timeout-parent.sh`, 12 checks. A run that may wait and whose parent is timeout(1) says so once (alone,
  `--small`, `--host` on this host, and with the session cap inside a caller's timeout) and still ends with CMD's own status. Nothing is
  said without timeout, with the limit on CMD, or for `--wait 0`, `--probe`, `--queue`, `--detach` and heavy-run's own session cap.
- Red first: 5 of the 12 failed before the change, all on the missing line.
- Mutants, by hand: 6 of 6 red (`--wait 0`, the session cap, said once, the parent's name, reads, the form in the line), the control green.
- Not covered: a timeout further up (around a shell, or around an ssh) is not seen. The line is a warning; nothing is refused.
