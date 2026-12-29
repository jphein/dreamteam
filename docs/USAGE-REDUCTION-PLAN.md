# Usage reduction — the measure → read → change loop

JP, Sun 2026-12-06 17:5x: "be very thorough pls, we need to get our usage down, but do more work" · 18:0x: "we need
to log and measure, then read the results, then implement more changes, in a loop". Goal it serves: 8 Team seats → 5
by 2027-01-31 (`project_seat_reduction_goal_2027_01_31`), with the same or more shipped per day.

## The loop (daily, owned by the lead's 08:11 pass)

1. **Measure** (automatic, every day): `plan data/usage-ledger/<day>.jsonl` (seats, buckets, walls, per-client tokens,
   every ~1–5 min) · `data/token-efficiency.jsonl` (cache read, messages between sessions, cards + merges shipped,
   per item) · CHECK seat-need (plan-62 b46cc922): seats drained at once, wall minutes, messages per model per lane.
2. **Read** (08:11): one table on "Are we working?" (plan-62 14f462d2) and in the brief — per lane: model, turns,
   cache read, messages sent, items shipped, cost-weighted units (turns × price ratio). Yesterday vs the 7-day median.
3. **Change** (one per day, written in the log below before it is made): the biggest measured line gets one lever;
   a change names the number it expects to move and by when.
4. **Judge** (next 08:11): the number moved or it did not; a change that did nothing in 3 days is reverted and logged.

Rule: no lever without a number. "Feels cheaper" is not a line in this file.

## Where the tokens go (measured, 12-02 → 12-06)

| line | measurement | source |
|---|---|---|
| Model mix | 45 % of fleet turns on Mythos 5.1 (2.5× Opus 5.5), 8 % Fable (2×) | transcripts `"model":` counts, 12-05/06 |
| Cache read per merged PR | 33–49 M most days, 71 M on 12-04; flat since 11-16 | token-efficiency.jsonl |
| Messages between sessions | 200–800 a day; each one is a full-context turn for the receiver | token-efficiency.jsonl `msgs` |
| Lead wake-ups | the sen-watch monitor woke the lead (Mythos, 450–720k context) every ~2 min on routine "ok" sweep lines | this session, 12-06 |
| Walls | 13 wall episodes in 4 days; 5–7 of 8 seats drained at once daily; Sunday 17:5x: 1 live seat (4 %) | usage-ledger |
| Shipped-item counter | cards closed = 0 since 11-27 (broken); per-item cost overstated | token-efficiency.jsonl |
| Subagents / oracles | inherit the lane's model (Mythos on the lead) unless told otherwise | agent-model-guard |

## Levers, ranked by measured size (each with its mechanism)

| # | lever | expected effect | mechanism | status |
|---|---|---|---|---|
| 1 | **Model by cost per lane** (lead Mythos; lanes Opus/Sonnet; mechanical Haiku) | −35–45 % cost-weighted drain at the same turn count | `docs/MODEL-POLICY.md`, registry `--model`, `/model` live, `agent-model-guard.sh` | live 12-06 18:0x: 9 lanes switched (Sonnet refused on 3 until the Mon 17:00 reset → Opus 5.5 meanwhile); **ended for lanes 12-27 18:30: every lane on Opus (JP)** |
| 2 | **Lead wakes only on anomalies** | −90 % of the lead's monitor turns (≈ 700 Mythos turns/day at 2-min cadence → ~60) | sen-watch filter drops routine `ok · 0 walled` lines | live 12-06 18:1x |
| 3 | **Fewer messages between sessions** | msgs/day 200–800 → < 150 | checkpoint-only reporting (11-16), no acks, one message carries several items; CHECK counts per lane | rule exists; count per lane goes on the daily table |
| 4 | **Smaller contexts** | cache read per turn down ~half | lanes compact at 45 %; the lead compacts at natural breakpoints; `output-styles/lane.md` | Steward threshold set 11-16; lead practice |
| 5 | **Subagents on the cheapest model** | oracles/verifiers on Sonnet, sweeps on Haiku | `MODEL-REASON:` line required; MODEL-POLICY rows | hook live 12-06 |
| 6 | **Headless `claude -p` runs in timers** | every mechanical CHECK that calls a model moves to Haiku or to no model at all | inventory of timers that invoke claude; each row says which | to measure (row below) |
| 7 | **Fix the shipped-item counter** | truthful cost per item | plan-62 eb1130a6 | ordered, due Tue |
| 8 | **Fable truth** | if a Fable request is served on a seat whose shared pool is 0, Fable buckets (70–93 % unused) are real capacity for the 2× price; if not, Fable is never a lever | one pinned 5-token request per model on a walled seat via `TC_ACCT` (teamclaude row) | ordered 12-06; the first attempt from the lead's shell got no proxy env (HTTP 000) |

## Change log (one line per change; the judge column is filled the next morning)

| date | change | expected number | judged |
|---|---|---|---|
| 12-06 18:0x | lanes switched: money, techempower (2 panes), plan-62, realmwatch, ubox0, morpheus-palace, teamclaude, morpheus-raven, nebula-management → Opus 5.5; techempower:1.1 → Sonnet 5.5 | Mythos share of fleet turns 45 % → ≤ 12 % (lead only) by 12-08 | |
| 12-06 18:1x | sen-watch drops routine ok lines | lead turns/day from the monitor ≤ 60 by 12-08 | |
| 12-08 08:1x | claude7 disabled in the proxy (rehearsal for 7 seats) | wall minutes/day at 7 seats ≤ 12-02→06 median | |
| 12-08 17:0x | retry Sonnet on money, techempower, luna-deadlines, nebula-management after the weekly reset | Sonnet share of lane turns ≥ 40 % by 12-10 | |
