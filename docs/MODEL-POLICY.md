# Model policy — lanes on Opus, their subagents on the cheapest model that fits the job

**The hard rule (JP, Sun 2026-12-27 18:30):** "Make sure all lanes use Opus and make sure that's a rule. We can still use
Sonnet and Haiku. Lanes can still use sonnet and haiku for discrete tasks, but lanes themselves have to be opus."

- **Every lane session runs on Opus** (`claude-opus-*`). No exceptions, no step down for one row. No `--model` means the
  fleet default below, and the launch passes that id by name: left out, `ANTHROPIC_MODEL` (which `cc sonnet` sets on a host)
  or a model in the lane's settings sidecar would decide.
- **Sonnet and Haiku are for a lane's discrete subagent tasks**, with the `MODEL-REASON:` first line
  `agent-model-guard.sh` demands.
- **The lead stays on Mythos.** It is not a lane.
- Enforced by `scripts/lane-launch.sh` and `scripts/lane-relaunch.sh` (they start nothing on another model) and watched by
  CHECK lane-model ("Mechanism" below).

JP, Sun 2026-12-06 17:3x: "the lead (Sen) should use mythos but we should use whichever model makes sense for
cost on the other lanes: haiku, sonnet, opus, fable". For lanes the rule above replaces it; for subagents it stands. It
superseded "Opus at max effort by default" (2026-07-01 / 2026-11-12). Why: every seat's weekly pool drains to zero and the pool is cost-weighted — a Mythos 5.1 turn costs it
2.5× an Opus 5.5 turn, Fable 5.2 2×, Sonnet 5.5 half, Haiku 5.5 a fortieth (API list, 2026-11-03 table).

## List price per MTok (in / out) the pool is weighted by

| model | id | in | out | vs Opus 5.5 |
|---|---|---|---|---|
| Haiku 5.5 | `claude-haiku-5-5` | 0.10 | 0.50 | 1/40 |
| Sonnet 5.5 | `claude-sonnet-5-5` | 2 | 10 | 1/2 |
| Opus 5.5 | `claude-opus-5-5` | 4 | 20 | 1 |
| Fable 5.2 | `claude-fable-5-2` | 8 | 40 | 2 |
| Fable 5.1 / Mythos 5.1 | `claude-fable-5-1` / `claude-mythos-5-1` | 10 | 50 | 2.5 |

## Per-lane assignment (from Sun 2026-12-27 18:30, at each lane's relaunch)

Four rows (money, techempower, luna-deadlines, nebula-management) were on Sonnet 5.5 from 2026-12-08 for cost. They are on
Opus since JP's rule of 2026-12-27 18:30.

| lane | host | job | model | reason |
|---|---|---|---|---|
| Sen (lead, spire) | familiar | routing, rulings, JP-facing | Mythos 5.1 | JP's word 12-06 |
| money | familiar | bookkeeping, credits, drafts | Opus 5.5 | JP 12-27: every lane on Opus; judgment calls go to Sen |
| techempower | familiar | admin docs, forms, drafts, site | Opus 5.5 | JP 12-27: every lane on Opus |
| luna-deadlines | familiar | deadlines, cards, filings | Opus 5.5 | JP 12-27: every lane on Opus |
| nebula-management | serialhub | research, docs, audits | Opus 5.5 | JP 12-27: every lane on Opus |
| Squire (web agent) | katana | browser driving in JP's Brave | Opus 5.5 | JP 2026-12-08 09:4x "squire should be opus": his-hands pages, no misreads; Sonnet tried 12-08 09:35–09:4x |
| plan-62 | familiar | plan site code, CHECKs, UI | Opus 5.5 | code JP sees daily; the visual gate |
| realmwatch | familiar | infra, deploys, fleet checks | Opus 5.5 | deployed infrastructure |
| ubox0 | familiar | host/infra | Opus 5.5 | deployed infrastructure |
| morpheus-palace | familiar | palace daemon, postgres | Opus 5.5 | data + migrations |
| morpheus-raven | serialhub | raven bus (Go, NATS) | Opus 5.5 | cross-host messaging code |
| subagents: sweeps, counts, format checks | any | mechanical | Haiku 5.5 | `MODEL-REASON:` line required by `agent-model-guard.sh` |
| subagents: review / xreview second reads | any | judgment | inherit (lane's model) | — |

A lane that is not in the table runs on Opus too. Fable is never a default. Any explicit `model` on a
subagent needs `MODEL-REASON:` as the prompt's first line (hook `~/.claude/hooks/agent-model-guard.sh`, test
`~/.claude/tests/test-agent-model-guard.sh`).

## Local first (JP #5489, 2026-12-20: "always utilize our local GPU models when we can")

A lane gives a task in this table to our own GPUs first, through its forge alias. It uses a paid model (a Claude seat,
Haiku included, or a paid API) only when the local answer fails that task's check, and says so where it reports the
work: `local failed: <check>`. A paid call through the gateway carries the same record as a request tag,
`local-failed:<check>` (`metadata.tags` in the body). `<check>` is the short name in the table's last column. No caller
sends the tag yet (2026-12-29); the first is expected to be `scripts/local-jobs.sh`, through `scripts/local-model.sh`.
"It is quicker" is not a reason. The tables above still decide which paid model does the rest.

| task | forge alias | local model | the check that allows paid |
|---|---|---|---|
| mail sorting, star routing | `mail-sort`, `star-route` | katana-qwen35-9b, then B60 | `label`: the label is not in the allowed set |
| brief and digest summaries; log and transcript digests | `brief-summary` | katana-qwen35-9b, then B60 | `source-line`: a line it cites is not in the source |
| dream judging | `dream-judge` | B60 | `rubric`: the verdict does not parse to the rubric's fields |
| ask and card wording; commit-message and changelog drafts | `ask-wording` | B60 | `format`: the ask gateway refuses it, or the caller's format check fails |
| first-pass code-review lens | `code-review-lens` | B60 | `finding`: the answer is neither a finding with a file:line in the diff nor an explicit "no findings" |
| embeddings | `embed` | familiar-nomic-embed | none: local only, fails closed (one vector space) |
| household text (Home Assistant) | `ember` | B60 | none: local only, never a cloud provider |

B60 is Ember's model, `b60-qwen36-coder`, on familiar's Arc Pro B60.

- **Counts, format and lint reads** are a script's job first. Where a model is needed, use the alias that fits the shape.
- **`donkey` is not in the table.** `donkey-4b` serves one request at a time, for the emberburrito donkey only. The forge
  keeps it out of every other chain so that fleet load never starves it.
- **Not local-grade:** deployed infrastructure, security and guard code, legal, money, anything sent as JP, code changes
  across several files, and the cross-model review (`xreview`). These stay on the paid tables.
- **When a local model does not answer,** the gateway moves on along the alias's chain. The four sorting, summary and
  judging aliases end on credit-funded cloud models (Nebius, then Bedrock), and `ask-wording` on Nebius. That fallback is
  allowed and is not a paid use under this rule; the CHECK counts it as neither local nor paid. The gateway cannot see a
  bad answer: the caller runs the check in the table.

Mechanism: the forge's routing rule `local-first` refuses an alias marked `mechanical: true` whose chain does not start
on a local model. CHECK local-model-share (teamclaude, Mondays 05:20, Flow 50167443) reads a week of the gateway's
spend log: calls and tokens served local and paid, per key alias, on those aliases (`mail-sort`, `star-route`,
`brief-summary`, `dream-judge`, `embed`). It fails on a call served by a provider it does not know. A paid call without
the tag is named by key: a warn that says no caller sends the tag yet, and a fail once a caller that sends it is listed
in the check. Until then no week reads ok; a week in which no local model served a call, and a week with no calls, are
each a warn, never an ok. The tag is the caller's claim: nothing checks that it is true. Not covered, no mechanism yet
(2026-12-29): the other aliases, and table work a lane gives straight to a Claude seat or a Haiku subagent, which never
reaches the gateway.

## Lane hosts

JP, Sun 2026-12-27 18:36: "we should be using familiar and serialhub and katana before using ubox as a lane right?" A new
lane goes on the first host in this order that has room:

1. familiar
2. serialhub
3. gpu0, gpu1
4. katana: 2 to 3 lanes, and only while JP is at it
5. exchange

**ubox0 carries no lane:** it is the production VM host. `lane-launch.sh` and `lane-relaunch.sh` refuse to start one there
without a dated reason of the last 7 days (`--host-reason "YYYY-MM-DD: why"`), so a boot relaunch never does. The order itself is not
enforced: the scripts know the host they run on, not whether an earlier one has room.

**On familiar a lane starts in the idle I/O class at nice 15** (`lane_prio` in `scripts/lib/lane-launch-lib.sh`, friction
2026-12-31 07:06), and so does everything it starts. A lane that was already running keeps what it has until its next
launch. Pane teammates are started by tmux and get neither. familiar's disks run mq-deadline, which lets an idle request
wait for the others (10 s at most); that is an order, not a cap: a lane that reads alone still gets the whole disk. The
bound is io.cost with a weight on the lanes (`scripts/host/io-shield`).

## Fleet default

The fleet default is **an Opus model**: the `.model` in `~/.claude/settings.json` on every fleet host (familiar,
katana, serialhub, gpu0, gpu1), the model a session starts on when nothing names another, is any `claude-opus-*` id.
Which Opus is JP's pick in his synced settings file: `claude-opus-5-6` since 2026-12-28 13:09 (it was `claude-opus-5-5`).
Watched by CHECK model-default (`scripts/model-default-check.sh`, hourly; friction row b64488d), which judges with
`lane_model_ok`, the one Opus test of the lane launch, so no pinned id there has to follow his pick (a pinned id failed
every host on 2026-12-30 06:38 when he moved to 5.6; Sen 06:43). A lane's own model comes from the table above, through
the registry; a lane that names none starts on `LANE_DEFAULT_MODEL` in `scripts/lib/lane-launch-lib.sh`,
`claude-opus-5-5` today, whatever settings.json says.

## Mechanism

- The lead (Sen) is relaunched by `scripts/lead-launch.sh`, which passes `--model` every time: `LEAD_MODEL` as the
  launch-env file (`~/.config/claude-code/env.sh`) sets it, else `LEAD_MODEL_DEFAULT` in the script, which is this
  table's Sen row (`claude-mythos-5-1`). Never settings.json `.model`: that is the fleet default (2026-12-17, JP 09:1x).
  `tests/test-lead-watchdog.sh` 11b pins the default to the Sen row: change both together.
- **Every lane on Opus:** `lane_model_ok` in `scripts/lib/lane-launch-lib.sh` is the one test. `lane-launch.sh` refuses a
  `--model`, and `lane-relaunch.sh` a recorded model, that is not a `claude-opus-*` id: nothing is started, exit 1, one
  stderr line naming the rule. CHECK lane-model (`scripts/lane-model-check.sh`, nightly, and for its own host after a
  relaunch) reads every registered lane's pane title and record and fails when one is not on Opus.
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
