# 2026-12-17: the lead's own model at relaunch (lead-launch.sh step 4c)

**The order:** Sen 09:1x on 2026-12-17, from JP's words at 09:1x: "you, my leader, should be Mythos, not Opus" and "Big friction
row here". The friction row is TOOLING-FRICTION 2026-12-17 09:14.

**The cause:** step 4c of `scripts/lead-launch.sh` passed `settings.json .model` on every relaunch. That file is the FLEET
default, which has been `claude-opus-5-5` since the 12-06 per-lane cost policy, while `docs/MODEL-POLICY.md` keeps Sen on
Mythos 5.1. The 12-04 fix (#335, "the model follows settings.json") was right while settings.json said Mythos, and wrong once
the fleet default moved.

**The rule now:**
- The launcher passes `--model` on every relaunch.
- The model comes from `LEAD_MODEL` as the launch-env file sets it, else `LEAD_MODEL_DEFAULT=claude-mythos-5-1`.
- `settings.json` is never read.
- A `LEAD_MODEL` the pane inherited is unset before the env file is sourced, so only the env file names it.
- A value not in a plain form gives the default, with one line on stderr. It never produces a broken command line and never
  falls back to the session's own model.

**Suite: `tests/test-lead-watchdog.sh`, 170 checks** (162 before; section 11b replaced, and two older checks changed):
- the scope call carries `--model claude-mythos-5-1` when the env file names none;
- **the case Sen asked for:** settings.json says `claude-opus-5-5`, and the launch line says `--model claude-mythos-5-1`, with
  no "opus" anywhere in it;
- `LEAD_MODEL=claude-test-5-9` in the env file is passed;
- `LEAD_MODEL="claude; rm -rf /"` in the env file gives the default, and argc stays 7;
- `LEAD_MODEL=claude-opus-5-5` inherited by the pane (exported, not in the env file) is not used;
- no settings file and no `LEAD_MODEL` gives the default;
- the default is MODEL-POLICY's Sen row: the row's model name, looked up in the price table's id column, must equal
  `LEAD_MODEL_DEFAULT` and `claude-mythos-5-1`;
- 10d: argc is 7 now (a model is always passed).

**Red first:** with the new tests and the old launcher, 8 checks fail: the scope call, the five 11b checks, the policy pin
(launcher '' vs policy claude-mythos-5-1) and argc 5. With the fix there are 170 ok and 0 failed.

**Mutants (`tests/perturb-lead-launch-model.sh`, by hand):**

| Mutant | What it breaks |
|---|---|
| M1 | the fleet default (`claude-opus-5-5`) in place of the lead's |
| M2 | an inherited `LEAD_MODEL` is used (no unset) |
| M3 | a `LEAD_MODEL` not in a plain form is passed |
| M4 | the default is not MODEL-POLICY's Sen row |
| M5 | `--model` only when `LEAD_MODEL` is set (the old optional form) |
| M6 | the default is never applied |
| M7 | settings.json `.model` read again |

The counts are in the PR.

**Not covered:**
- The live lead. The suite runs the launcher against a stub `claude`; it does not check what model a real resumed session
  reports. The next real relaunch of Sen is that check: its transcript's assistant records should name `claude-mythos-5-1`.
- `cc <model>` on familiar still writes settings.json for the fleet; nothing here stops a person from changing the lead's model
  in-session with `/model`, which lasts until the next relaunch.
