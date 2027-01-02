#!/usr/bin/env bash
# dreamteam — tests for scripts/local-jobs.sh (row 4159452b): the MECHANICAL jobs the local lane carries
# (briefing and audit digests, commit-message stubs, pre-filter triage), each behind the oracle-before-commit law.
# Hermetic: local-model.sh is a stub (seam DREAMTEAM_LOCAL_MODEL_SH) that records its arguments and its stdin and
# answers a canned text, or exits 3 (the lane unavailable). No model, no network.
set -uo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
LJ="$ROOT/scripts/local-jobs.sh"
PASS=0; FAIL=0
pass(){ echo "PASS: $1"; PASS=$((PASS+1)); }
fail(){ echo "FAIL: $1"; FAIL=$((FAIL+1)); }
TMP="$(mktemp -d)"; trap 'rm -rf "$TMP"' EXIT
STUB="$TMP/local-model.sh"; ARGS="$TMP/args"; IN="$TMP/stdin"
cat > "$STUB" <<'STUB'
#!/usr/bin/env bash
printf '%s\n' "$*" > "$STUB_ARGS"; readlink /proc/self/fd/0 > "$STUB_IN.path" 2>/dev/null; cat > "$STUB_IN"
[ "${STUB_RC:-0}" -ne 0 ] && exit "$STUB_RC"
case " $* " in *" --stats "*) printf '%s\n' '{"backend":"gateway","model":"brief-summary","served_by":"'"${STUB_SERVED:-local/katana-qwen35-9b}"'","prompt_tokens":120,"completion_tokens":33,"seconds":0.5,"tok_s":66}' | sed "s/\"gateway\"/\"${STUB_BACKEND:-gateway}\"/" >&2;; esac
printf '%s\n' "${STUB_REPLY-CANNED REPLY}"
STUB
chmod +x "$STUB"
run(){  # run [env…] -- <job args…>: OUT, ERR, RC
  local e=(); while [ "$1" != -- ]; do e+=("$1"); shift; done; shift
  : > "$ARGS"; : > "$IN"
  OUT="$(env "${e[@]}" STUB_ARGS="$ARGS" STUB_IN="$IN" DREAMTEAM_LOCAL_MODEL_SH="$STUB" XDG_RUNTIME_DIR="$XRD" TMPDIR="$DECOY" CLAUDE_PLUGIN_ROOT="$ROOT" bash "$LJ" "$@" 2>"$TMP/err")"; RC=$?; ERR="$(cat "$TMP/err")"
}
XRD="$TMP/xrd"; mkdir -p -m 700 "$XRD"       # a stand-in XDG_RUNTIME_DIR (the user's private tmpfs on a real host)
DECOY="$TMP/decoy-tmp"; mkdir -p "$DECOY"       # a TMPDIR nothing may use
bash -n "$LJ" && pass "local-jobs.sh passes bash -n" || fail "bash -n"

echo "── digest-briefing ──"
B="$TMP/briefing.md"; printf '%s\n' "# Dreamteam briefing — 2026-11-29" "- **PRs**: 2 merged (last 12h) · 1 open" "- **Memory**: ✓ no OOM kills overnight" > "$B"
run STUB_REPLY="Two PRs merged, one open, no OOM." -- digest-briefing "$B"
{ [ "$RC" -eq 0 ] && [ "$OUT" = "Two PRs merged, one open, no OOM." ] && grep -q "2 merged (last 12h)" "$IN" && grep -q -- '--system' "$ARGS"; } \
  && pass "digest-briefing: the briefing's text reaches the model on stdin with a system prompt; the digest is stdout; exit 0" \
  || fail "digest-briefing (rc=$RC out=[$OUT] args=[$(cat "$ARGS")] in=[$(head -c 80 "$IN")])"
grep -q "sentences" "$ARGS" && grep -q -i "only facts" "$ARGS" && pass "…the system prompt bounds it (sentences, only facts in the input)" || fail "system prompt: $(cat "$ARGS")"
run STUB_RC=3 -- digest-briefing "$B"
{ [ "$RC" -eq 3 ] && [ -z "$OUT" ]; } && pass "digest-briefing: the lane unavailable → exit 3, nothing on stdout (the caller goes on without)" || fail "unavailable (rc=$RC out=[$OUT])"
run -- digest-briefing "$TMP/absent.md"
[ "$RC" -eq 22 ] && pass "digest-briefing: a missing file → 22" || fail "missing file rc=$RC"
run STUB_REPLY="" -- digest-briefing "$B"
{ [ "$RC" -eq 3 ] && [ -z "$OUT" ]; } && pass "an empty answer is 'unavailable' (3), never an empty digest" || fail "empty answer (rc=$RC out=[$OUT])"

echo "── digest-audit ──"
run STUB_REPLY="test-x.sh failed on one assertion." -- digest-audit <<'EOF'
━━━ test-x.sh
FAIL: the thing
FAILED: 1/60 suites — test-x.sh
EOF
{ [ "$RC" -eq 0 ] && [ "$OUT" = "test-x.sh failed on one assertion." ] && grep -q "FAIL: the thing" "$IN"; } \
  && pass "digest-audit: the suite output on stdin reaches the model; the digest is stdout" || fail "digest-audit (rc=$RC out=[$OUT])"

echo "── commit-stub ──"
run STUB_REPLY=$'fix(x): do the thing\n\n- one line' -- commit-stub <<'EOF'
diff --git a/x b/x
+added
EOF
first="$(printf '%s\n' "$OUT" | head -n 1)"
{ [ "$RC" -eq 0 ] && [[ "$first" == "# DRAFT by the local lane"* ]] && [[ "$first" == *"oracle before commit"* ]] && printf '%s\n' "$OUT" | grep -qx 'fix(x): do the thing' && grep -q '^+added' "$IN"; } \
  && pass "commit-stub: the diff reaches the model; the FIRST line is the DRAFT header naming the oracle-before-commit law; the stub follows" \
  || fail "commit-stub (rc=$RC out=[$OUT])"
run STUB_RC=3 -- commit-stub <<< "diff"
{ [ "$RC" -eq 3 ] && [ -z "$OUT" ]; } && pass "commit-stub: unavailable → 3, no header, nothing" || fail "commit-stub unavailable (rc=$RC out=[$OUT])"

echo "── triage ──"
run STUB_REPLY=$'scripts/b.sh\nscripts/not-in-the-list.sh\nscripts/a.sh' -- triage "which files touch the timer" <<'EOF'
scripts/a.sh
scripts/b.sh
scripts/c.sh
EOF
{ [ "$RC" -eq 0 ] && [ "$(printf '%s\n' "$OUT" | grep -v '^#')" = $'scripts/b.sh\nscripts/a.sh' ] && [[ "$(printf '%s\n' "$OUT" | sed -n 1p)" == "# DRAFT by the local lane"* ]] && grep -q "which files touch the timer" "$IN"; } \
  && pass "triage: prints only names that were IN the input (a name the model invents is dropped), in the model's order, under the DRAFT header" \
  || fail "triage (rc=$RC out=[$OUT])"
run STUB_REPLY='nothing here' -- triage "q" <<< "scripts/a.sh"
{ [ "$RC" -eq 3 ] && [ -z "$OUT" ]; } && pass "triage: an answer naming nothing from the list is 'unavailable' (3): the caller reads everything, as before" || fail "triage nothing (rc=$RC out=[$OUT])"

echo "── scratch (xreview #313 r1): the prompt and the answer never touch a shared temp dir ──"
run STUB_REPLY="d" -- digest-briefing "$B"
ip="$(cat "$IN.path" 2>/dev/null)"
{ [ "$RC" -eq 0 ] && [[ "$ip" == "$XRD/dreamteam-lj."*"/in" ]] && [ -z "$(ls -A "$DECOY")" ] && [ -z "$(ls -A "$XRD")" ]; } \
  && pass "the prompt file the model read is under \$XDG_RUNTIME_DIR in a dreamteam-lj.* dir (0700 by mktemp); nothing under TMPDIR; the dir is gone on exit" \
  || fail "scratch (stdin path=[$ip] decoy=[$(ls -A "$DECOY")] left=[$(ls -A "$XRD")])"
H2="$TMP/home2"; mkdir -p "$H2"
OUT="$(env -u XDG_RUNTIME_DIR -u XDG_CACHE_HOME HOME="$H2" STUB_ARGS="$ARGS" STUB_IN="$IN" DREAMTEAM_LOCAL_MODEL_SH="$STUB" TMPDIR="$DECOY" CLAUDE_PLUGIN_ROOT="$ROOT" STUB_REPLY=d bash "$LJ" digest-briefing "$B" 2>/dev/null)"; RC=$?
ip="$(cat "$IN.path" 2>/dev/null)"
{ [ "$RC" -eq 0 ] && [[ "$ip" == "$H2/.cache/dreamteam/run/dreamteam-lj."*"/in" ]] && [ "$(stat -c %a "$H2/.cache/dreamteam/run")" = 700 ] && [ -z "$(ls -A "$DECOY")" ] && [ -z "$(ls -A "$H2/.cache/dreamteam/run")" ]; } \
  && pass "without a runtime dir: a 0700 dir under the user's cache, never TMPDIR; removed on exit" || fail "scratch fallback (path=[$ip] mode=[$(stat -c %a "$H2/.cache/dreamteam/run" 2>/dev/null)] decoy=[$(ls -A "$DECOY")])"

echo "── --stats, the measured line per job ──"
run STUB_REPLY="d" -- --stats digest-briefing "$B"
S="$(printf '%s\n' "$ERR" | grep '^job=' | tail -1)"
{ [ "$RC" -eq 0 ] && [[ "$S" == "job=digest-briefing backend=gateway model=brief-summary served_by=local/katana-qwen35-9b tok_s=66 prompt_tokens=120 completion_tokens=33 claude_tokens_replaced=153 seconds=0.5" ]]; } \
  && pass "--stats: one 'job=…' line on stderr: backend, alias, the serving model, tok/s, tokens, and the Claude tokens the run replaced (prompt + completion)" \
  || fail "--stats line: [$S] err=[$ERR]"
grep -q -- '--stats' "$ARGS" && pass "--stats is passed down to local-model.sh" || fail "stats passthrough: $(cat "$ARGS")"

echo "── local-failed:<check>: a local answer that fails the policy's quality check (row 0db29ad9) ──"
tagis() { [ "$(grep -c '^local-failed:' <<< "$ERR")" = "$2" ] && { [ "$2" = 0 ] || grep -qx "local-failed:$1" <<< "$ERR"; }; }
failed() { [ "$RC" -eq 3 ] && [ -z "$OUT" ] && tagis "$1" 1; }
passed() { [ "$RC" -eq 0 ] && [ -n "$OUT" ] && tagis x 0; }
A=$'━━━ test-x.sh\nFAIL: the  thing\nFAILED: 1/60 suites — test-x.sh'
run STUB_REPLY='test-y.sh failed.' -- digest-audit <<< "$A"
failed source-line && pass "digest-audit naming a suite that is not in the output: 3, nothing on stdout, local-failed:source-line on stderr" || fail "audit invented suite (rc=$RC out=[$OUT] err=[$ERR])"
run STUB_REPLY='test-x.sh failed: "the other thing".' -- digest-audit <<< "$A"
failed source-line && pass "…a quoted line that is not in it: the same" || fail "audit invented quote (rc=$RC out=[$OUT] err=[$ERR])"
run STUB_REPLY='test-x.sh failed: `no such line`.' -- digest-audit <<< "$A"
failed source-line && pass "…in backticks too" || fail "audit backticks (rc=$RC out=[$OUT] err=[$ERR])"
run STUB_REPLY='test-x.sh failed: “the other thing”.' -- digest-audit <<< "$A"
failed source-line && pass "…and in curly quotes" || fail "audit curly quote (rc=$RC out=[$OUT] err=[$ERR])"
run STUB_REPLY='test-x.sh failed: “FAIL: the thing.” One suite of 60.' -- digest-audit <<< "$A"
passed && pass "names and quotes that are in it pass (curly quotes, a closing full stop and spacing aside)" || fail "audit good (rc=$RC out=[$OUT] err=[$ERR])"
run LC_ALL=C STUB_REPLY='test-x.sh failed — one — suite.' -- digest-audit <<< "$A"
passed && pass "…and in the C locale a dash is not read as a quote mark" || fail "audit C locale (rc=$RC out=[$OUT] err=[$ERR])"
run STUB_REPLY='The plan is in notes/other.md.' -- digest-briefing "$B"
failed source-line && pass "digest-briefing naming a file that is not in the briefing: local-failed:source-line" || fail "briefing (rc=$RC out=[$OUT] err=[$ERR])"
run STUB_REPLY='nothing here' -- triage "q" <<< "scripts/a.sh"
failed source-line && pass "triage naming nothing from the list: local-failed:source-line" || fail "triage tag (rc=$RC err=[$ERR])"
n=0; for r in 'Here is a message' $'fix: do it\nno blank line' $'```\nfix: do it\n```' "fix: $(printf 'x%.0s' $(seq 68))" 'thing(x): do it' 'fix:do it' 'fix: '; do
  run STUB_REPLY="$r" -- commit-stub <<< "+added"; failed format && n=$((n+1)) || fail "commit-stub [${r:0:30}] (rc=$RC out=[$OUT] err=[$ERR])"; done
[ "$n" = 7 ] && pass "commit-stub that is not a conventional commit: 3, no header, local-failed:format (7 shapes, a subject of 73 characters among them)"
n=0; for r in 'fix: do it' 'feat(scope)!: do it' $'docs(a/b): do it\n\n- one\n- two' "fix: $(printf 'x%.0s' $(seq 67))"; do
  run STUB_REPLY="$r" -- commit-stub <<< "+added"; passed && n=$((n+1)) || fail "commit-stub good [${r:0:30}] (rc=$RC err=[$ERR])"; done
[ "$n" = 4 ] && pass "a conventional commit passes (72 characters and a breaking mark included)"
run STUB_RC=3 -- digest-audit <<< "$A"; [ "$RC" -eq 3 ] && tagis x 0 && pass "no answer at all is not a failed answer: 3 and no local-failed line" || fail "unavailable tagged (rc=$RC err=[$ERR])"
run STUB_REPLY='' -- triage q <<< "a"; [ "$RC" -eq 3 ] && tagis x 0 && pass "…an empty one neither" || fail "empty tagged (rc=$RC err=[$ERR])"
for s in nebius/some-model brief-summary '?'; do
  run STUB_SERVED="$s" STUB_REPLY='test-y.sh failed.' -- digest-audit <<< "$A"
  [ "$RC" -eq 3 ] && [ -z "$OUT" ] && tagis x 0 && grep -qF "check-failed:source-line (served by $s," <<< "$ERR" && pass "a bad answer not known to be a local model's ($s): 3, no local-failed line, the server named" || fail "served by $s (rc=$RC err=[$ERR])"
done
run STUB_BACKEND=ollama STUB_SERVED=qwen3.5:9b STUB_REPLY='test-y.sh failed.' -- digest-audit <<< "$A"
failed source-line && pass "raw Ollama is local whatever the model's name" || fail "ollama (rc=$RC err=[$ERR])"
run STUB_REPLY='test-y.sh failed.' -- --stats digest-audit <<< "$A"
failed source-line && grep -q '^job=digest-audit ' <<< "$ERR" && pass "--stats still gives the measured line of a failed job" || fail "stats on failure (rc=$RC err=[$ERR])"
run -- bogus
[ "$RC" -eq 22 ] && pass "an unknown job → 22" || fail "unknown job rc=$RC"
run --
[ "$RC" -eq 22 ] && pass "no job → 22" || fail "no job rc=$RC"

echo "─────────────────────────────────────────────────────────────────"
echo "local-jobs: $PASS passed, $FAIL failed"
[ "$FAIL" -eq 0 ] || exit 1
exit 0
