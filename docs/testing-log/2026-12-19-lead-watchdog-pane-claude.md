# 2026-12-19: the lead watchdog counts a Claude that is the lead pane's own process

**The order:** the lead rotation work (Flow row 796d175e), 2026-12-19 08:2x. Tracing what the watchdog does to a
lead swapped into the lead's pane (docs/LEAD-ROTATION.md, its own PR) found a way it could kill that lead.

**The cause:**
- Step 1 and the gate counted the lead alive only when the pane's process had a child (`pane_child`).
- A session started with the command itself has no shell between tmux and Claude: the pane's process IS Claude.
  A lane is started that way (`bash -lc '…; claude …'` execs claude), and so is a lead rotated in from a lane.
- When such a Claude had no child, step 1 missed. The gate's other two tests missed too: the id was not on its
  command line, and the lead's named scope was not active. So the watchdog respawned the pane over the live lead
  and typed the launcher.
- On 2026-12-19, 22 of 22 pane-level Claude processes on the fleet host had a child at the moment they were read.
  The miss needs one tick where the Claude has none.

**The fix:** `pane_claude` asks the existing `claude_like()` about the pane's own pid. Step 1 and the gate each take
it as a second clause. Nothing else changes, and a shell with no child is still no lead.

**Suite: `tests/test-lead-watchdog.sh`, 196 checks (188 before, at d3c107d).** New in 11d, each run on a private
tmux socket with a stub named `claude` whose only wait is a builtin `read` on a FIFO, so it has no child:
- control: the pane's own process is that stub and has no child;
- **the case:** the record names the stub's session. The tick says `ok`, the pane's pid is unchanged, the launcher
  never ran, and the record is kept;
- positive control, today's rule kept: a plain shell with no child in the lead's pane is still no lead, and the
  lead is relaunched;
- a childless pane Claude whose session is NOT the record's follows today's reconcile path (the record is
  rewritten and the lead told once). It is then not respawned;
- **the gate case:** step 1 sees a shell. At the first gate, a test hook respawns the pane with the stub. The gate
  calls it a lead, so nothing is respawned and nothing is typed.

**Red first:** at d3c107d with the new tests, 191 ok and 5 failed. The two 11d checks, the reconcile mail and the
reconciled respawn each showed `pane respawned … relaunched`, and the gate case showed the pane respawned back to
a shell and a launch started.

**Mutants, on copies (git archive of the head), after a green unmutated control (196/0):**

| Mutant | Checks red |
|---|---|
| step 1's new clause cut | 2: the gate then catches the Claude and says `warn … nothing made, nothing typed` where `ok` is expected, and the reconcile mail case |
| the gate's new clause cut | 1: the gate case, pane respawned back to a shell and a launch started |

**Also run:** `tests/test-unit-path.sh` (the watchdog's unit), ALL PASS (88). shellcheck `-S warning`: the same 6
warnings at the base and the head, all on lines this change does not touch.

**Not run:** `tests/perturb-lead-launch-model.sh`. It is a by-hand runner of the launcher's model mutants, using this
suite as its instrument, about 14 suite runs, and belongs on a lane host. This change adds checks and removes none,
so it cannot let one of those mutants survive.
