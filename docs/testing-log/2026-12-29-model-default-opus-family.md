# CHECK model-default judges the Opus family, not one id (Sen 2026-12-29 08:17, Flow d8c68d1d follow-up)

Why: the check pinned `claude-opus-5-5` while every host's `~/.claude/settings.json` says `claude-opus-5-6` since
2026-12-28 13:09, and the fleet runs Opus 5.5 and 5.6; it read "0 ok" for a fleet that keeps JP's rule (2026-12-27
18:30, family-level: "lanes themselves have to be opus").

- `tests/test-model-default-check.sh` (49 checks): the fixture is the real fleet (every host on `claude-opus-5-6`). ok
  names each host with its own id ("5 hosts on Opus: familiar claude-opus-5-6, ..."); Opus 5.5 and 5.6 mixed read ok,
  and so does a later id of the same shape (`claude-opus-12-34`). Fail: sonnet, haiku, mythos, the bare alias `opus`,
  `claude-opus`, `claude-opus-5`, `claude-opus-5-6-evil`, `claude-opus-5-6-1`, `claude-opus-5-6[1m]`, `claude-opus-5-x`,
  `claude-opus-5.6`, a leading or trailing space, upper case, an embedded newline, `xclaude-opus-5-6`, empty, unset, a
  non-string. Warn for unreachable / missing / unreadable / invalid, unchanged. The family seam
  (`DREAMTEAM_MODEL_DEFAULT_FAMILY`, one lower-case word, else back to opus) replaces the one-id seam. Static pins: the
  constant is `EXPECTED_FAMILY="opus"`, no `EXPECTED_DEFAULT` is left, `LANE_DEFAULT_MODEL` has the shape the check reads
  ok, MODEL-POLICY "Fleet default" names `claude-opus-<n>-<n>`, and its price table has an Opus 5.6 row.
- `tests/test-lane-registry.sh`: the lane default (`DEFM`) is read from `LANE_DEFAULT_MODEL` in
  `scripts/lib/lane-launch-lib.sh`, no longer from the check's constant, which is now a family.
- Red first: at 51206a7c, 43 FAIL / 6 ok (every `claude-opus-5-6` host read fail there).
- Mutants (by hand, `scratch/`, on a non-gate host, a fresh copy each through `MODELDEFAULT_SCRIPT`): 9 of 9 red, control
  green: no end anchor, no start anchor, any tail, a prefix test, one pinned id, ok without ids, the family seam
  unchecked, unset as warn, a case-insensitive match.
- NOT covered: the price of Opus 5.6 (the table row says "not recorded here"); the check live on familiar after the
  merge (its unit is deployed by hand).
