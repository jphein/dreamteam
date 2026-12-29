#!/usr/bin/env bash
# dreamteam tests — the compaction log (scripts/compaction-log.sh, run by compact-guard.sh on PreCompact; plan FRICTION
# 265, Sen 2026-12-12 18:58): one JSON line per compaction in state/compactions-<host>.jsonl (ts, event, trigger, session
# id, host, tmux, project; never transcript text), capped, locked, and unable to fail, block or change the hook's
# stdout: the hook's stdout is compared byte for byte with main's hook on the same input. Hermetic: its own state dir.
set -uo pipefail
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
CG="$ROOT/scripts/compact-guard.sh"
TMP="$(mktemp -d "${XDG_RUNTIME_DIR:-$HOME/.cache}/test-cl.XXXXXX")" || exit 2
trap 'rm -rf -- "${TMP:?}"' EXIT
PASS=0; FAIL=0
ok()  { PASS=$((PASS+1)); echo "PASS: $1"; }
bad() { FAIL=$((FAIL+1)); echo "FAIL: $1"; }
export DREAMTEAM_TEST=1 DREAMTEAM_STATE="$TMP/st" CLAUDE_PLUGIN_ROOT="$ROOT"
unset TMUX COMPACT_LOG_MAX HOOK BASE_HOOK
# The HANDOFF rotation compact-guard.sh launches on PreCompact: a fixture host (its overlay never exists, so the shipped
# config's empty lane list applies), a temp lane registry and a temp log; never this host's overlay or real state
# (tests/test-compact-guard-hermetic.sh runs this suite standalone on a lane host's shape to prove it).
# an empty teams dir: the roster line in stdout read this host's live teams, which could change between the two hooks compared
export DREAMTEAM_TEAMS_DIR="$TMP/teams"
export DREAMTEAM_HOST=dreamteam-test DREAMTEAM_LANE_REGISTRY="$TMP/lane-registry" DREAMTEAM_HANDOFF_ROTATE_LOG="$TMP/handoff-rotation.log"
# and no seam inherited from the caller reaches it (xreview #556 r1 item 7): a config, a registry log, the tests-only pauses and trace
export DREAMTEAM_LANE_REGISTRY_LOG="$TMP/lane-registry.log"; unset DREAMTEAM_CONFIG DREAMTEAM_HANDOFF_ROTATE_PAUSE DREAMTEAM_HANDOFF_ROTATE_PAUSE_COMMIT DREAMTEAM_HANDOFF_ROTATE_TRACE
# main's hook without the log, for the byte-for-byte stdout check (the log is the only change to the hook)
sed '/^compaction_log() {/,/^}/d; /compaction_log >\/dev\/null || true/d' "$CG" > "$TMP/cg-base.sh"
grep -q -e compaction_log -e 'scripts/compaction-log.sh"' "$TMP/cg-base.sh" && { echo "the baseline still logs"; exit 2; }
HOST="$(hostname -s 2>/dev/null || uname -n)"; HOST="$(printf '%s' "$HOST" | tr -cd 'A-Za-z0-9._-' | cut -c1-64)"
LOG="$TMP/st/compactions-$HOST.jsonl"
pre() { jq -cn --arg sid "$1" --arg cwd "$2" --arg tr "${3:-auto}" \
          '{hook_event_name:"PreCompact", trigger:$tr, session_id:$sid, cwd:$cwd, transcript_path:"/x/secret-transcript.jsonl", custom_instructions:"TRANSCRIPT TEXT"}'; }
run() { local t0=$SECONDS
  printf '%s' "$1" | bash "${HOOK:-$CG}" >"$TMP/out" 2>"$TMP/err"; RC=$?; SECS=$((SECONDS - t0))
  OUT="$(cat "$TMP/out")"; ERR="$(cat "$TMP/err")"
  t0=$SECONDS; printf '%s' "$1" | bash "${BASE_HOOK:-$TMP/cg-base.sh}" >"$TMP/base" 2>/dev/null; BASE_S=$((SECONDS - t0)); }
# within <s>: the hook took at most <s> seconds, plus twice what the hook without the logger took just after (0 at rest;
# seconds on a loaded host, where 8 s read as a hang, 2026-12-27)
within() { [ "$SECS" -le $(($1 + 2 * BASE_S)) ]; }
same() { cmp -s "$TMP/out" "$TMP/base" && [ -s "$TMP/out" ]; }          # byte for byte, trailing newlines too
errn() { wc -l < "$TMP/err" | tr -d ' '; }

# 1. one line with exactly the seven fields; stdout byte for byte main's
run "$(pre 7c1e-sid /home/jp/srv/plan.realm.watch manual)"
[ "$RC" = 0 ] && same && ok "exit 0, stdout identical to main's hook" || bad "rc $RC or stdout differs: [$OUT] vs [$(cat "$TMP/base")]"
[ "$(errn)" = 0 ] && ok "nothing on stderr when it works" || bad "stderr: $ERR"
[ "$(wc -l < "$LOG" 2>/dev/null)" = 1 ] && ok "one line" || bad "lines: $(cat "$LOG" 2>&1)"
L="$(tail -1 "$LOG")"
[ "$(printf '%s' "$L" | jq -c 'keys')" = '["event","host","project","session_id","tmux","trigger","ts"]' ] && ok "exactly the seven fields" || bad "keys: $L"
printf '%s' "$L" | jq -e --arg h "$HOST" '.event=="PreCompact" and .trigger=="manual" and .session_id=="7c1e-sid" and .host==$h and .project=="plan.realm.watch" and .tmux==""' >/dev/null \
  && ok "event, trigger, session, host, project" || bad "fields: $L"
printf '%s' "$L" | jq -e '.ts | test("^[0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9:]{8}[+-][0-9]{2}:[0-9]{2}$")' >/dev/null && ok "ts carries its offset" || bad "ts: $L"
grep -q -e TRANSCRIPT -e secret-transcript "$LOG" && bad "transcript text or path in the log" || ok "no transcript text or path"

# 2. PostCompact adds nothing. Its texts have fallbacks for when the hook's 6 s budget runs out, so on a loaded host the
#    two hooks said different things: here both run as copies with a 60 s budget (the budget is not what this case tests)
for f in "$CG" "$TMP/cg-base.sh"; do sed 's/\[ "\$_b" -le 6500 \] || _b=6500/_b=60000/' "$f" > "$TMP/long-${f##*/}"; done
[ "$(grep -l '_b=60000' "$TMP"/long-*.sh | wc -l)" = 2 ] || { echo "the long-budget copies kept their budget"; exit 2; }
HOOK="$TMP/long-${CG##*/}" BASE_HOOK="$TMP/long-cg-base.sh" run '{"hook_event_name":"PostCompact"}'
[ "$(wc -l < "$LOG")" = 1 ] && same && ok "PostCompact: no line, stdout unchanged" || bad "PostCompact wrote or changed: $(cat "$LOG")"

# 3. hostile session id, trigger and cwd: data, one valid line, nothing run
cd "$TMP" || exit 2
run "$(pre $'a"b\nc\\d$(touch pwned1)' $'/x/-rf $(touch pwned2)\n/evil' $'auto"; touch pwned3; "')"
[ "$(wc -l < "$LOG")" = 2 ] && tail -1 "$LOG" | jq -e '(.session_id|startswith("a\"b\nc\\d")) and (.trigger|startswith("auto\";")) and (.project|endswith("evil"))' >/dev/null \
  && ok "hostile values: one escaped line" || bad "hostile: $(tail -1 "$LOG")"
ls "$TMP" | grep -q pwned && bad "a payload value ran" || ok "no payload value ran"
cd - >/dev/null || exit 2

# 4. the log path is a directory: exit 0, same stdout, exactly one stderr line (ours), snapshot written
mv "$LOG" "$LOG.keep"; mkdir -p "$LOG"
run "$(pre s2 /tmp/y)"
[ "$RC" = 0 ] && same && ok "log is a directory: exit 0, same stdout" || bad "dir: rc $RC out $OUT"
[ "$(errn)" = 1 ] && grep -q "^compact-guard: compaction log: .* is not a regular file" <<< "$ERR" && ok "log is a directory: one stderr line" || bad "stderr ($(errn)): $ERR"
[ -f "$TMP/st/HANDOFF-auto.md" ] && ok "the snapshot is still written" || bad "no snapshot"
rmdir "$LOG"

# 5. the log path is a FIFO with no reader: no hang
mkfifo "$LOG"
run "$(pre s3 /tmp/f)"
[ "$RC" = 0 ] && same && within 6 && ok "log is a FIFO: no hang ($SECS s), same stdout" || bad "fifo: rc $RC secs $SECS base $BASE_S"
rm -f "$LOG"

# 6. the lock path is a FIFO (the open blocks): the 3 s deadline ends it
rm -f "$LOG.lock"; mkfifo "$LOG.lock"
run "$(pre s4 /tmp/g)"
[ "$RC" = 0 ] && same && within 7 && ok "lock open blocks: deadline ends it ($SECS s)" || bad "lock fifo: rc $RC secs $SECS base $BASE_S"
[ "$(errn)" = 1 ] && grep -q "didn't finish" <<< "$ERR" && ok "deadline: one stderr line" || bad "deadline stderr: $ERR"
rm -f "$LOG.lock"; mv "$LOG.keep" "$LOG"

# 7. the cap: newest 10 kept; 08 is decimal; 0 never empties the log
: > "$LOG"; for i in $(seq 1 12); do printf '{"n":%d}\n' "$i" >> "$LOG"; done
COMPACT_LOG_MAX=10 run "$(pre s5 /tmp/z)"
[ "$(wc -l < "$LOG")" = 10 ] && tail -1 "$LOG" | jq -e '.session_id=="s5"' >/dev/null && head -1 "$LOG" | jq -e '.n==4' >/dev/null \
  && ok "capped to the newest 10" || bad "cap: $(wc -l < "$LOG") lines, first $(head -1 "$LOG")"
COMPACT_LOG_MAX=08 run "$(pre s6 /tmp/z)"
[ "$RC" = 0 ] && [ "$(errn)" = 0 ] && tail -1 "$LOG" | jq -e '.session_id=="s6"' >/dev/null && ok "COMPACT_LOG_MAX=08: no octal error" || bad "08: rc $RC err $ERR"
COMPACT_LOG_MAX=0 run "$(pre s7 /tmp/z)"
[ "$(wc -l < "$LOG")" -ge 10 ] && ok "COMPACT_LOG_MAX=0: never empties the log" || bad "0 emptied: $(wc -l < "$LOG")"
ls "$TMP/st" | grep -q -e 'jsonl\.[A-Za-z0-9]\{6\}$' -e 'jsonl\.trim' && bad "a trim temp file was left" || ok "no temp file left"

# 8. jq fails only for the line (the hook's own jq works): exit 0, same stdout, one stderr line
mkdir -p "$TMP/shim"; RJQ="$(command -v jq)"
printf '#!/bin/sh\n[ "$1" = -cn ] && exit 3\nexec %s "$@"\n' "$RJQ" > "$TMP/shim/jq"; chmod +x "$TMP/shim/jq"
n0="$(wc -l < "$LOG")"
PATH="$TMP/shim:$PATH" run "$(pre s8 /tmp/j)"
[ "$RC" = 0 ] && same && [ "$(wc -l < "$LOG")" = "$n0" ] && ok "jq fails for the line: exit 0, same stdout, no line" || bad "jq shim: rc $RC"
[ "$(errn)" = 1 ] && grep -q "couldn't build the line" <<< "$ERR" && ok "jq fails: one stderr line" || bad "jq stderr: $ERR"

# 9. twenty sessions at once, across a trim: no line lost, every line valid. LOST means a session's line is not in the
#    log AND the session said nothing: a lock not taken within 1 s skips the line and says so on stderr (the logger's
#    design, scripts/compaction-log.sh), and how many skip depends on the host's load, so a said skip is counted apart,
#    never as lost. A trim that dropped another session's line leaves that line missing with nothing said: lost.
# outcomes <prefix>: KEPT, SAID and LOST over sessions <prefix>-1..20, each session's stderr in $TMP/err.<prefix>.<i>
outcomes() { KEPT=0; SAID=0; LOST=0; local i
  for i in $(seq 1 20); do
    if grep -q "\"$1-$i\"" "$LOG"; then KEPT=$((KEPT+1))
    elif grep -q '^compact-guard: compaction log: ' "$TMP/err.$1.$i" 2>/dev/null; then SAID=$((SAID+1))
    else LOST=$((LOST+1)); fi
  done; }
: > "$LOG"; for i in $(seq 1 1195); do printf '{"n":%d}\n' "$i" >> "$LOG"; done
for i in $(seq 1 20); do (pre "par-$i" /tmp/p | COMPACT_LOG_MAX=1000 COMPACT_LOG_TEST_DELAY=0.3 bash "$CG" >/dev/null 2>"$TMP/err.par.$i") & sleep 0.05; done; wait
outcomes par
[ "$LOST" = 0 ] && [ "$KEPT" -ge 1 ] && ok "20 at once across a trim: no line lost ($KEPT kept, $SAID skipped and said so)" || bad "20 at once: $LOST lost, $KEPT kept, $SAID said; $(cat "$TMP"/err.par.* | sort | uniq -c | head -3)"
jq -e . "$LOG" >/dev/null 2>&1 && [ "$(wc -l < "$LOG")" -le 1200 ] && ok "every line valid JSON, under the soft cap" || bad "corrupt or over: $(wc -l < "$LOG")"
# 9b. the same with the trim holding the lock past the 1 s wait (COMPACT_LOG_TEST_DELAY=2; the seam takes 0.N, 0.NN or
#     a whole 1-5): what a loaded host does to case 9 (a sharded gate, 2026-12-24: "20 at once: 3 lost"). The log starts
#     at the soft cap, so the first line kept trims, and the sessions that arrive during the trim wait longer than 1 s.
: > "$LOG"; for i in $(seq 1 1200); do printf '{"n":%d}\n' "$i" >> "$LOG"; done
for i in $(seq 1 20); do (pre "slow-$i" /tmp/p | COMPACT_LOG_MAX=1000 COMPACT_LOG_TEST_DELAY=2 bash "$CG" >/dev/null 2>"$TMP/err.slow.$i") & sleep 0.05; done; wait
outcomes slow
[ "$LOST" = 0 ] && [ "$KEPT" -ge 1 ] && [ "$SAID" -ge 1 ] && ok "a trim past the lock wait: no line lost ($KEPT kept, $SAID skipped and said so)" || bad "a trim past the lock wait: $LOST lost, $KEPT kept, $SAID said; $(cat "$TMP"/err.slow.* | sort | uniq -c | head -3)"
#     The hook ends the logger after 3 s, so on a loaded host the 2 s hold can be cut before the trim lands (serialhub,
#     2026-12-27: 1201 to 1207 lines, 4 of 4 runs). That is by design, but only when a session said so, and the next
#     session without the hold must then trim.
n="$(wc -l < "$LOG")"; cut_said="$(cat "$TMP"/err.slow.* | grep -c "^compact-guard: compaction log: didn't finish")"
if [ "$n" -gt 1020 ] && [ "$cut_said" -ge 1 ]; then
  COMPACT_LOG_MAX=1000 run "$(pre slow-next /tmp/p)"; n="$(wc -l < "$LOG")"
fi
[ "$n" -le 1020 ] && jq -e . "$LOG" >/dev/null 2>&1 && ok "a trim past the lock wait: the trim ran, every line valid JSON" || bad "trim past the wait: $n lines, $cut_said cut at the deadline and said so"

# 10. DREAMTEAM_STATE unset (the usual case): the hook's own state dir, $ROOT/state
mkdir -p "$TMP/root"; cp -r "$ROOT/scripts" "$TMP/root/"
printf '%s' "$(pre s10 /tmp/u)" | env -u DREAMTEAM_STATE CLAUDE_PLUGIN_ROOT="$TMP/root" bash "$TMP/root/scripts/compact-guard.sh" >/dev/null 2>"$TMP/err10"
tail -1 "$TMP/root/state/compactions-$HOST.jsonl" 2>/dev/null | jq -e '.session_id=="s10"' >/dev/null && [ ! -s "$TMP/err10" ] \
  && ok "DREAMTEAM_STATE unset: logged in the hook's own state dir" || bad "unset state: $(cat "$TMP/err10")"

# 11. no flock on the host: the line is skipped with one stderr line, never written unlocked
mkdir -p "$TMP/noflock"; for b in bash jq hostname uname tr cut date basename cat wc tail mv mktemp rm sleep timeout head; do
  p="$(command -v "$b" 2>/dev/null)" && ln -sf "$p" "$TMP/noflock/$b"; done
n0="$(wc -l < "$LOG")"
printf '%s' "$(pre s11 /tmp/n)" | PATH="$TMP/noflock" "$TMP/noflock/bash" "$ROOT/scripts/compaction-log.sh" >/dev/null 2>"$TMP/err11"
[ "$(wc -l < "$LOG")" = "$n0" ] && [ "$(wc -l < "$TMP/err11" | tr -d ' ')" = 1 ] && grep -q "no flock on this host" "$TMP/err11" \
  && ok "no flock: skipped, one stderr line" || bad "no flock: $(cat "$TMP/err11")"

# 12. the deadline's TERM lands mid-trim: no temp file left, the log intact
: > "$LOG"; for i in $(seq 1 13); do printf '{"n":%d}\n' "$i" >> "$LOG"; done
COMPACT_LOG_MAX=10 COMPACT_LOG_TEST_DELAY=5 run "$(pre s12 /tmp/t)"
[ "$RC" = 0 ] && same && grep -q "didn't finish" <<< "$ERR" && ok "TERM mid-trim: exit 0, same stdout, said ($SECS s)" || bad "TERM mid-trim: rc $RC err $ERR"
ls "$TMP/st" | grep -q -e 'jsonl\.[A-Za-z0-9]\{6\}$' -e 'jsonl\.trim' && bad "TERM mid-trim left a temp file" || ok "TERM mid-trim: no temp file left"
[ "$(wc -l < "$LOG")" = 14 ] && head -1 "$LOG" | jq -e '.n==1' >/dev/null && ok "TERM mid-trim: log intact (13 + the new line)" || bad "log after TERM: $(wc -l < "$LOG")"

# 13. the delay seam is inert outside tests
: > "$LOG"; for i in $(seq 1 13); do printf '{"n":%d}\n' "$i" >> "$LOG"; done
t0=$SECONDS; printf '%s' "$(pre s13 /tmp/d)" | env -u DREAMTEAM_TEST COMPACT_LOG_MAX=10 COMPACT_LOG_TEST_DELAY=5 DREAMTEAM_STATE="$TMP/st" bash "$ROOT/scripts/compaction-log.sh" >/dev/null 2>&1
[ $((SECONDS - t0)) -lt 5 ] && [ "$(wc -l < "$LOG")" = 10 ] && ok "delay ignored without DREAMTEAM_TEST" || bad "delay seam live outside tests: $((SECONDS - t0)) s"

# 14. a KILL's leftover trim file is cleared by the next trim
: > "$LOG"; for i in $(seq 1 13); do printf '{"n":%d}\n' "$i" >> "$LOG"; done; echo stale > "$LOG.trim.Ab12Cd"
COMPACT_LOG_MAX=10 run "$(pre s14 /tmp/k)"
[ ! -e "$LOG.trim.Ab12Cd" ] && [ "$(wc -l < "$LOG")" = 10 ] && ! grep -q stale "$LOG" && ok "a leftover trim file is cleared, never merged" || bad "leftover: $(ls "$TMP/st")"

# 14b. (xreview r4) symlinks at the trim names pointing at the live log, in a dir we can't write: the log is never truncated
if [ "$(id -u)" = 0 ]; then echo "SKIP: 14b needs a non-root runner (root ignores the read-only dir)"; else
: > "$LOG"; for i in $(seq 1 13); do printf '{"n":%d}\n' "$i" >> "$LOG"; done
ln -s "$LOG" "$LOG.trim"; ln -s "$LOG" "$LOG.trim.Zz99Yy"; chmod a-w "$TMP/st"
printf '%s' "$(pre s14b /tmp/s)" | COMPACT_LOG_MAX=10 bash "$ROOT/scripts/compaction-log.sh" >/dev/null 2>"$TMP/err14"
chmod u+w "$TMP/st"
[ "$(wc -l < "$LOG")" = 14 ] && head -1 "$LOG" | jq -e '.n==1' >/dev/null && tail -1 "$LOG" | jq -e '.session_id=="s14b"' >/dev/null \
  && ok "symlinked trim names: the log is intact (13 + the new line)" || bad "symlink truncated the log: $(wc -l < "$LOG") lines"
[ "$(wc -l < "$TMP/err14" | tr -d ' ')" = 1 ] && grep -q "couldn't trim" "$TMP/err14" && ok "symlinked trim names: one stderr line" || bad "14b stderr: $(cat "$TMP/err14")"
rm -f "$LOG.trim" "$LOG.trim.Zz99Yy"
fi

# 14c. the log itself is a symlink: skipped, the target untouched
echo keep > "$TMP/target"; mv "$LOG" "$LOG.real"; ln -s "$TMP/target" "$LOG"
run "$(pre s14c /tmp/c)"
[ "$(cat "$TMP/target")" = keep ] && same && [ "$(errn)" = 1 ] && grep -q "is a symlink" <<< "$ERR" && ok "symlinked log: skipped, target untouched, one line" || bad "14c: $(cat "$TMP/target") / $ERR"
rm -f "$LOG"; mv "$LOG.real" "$LOG"

# 15. the launcher can't start (no timeout; no logger script): exit 0, same stdout, exactly one stderr line
mkdir -p "$TMP/notimeout"; for b in bash jq hostname uname tr cut date basename cat wc tail mv mktemp rm sleep head sed git dirname mkdir seq ls grep flock tmux; do
  p="$(command -v "$b" 2>/dev/null)" && ln -sf "$p" "$TMP/notimeout/$b"; done
# (the HANDOFF rotation is launched the same way, so it adds exactly one line of its own: two in all)
PATH="$TMP/notimeout" run "$(pre s15 /tmp/l)"
[ "$RC" = 0 ] && same && [ "$(errn)" = 2 ] && [ "$(grep -c "compaction log: can't start" <<< "$ERR")" = 1 ] \
  && [ "$(grep -c "handoff rotation: can't start" <<< "$ERR")" = 1 ] && ok "no timeout command: one stderr line each" || bad "no timeout ($(errn)): $ERR"
mkdir -p "$TMP/root2"; cp -r "$ROOT/scripts" "$TMP/root2/"; rm -f "$TMP/root2/scripts/compaction-log.sh"
printf '%s' "$(pre s16 /tmp/m)" | CLAUDE_PLUGIN_ROOT="$TMP/root2" bash "$TMP/root2/scripts/compact-guard.sh" >/dev/null 2>"$TMP/err16"; RC=$?
[ "$RC" = 0 ] && [ "$(wc -l < "$TMP/err16" | tr -d ' ')" = 1 ] && grep -q "can't start" "$TMP/err16" && ok "no logger script: one stderr line" || bad "no script: $(cat "$TMP/err16")"

# 15b. (xreview r4) timeout present but no bash on PATH (the hook run by an absolute bash): exactly one compaction-log line
mkdir -p "$TMP/nobash"; for b in jq hostname uname tr cut date basename cat wc tail mv mktemp rm sleep head sed git dirname mkdir seq ls grep flock tmux timeout ps awk; do
  p="$(command -v "$b" 2>/dev/null)" && ln -sf "$p" "$TMP/nobash/$b"; done
BASHP="$(command -v bash)"
printf '%s' "$(pre s15b /tmp/b)" | PATH="$TMP/nobash" "$BASHP" "$CG" >/dev/null 2>"$TMP/err15"; RC=$?
[ "$RC" = 0 ] && [ "$(grep -c 'compaction log' "$TMP/err15")" = 1 ] && ! grep -q '^timeout:' "$TMP/err15" \
  && ok "no bash on PATH: one compaction-log line, no raw timeout line" || bad "15b: $(cat "$TMP/err15")"

echo "compact-log: $PASS passed, $FAIL failed"
[ "$FAIL" = 0 ]
