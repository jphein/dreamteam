# Model policy — the cheapest model that fits the job

JP, Sun 2026-12-06 17:3x: "the lead (Sen) should use mythos but we should use whichever model makes sense for
cost on the other lanes: haiku, sonnet, opus, fable". Supersedes "Opus at max effort by default" (2026-07-01 /
2026-11-12). Why: every seat's weekly pool drains to zero and the pool is cost-weighted — a Mythos 5.1 turn costs it
2.5× an Opus 5.5 turn, Fable 5.2 2×, Sonnet 5.5 half, Haiku 5.5 a fortieth (API list, 2026-11-03 table).

## List price per MTok (in / out) the pool is weighted by

| model | id | in | out | vs Opus 5.5 |
|---|---|---|---|---|
| Haiku 5.5 | `claude-haiku-5-5` | 0.10 | 0.50 | 1/40 |
| Sonnet 5.5 | `claude-sonnet-5-5` | 2 | 10 | 1/2 |
| Opus 5.5 | `claude-opus-5-5` | 4 | 20 | 1 |
| Fable 5.2 | `claude-fable-5-2` | 8 | 40 | 2 |
| Fable 5.1 / Mythos 5.1 | `claude-fable-5-1` / `claude-mythos-5-1` | 10 | 50 | 2.5 |

## Per-lane assignment (from Mon 2026-12-08 08:1x, at each lane's relaunch)

| lane | host | job | model | reason |
|---|---|---|---|---|
| Sen (lead, spire) | familiar | routing, rulings, JP-facing | Mythos 5.1 | JP's word 12-06 |
| money | familiar | bookkeeping, credits, drafts | Sonnet 5.5 | text + arithmetic over records; judgment calls go to Sen |
| techempower | familiar | admin docs, forms, drafts, site | Sonnet 5.5 | templated writing, reviewed by the lane's gates |
| luna-deadlines | familiar | deadlines, cards, filings | Sonnet 5.5 | tracking and drafting |
| nebula-management | serialhub | research, docs, audits | Sonnet 5.5 | reading and synthesis; a hard multi-source row may name Fable on the row |
| Squire (web agent) | katana | browser driving in JP's Brave | Opus 5.5 | JP 2026-12-08 09:4x "squire should be opus": his-hands pages, no misreads; Sonnet tried 12-08 09:35–09:4x |
| plan-62 | familiar | plan site code, CHECKs, UI | Opus 5.5 | code JP sees daily; the visual gate |
| realmwatch | familiar | infra, deploys, fleet checks | Opus 5.5 | deployed infrastructure |
| ubox0 | familiar | host/infra | Opus 5.5 | deployed infrastructure |
| morpheus-palace | familiar | palace daemon, postgres | Opus 5.5 | data + migrations |
| morpheus-raven | serialhub | raven bus (Go, NATS) | Opus 5.5 | cross-host messaging code |
| subagents: sweeps, counts, format checks | any | mechanical | Haiku 5.5 | `MODEL-REASON:` line required by `agent-model-guard.sh` |
| subagents: review / xreview second reads | any | judgment | inherit (lane's model) | — |

A lane may ask Sen for a step up for one row (write it on the row); Fable is never a default. Any explicit `model` on a
subagent needs `MODEL-REASON:` as the prompt's first line (hook `~/.claude/hooks/agent-model-guard.sh`, test
`~/.claude/tests/test-agent-model-guard.sh`).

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

## API share (Sen 2026-12-27 08:0x, until the seat cancellations)

JP 2026-12-26 07:34: use up the prepaid API credit as well as the seats. teamclaude's `overflow.directClients` sends
every request from a named client key straight to the API key, whatever the pool holds (stacked on teamclaude #227;
NOT live until that deploys, then this section is in force).

- The named lane is **wisp**. It runs on its own client key: `claude --settings ~/.config/teamclaude-client/wisp.settings.json`.
- **Oracles and subagents count toward the share only when they run as their own `claude` process on the share key**:
  a tmux worker, or `claude -p`, started with `--settings ~/.config/teamclaude-client/api-share.settings.json`. A
  subagent from the Agent tool runs inside its lead's process and goes through the lead's key and route, so it counts
  as the lead's traffic. To bill one to the API, run it as a worker.
- The model does not change: the share changes who pays, not which model a job gets (the table above still applies).
- The two settings files (0600) are written at the deploy, from client keys added to `proxy.clientKeys`. Until then a
  `--settings` path that does not exist is an error, so do not use it yet.
- Mechanism: teamclaude `overflow.directClients` (config, reversible by a reload) and the overflow status's per-client
  calls and dollars, read at the lead's 20:33 pass. Before the deploy: none yet (2026-12-27).
