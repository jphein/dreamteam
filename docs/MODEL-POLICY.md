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

## Local first (2026-12-20: "always utilize our local GPU models when we can")

Work a local model can do goes to the local models first, through a forge alias. A paid model (a Claude seat, Haiku
included, or a cloud provider) takes it only when the local answer fails that task's machine check. The fallback is
recorded with its reason (`local failed: <check>`); "it is quicker" is not a reason. The table above still decides
which paid model a lane uses for the work below the line.

| task | forge alias (first entry serves) | local model | the check that sends it to paid |
|---|---|---|---|
| mail sorting, star routing | `mail-sort`, `star-route` | katana-qwen35-9b, then b60-qwen36-coder | the label is not in the allowed set |
| brief and digest summaries | `brief-summary` | katana-qwen35-9b, then b60-qwen36-coder | a line the summary cites is not in the source |
| dream judging | `dream-judge` | b60-qwen36-coder | the verdict does not parse to the rubric's fields |
| ask and card wording | `ask-wording` | b60-qwen36-coder | the ask gateway rejects the wording |
| first-pass code-review lens | `code-review-lens` | b60-qwen36-coder | no finding names a file:line in the diff |
| embeddings | `embed` | familiar-nomic-embed | none: local only, fails closed (one vector space) |
| household text (Home Assistant) | `ember` | b60-qwen36-coder | none: local only, never a cloud provider |
| mechanical subagent work now on Haiku: counts, format and lint reads, log and transcript digests, commit-message and changelog drafts, classification | `brief-summary` or `ask-wording` by shape | b60-qwen36-coder | the output fails the caller's parse or count check |

- `donkey` (donkey-4b, parallel 1) serves the emberburrito donkey only. It is kept out of every fleet chain, so fleet
  load never starves it.
- Not local-grade, staying on the paid table above: deployed infrastructure, security and guard code, legal, money and
  anything sent as the owner, code changes across several files, and the cross-model review (`xreview`).
- A local model that sleeps (each host above has `sleeps: true`) is woken by the gateway's first call. A wake that
  fails is a failed check, not a reason to skip local next time.

Mechanism: the forge routing rule `local-first` (a `mechanical: true` alias must start on a local model; the
gateway's rules tests refuse one that does not) and CHECK local-model-share (weekly, Flow 208a8b03). The CHECK reads
the gateway's spend logs and the forge model list: it reports the share of calls and tokens served local vs paid, per
lane, and names any lane that spends paid tokens on a task in the table above.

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
