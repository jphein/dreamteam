#!/usr/bin/env bash
# dreamteam — local-model.sh: the OPTIONAL local-model lane (issue #16; the gateway adapter: Flow row 4159452b).
#
# A consumer SEAM (not a hook) for offloading work that does NOT need frontier
# reasoning onto local models: mechanical bulk (rename/format/comment sweeps,
# commit-message & changelog stubs), cron summaries (morning-briefing.sh /
# self-audit.sh digests), embeddings (palace/dreamteam search), and pre-filter
# triage (which files/logs a real agent should read). JP's model ruling
# (2026-07-01) STANDS — this is NOT a third agent-brain tier; agent reasoning
# stays Fable 5 → latest Opus, never sonnet/haiku/local. See the skill's
# "Local-Model Lane" section for what belongs here and the oracle-before-commit
# verification law. The jobs themselves live in scripts/local-jobs.sh.
#
# TWO BACKENDS, in this order:
#   1. the forge GATEWAY (LiteLLM, OpenAI-compatible): POST <gateway>/v1/chat/completions with a model ALIAS
#      (the gateway's own routing chain picks the local box that serves it; its answer names the model that did).
#      Needs the gateway URL, the alias and a 0600 KEY FILE (never a key in config, env or argv). Any failure
#      there (unreachable, refused key, an error body, an empty answer) is one line under --check and a fall
#      through to 2; it is never a hard stop.
#   2. raw OLLAMA: POST <host>/api/generate, as before.
#   Neither answers → exit 3, as before. --embed goes to the embed server (embedApi openai: <embedHost>/v1/embeddings
#   with its own key file; ollama (default): <host>/api/embeddings).
#
# CONTRACT (deliberately UNLIKE the hook scripts — those always exit 0; this one
# signals availability by EXIT CODE so a caller can fall back to the cloud):
#   local-model.sh [--model M] [--system S] [--timeout N] [--stats] "prompt"   # generate → stdout
#   printf '%s' "prompt" | local-model.sh [--model M]                          # prompt on stdin
#   local-model.sh --embed [--model M] "text"                                  # embedding JSON array → stdout
#   local-model.sh --check                                                     # human status → STDERR (stdout stays clean)
#   local-model.sh --available                                                 # quiet probe (no output at all)
#   --tag local-failed:<check>: the record that a local answer failed its check (docs/MODEL-POLICY.md; local-jobs.sh
#            prints it), sent as metadata.tags on the gateway call; raw Ollama keeps no log, so it carries none
#   --stats: ONE JSON line on stderr per completed call: {"backend","model","served_by","prompt_tokens",
#            "completion_tokens","seconds","tok_s"} (the measured line per job; nothing without the flag)
#
#   exit 0  → success; completion / embedding array on STDOUT
#             (or, for --check/--available, the lane is usable)
#   exit 3  → lane UNAVAILABLE: disabled, no backend answering, curl/jq missing,
#             model/API error, or empty completion. NOTHING on stdout. The caller
#             MUST fall back to the cloud path.
#   exit 1  → usage error (a generate/embed call with no prompt/text; a --tag of another shape, or with --embed).
#
# Config lane (.local in config.json) + the private overlay + env overrides (env > overlay > config > default):
#   enabled        (bool, DEFAULT false)  DREAMTEAM_LOCAL_ENABLED          — only literal true arms it (config/env only)
#   host           (url)                  DREAMTEAM_LOCAL_HOST             default http://localhost:11434 (raw Ollama)
#   model          (str)                  DREAMTEAM_LOCAL_MODEL            default qwen3.5:9b-q4_K_M (raw Ollama)
#   gateway        (url)                  DREAMTEAM_LOCAL_GATEWAY          default none: no gateway (host data: overlay)
#   gatewayModel   (alias)                DREAMTEAM_LOCAL_GATEWAY_MODEL    default brief-summary (a mechanical alias)
#   gatewayKeyFile (path)                 DREAMTEAM_LOCAL_GATEWAY_KEY_FILE default ~/.config/dreamteam/gateway.key, 0600
#   embedApi       (ollama|openai)        DREAMTEAM_LOCAL_EMBED_API        default ollama
#   embedHost      (url)                  DREAMTEAM_LOCAL_EMBED_HOST       default = host
#   embedModel     (str)                  DREAMTEAM_LOCAL_EMBED_MODEL      default nomic-embed-text:v1.5
#   embedKeyFile   (path)                 DREAMTEAM_LOCAL_EMBED_KEY_FILE   default ~/.config/dreamteam/embed.key, 0600 (openai only)
#   timeoutSec     (int)                  DREAMTEAM_LOCAL_TIMEOUT          default 120 (per-request curl cap)
set -uo pipefail
ROOT="${CLAUDE_PLUGIN_ROOT:-$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)}"
CFG="${DREAMTEAM_CONFIG:-$ROOT/config.json}"
RC_OK=0; RC_USAGE=1; RC_UNAVAIL=3

# ── args ─────────────────────────────────────────────────────────────────────
MODE=generate                       # generate | embed | check | available
MODEL=""; SYSTEM=""; TIMEOUT=""; PROMPT=""; STATS=0; TAGGED=0; TAG=""
while [ $# -gt 0 ]; do
  case "$1" in
    --embed)     MODE=embed; shift;;
    --check)     MODE=check; shift;;
    --available) MODE=available; shift;;
    --stats)     STATS=1; shift;;
    --model)     MODEL="${2:-}"; shift 2 2>/dev/null || shift;;
    --model=*)   MODEL="${1#--model=}"; shift;;
    --system)    SYSTEM="${2:-}"; shift 2 2>/dev/null || shift;;
    --system=*)  SYSTEM="${1#--system=}"; shift;;
    --tag)       TAGGED=1; TAG="${2:-}"; shift 2 2>/dev/null || shift;;
    --tag=*)     TAGGED=1; TAG="${1#--tag=}"; shift;;
    --timeout)   TIMEOUT="${2:-}"; shift 2 2>/dev/null || shift;;
    --timeout=*) TIMEOUT="${1#--timeout=}"; shift;;
    -h|--help)   sed -n '2,55p' "$0"; exit 0;;
    --)          shift; PROMPT="${*:-}"; break;;
    *)           PROMPT="$1"; shift;;
  esac
done

if [ "$TAGGED" = 1 ] && { [ "$MODE" != generate ] || ! [[ "$TAG" =~ ^local-failed:[a-z0-9][a-z0-9-]{0,39}$ ]]; }; then
  echo "local-model.sh: --tag takes local-failed:<check> (lower case, digits, '-'), on a generate call" >&2; exit $RC_USAGE
fi

# Prompt may arrive on stdin — but only READ it for generate/embed and only when
# stdin is NOT a tty (so an interactive `--check` never blocks on cat).
if [ "$MODE" = generate ] || [ "$MODE" = embed ]; then
  if [ -z "$PROMPT" ] && [ ! -t 0 ]; then PROMPT="$(cat 2>/dev/null || true)"; fi
fi

# ── config / env resolution ──────────────────────────────────────────────────
# Strings/ints only — jq's // is safe for them (they're never boolean-false).
# A private per-host overlay (a flat JSON object) wins over config.json, so a host-specific address (a GPU box, the
# gateway) never lands in this public repo. It never arms the lane: `enabled` stays env/config only.
OVERLAY="${DREAMTEAM_LOCAL_OVERLAY:-${XDG_CONFIG_HOME:-$HOME/.config}/dreamteam/local.json}"
getcfg() {
  local v=""
  [ -r "$OVERLAY" ] && v="$(jq -r --arg k "$1" '.[$k] // empty | tostring' "$OVERLAY" 2>/dev/null)"
  [ -z "$v" ] && v="$(jq -r --arg k "$1" --arg d "$2" '.local[$k] // $d' "$CFG" 2>/dev/null)"
  [ -n "$v" ] && printf '%s' "$v" || printf '%s' "$2"
}
have() { command -v "$1" >/dev/null 2>&1; }

# enabled — env wins; else config. Deliberately AVOIDS jq's `//` (which treats
# false as null, making `.local.enabled // true` un-disableable): only a literal
# `true` arms the lane, so absent/null/false all stay OFF.
enabled() {
  if [ -n "${DREAMTEAM_LOCAL_ENABLED:-}" ]; then
    case "$DREAMTEAM_LOCAL_ENABLED" in true|1|yes|on) return 0;; *) return 1;; esac
  fi
  [ "$(jq -r 'if .local.enabled == true then "1" else "0" end' "$CFG" 2>/dev/null || echo 0)" = "1" ]
}

CONFDIR="${XDG_CONFIG_HOME:-$HOME/.config}/dreamteam"
HOST="${DREAMTEAM_LOCAL_HOST:-$(getcfg host http://localhost:11434)}"; HOST="${HOST%/}"
GATEWAY="${DREAMTEAM_LOCAL_GATEWAY:-$(getcfg gateway "")}"; GATEWAY="${GATEWAY%/}"
GW_MODEL="${DREAMTEAM_LOCAL_GATEWAY_MODEL:-$(getcfg gatewayModel brief-summary)}"
GW_KEYFILE="${DREAMTEAM_LOCAL_GATEWAY_KEY_FILE:-$(getcfg gatewayKeyFile "$CONFDIR/gateway.key")}"
EMBED_API="${DREAMTEAM_LOCAL_EMBED_API:-$(getcfg embedApi ollama)}"
EMBED_HOST="${DREAMTEAM_LOCAL_EMBED_HOST:-$(getcfg embedHost "$HOST")}"; EMBED_HOST="${EMBED_HOST%/}"
EMBED_KEYFILE="${DREAMTEAM_LOCAL_EMBED_KEY_FILE:-$(getcfg embedKeyFile "$CONFDIR/embed.key")}"
if [ -z "$MODEL" ]; then
  if [ "$MODE" = embed ]; then
    MODEL="${DREAMTEAM_LOCAL_EMBED_MODEL:-$(getcfg embedModel nomic-embed-text:v1.5)}"
  else
    MODEL="${DREAMTEAM_LOCAL_MODEL:-$(getcfg model qwen3.5:9b-q4_K_M)}"
  fi
fi
[ -z "$TIMEOUT" ] && TIMEOUT="${DREAMTEAM_LOCAL_TIMEOUT:-$(getcfg timeoutSec 120)}"
# the deadline is clamped (xreview #313 r1): a missing, zero or non-numeric value is the DEFAULT, never a disabled
# deadline (curl's --max-time 0 is "no limit", and a stripped "a5b" would be 5)
[[ "$TIMEOUT" =~ ^[0-9]{1,6}$ ]] && [ "$TIMEOUT" -ge 1 ] || TIMEOUT=120
trim() { local s="$1"; s="${s#"${s%%[![:space:]]*}"}"; s="${s%"${s##*[![:space:]]}"}"; printf '%s' "$s"; }
# scratch (xreview #313 r1): a 0700 directory of our own under $XDG_RUNTIME_DIR (user-private tmpfs), never /tmp or
# /var/tmp (RAM on these hosts, world-readable by name); without a runtime dir, under the user's cache. Removed in a trap.
scratch_dir() {
  local base="${XDG_RUNTIME_DIR:-}"
  { [ -n "$base" ] && [ -d "$base" ] && [ -O "$base" ]; } || { base="${XDG_CACHE_HOME:-$HOME/.cache}/dreamteam/run"; mkdir -p -m 700 "$base" 2>/dev/null || return 1; }
  mktemp -d "$base/dreamteam-lm.XXXXXX"
}

# ── the key file: a regular file, ours, 0600 (or tighter), one line. Its VALUE goes into a 0600 header file
# that curl reads (-H @file): never on argv (visible to every process of the user), never in any output.
KEYWHY=""; HDRDIR=""; HF=""
mkhdr() {  # mkhdr <keyfile> → sets HF to the header file path, or returns 1 with $KEYWHY set (no subshell: the reason must survive)
  local f="$1" mode k
  [ -f "$f" ] && [ ! -L "$f" ] || { KEYWHY="key file $f is missing (a 0600 file holding the key, placed by the lead)"; return 1; }
  mode=$(stat -c %a "$f" 2>/dev/null); case "$mode" in 400|600|200|000) ;; *) KEYWHY="key file $f must be 0600 (it is $mode)"; return 1;; esac
  k=$(head -n 1 "$f" 2>/dev/null | tr -d '\r'); [ -n "$k" ] || { KEYWHY="key file $f is empty"; return 1; }
  [ -n "$HDRDIR" ] || { HDRDIR=$(scratch_dir) || { KEYWHY="no private scratch dir for the header"; return 1; }; }
  HF="$HDRDIR/$(basename "$f").hdr"
  ( umask 077; printf 'Authorization: Bearer %s\n' "$k" > "$HF" ) || { KEYWHY="could not write the header file"; return 1; }
}
trap '[ -n "$HDRDIR" ] && rm -rf "$HDRDIR"' EXIT

# daemon_up — is an ollama actually answering at $HOST? Bounded so a hung daemon can't stall a caller.
daemon_up() {
  have curl && have jq || return 1
  curl -s --connect-timeout 2 --max-time 4 "$HOST/api/tags" 2>/dev/null | jq -e 'has("models")' >/dev/null 2>&1
}
# gateway_state — READY / DOWN / "key refused" / an error, for --check and the generate path's choice. Sets GWWHY.
GWWHY=""
gateway_state() {
  local hf resp code
  [ -n "$GATEWAY" ] || { GWWHY="none configured"; return 1; }
  mkhdr "$GW_KEYFILE" || { GWWHY="$KEYWHY"; return 1; }; hf=$HF
  resp=$(curl -s --connect-timeout 3 --max-time 8 -H "@$hf" "$GATEWAY/v1/models" 2>/dev/null) || { GWWHY="DOWN (no answer at $GATEWAY)"; return 1; }
  code=$(printf '%s' "$resp" | jq -r '.error.code // empty' 2>/dev/null)
  [ "$code" = 401 ] && { GWWHY="key refused (401 from $GATEWAY)"; return 1; }
  printf '%s' "$resp" | jq -e 'has("data")' >/dev/null 2>&1 || { GWWHY="unexpected answer at $GATEWAY/v1/models"; return 1; }
  return 0
}
now() { printf '%s' "${EPOCHREALTIME:-$(date +%s.%N)}"; }
stats() {  # stats <backend> <model> <served_by> <prompt_tokens> <completion_tokens> <seconds> [tok_s]
  [ "$STATS" -eq 1 ] || return 0
  jq -cn --arg b "$1" --arg m "$2" --arg s "$3" --argjson pt "${4:-0}" --argjson ct "${5:-0}" --argjson sec "$6" --argjson ts "${7:-null}" \
    '{backend:$b, model:$m, served_by:$s, prompt_tokens:$pt, completion_tokens:$ct, seconds:$sec, tok_s:(if $ts == null then (if $sec > 0 then ($ct / $sec * 100 | round / 100) else 0 end) else $ts end)}' >&2
}

# ── probe modes: --check (verbose→stderr) / --available (silent) ──────────────
if [ "$MODE" = check ] || [ "$MODE" = available ]; then
  say() { [ "$MODE" = check ] && printf '%s\n' "$1" >&2 || true; }   # NEVER stdout
  if ! enabled;               then say "local lane: DISABLED (.local.enabled is not true — opt in to arm)"; exit $RC_UNAVAIL; fi
  if ! have curl || ! have jq; then say "local lane: UNAVAILABLE (curl/jq missing)"; exit $RC_UNAVAIL; fi
  gw=1; if gateway_state; then say "gateway: READY $GATEWAY alias $GW_MODEL"; gw=0; else say "gateway: $GWWHY"; fi
  if daemon_up; then
    models="$(curl -s --max-time 4 "$HOST/api/tags" 2>/dev/null | jq -r '.models[]?.name' 2>/dev/null || true)"
    if printf '%s\n' "$models" | grep -qxF "$MODEL"; then mp="present"; else mp="NOT pulled → 'ollama pull $MODEL'"; fi
    say "ollama: READY host=$HOST model=$MODEL ($mp)"; ol=0
  else say "ollama: DOWN (no ollama responding at $HOST — 'ollama serve'?)"; ol=1; fi
  say "embed: $EMBED_API at $EMBED_HOST model $(getcfg embedModel nomic-embed-text:v1.5)"
  if [ "$gw" -eq 0 ] || [ "$ol" -eq 0 ]; then say "local lane: READY"; exit $RC_OK; fi
  say "local lane: DOWN (neither the gateway nor ollama answers)"; exit $RC_UNAVAIL
fi

# ── generate / embed ─────────────────────────────────────────────────────────
enabled || exit $RC_UNAVAIL                          # disabled → clean no-op, caller falls back
have curl && have jq || exit $RC_UNAVAIL             # toolchain absent → fall back
[ -n "$PROMPT" ] || { printf 'local-model.sh: no prompt/text supplied\n' >&2; exit $RC_USAGE; }

if [ "$MODE" = embed ]; then
  if [ "$EMBED_API" = openai ]; then
    mkhdr "$EMBED_KEYFILE" || exit $RC_UNAVAIL; hf=$HF
    body="$(jq -cn --arg m "$MODEL" --arg p "$PROMPT" '{model:$m, input:$p}')"
    t0=$(now)
    resp="$(curl -s --connect-timeout 3 --max-time "$TIMEOUT" -H "@$hf" -H 'Content-Type: application/json' "$EMBED_HOST/v1/embeddings" --data-binary "$body" 2>/dev/null)" || exit $RC_UNAVAIL
    emb="$(printf '%s' "$resp" | jq -c '.data[0].embedding // empty' 2>/dev/null || true)"
    [ -n "$emb" ] || exit $RC_UNAVAIL
    stats embed-openai "$MODEL" "$MODEL" "$(printf '%s' "$resp" | jq -r '.usage.prompt_tokens // 0')" 0 "$(jq -n --argjson a "$t0" --argjson b "$(now)" '($b - $a) * 1000 | round / 1000')" 0
    printf '%s\n' "$emb"; exit $RC_OK
  fi
  daemon_up || exit $RC_UNAVAIL                      # ollama absent/down → fall back
  body="$(jq -cn --arg m "$MODEL" --arg p "$PROMPT" '{model:$m, prompt:$p}')"
  resp="$(curl -s --connect-timeout 3 --max-time "$TIMEOUT" "$EMBED_HOST/api/embeddings" --data-binary "$body" 2>/dev/null)" || exit $RC_UNAVAIL
  emb="$(printf '%s' "$resp" | jq -c '.embedding // empty' 2>/dev/null || true)"
  [ -n "$emb" ] || exit $RC_UNAVAIL
  printf '%s\n' "$emb"
  exit $RC_OK
fi

# generate, 1: the gateway (OpenAI-compatible chat; the alias is the model; temperature 0; no stream)
if [ -n "$GATEWAY" ] && mkhdr "$GW_KEYFILE" && hf=$HF; then
  if [ -n "$SYSTEM" ]; then msgs="$(jq -cn --arg p "$PROMPT" --arg s "$SYSTEM" '[{role:"system",content:$s},{role:"user",content:$p}]')"
  else msgs="$(jq -cn --arg p "$PROMPT" '[{role:"user",content:$p}]')"; fi
  body="$(jq -cn --arg m "$GW_MODEL" --argjson msgs "$msgs" --arg tag "$TAG" '{model:$m, messages:$msgs, stream:false, temperature:0} + (if $tag == "" then {} else {metadata:{tags:[$tag]}} end)')"
  t0=$(now)
  if resp="$(curl -s --connect-timeout 3 --max-time "$TIMEOUT" -H "@$hf" -H 'Content-Type: application/json' "$GATEWAY/v1/chat/completions" --data-binary "$body" 2>/dev/null)"; then
    out="$(trim "$(printf '%s' "$resp" | jq -r '.choices[0].message.content // empty' 2>/dev/null || true)")"
    if [ -n "$out" ]; then                           # a whitespace-only answer is empty: fall through
      sec=$(jq -n --argjson a "$t0" --argjson b "$(now)" '($b - $a) * 1000 | round / 1000')
      stats gateway "$GW_MODEL" "$(printf '%s' "$resp" | jq -r '.model // "?"')" "$(printf '%s' "$resp" | jq -r '.usage.prompt_tokens // 0')" "$(printf '%s' "$resp" | jq -r '.usage.completion_tokens // 0')" "$sec"
      printf '%s\n' "$out"; exit $RC_OK
    fi
  fi
fi
# generate, 2: raw ollama — `system` is optional (top-level ollama param); stream off for one shot.
daemon_up || exit $RC_UNAVAIL                        # ollama absent/down → fall back
# think:false — a thinking model spends most of its tokens thinking (measured 2026-11-29: 802 of 1351 on a triage);
# the lane's jobs are mechanical, so the answer is asked for directly. Ollama < 0.9 ignores the key.
if [ -n "$SYSTEM" ]; then
  body="$(jq -cn --arg m "$MODEL" --arg p "$PROMPT" --arg s "$SYSTEM" '{model:$m, prompt:$p, system:$s, stream:false, think:false}')"
else
  body="$(jq -cn --arg m "$MODEL" --arg p "$PROMPT" '{model:$m, prompt:$p, stream:false, think:false}')"
fi
t0=$(now)
resp="$(curl -s --connect-timeout 3 --max-time "$TIMEOUT" "$HOST/api/generate" --data-binary "$body" 2>/dev/null)" || exit $RC_UNAVAIL
out="$(trim "$(printf '%s' "$resp" | jq -r '.response // empty' 2>/dev/null || true)")"
[ -n "$out" ] || exit $RC_UNAVAIL                    # empty, absent or whitespace-only completion → fall back
sec=$(jq -n --argjson a "$t0" --argjson b "$(now)" '($b - $a) * 1000 | round / 1000')
ts=$(printf '%s' "$resp" | jq -r 'if (.eval_duration // 0) > 0 then ((.eval_count // 0) / (.eval_duration / 1e9) | round) else null end')
stats ollama "$MODEL" "$MODEL" "$(printf '%s' "$resp" | jq -r '.prompt_eval_count // 0')" "$(printf '%s' "$resp" | jq -r '.eval_count // 0')" "$sec" "$ts"
printf '%s\n' "$out"
exit $RC_OK
