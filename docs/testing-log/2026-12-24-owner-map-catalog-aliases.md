# owner-map: known lanes include the catalog's aliases (Flow 5550c573)

**Suite:** `tests/test-owner-map.sh`, the section that runs the real sources through `scripts/lib/known_lanes.py` (a throwaway root,
a fixture catalog, an overlay, no registry). Earlier entry: `2026-12-22-owner-map-known-lanes.md`.

**What it pins now:**
- known: an active agent's catalog alias (`cat-lane` lists `cat-deadlines`);
- unknown: a retired agent's alias (`old-lane`, retired, lists `old-alias`);
- unknown: a letter of an `aliases` that is a string, not a list (`plain-lane` has `aliases: xy`; `x` is refused);
- the helper's own output is exactly `cat-deadlines cat-lane far-lane plain-lane`: bad aliases (`"Bad Alias"`, the number 7) are
  dropped like the bad overlay entry.

**Red first:** with the reader unchanged, "known: an active agent's catalog alias" and the helper's sorted list failed (99 passed,
2 failed); the two refusals passed (controls). 101 passed, 0 failed with the change.

**Mutants (`tests/perturb-owner-map.sh`):** `kl.py: aliases are not read` and `kl.py: an aliases string is split`, both red;
a retired agent's aliases counting is already caught by `kl.py: a retired catalog id counts` (k4 and k7 both fail). The `^kl`
subset: 12 red, 0 still green, 0 not applied.

**Not covered:** the catalog side (the `aliases` field and its validation) is lexicon's, tested there
(`go/agents_test.go`, lexicon PR 164). A host without a lexicon tree still names such a lane in its overlay's
`.ownerMap.knownLanes`.

Order: Sen 2026-12-22 19:2x (Flow 5550c573).
