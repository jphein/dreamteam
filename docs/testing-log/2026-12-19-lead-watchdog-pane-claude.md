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
it as a second clause. Nothing else changes, and a shell with no child is still no lead. This is process resemblance,
not proof that the recorded lead session is healthy: a childless Claude of another session, or a stopped one, also
passes. It only keeps the watchdog from respawning over a live Claude, the same conservative policy as `pane_child`.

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

**Not run:** `tests/perturb-lead-launch-model.sh` (the launcher-model perturbation suite, about 14 suite runs). The
guard mutants above do not stand in for it.

## Round 1 (xreview, MERGE-AFTER-FIXES), 2026-12-25
- **A dead pane's reused pid (blocking).** With remain-on-exit a dead pane keeps its pane_pid; a childless claude-like
  process that got that pid made step 1 say ok forever. `pane_claude` now counts only a LIVE Claude in a LIVE pane:
  one tmux look gives `#{pane_id} #{pane_dead} #{pane_pid}` (dead: no); the pid's state must not be Z or X; its start
  time is read before and after the comm and state, and must match; and the pane is asked again after /proc was read
  and must answer exactly as the first time. Test seam: a tmux wrapper on PATH rewrites one pid to another in `display`
  answers (the reuse), and can answer the SECOND pane_dead look as dead (a pane that dies between looks).
- **Found while fixing, same PR:** step 1's new clause sat after the `if/elif` block, so a dry run as if down took the
  pane as gone and then reported it ok. It is now an `elif`, and the as-if-down gate lists a pane Claude among what it
  sets aside.
- **Counts.** At the merge base (c1b379e3) the suite has 205 checks. 11d adds 11 (216 at 7bfd807), and 11e adds 6
  (222 now). The new tests against main's own watchdog (unchanged since the merge base): 215 ok, 7 failed:
  - red on main, the regressions this PR fixes: 11d's "not respawned", "no launcher ran", the reconcile mail, the
    reconciled pane not respawned, the gate case; 11e's pane looked at again, and the as-if-down dry run;
  - pass on main, by design: the two 11d controls (a childless stub, a plain shell), the shell relaunch and the
    reconcile rewrite (today's behaviour, pinned), "the record is kept" (a relaunch keeps it too), and 11e's two
    controls; 11e's dead-pane and zombie cases pass on main (main has no `pane_claude`) and guard the new predicate:
    both were red on 7bfd807;
  - "…and the tick says ok" passed on main because a relaunch's line also starts "CHECK lead-liveness ok". It now
    requires "runs a Claude as its own process".
- **Red:** 0c3c543, 4 FAIL on 7bfd807 (dead pane, zombie, pane looked at again, as-if-down). **Green:** 222 ok,
  0 failed.
- **Mutants**, on copies, one at a time: the dead-pane check dropped, a zombie accepted, the pane not looked at again,
  step 1's clause a separate `if` again: 1 red each. Not covered by a test: a pid reused DURING the /proc read (the
  start-time comparison), which needs the kernel to recycle a pid on cue.
