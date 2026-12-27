# lane-launch: AGENT_MAIL_FROM only for a name raven knows (2026-12-26)

**Order:** the fleet lead, 2026-12-26. Friction row 207c3ea (2026-12-26 15:14, `scripts/lib/lane-launch-lib.sh`
launch): every lane started or relaunched through lane-launch got `AGENT_MAIL_FROM=<lane name>`. raven refuses a
sender that is not a raven agent, so a worker lane whose name is not registered (`<lane>-w1`) unset the variable on every
send, and the lane registry put it back at each relaunch.

**Change:** `launch()` asks `raven where --json <name>` first, under `timeout -k 2 10`. That reads the local registry and
needs no network.
- Exit 22 with raven's own envelope for this name, `{"code":22,"error":"<name> is not a raven agent","ok":false}`: the
  export is left out, and one stderr line says so and names `raven --as`.
- Any other result keeps the export:
  - any other exit 22;
  - no raven (`LANE_RAVEN`, default `raven`, not found);
  - any other exit.

  A registered lane never goes back to from=agent (Flow e57241c9). A kept exit 22 prints one stderr line naming raven's
  first stderr line. So does exit 78, which raven is giving a config or registry that fails to load.

**Round 2 (PR #758 r1, DO-NOT-MERGE, comment 8106969367):** raven exits 22 before its CLI answers when its config.yaml or
its registry fails to load, with nothing on stdout. A strict decoder rejects a key written by a newer raven, and hosts run
raven builds from different days. The first version read any 22 as "not a raven agent", so under that skew a registered
lane lost its name, and its replies went to the host mailbox.

**Suite:** `tests/test-lane-registry.sh`, 210 checks (11 new across both rounds).
- **The stub:** a raven stub joins the tmux stub.
  - `where [--json]` answers 0 for a name in `raven.known`, and 22 with the envelope otherwise.
  - `raven.rc` forces another exit, `raven.out` sets its stdout (empty when absent), and `raven.err` sets its stderr.
  - Every call is logged.
- **Round 1 red:** 4 rows failed:
  - an unknown name is still exported, at launch and at relaunch;
  - raven is never asked;
  - nothing is said.
- **Round 2 red:** 7 rows failed on the first fix. Each of these keeps the name:
  - an exit 22 with empty stdout and a config error on stderr, which must also be said;
  - an exit 22 with another `--json` error;
  - an exit 22 with the words but no envelope;
  - an envelope naming another agent.

  The other three rows: the lib must ask `--json`, for an unknown name and for a known one. Then, after main was merged,
  one more row: exit 78 with a JSON config error keeps the name and says raven's cause (1 red against db0dd281).
- **Controls:**
  - raven exiting 3 keeps the name;
  - no raven on the host keeps the name;
  - a known name is exported, raven is asked, and stderr stays quiet.

The existing launch pins (money, fresh1) are names the stub knows, so their documented command is unchanged word for word.

**Mutants:** `tests/perturb-lane-registry.sh`, 10 (`ONLY='^mail-from'`):
- the unknown name still exported;
- raven never asked;
- raven asked without `--json`;
- any exit 22 drops the name (the first version);
- an envelope naming any agent drops it;
- the drop not said;
- a kept 22 not said;
- a kept 22 hides raven's cause;
- exit 78 not said;
- the name never exported.

**Not covered:**
- a real raven registry or config (the stub stands in for it; the review measured the real binary);
- the `-k 2` of the timeout (no row hangs a stub);
- `lead-launch.sh`, whose lead name has its own setting (`LEAD_MAIL_FROM`).

## The per-suite timeout (r2 row, comment 8116074144; morpheus-raven)

The harness gave each suite a fixed 300 s (and 120 s), and at gpu1 load near 60 the registry suite alone took 407 s, so
a mutant could read red by a timeout. Now each suite's limit is three times the control's own time for it, never under
the old floors (`PERTURB_SUITE_MIN_S` overrides both), and the control line prints both times and both limits. A suite
that times out (124, or 137 after the kill) is `TIMED OUT (no verdict)`, counted apart on the final line, and fails the
harness.

**Test:** `tests/test-perturb-lane-timeout.sh` runs the real harness on a stand-in tree whose registry suite takes 2 s,
then hangs (`exec sleep`) for one mutant and fails after the same 2 s for another: the hang is TIMED OUT in about 6 s,
the slow failure is red, the final line reads "1 red, 0 still green, 1 timed out, 0 not applied", the harness exits 1.
Red before the fix (4 passed, 3 failed), green after (7 passed).
