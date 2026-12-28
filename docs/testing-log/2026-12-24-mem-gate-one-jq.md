# mem-gate: one jq pass over the hook input, one over the config (Flow 45ac2fc5)

**Order:** Sen 13:14, from a tooling-friction row: the Agent PreToolUse chain timed out on a loaded lane host. At load 40-60 on 8
cores each jq call cost 0.3-0.5 s, and `scripts/mem-gate.sh` made 21 of them: two per tunable (the raw read plus the numeric check),
the object check, and five over the hook input. The gate took 4.5 s of its 5 s hook timeout, and the harness dropped the spawn ("the
hook's new input was read after its timeout").

**Change:**
- `scripts/lib/config.sh` gains `dreamteam_cfg_many <json> <spec>...`. It judges many keys in one jq pass, with the same per-key
  rules and reason text as `dreamteam_int` / `dreamteam_bool` (#230 r5/r7). A new `pos` type is an int that must be at least 1.
- `scripts/mem-gate.sh` reads every tunable in one call. The keys keep their old order, so the first reason is unchanged. perAgentMB
  is listed a second time as `pos`, after the seven integers and before the bools.
- The gate also reads its hook input in one jq pass: tool, session, type, the session-token check, the transcript path, and the
  stamped spawn input, built with the reservation id minted first.
- Admitting run: 21 jq calls before, 2 after.

## `tests/test-mem-gate.sh`, section "one jq pass for the tunables"

**Slow-jq stub:** a jq on PATH that logs each call and sleeps 0.3 s, then runs the real jq.

**Admitting run:**
- rc 0.
- At most 2 jq calls.
- Under 5 s wall time.
- The slow run's extra time over the same run with the real jq is under 1.5 s. This difference is used instead of a wall-clock
  bound because it does not move with load or a nice level. Under nice 15 at load 20: 965 ms total, 721 ms more than with the real jq.
- The stamp is still exact: `[dreamteam reservation <32 hex>]\n` + prompt, subagent_type kept.

**Invalid configs (each a block with its reason, no reservation):**
- a string maxAgents;
- a negative local.reserveMB;
- `{"memory":"x"}`;
- two bad integers: the first in key order is the reason;
- order kept both ways: perAgentMB 0 with a bad scopeToDreamteam gives "perAgentMB is 0", and perAgentMB 0 with a bad
  hostReserveMB gives the hostReserveMB reason.

**Hook input:**
- An Agent call whose tool_input is a string is still a block (the stamp cannot be built). A failing field does not empty the others.
- Input that is not exactly one readable JSON value is a block, with no stamp and no reservation (xreview #665 r1 items 1-2; the
  matcher is Agent|Task, so it is a spawn). Cases: `{Agent} {}`, `{Agent} [`, two Agents, nothing, not JSON.
- A jq that fails on the input pass, and one that dies part way through it (status and tool written, no END): each is a block
  before any reservation.
- A non-Agent tool passes.
- A number session id or subagent_type reads as its JSON text, as `jq -r` gave it.

**The reader itself:**
- not an object → rc 3;
- pos 0 → "… is 0", rc 2;
- a pos default of 0 → bad spec;
- values come back in spec order (7.0 → 7, defaults filled in);
- a default above 10^7 is a bad spec, and exactly 10^7 is a value. This is the one deliberate difference from dreamteam_int, which
  printed any default for an absent key.

## `tests/test-roster.sh`

The defaults-agreement check now reads mem-gate's literals in their new form, `memory.KEY:int:N` and `local.reserveMB:int:N`. The
pin is unchanged: dashboard-data, mem-budget and mem-gate must agree on every default.

## Red first and mutants

- **Red:** the new suite against main's scripts: 89 passed, 7 failed. Main's gate makes 21 jq calls and takes 7535 ms with the slow
  jq (7345 ms more than with the real jq), and the lib checks find no reader.
- **Mutants:** `tests/perturb-mem-gate.sh` M34-M42:
  - M34: the int check is `if true`;
  - M35: the last reason wins instead of the first;
  - M36: pos 0 passes;
  - M37: a non-object is not seen;
  - M38: a field read without its `try`, so one bad field hides the rest;
  - M39: two input values read as one;
  - M40: a bad read stands aside;
  - M41: no END check;
  - M42: a default over 10^7 passes.
- M31-M33 are left free for an open PR that adds them.

## Not covered

- The live hook under real load is not timed. The stub stands in for a loaded jq.
- `dreamteam_cfg_many` has no suite of its own: mem-gate is its only caller, and its checks live in test-mem-gate.sh.
- A config base that is not an object is `{}` by config_merge.py's contract, so the gate's rc 3 branch is defensive: no config file
  reaches it.
