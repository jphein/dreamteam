#!/usr/bin/env bash
# dreamteam — regression tests for the OPTIONAL local-model (ollama) lane (#16).
#
#   • scripts/local-model.sh — consumer SEAM (not a hook): generate/embed against
#     ollama, gated by a default-OFF ==false-safe .local.enabled switch, signalling
#     by EXIT CODE (0 ok / 3 unavailable→fall-back / 1 usage) so a caller can fall
#     back to the cloud. Degrades to a clean exit-3 no-op when ollama is absent.
#
# HERMETIC — no real ollama, no network:
#   A fake `curl` (baked into $BIN, dispatches on the ollama endpoint in argv,
#   honors FAKE_DAEMON=up|down, records every request to $REC) is wired through
#   the REAL local-model.sh via PATH. `jq` stays REAL — we exercise the true
#   config-parse + JSON-build/parse contract, not a reimplementation. Config lanes
#   and enable/disable are driven through the DREAMTEAM_CONFIG / DREAMTEAM_LOCAL_*
#   env seams, so no production config is touched.
#
# NON-VACUOUS: the disabled-blocks (§2/§3) and the enabled-succeeds (§5) cases are
#   a matched pair on the SAME prompt — only .local.enabled differs (3 vs 0) — so
#   the block paths are proven not to be trivially always-failing.
#
# Run standalone:  bash tests/test-local-model.sh   (exit 0 = all pass, 1 = any fail)
set -uo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
LM="$ROOT/scripts/local-model.sh"

PASS=0; FAIL=0
pass(){ echo "PASS: $1"; PASS=$((PASS+1)); }
fail(){ echo "FAIL: $1"; FAIL=$((FAIL+1)); }

TMP="$(mktemp -d)"; trap 'rm -rf "$TMP"' EXIT
BIN="$TMP/bin"; REC="$TMP/curl-rec.log"
mkdir -p "$BIN"

# fake curl — records "$*" (incl. the --data-binary body → the model is visible)
# to $REC, then either mimics a connection failure (FAKE_DAEMON=down → exit 7, no
# output) or returns canned ollama JSON keyed on the endpoint. $REC is baked in at
# write time; FAKE_DAEMON is read live from the env the script passes through.
HDR="$TMP/curl-headers.log"   # what a `-H @file` header file held (the key must reach the request, never argv/stdout)
cat > "$BIN/curl" <<CURL
#!/usr/bin/env bash
printf '%s\n' "\$*" >> "$REC"
prev=""; for a in "\$@"; do [ "\$prev" = -H ] && case "\$a" in @*) cat "\${a#@}" >> "$HDR" 2>/dev/null;; esac; prev="\$a"; done
case "\$*" in
  *gateway.example*|*embed.example*) [ "\${FAKE_GATEWAY:-up}" = down ] && exit 7
    [ "\${FAKE_GATEWAY:-up}" = 401 ] && { printf '%s' '{"error":{"message":"Invalid API Key","code":401}}'; exit 0; }
    case "\$*" in
      */v1/models*)           printf '%s' '{"data":[{"id":"brief-summary"},{"id":"mail-sort"}]}';;
      */v1/chat/completions*) [ "\${FAKE_WS:-}" = gateway ] && { printf '%s' '{"choices":[{"message":{"role":"assistant","content":"  \n\t \n"}}],"usage":{"prompt_tokens":4,"completion_tokens":3}}'; exit 0; }
                              printf '%s' '{"choices":[{"message":{"role":"assistant","content":"GATEWAY COMPLETION"}}],"usage":{"prompt_tokens":40,"completion_tokens":12},"model":"local/katana-qwen35-9b"}';;
      */v1/embeddings*)       printf '%s' '{"data":[{"embedding":[0.4,0.5]}],"usage":{"prompt_tokens":3}}';;
    esac; exit 0;;
esac
[ "\${FAKE_DAEMON:-up}" = down ] && exit 7
case "\$*" in
  */api/tags*)       printf '%s' '{"models":[{"name":"qwen2.5:14b-instruct-q4_K_M"},{"name":"nomic-embed-text:v1.5"}]}';;
  */api/generate*)   [ "\${FAKE_WS:-}" = ollama ] && { printf '%s' '{"response":" \n\n  ","done":true}'; exit 0; }
                     printf '%s' '{"response":"MOCK COMPLETION","done":true,"prompt_eval_count":30,"eval_count":9,"eval_duration":150000000}';;
  */api/embeddings*) printf '%s' '{"embedding":[0.1,0.2,0.3]}';;
  *)                 exit 0;;
esac
exit 0
CURL
chmod +x "$BIN/curl"

# config fixtures
CFG_ON="$TMP/on.json";     printf '%s' '{"local":{"enabled":true}}'  > "$CFG_ON"
CFG_OFF="$TMP/off.json";   printf '%s' '{"local":{"enabled":false}}' > "$CFG_OFF"
CFG_ABSENT="$TMP/none.json"; printf '%s' '{"memory":{"maxAgents":36}}' > "$CFG_ABSENT"

# runlm <cfg> <daemon up|down> [args...]  → sets OUT (stdout) + RC; resets $REC.
runlm(){
  : > "$REC"
  OUT="$(env FAKE_DAEMON="$2" PATH="$BIN:$PATH" DREAMTEAM_CONFIG="$1" DREAMTEAM_LOCAL_OVERLAY="${OVERLAY_FILE:-$TMP/no-overlay.json}" \
         CLAUDE_PLUGIN_ROOT="$ROOT" bash "$LM" "${@:3}" </dev/null 2>/dev/null)"
  RC=$?
}

echo "── local-model.sh (ollama lane seam) ────────────────────────────"

bash -n "$LM" && pass "local-model.sh passes bash -n" || fail "local-model.sh syntax error"

# §2  disabled (.local.enabled=false) → exit 3, no stdout, curl NEVER called (no-op)
runlm "$CFG_OFF" up "hi there"
{ [ "$RC" -eq 3 ] && [ -z "$OUT" ] && [ ! -s "$REC" ]; } \
  && pass "disabled → exit 3, empty stdout, curl untouched (==false switch works, clean no-op)" \
  || fail "disabled path (rc=$RC out=[$OUT] rec_lines=$(wc -l <"$REC" 2>/dev/null))"

# §3  .local absent entirely → DEFAULT off → exit 3, curl never called
runlm "$CFG_ABSENT" up "hi there"
{ [ "$RC" -eq 3 ] && [ ! -s "$REC" ]; } \
  && pass "no .local section → default-OFF → exit 3, curl untouched" \
  || fail "default-off path (rc=$RC rec_lines=$(wc -l <"$REC" 2>/dev/null))"

# §4  enabled but daemon DOWN → graceful exit 3, no stdout (ollama absent contract)
runlm "$CFG_ON" down "hi there"
{ [ "$RC" -eq 3 ] && [ -z "$OUT" ]; } \
  && pass "enabled + daemon down → exit 3, empty stdout (graceful no-op, caller falls back)" \
  || fail "daemon-down path (rc=$RC out=[$OUT])"

# §5  enabled + daemon UP → generate → exit 0, completion on stdout (matched pair vs §2)
runlm "$CFG_ON" up "hi there"
{ [ "$RC" -eq 0 ] && [ "$OUT" = "MOCK COMPLETION" ]; } \
  && pass "enabled + up → exit 0, completion on stdout (same prompt §2 blocked → non-vacuous)" \
  || fail "generate happy path (rc=$RC out=[$OUT])"

# §6  --embed → exit 0, embedding JSON array on stdout
runlm "$CFG_ON" up --embed "hello world"
{ [ "$RC" -eq 0 ] && [ "$OUT" = "[0.1,0.2,0.3]" ]; } \
  && pass "--embed → exit 0, JSON embedding array on stdout" \
  || fail "embed path (rc=$RC out=[$OUT])"

# §7  enabled + up but NO prompt → usage error (exit 1)
runlm "$CFG_ON" up
[ "$RC" -eq 1 ] && pass "enabled + no prompt → exit 1 (usage error)" || fail "usage path (rc=$RC)"

# §8  --available quiet probe: usable=0, disabled=3, down=3 (no stdout ever)
runlm "$CFG_ON"  up   --available; A=$RC; AO="$OUT"
runlm "$CFG_OFF" up   --available; B=$RC
runlm "$CFG_ON"  down --available; C=$RC
{ [ "$A" -eq 0 ] && [ -z "$AO" ] && [ "$B" -eq 3 ] && [ "$C" -eq 3 ]; } \
  && pass "--available: usable→0 (silent), disabled→3, daemon-down→3" \
  || fail "--available probe (on=$A[$AO] off=$B down=$C)"

# §9  --check: exit 0 when ready, status goes to STDERR — STDOUT must stay clean
runlm "$CFG_ON" up --check
CHECK_ERR="$(env FAKE_DAEMON=up PATH="$BIN:$PATH" DREAMTEAM_CONFIG="$CFG_ON" \
             CLAUDE_PLUGIN_ROOT="$ROOT" bash "$LM" --check </dev/null 2>&1 >/dev/null)"
{ [ "$RC" -eq 0 ] && [ -z "$OUT" ] && printf '%s' "$CHECK_ERR" | grep -q 'READY'; } \
  && pass "--check → exit 0, stdout CLEAN, 'READY' status on stderr" \
  || fail "--check hygiene (rc=$RC stdout=[$OUT] stderr=[$CHECK_ERR])"

# §10  --model override lands in the request body (recorded by fake curl)
runlm "$CFG_ON" up --model my-coder:7b "sweep"
{ [ "$RC" -eq 0 ] && grep -q 'my-coder:7b' "$REC"; } \
  && pass "--model override reflected in the ollama request body" \
  || fail "--model override (rc=$RC rec: $(cat "$REC" 2>/dev/null))"

# §11  env DREAMTEAM_LOCAL_ENABLED=true OVERRIDES config enabled:false → armed
: > "$REC"
OUT="$(env FAKE_DAEMON=up DREAMTEAM_LOCAL_ENABLED=true PATH="$BIN:$PATH" \
       DREAMTEAM_CONFIG="$CFG_OFF" CLAUDE_PLUGIN_ROOT="$ROOT" bash "$LM" "hi" </dev/null 2>/dev/null)"; RC=$?
{ [ "$RC" -eq 0 ] && [ "$OUT" = "MOCK COMPLETION" ]; } \
  && pass "env DREAMTEAM_LOCAL_ENABLED=true overrides config false (env wins)" \
  || fail "env-enable override (rc=$RC out=[$OUT])"

# §12  env DREAMTEAM_LOCAL_MODEL reflected in the request body
: > "$REC"
env FAKE_DAEMON=up DREAMTEAM_LOCAL_MODEL=envmodel-xyz PATH="$BIN:$PATH" \
    DREAMTEAM_CONFIG="$CFG_ON" CLAUDE_PLUGIN_ROOT="$ROOT" bash "$LM" "hi" </dev/null >/dev/null 2>&1
grep -q 'envmodel-xyz' "$REC" \
  && pass "env DREAMTEAM_LOCAL_MODEL reflected in the ollama request body" \
  || fail "env-model override (rec: $(cat "$REC" 2>/dev/null))"

# §13  prompt via STDIN (no positional) → exit 0, prompt reaches the request body
: > "$REC"
OUT="$(printf 'STDIN-PROMPT-42' | env FAKE_DAEMON=up PATH="$BIN:$PATH" \
       DREAMTEAM_CONFIG="$CFG_ON" CLAUDE_PLUGIN_ROOT="$ROOT" bash "$LM" 2>/dev/null)"; RC=$?
{ [ "$RC" -eq 0 ] && [ "$OUT" = "MOCK COMPLETION" ] && grep -q 'STDIN-PROMPT-42' "$REC"; } \
  && pass "prompt on stdin → exit 0, forwarded to the request body" \
  || fail "stdin prompt (rc=$RC out=[$OUT] rec: $(cat "$REC" 2>/dev/null))"

# §14  a private overlay supplies host + model (beats config), env still beats the overlay,
#      and the overlay can never arm a lane that config leaves off
OVL="$TMP/overlay.json"; printf '%s' '{"host":"http://gpu-box.example:11434","model":"overlay-model:9b","enabled":true}' > "$OVL"
OVERLAY_FILE="$OVL" runlm "$CFG_ON" up "hi"
{ [ "$RC" -eq 0 ] && grep -q 'gpu-box.example:11434/api/generate' "$REC" && grep -q 'overlay-model:9b' "$REC"; } \
  && pass "overlay host + model reach the request (overlay beats config)" \
  || fail "overlay host/model (rc=$RC rec: $(cat "$REC" 2>/dev/null))"
: > "$REC"
env FAKE_DAEMON=up DREAMTEAM_LOCAL_MODEL=env-wins:1b DREAMTEAM_LOCAL_OVERLAY="$OVL" PATH="$BIN:$PATH" \
    DREAMTEAM_CONFIG="$CFG_ON" CLAUDE_PLUGIN_ROOT="$ROOT" bash "$LM" "hi" </dev/null >/dev/null 2>&1
grep -q 'env-wins:1b' "$REC" && pass "env model beats the overlay" || fail "env vs overlay (rec: $(cat "$REC"))"
OVERLAY_FILE="$OVL" runlm "$CFG_OFF" up "hi"
{ [ "$RC" -eq 3 ] && [ ! -s "$REC" ]; } \
  && pass "overlay enabled:true cannot arm a lane config leaves off" \
  || fail "overlay must not arm (rc=$RC)"

echo "── the gateway adapter (row 4159452b): OpenAI-compatible chat against the forge gateway, raw Ollama as the fallback ──"
# the gateway URL and the model ALIAS come from the overlay (host data, never this repo); the key from a 0600 file.
KEY="$TMP/gateway.key"; printf 'sk-sekrit-123\n' > "$KEY"; chmod 600 "$KEY"
GW="$TMP/gw-overlay.json"; printf '%s' "{\"host\":\"http://gpu-box.example:11434\",\"gateway\":\"http://gateway.example:4000\",\"gatewayModel\":\"brief-summary\",\"gatewayKeyFile\":\"$KEY\"}" > "$GW"
XRD="$TMP/xrd"; mkdir -p -m 700 "$XRD"       # a stand-in XDG_RUNTIME_DIR: the user's private tmpfs on a real host
DECOY="$TMP/decoy-tmp"; mkdir -p "$DECOY"       # a TMPDIR nothing may use
rungw(){  # rungw <cfg> <gateway up|down|401> <daemon up|down> [args…] → OUT, ERR, RC; resets the records
  : > "$REC"; : > "$HDR"
  OUT="$(env FAKE_GATEWAY="$2" FAKE_DAEMON="$3" PATH="$BIN:$PATH" DREAMTEAM_CONFIG="$1" DREAMTEAM_LOCAL_OVERLAY="${OVERLAY_FILE:-$GW}" \
         XDG_RUNTIME_DIR="$XRD" TMPDIR="$DECOY" CLAUDE_PLUGIN_ROOT="$ROOT" bash "$LM" "${@:4}" </dev/null 2>"$TMP/err")"; RC=$?; ERR="$(cat "$TMP/err")"
}
# §15 gateway up → the chat completion, through /v1/chat/completions with the alias; Ollama NOT asked
rungw "$CFG_ON" up up "summarize this"
{ [ "$RC" -eq 0 ] && [ "$OUT" = "GATEWAY COMPLETION" ] && grep -q 'gateway.example:4000/v1/chat/completions' "$REC" \
  && grep -q '"model":"brief-summary"' "$REC" && grep -q '"stream":false' "$REC" && ! grep -q '/api/generate' "$REC"; } \
  && pass "gateway up → exit 0, the completion on stdout, /v1/chat/completions with the overlay's alias, Ollama not asked" \
  || fail "gateway happy path (rc=$RC out=[$OUT] rec: $(cat "$REC"))"
# §16 the key reaches the request as a Bearer header FROM A FILE: never on curl's argv, never on stdout/stderr
{ grep -q '^Authorization: Bearer sk-sekrit-123$' "$HDR" && ! grep -q 'sk-sekrit-123' "$REC" && [ "$OUT" = "GATEWAY COMPLETION" ] && ! printf '%s' "$ERR" | grep -q 'sk-sekrit'; } \
  && pass "the key is sent as 'Authorization: Bearer' from a header file: not in argv, not in the output" \
  || fail "key handling (hdr: $(cat "$HDR") rec: $(cat "$REC") err: $ERR)"
# §17 gateway down → the raw-Ollama path answers (fallback kept); both asked, in that order
rungw "$CFG_ON" down up "summarize this"
{ [ "$RC" -eq 0 ] && [ "$OUT" = "MOCK COMPLETION" ] && grep -q '/v1/chat/completions' "$REC" && grep -q '/api/generate' "$REC"; } \
  && pass "gateway down → falls back to raw Ollama (exit 0, Ollama's completion)" \
  || fail "gateway fallback (rc=$RC out=[$OUT] rec: $(cat "$REC"))"
# §18 gateway down AND Ollama down → exit 3, nothing on stdout (the contract is unchanged)
rungw "$CFG_ON" down down "summarize this"
{ [ "$RC" -eq 3 ] && [ -z "$OUT" ]; } && pass "gateway down + Ollama down → exit 3, empty stdout (unchanged contract)" || fail "both down (rc=$RC out=[$OUT])"
# §19 the gateway refuses the key (401) → not a hard stop: Ollama answers; --check names the refusal
rungw "$CFG_ON" 401 up "summarize this"
{ [ "$RC" -eq 0 ] && [ "$OUT" = "MOCK COMPLETION" ]; } && pass "gateway 401 → falls back to Ollama" || fail "gateway 401 (rc=$RC out=[$OUT])"
rungw "$CFG_ON" 401 up --check
printf '%s' "$ERR" | grep -q 'gateway: key refused' && pass "--check: a refused key is named ('gateway: key refused')" || fail "--check on 401: $ERR"
# §20 no key file → the gateway is skipped (never called without a key), Ollama answers; a key file others can read is refused the same way
NOKEY="$TMP/nokey.json"; printf '%s' '{"gateway":"http://gateway.example:4000","gatewayKeyFile":"/nonexistent/gateway.key"}' > "$NOKEY"
OVERLAY_FILE="$NOKEY" rungw "$CFG_ON" up up "hi"
{ [ "$RC" -eq 0 ] && [ "$OUT" = "MOCK COMPLETION" ] && ! grep -q 'gateway.example' "$REC"; } \
  && pass "no key file → the gateway is not called; Ollama answers" || fail "no key file (rc=$RC out=[$OUT] rec: $(cat "$REC"))"
LOOSE="$TMP/loose.key"; printf 'sk-loose\n' > "$LOOSE"; chmod 644 "$LOOSE"
LK="$TMP/loose.json"; printf '%s' "{\"gateway\":\"http://gateway.example:4000\",\"gatewayKeyFile\":\"$LOOSE\"}" > "$LK"
OVERLAY_FILE="$LK" rungw "$CFG_ON" up up "hi"
{ [ "$RC" -eq 0 ] && [ "$OUT" = "MOCK COMPLETION" ] && ! grep -q 'gateway.example' "$REC"; } \
  && pass "a key file readable by group/others (0644) is refused: the gateway is not called" || fail "loose key file (rc=$RC rec: $(cat "$REC"))"
OVERLAY_FILE="$LK" rungw "$CFG_ON" up up --check
printf '%s' "$ERR" | grep -q 'gateway: key file .* must be 0600' && pass "--check names the loose key file" || fail "--check on a loose key: $ERR"
# §21 --stats: ONE JSON line on stderr per call (backend, model, tokens, tok_s), stdout untouched; for both backends
rungw "$CFG_ON" up up --stats "summarize this"
S="$(printf '%s\n' "$ERR" | grep '^{' | tail -1)"
{ [ "$OUT" = "GATEWAY COMPLETION" ] && [ "$(printf '%s' "$S" | jq -r '.backend')" = gateway ] && [ "$(printf '%s' "$S" | jq -r '.model')" = brief-summary ] \
  && [ "$(printf '%s' "$S" | jq -r '.served_by')" = "local/katana-qwen35-9b" ] && [ "$(printf '%s' "$S" | jq -r '.prompt_tokens')" = 40 ] && [ "$(printf '%s' "$S" | jq -r '.completion_tokens')" = 12 ] \
  && printf '%s' "$S" | jq -e '.seconds >= 0 and .tok_s >= 0' >/dev/null; } \
  && pass "--stats (gateway): one JSON line on stderr with backend, alias, the model that served, tokens, seconds, tok_s" \
  || fail "--stats gateway (out=[$OUT] stats=[$S] err=[$ERR])"
rungw "$CFG_ON" down up --stats "summarize this"
S="$(printf '%s\n' "$ERR" | grep '^{' | tail -1)"
{ [ "$OUT" = "MOCK COMPLETION" ] && [ "$(printf '%s' "$S" | jq -r '.backend')" = ollama ] && [ "$(printf '%s' "$S" | jq -r '.prompt_tokens')" = 30 ] && [ "$(printf '%s' "$S" | jq -r '.completion_tokens')" = 9 ] \
  && [ "$(printf '%s' "$S" | jq -r '.tok_s')" = 60 ]; } \
  && pass "--stats (ollama): tokens from the Ollama counters, tok_s from eval_duration (9 tokens in 0.15 s = 60)" \
  || fail "--stats ollama (stats=[$S])"
rungw "$CFG_ON" up up "summarize this"
[ -z "$(printf '%s\n' "$ERR" | grep '^{')" ] && pass "without --stats nothing is printed on stderr" || fail "stats leak: $ERR"
# §22 --embed through an OpenAI-compatible embedding server (embedApi openai, its own host and key file): /v1/embeddings, .data[0].embedding
EK="$TMP/embed.key"; printf 'sk-embed-9\n' > "$EK"; chmod 600 "$EK"
EO="$TMP/embed-overlay.json"; printf '%s' "{\"host\":\"http://gpu-box.example:11434\",\"embedHost\":\"http://embed.example:11435\",\"embedApi\":\"openai\",\"embedModel\":\"nomic-embed-text-v1.5\",\"embedKeyFile\":\"$EK\"}" > "$EO"
OVERLAY_FILE="$EO" rungw "$CFG_ON" up up --embed "hello world"
{ [ "$RC" -eq 0 ] && [ "$OUT" = "[0.4,0.5]" ] && grep -q 'embed.example:11435/v1/embeddings' "$REC" && grep -q '"model":"nomic-embed-text-v1.5"' "$REC" \
  && grep -q '"input":"hello world"' "$REC" && grep -q '^Authorization: Bearer sk-embed-9$' "$HDR" && ! grep -q 'gpu-box.example' "$REC"; } \
  && pass "--embed with embedApi openai → /v1/embeddings on the embed host with its own Bearer key; the generate host is not asked" \
  || fail "openai embed (rc=$RC out=[$OUT] rec: $(cat "$REC") hdr: $(cat "$HDR"))"
OVERLAY_FILE="$EO" rungw "$CFG_ON" up down --embed "hello world"
[ "$RC" -eq 0 ] && [ "$OUT" = "[0.4,0.5]" ] && pass "…and it does not need the Ollama daemon up (the embed host is its own server)" || fail "embed without ollama (rc=$RC out=[$OUT])"
OVERLAY_FILE="$GW" rungw "$CFG_ON" up up --embed "hello world"
{ [ "$RC" -eq 0 ] && [ "$OUT" = "[0.1,0.2,0.3]" ] && grep -q 'gpu-box.example:11434/api/embeddings' "$REC"; } \
  && pass "--embed without embedApi → the Ollama path on the generate host, unchanged" || fail "ollama embed default (rc=$RC out=[$OUT] rec: $(cat "$REC"))"
# §23 --check names the gateway's state; env DREAMTEAM_LOCAL_GATEWAY beats the overlay
rungw "$CFG_ON" up up --check
printf '%s' "$ERR" | grep -q 'gateway: READY http://gateway.example:4000 alias brief-summary' && pass "--check: 'gateway: READY <url> alias <alias>'" || fail "--check gateway line: $ERR"
rungw "$CFG_ON" down up --check
printf '%s' "$ERR" | grep -q 'gateway: DOWN' && pass "--check: 'gateway: DOWN' when it does not answer (the lane is still READY through Ollama)" || fail "--check gateway down: $ERR"
: > "$REC"
env FAKE_GATEWAY=up FAKE_DAEMON=up DREAMTEAM_LOCAL_GATEWAY=http://env-gateway.example:4000 DREAMTEAM_LOCAL_GATEWAY_MODEL=mail-sort DREAMTEAM_LOCAL_GATEWAY_KEY_FILE="$KEY" PATH="$BIN:$PATH" \
    DREAMTEAM_LOCAL_OVERLAY="$GW" DREAMTEAM_CONFIG="$CFG_ON" CLAUDE_PLUGIN_ROOT="$ROOT" bash "$LM" "hi" </dev/null >/dev/null 2>&1
grep -q 'env-gateway.example:4000/v1/chat/completions' "$REC" && grep -q '"model":"mail-sort"' "$REC" && pass "env gateway + alias beat the overlay" || fail "env gateway (rec: $(cat "$REC"))"
# §25 (xreview #313 r1, 1) the key's header file lives in a 0700 dir of ours under $XDG_RUNTIME_DIR, never TMPDIR,
#      and is gone when the call returns
rungw "$CFG_ON" up up "summarize this"
hp="$(grep -m1 -o -- '-H @[^ ]*' "$REC" | sed -n 1p | cut -c5-)"
{ [ "$OUT" = "GATEWAY COMPLETION" ] && [[ "$hp" == "$XRD/dreamteam-lm."* ]] && [ -z "$(ls -A "$DECOY")" ] && [ ! -e "$hp" ] && [ -z "$(ls -A "$XRD")" ]; } \
  && pass "the header file is under \$XDG_RUNTIME_DIR in a dreamteam-lm.* dir (0700 by mktemp), nothing under TMPDIR, and it is removed on exit" \
  || fail "scratch dir (hdr path=[$hp] decoy=[$(ls -A "$DECOY")] left=[$(ls -A "$XRD")])"
# §26 (xreview #313 r1, 2) a whitespace-only completion is EMPTY: the gateway's falls through to Ollama, Ollama's is exit 3
: > "$REC"
OUT="$(env FAKE_GATEWAY=up FAKE_DAEMON=up FAKE_WS=gateway PATH="$BIN:$PATH" DREAMTEAM_CONFIG="$CFG_ON" DREAMTEAM_LOCAL_OVERLAY="$GW" XDG_RUNTIME_DIR="$XRD" CLAUDE_PLUGIN_ROOT="$ROOT" bash "$LM" "hi" </dev/null 2>/dev/null)"; RC=$?
{ [ "$RC" -eq 0 ] && [ "$OUT" = "MOCK COMPLETION" ] && grep -q '/v1/chat/completions' "$REC" && grep -q '/api/generate' "$REC"; } \
  && pass "a whitespace-only gateway completion is empty → Ollama answers" || fail "whitespace gateway (rc=$RC out=[$OUT])"
OUT="$(env FAKE_GATEWAY=down FAKE_DAEMON=up FAKE_WS=ollama PATH="$BIN:$PATH" DREAMTEAM_CONFIG="$CFG_ON" DREAMTEAM_LOCAL_OVERLAY="$GW" XDG_RUNTIME_DIR="$XRD" CLAUDE_PLUGIN_ROOT="$ROOT" bash "$LM" "hi" </dev/null 2>/dev/null)"; RC=$?
{ [ "$RC" -eq 3 ] && [ -z "$OUT" ]; } && pass "a whitespace-only Ollama completion is empty → exit 3, nothing on stdout" || fail "whitespace ollama (rc=$RC out=[$OUT])"
# §27 (xreview #313 r1, 3) the deadline is clamped: 0, empty, non-numeric, a digit-bearing word, and an overlay 0 are all the default (120), on BOTH curls
for tv in 0 "" abc a5b; do
  rungw "$CFG_ON" down up --timeout "$tv" "hi"
  n=$(grep -c -- '--max-time 120 ' "$REC"); m=$(grep -c -- '--max-time 0 \|--max-time 5 \|--max-time  ' "$REC")
  { [ "$OUT" = "MOCK COMPLETION" ] && [ "$n" -ge 2 ] && [ "$m" -eq 0 ]; } && pass "--timeout '$tv' → --max-time 120 on the gateway curl and the Ollama curl" || fail "timeout '$tv': rec: $(cat "$REC")"
done
: > "$REC"
env FAKE_GATEWAY=down FAKE_DAEMON=up DREAMTEAM_LOCAL_TIMEOUT=0 PATH="$BIN:$PATH" DREAMTEAM_CONFIG="$CFG_ON" DREAMTEAM_LOCAL_OVERLAY="$GW" XDG_RUNTIME_DIR="$XRD" CLAUDE_PLUGIN_ROOT="$ROOT" bash "$LM" "hi" </dev/null >/dev/null 2>&1
[ "$(grep -c -- '--max-time 120 ' "$REC")" -ge 2 ] && ! grep -q -- '--max-time 0 ' "$REC" && pass "env DREAMTEAM_LOCAL_TIMEOUT=0 → 120" || fail "env timeout 0: $(cat "$REC")"
T0="$TMP/t0.json"; printf '%s' '{"gateway":"http://gateway.example:4000","gatewayKeyFile":"'"$KEY"'","timeoutSec":0}' > "$T0"
OVERLAY_FILE="$T0" rungw "$CFG_ON" down up "hi"
[ "$(grep -c -- '--max-time 120 ' "$REC")" -ge 2 ] && ! grep -q -- '--max-time 0 ' "$REC" && pass "overlay timeoutSec 0 → 120" || fail "overlay timeout 0: $(cat "$REC")"
rungw "$CFG_ON" down up --timeout 7 "hi"
[ "$(grep -c -- '--max-time 7 ' "$REC")" -ge 2 ] && pass "a real --timeout (7) is used as given" || fail "timeout 7: $(cat "$REC")"
# §24 a disabled lane never touches the gateway either
OVERLAY_FILE="$GW" rungw "$CFG_OFF" up up "hi"
{ [ "$RC" -eq 3 ] && [ ! -s "$REC" ]; } && pass "disabled → the gateway is not called either (exit 3, curl untouched)" || fail "disabled with gateway (rc=$RC rec: $(cat "$REC"))"

# §27 --tag (row 0db29ad9): the record of a failed local answer, carried on a later gateway call as metadata.tags
rungw "$CFG_ON" up up --tag local-failed:source-line "hi"
{ [ "$RC" -eq 0 ] && grep -q '"metadata":{"tags":\["local-failed:source-line"\]}' "$REC"; } && pass "--tag: the gateway call carries metadata.tags" || fail "--tag (rc=$RC rec: $(cat "$REC"))"
rungw "$CFG_ON" up up --tag=local-failed:format "hi"
{ [ "$RC" -eq 0 ] && grep -q '"tags":\["local-failed:format"\]' "$REC"; } && pass "--tag=…: the same" || fail "--tag= (rc=$RC rec: $(cat "$REC"))"
rungw "$CFG_ON" up up "hi"
{ [ "$RC" -eq 0 ] && ! grep -q metadata "$REC"; } && pass "no --tag: no metadata in the body, as before" || fail "untagged (rc=$RC rec: $(cat "$REC"))"
rungw "$CFG_ON" down up --tag local-failed:format "hi"
{ [ "$RC" -eq 0 ] && [ "$OUT" = "MOCK COMPLETION" ]; } && pass "--tag with the gateway down: Ollama answers (it keeps no log)" || fail "--tag fallback (rc=$RC out=[$OUT])"
n=0; for t in '' local-failed: local-failed:Bad local-failed:-x 'local-failed:a b' paid "local-failed:$(printf 'a%.0s' $(seq 41))"; do
  rungw "$CFG_ON" up up --tag "$t" "hi"; { [ "$RC" -eq 1 ] && [ -z "$OUT" ] && [ ! -s "$REC" ]; } && n=$((n+1)) || fail "--tag [$t] (rc=$RC)"; done
[ "$n" = 7 ] && pass "a --tag that is not local-failed:<check>: 1, no call (7 shapes)"
rungw "$CFG_ON" up up --embed --tag local-failed:format "hi"
[ "$RC" -eq 1 ] && pass "--tag with --embed: 1 (embeddings are local only)" || fail "--tag --embed (rc=$RC)"

echo "─────────────────────────────────────────────────────────────────"
echo "SUMMARY: $PASS passed, $FAIL failed, $((PASS+FAIL)) total"
[ "$FAIL" -eq 0 ] || exit 1
exit 0
