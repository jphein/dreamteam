# lane-launch: AGENT_MAIL_FROM only for a name raven knows (2026-12-26)

**Order:** the fleet lead, 2026-12-26. Friction row 207c3ea (2026-12-26 15:14, `scripts/lib/lane-launch-lib.sh`
launch): every lane started or relaunched through lane-launch got `AGENT_MAIL_FROM=<lane name>`. raven refuses a
sender that is not a raven agent, so a worker lane whose name is not registered (`<lane>-w1`) unset the variable on every
send, and the lane registry put it back at each relaunch.

**Change:** `launch()` asks `raven where <name>` first. That reads the local registry and needs no network.
- Exit 22 ("not a raven agent"): the export is left out, and one stderr line says so and names `raven --as`.
- No raven (`LANE_RAVEN`, default `raven`, not found), or any other exit: the export stays. A transient error never sends
  a lane back to from=agent (Flow e57241c9).

**Suite:** `tests/test-lane-registry.sh`, 204 checks (5 new). A raven stub joins the tmux stub: `where` answers 0 for a
name in `raven.known` and 22 otherwise, `raven.rc` forces another exit, and every call is logged. The red commit failed
4 rows:
- an unknown name is still exported, at launch and at relaunch;
- raven is never asked;
- nothing is said.

Controls that pass on both commits:
- raven exiting 3 keeps the name;
- no raven on the host keeps the name.

The control on the fix commit: a known name is exported, raven is asked, and stderr stays quiet. The existing launch pins
(money, fresh1) are names the stub knows, so their documented command is unchanged word for word.

**Mutants:** `tests/perturb-lane-registry.sh`, 6 new (`ONLY='^mail-from'`):
- the unknown name still exported;
- raven never asked;
- any failure drops the name;
- no raven drops the name;
- the drop not said;
- the name never exported.

**Not covered:** a real raven registry (the stub stands in for it), and `lead-launch.sh`, whose lead name has its own
setting (`LEAD_MAIL_FROM`).
