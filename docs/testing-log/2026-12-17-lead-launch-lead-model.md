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

**Suite: `tests/test-lead-watchdog.sh`, 170 checks at the first push, 178 after round 1** (162 before; section 11b replaced, and two older checks changed):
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
| M8 | settings.json read and its value dropped (the static check) |
| M9 | no stderr line for a value not in a plain form |
| M10 | `LEAD_MODEL_DEFAULT` not readonly, so the env file can move it |
| M11 | the plain form widened to 65 characters (`{0,64}`) |

Result: 11/11 RED on a green baseline (178 ok, 0 failed; full-tree copy at the r1 fixes, 12-17 09:3x-10:2x). The runner copies every file git lists and stops unless the unmutated copy is green.

**xreview round 1 (HOLD, 6 findings, comment 7814732703), fixed:**
- **(1)** An env file could set `LEAD_MODEL_DEFAULT` itself. It is now `readonly` before the file is sourced. New check: an env
  file setting `LEAD_MODEL_DEFAULT=claude-opus-5-5` still gives Mythos. Mutant M10 (not readonly).
- **(2, 3)** The env file is shell code sourced in the launcher. A function named `exec`, `readonly MODEL` or `unset LR_SID` can
  break any guarantee. This is pre-existing and not fixable while the file must export the lead's environment. The script
  header now says the file is TRUSTED code, outside every guarantee, and the model rule holds for a file that only sets
  variables.
- **(4)** The policy pin now needs exactly ONE price-table row naming the Sen row's model. The literal `claude-mythos-5-1` stays
  on purpose (JP's word): moving Sen off Mythos means editing the policy, the launcher and this test.
- **(5)** New checks: the stderr line for a value not in a plain form (the launcher run directly, so its stderr is captured);
  the plain form's edges (64 characters pass; 65, upper case, a leading dot and empty all give the default); no code line of
  the launcher names a settings file. Mutants M8 (settings read, value dropped), M9 (no stderr line), M11 ({0,64}).
- **(6)** The runner copied only scripts/, tests/ and docs/, and the copy was NOT green (hooks.json and the unit checks failed),
  so every mutant would have looked killed. The first run was stopped for this reason. It now copies every file git lists
  and stops unless the unmutated copy is green.
- The suite is now 178 checks.

**Not covered:**
- The live lead. The suite runs the launcher against a stub `claude`; it does not check what model a real resumed session
  reports. The next real relaunch of Sen is that check: its transcript's assistant records should name `claude-mythos-5-1`.
- The other direction is not covered. `/model` typed in the lead's session changes its model until the next relaunch, AND
  Claude Code persists the choice to settings.json `.model`, which is the fleet default. On 2026-12-17 Sen's in-session
  `/model` moved every settings-default lane to Mythos (09:14:18) until `cc opus` put it back (Sen 09:3x). This PR stops the
  fleet default from moving the lead; nothing here stops the lead's `/model` from moving the fleet default.
