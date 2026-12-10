# Backends

Outside services dreamteam talks to, by tier. Every row names what it needs and its status.

## Local model lane (`scripts/local-model.sh`, issue #16)

Optional and off by default (`.local.enabled`). Only for work that needs no frontier reasoning:
mechanical bulk, cron summaries, embeddings, pre-filter triage. Its output goes through the oracle
before any commit.

| Backend | API | Needs | Status | Token | Token-less by |
|---|---|---|---|---|---|
| Ollama on a desktop GPU box (RTX 2080 Ti, 11 GiB, Turing sm_75) | Ollama `/api/generate`, `/api/tags` | Ollama >= 0.40 as a user unit; host and model in the private overlay `~/.config/dreamteam/local.json` on each consumer; the box's firewall allows only the consumer host | **live 2026-11-12**: `qwen3.5:9b-q4_K_M` (6.6 GB, all in VRAM, 16k context, unloads after 5 idle minutes); 61-65 tok/s, summaries pass, code fails (table below) | none | — |
| Ollama embeddings | `/api/embeddings` | `nomic-embed-text:v1.5` pulled on the same box | the default `embedApi`; `--embed` exits 3 where it is not pulled and the caller falls back | none | — |
| The forge gateway (LiteLLM on the always-on box; OpenAI-compatible) | `/v1/chat/completions`, `/v1/models` | the URL and a model alias in the private overlay (`gateway`, `gatewayModel`); a 0600 key file the lead places (`gatewayKeyFile`) | **live since 2026-11-29 (row 4159452b)**: the FIRST backend of `local-model.sh`; its chain (e.g. `brief-summary` → the desktop 9B, the server's 35B, a cloud fallback) picks the box; raw Ollama is the fallback | unclear | — |
| The fleet's embedding server (an OpenAI-compatible llama-server serving nomic-embed-text-v1.5) | `/v1/embeddings` | `embedApi: openai`, `embedHost` in the overlay, a 0600 key file (`embedKeyFile`) | adapter live 2026-11-29 (row 4159452b); each host needs the key file placed | unclear | — |
| OpenAI-compatible llama-server (a server GPU, qwen3.6-35B-A3B) | `/v1/chat/completions` | reached through the gateway's chains above | served through the gateway since 2026-11-29; no direct adapter | unclear | — |

### Model choice for an 11 GiB Turing card (2026-11-12)

Picked by fit first, then quality, then freshness, because the card is shared with a live desktop:

1. **Qwen3.5-9B (Mar 2026), Q4_K_M, 6.6 GB.** Fits entirely in VRAM. MMLU-Pro 82.5 and LiveCodeBench
   65.6 (thinking mode, model-card figures via aggregators). Chosen.
2. **Gemma 4 E4B (Apr 2026).** Smaller and faster, clearly weaker (MMLU-Pro 69.4). A fallback.
3. **Qwen3.6-35B-A3B (Apr 2026) with experts offloaded to the CPU.** The strongest that runs, but its
   experts would sit in 12-15 GB of the desktop's RAM and load its 8-core CPU while someone works.
   Rejected for a shared desktop; it stays on the server GPU.

**Measured 2026-11-12 09:43** (Ollama 0.40.16, `num_ctx` 16384, temperature 0, thinking off, one request):

| Probe | Generation | Prompt | VRAM | Verdict |
|---|---|---|---|---|
| Summarise a 1,676-token README into 5 bullets | 64.7 tok/s | 2,104 tok/s | 7.8 GB loaded (1.0 GB before), 3.2 GB free | **pass**: 5 accurate bullets, 267 tokens |
| Write an ISO-8601 duration parser and 5 pytest tests | 61.0 tok/s | 467 tok/s | same | **fail**: 3,826 tokens for "code only"; its regex has 6 groups and the code unpacks 7, so every call raises |

For comparison, the server GPU's qwen3.6-35B-A3B generates about 50 tok/s. The 9B is faster, but only
good enough for summaries and triage. Keep code generation and review on the larger model.

Too big for this card: Qwen3.8-27B (dense, 18 GB at Q4), Qwen3.8-Flash-Next (125-180B MoE), Gemma 4
26B/31B.
