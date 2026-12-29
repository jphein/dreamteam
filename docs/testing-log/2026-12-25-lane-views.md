# 2026-12-25 · lane-views.sh: one view window per running lane

Friction row 2026-12-08 08:20 (ghostty lane views). Tooling class.

## The gap

- The desktop's lane view windows were launched by hand.
- They needed the terminal's terminfo on the lane host, and ControlMaster=no: the desktop's ssh mux to the lane host hit its session cap.
- The hand-rolled launches gave 38 duplicate windows, and one of them ended a lane.

## What the script does

`scripts/lane-views.sh --host HOST [--host ...] [--dry-run] [LANE ...]`, run on the desktop:

1. **Probe.** One ssh probe per host (BatchMode, ControlMaster=no). For each lane in `lane-registry.sh list` it reads:
   - parked, from the registry;
   - running: `tmux has-session`;
   - viewed: a client on `view-<lane>`;
   - whether the host has the xterm-ghostty terminfo.
2. **Window.** Each running, unparked lane that has no view gets one detached terminal window. The window runs `ssh -t -o ControlMaster=no HOST 'TERM=<t> tmux new-session -A -s view-<lane> -t =<lane>'`:
   - `view-<lane>` is a grouped session, so closing the view never ends the lane;
   - `-A` attaches if the view session already exists.
3. **No duplicates.** A lane opened in the last 30 s gets no second window, even before its client shows up.
4. **Checks.** Names and TERM values from the probe must match their patterns; a row that doesn't is refused and named. Nothing in the script ends anything.
5. **Exit codes:** 0 ok · 1 a refused row, or a named lane the host doesn't list · 3 an unreachable host · 22 usage.

## Suite: `tests/test-lane-views.sh` (19 checks)

- Red first: 95df8b95, where the script does not exist.
- ssh, the terminal and setsid are fakes that log their argv. The probe's answer is a fixture.
- Lint suites that scan scripts/ stay green: grep-first-match 11/0, lane-style 99/0, perturb-bytecode 32/0.

## Mutants: `tests/perturb-lane-views.sh` (18, all red)

- **ssh options:** the probe without ControlMaster=no; the probe without BatchMode; the window's ssh without ControlMaster=no.
- **The window command:** the view not grouped with the lane; TERM not taken from the probe.
- **Which lanes open:** a viewed, parked or stopped lane opens; named lanes not filtered; an unlisted named lane passes.
- **Duplicate guard:** no just-opened mark; the mark held forever.
- **Checks and exits:** `--dry-run` opening windows; names not checked; TERM not checked; an unreachable host not giving exit 3; no `--host` accepted.
- **Detaching:** the window not detached.

## Positive control

The real probe text was run locally, with `bash -c` in place of ssh and only read-only tmux queries, against a fake registry and `--dry-run`:
- a live session got the right window command;
- an absent lane was skipped as "not running";
- a parked lane was skipped;
- the host's xterm-ghostty terminfo was detected.

## Not covered

- No window was opened on a desktop: no real terminal, no real ssh to a lane host.
- Two runs started within the same second could both pass the 30 s check.

## Round 2 (2026-12-26): attach to the lane, no grouped session

Round 1 was DO-NOT-MERGE at e080006c. A real-tmux probe on private sockets confirmed four findings:

1. The grouped `view-<lane>` session renamed the lane, as its own pane sees it (`#S` = `view-alpha`). This held while the view was open and after it closed.
2. Killing the lane's session left its windows linked to `view-alpha`, an orphan lane.
3. The header said the view has its own size; it does not.
4. A host without the registry script read as "no lanes", with rc 0.

The fix:

- The window runs `tmux attach-session -t =<lane>`, a client on the lane's own session.
- "Already open" is read from `list-clients` on the lane.
- The probe sets `pipefail` and checks that the registry exists first, so a missing or failing registry is exit 3.
- The header now says the lane's size follows the attached clients.

`tests/test-lane-views.sh` cases 10-13 run the real probe text and the real window command against real tmux (3.6) on two private sockets. A second tmux server's pane stands in for the terminal's pty. The red at 2461fee2 is 28 checks, 10 FAIL; the head is 28/0 (three runs).

The perturb runner trades the grouped-session mutant for three r2 mutants: grouped again, already-open read from a view session, and the probe without pipefail.

Still not covered:

- A real desktop terminal or real ssh.
- Findings 5 (a missing terminal binary reports "opened") and 6 (a dotted lane name is renamed by tmux) are left as rows.
- Removing the probe's registry check alone survives, because pipefail also catches a missing registry.
