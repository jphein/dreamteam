# heavy-run: the unit list says what waits and what runs; --job NAME (2026-12-29)

One snapshot of a two-slot host at 10:25: `systemctl --user list-units 'heavy-run-*'` listed 19 units, all "active running"
with the same generic description. 2 ran their job, 1 held a slot and waited for load, 16 stood in line. The host was read
as running eighteen jobs at once; the job log says it never ran more than 4 in the last three days.

- `tests/test-heavy-run-state.sh` (42 checks; two halves side by side, about 55 s): the description of a `--detach` unit
  (WAITING, ADMITTING, RUNNING, RELAY) and `--job NAME`. systemd-run and systemctl are stubs there.
- `tests/perturb-heavy-run-state.sh` (31 mutants): each on its own fresh copy, JOBS side by side; a mutant counts only when the
  check it names fails.
- By hand, against the real user manager (systemd 255) on private locks: RUNNING and WAITING show in the list, a replaced
  waiter ends with 73 at its next look, `systemctl --user stop` ends a waiting unit, and no drop-in is left when a unit ends.
- Not covered: a unit started by an older copy of the script shows no state; a waiter killed with its whole group leaves a
  ticket file, which the next run removes.
