#!/usr/bin/env bash
# dreamteam tests — compact-guard.sh's compaction log (plan FRICTION 265, Sen 2026-12-12 18:58): one JSON line per
# PreCompact in state/compactions-<host>.jsonl (ts, event, trigger, session id, host, tmux, project; never transcript
# text), capped, and an append that can never fail the hook or change its systemMessage. Hermetic: its own state dir.
set -uo pipefail
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
CG="$ROOT/scripts/compact-guard.sh"
TMP="$(mktemp -d "${XDG_RUNTIME_DIR:-$HOME/.cache}/test-cl.XXXXXX")" || exit 2
trap 'rm -rf -- "${TMP:?}"' EXIT
PASS=0; FAIL=0
ok()  { PASS=$((PASS+1)); echo "PASS: $1"; }
bad() { FAIL=$((FAIL+1)); echo "FAIL: $1"; }
export DREAMTEAM_TEST=1 DREAMTEAM_STATE="$TMP/st"
unset TMUX CLAUDE_PLUGIN_ROOT
HOST="$(hostname -s 2>/dev/null || uname -n)"; HOST="$(printf '%s' "$HOST" | tr -cd 'A-Za-z0-9._-' | cut -c1-64)"
LOG="$TMP/st/compactions-$HOST.jsonl"
pre() { jq -cn --arg sid "$1" --arg cwd "$2" --arg tr "${3:-auto}" \
          '{hook_event_name:"PreCompact", trigger:$tr, session_id:$sid, cwd:$cwd, transcript_path:"/x/secret-transcript.jsonl", custom_instructions:"TRANSCRIPT TEXT"}'; }
run() { OUT="$(printf '%s' "$1" | bash "$CG" 2>"$TMP/err")"; RC=$?; ERR="$(cat "$TMP/err")"; }
msg_ok() { printf '%s' "$OUT" | jq -e '.systemMessage | startswith("🕯 dreamteam: pre-compaction snapshot written")' >/dev/null 2>&1; }

# 1. a PreCompact writes one line with exactly the seven fields; the systemMessage is unchanged
run "$(pre 7c1e-sid /home/jp/srv/plan.realm.watch manual)"
[ "$RC" = 0 ] && msg_ok && ok "exit 0 and the same systemMessage" || bad "rc $RC or message changed: $OUT"
[ "$(wc -l < "$LOG" 2>/dev/null)" = 1 ] && ok "one line" || bad "lines: $(cat "$LOG" 2>&1)"
L="$(tail -1 "$LOG")"
[ "$(printf '%s' "$L" | jq -c 'keys')" = '["event","host","project","session_id","tmux","trigger","ts"]' ] && ok "exactly the seven fields" || bad "keys: $L"
printf '%s' "$L" | jq -e --arg h "$HOST" '.event=="PreCompact" and .trigger=="manual" and .session_id=="7c1e-sid" and .host==$h and .project=="plan.realm.watch" and .tmux==""' >/dev/null \
  && ok "event, trigger, session, host, project" || bad "fields: $L"
printf '%s' "$L" | jq -e '.ts | test("^[0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9:]{8}[+-][0-9]{2}:[0-9]{2}$")' >/dev/null && ok "ts carries its offset" || bad "ts: $L"
grep -q -e TRANSCRIPT -e secret-transcript "$LOG" && bad "transcript text or path in the log" || ok "no transcript text or path"

# 2. PostCompact adds nothing
run '{"hook_event_name":"PostCompact"}'
[ "$(wc -l < "$LOG")" = 1 ] && ok "PostCompact writes no line" || bad "PostCompact wrote: $(cat "$LOG")"

# 3. a session id with quotes and newlines stays one valid JSON line
run "$(pre $'a"b\nc\\d' /tmp/x)"
[ "$(wc -l < "$LOG")" = 2 ] && tail -1 "$LOG" | jq -e '.session_id == "a\"b\nc\\d"' >/dev/null && ok "odd session id: one escaped line" || bad "odd id: $(tail -2 "$LOG")"

# 4. the append can't happen (the log path is a directory): exit 0, same systemMessage, one stderr line
rm -f "$LOG"; mkdir -p "$LOG"
run "$(pre s2 /tmp/y)"
[ "$RC" = 0 ] && msg_ok && ok "failed append: still exit 0 and the same message" || bad "failed append: rc $RC out $OUT"
grep -q "compact-guard: compaction log: couldn't append" <<< "$ERR" && ok "failed append: said on stderr" || bad "stderr: $ERR"
[ -f "$TMP/st/HANDOFF-auto.md" ] && ok "failed append: the snapshot is still written" || bad "no snapshot"
rmdir "$LOG"

# 5. the cap: past max + a fifth it keeps the newest max lines, the new one last
for i in $(seq 1 12); do printf '{"n":%d}\n' "$i" >> "$LOG"; done
COMPACT_LOG_MAX=10 run "$(pre s3 /tmp/z)"
[ "$(wc -l < "$LOG")" = 10 ] && tail -1 "$LOG" | jq -e '.session_id=="s3"' >/dev/null && head -1 "$LOG" | jq -e '.n==4' >/dev/null \
  && ok "capped to the newest 10" || bad "cap: $(wc -l < "$LOG") lines, first $(head -1 "$LOG")"
ls "$TMP/st" | grep -q 'jsonl\.' && bad "a trim temp file was left" || ok "no temp file left"

# 6. no jq: the hook still exits 0 (the line can't be built; said on stderr)
mkdir -p "$TMP/nojq"; for b in bash cat date hostname uname tr cut wc tail mv mktemp rm mkdir basename head sed git dirname printf seq ls grep; do
  p="$(command -v "$b" 2>/dev/null)" && ln -sf "$p" "$TMP/nojq/$b"; done
OUT="$(printf '%s' "$(pre s4 /tmp/q)" | PATH="$TMP/nojq" "$TMP/nojq/bash" "$CG" 2>"$TMP/err")"; RC=$?
[ "$RC" = 0 ] && ok "no jq: exit 0" || bad "no jq: rc $RC"

echo "compact-log: $PASS passed, $FAIL failed"
[ "$FAIL" = 0 ]
