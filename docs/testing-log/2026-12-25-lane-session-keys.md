# lane-relaunch.sh --session-keys (2026-12-25)

## Why
On a no-login lane host, named pane teammates spawned by two lanes started with "Not logged in" (20:01 and 20:02). The pool had live seats at the time, and an unnamed in-process subagent worked from the same lanes. Earlier friction rows (12-24 20:26 and 12-25 02:31) describe the same failure.

## Measured (names and shapes only, never a value)
- Each failing teammate process lacks `ANTHROPIC_API_KEY`. Its lead process holds the env file's placeholder. The proxy variables and the CA path are the same in lead and teammate.
- A pane teammate inherits the tmux SESSION env, and its spawn command passes no key.
- 4 of the host's 9 lane sessions had no key in their session env:
  - 3 were made before `lane_session_key` existed (#545, 12-21);
  - 1 was made on 12-22 at 06:19, before the host's placeholder allowlist (12:40). The launch therefore copied nothing, which is the designed fail-closed behaviour.
- Every session launched later has the key, and a named sonnet teammate in one of those sessions works.
- `launch()` writes the key only at new-session time, and nothing put it into a live session.

## The resume path is not the gap
`quota_resume.py` and `quota-resume-ctl.sh` never create or respawn a session (no `new-session` or `respawn` in either): they type into the lane's existing session. Lane sessions are made only by `launch()` (lane-launch.sh and lane-relaunch.sh), which writes the key. The gap is sessions made before #545 or before a host's allowlist existed. A live session can be fixed only from outside, which is what this change adds.

## The change
`lane-relaunch.sh --session-keys [--dry-run] [--only <name>]` walks the registered lanes of this host:
- **Running lane** (Claude is in its session):
  1. `lane_session_key` sets the key, with the same allowlist and the same notes as a launch.
  2. A presence read-back follows. `show-environment` output goes to `grep -q`, never to the screen or the log.
  3. The lane's line says `session key set`, or `session key NOT set` and the run exits 1.
- **A session without Claude** is left alone. **Parked, down and other-host lanes** get nothing.
- **Never:** it starts, types into or ends nothing, and it does not rewrite the lane-liveness CHECK line.
- **`--as-if-down`** is refused (exit 22).

## Tests
- **`tests/test-lane-relaunch-session-keys.sh`**: hermetic, with a stub tmux and ps and a fake /proc.
  - At the red commit, 8 of 11 checks fail (the flag is a usage error).
  - At the fix, 13/0. Two checks were added after the red commit: no CHECK-line rewrite, and an empty value reads back as NOT set.
- **Regression:** `test-lane-registry.sh` 198/0, `test-lane-session-key.sh` 72/0, `test-lane-relaunch-parked-unregistered.sh` 5/0.
- **`tests/perturb-lane-relaunch-session-keys.sh`**: 12 mutants, each run on a copy of `scripts/`. All 12 went red, with 0 survivors and 0 not applied, and the unchanged copy passes. The mutants:
  1. the flag not parsed;
  2. a bare session counted as running;
  3. dry-run ignored;
  4. the helper never called;
  5. a read-back that always says set;
  6. an empty value counted as set;
  7. NOT set does not fail the run;
  8. a shell-only session gets the key;
  9. a fall-through to the boot path;
  10. a parked lane gets the key;
  11. `--as-if-down` accepted;
  12. the CHECK line rewritten.

## Not verified
- Not run against a live tmux server: the suite uses stubs. The real tmux `show-environment -t =name VAR` form is inferred from tmux's documented target syntax and from the helper's own `set-environment -t =name`.
- Panes that already exist keep their env: only teammates spawned after a run see the key.

## Round 2 (review round 1: DO-NOT-MERGE)
- **Blocker fixed:** the key run discarded the helper's status, and its presence read-back accepted any value already in the session. So a stale or unlisted value, a failed set, or an env file with no key read "session key set", exit 0. Now `lane_session_key` records why (`LANE_SESSION_KEY_RESULT`). With `LANE_SESSION_KEY_READBACK=1` it reads the session env back and compares it, in memory, with the value it just set. The key run says `set` only for its status 0 and `verified`; anything else is `session key NOT set: <the reason>` and exit 1.
- **xtrace:** off inside the helper, restored after it; `bash -x` and an exported xtrace to `BASH_XTRACEFD` (children included) never carry the value. Each test has a positive control: the trace reaches the helper and resumes after it.
- **Exact target `=<name>:`:** probed on tmux 3.6 with a private socket and fake values. Without the colon, `=a.1` is session a, pane 1, and `set-environment` there wrote into session a with exit 0. tmux never names a session with a dot (it makes `a_1`). The write and the read-back now use `=<name>:`; `launch()` shares the helper.
- **Wording:** a parked lane in a key run says `parked: nothing set`, with `--only` too.
- **Red** `3ad67361` (the new cases on the round-1 code): `test-lane-relaunch-session-keys.sh` 9 passed, 15 failed; `test-lane-session-key.sh` 10 FAIL, two of them on a real tmux server (`=beta.0` wrote into beta; no read-back result).
- **At the fix:** 24/0 and 74/0, the real-tmux section included (it verifies the read-back against real `show-environment` output).
- **Mutants:** `perturb-lane-relaunch-session-keys.sh` 23/23 red. It now mutates the lib too, and kills the three round-1 survivors: the global env read, the socket dropped from the read-back, the other-host filter. `perturb-lane-session-key.sh` 37/37 red, re-anchored, plus the colon and the read-back. 0 not applied.
- **Not changed here:** `lane-registry.sh` `alive()` still passes `=<name>` without the colon (pre-existing; friction row filed). A key run fails safe on it: the exact write fails and the lane reads NOT set.
