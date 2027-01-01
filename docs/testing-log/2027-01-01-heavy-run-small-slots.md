# heavy-run: the small class takes its slots from the host overlay (2027-01-01)

**Suite:** `tests/test-heavy-run-small-slots.sh` (new). A lane host's small queue ran 31 deep behind its one small slot.

**What it pins:** `.heavyRun.smallSlots` in the host overlay (config.json merged with config.<host>.json by
`scripts/lib/config_merge.py`, from heavy-run's own tree) gives the small class N slots the way the heavy class has them:
slot 1 the small lock, slot K `LOCK.K`, the same queue, and `--probe --small` / `--queue --small --json` count them.
The key absent is one slot; a value that is not 1-8 (9, 0, "x", "2", 2.5, null) is 22 with CMD not run. No caller
variable raises it: HEAVY_RUN_CONFIG and DREAMTEAM_HOST are not read for it, and HEAVY_RUN_SMALL_SLOTS only lowers it.
The heavy class keeps its own slots, and a gate-only host still refuses `--small`. The 15-min warning now says "a small
slot is held past 15 min" (tests/test-heavy-run.sh 19e). The other heavy-run suites that run small jobs pin
HEAVY_RUN_SMALL_SLOTS=1, as they pin HEAVY_RUN_SLOTS=1.

**Red first:** the red commit holds only tests; the counts are on the PR.

**Mutants:** `tests/perturb-heavy-run-small-slots.sh` (9 mutants), the first runner here to start with
`tests/mutant-preamble.sh` (the preamble of claude-config #739: no argument, and on a gate host only inside a --small or
--long ticket, any small or long slot counting).

**Not covered:** an overlay that config_merge.py calls invalid gives 1 slot, not an error (by reading; no row). The long
class still has one slot.
