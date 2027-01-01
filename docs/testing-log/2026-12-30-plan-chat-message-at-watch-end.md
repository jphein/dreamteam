# A plan-chat message that is on its way when the watch ends (2026-12-30)

**Suite:** `tests/test-watch-once-check-fail-burst.sh` (25 checks, 2 new). Flow eca2f44a.

**Fault:** plan-chat writes a message, marks it as seen, and `plan_chat_loop` passes it on in two stages (a bash reader and
`lineout`). When another source's event ended the watch at that moment, the TERM killed both stages and the message was gone.
The window is widest in a watch's first moments, while `lineout` is still starting.
**Now** both stages ignore TERM and end at the end of their input. The loop and plan-chat still die at once, and the
wrapper still KILLs whatever is left after 1 s.

**Red first:** with a slow last stage, 28 lines were written and marked and none was printed (4 of 4 runs). The row with four
ordinary starts lost one message in some runs only: it shows the case but does not pin it. **Mutants:** two new ones, one per
stage, in `tests/perturb-watch-once-check-fail-burst.sh` (11, all red).

**Not covered:** the real plan-chat; it can still mark a message and be ended before it has written it. A message that takes
longer than the 1 s before the KILL.
