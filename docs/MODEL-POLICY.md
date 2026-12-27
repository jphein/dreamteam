# Model policy: every lane on Opus; Sonnet and Haiku only for one bounded mechanical item

JP, Sat 2026-12-26 17:45 (relayed by the lead): "agents are not sonnet anymore, just use sonnet for very discrete
tasks". This supersedes the cheapest-model-per-lane policy of 2026-12-06 ("the lead (Sen) should use mythos but we should
use whichever model makes sense for cost on the other lanes"). The lead stays on Mythos.

The rule:
- Every lane runs `claude-opus-5-5`.
- Sonnet or Haiku runs only as a subagent doing ONE bounded mechanical item (a sweep, a count, a format check) under an
  Opus lead.
- Sonnet or Haiku never runs a lane, and never runs anything that owns a row.

The price table below still says what each turn costs the pool.

## List price per MTok (in / out) the pool is weighted by

| model | id | in | out | vs Opus 5.5 |
|---|---|---|---|---|
| Haiku 5.5 | `claude-haiku-5-5` | 0.10 | 0.50 | 1/40 |
| Sonnet 5.5 | `claude-sonnet-5-5` | 2 | 10 | 1/2 |
| Opus 5.5 | `claude-opus-5-5` | 4 | 20 | 1 |
| Fable 5.2 | `claude-fable-5-2` | 8 | 40 | 2 |
| Fable 5.1 / Mythos 5.1 | `claude-fable-5-1` / `claude-mythos-5-1` | 10 | 50 | 2.5 |

## Lane default

`claude-opus-5-5` is every lane's model: `LANE_MODEL_DEFAULT` in `scripts/lane-launch.sh`, used when a launch names no
`--model`, recorded in the lane registry and kept by `lane-relaunch.sh`.

| who | host | job | model | reason |
|---|---|---|---|---|
| Sen (lead, spire) | familiar | routing, rulings, JP-facing | Mythos 5.1 | JP's word 12-06; `scripts/lead-launch.sh` (below) |
| every lane: money, techempower, luna-deadlines, nebula-management, Squire, plan-62, realmwatch, ubox0, morpheus-*, teamclaude, ha, ... | its own | owns rows | Opus 5.5 | JP 2026-12-26 17:45 |
| a subagent doing ONE bounded mechanical item (a sweep, a count, a format check) under an Opus lead | any | mechanical | Sonnet 5.5 or Haiku 5.5 | `MODEL-REASON:` first line names the item (`agent-model-guard.sh`) |
| subagents: review, second reads, anything that owns a row | any | judgment | inherit (the lane's Opus) | no explicit model |

A row may ask Sen for a step UP (Fable) for that row only, written on the row; Fable is never a default. A step DOWN to
Sonnet or Haiku is never a lane's model. CHECK model-default (`scripts/model-default-check.sh`, hourly) reads the lane
registry: a registered, unparked lane on Sonnet or Haiku is a fail, a step up or a lane with no model recorded is a warn.
Any explicit `model` on a subagent needs `MODEL-REASON:` as the prompt's first line (hook
`~/.claude/hooks/agent-model-guard.sh`, test `~/.claude/tests/test-agent-model-guard.sh`; that hook still carries the
12-06 wording: a friction row tracks bringing it to this policy).

## Fleet default

`claude-opus-5-5` is the fleet default: the `.model` in `~/.claude/settings.json` on every fleet host (familiar,
katana, serialhub, gpu0, gpu1), the model a session starts on when nothing names another. A lane's own model comes
from the table above, through the registry. Watched by CHECK model-default (`scripts/model-default-check.sh`, hourly;
friction row b64488d), whose constant `EXPECTED_DEFAULT` must change together with this line.

## Mechanism

- The lead (Sen) is relaunched by `scripts/lead-launch.sh`, which passes `--model` every time: `LEAD_MODEL` as the
  launch-env file (`~/.config/claude-code/env.sh`) sets it, else `LEAD_MODEL_DEFAULT` in the script, which is this
  table's Sen row (`claude-mythos-5-1`). Never settings.json `.model`: that is the fleet default (2026-12-17, JP 09:1x).
  `tests/test-lead-watchdog.sh` 11b pins the default to the Sen row: change both together.
- The lane registry carries each lane's model (`scripts/lane-registry.sh record <lane> --model <id>`); `lane-relaunch.sh`
  starts it with that model. Changing a running lane's model = a relaunch at its next idle (Monday 08:1x first).
- CHECK seat-need (plan-62 row b46cc922) reports assistant messages per model per lane per day from the transcripts and
  the registry's model per lane; a lane running above its table row is a warn.
- Effort stays `high` by default on every lane; `xhigh`/`max` only on a row that says why.
