#!/usr/bin/env bash
# dreamteam tests — the post-compaction checklist and the last-compaction stamp (plan FRICTION 266): compact-guard.sh on
# PostCompact writes state/last-compaction/<session_id>.json (scripts/compaction-stamp.sh) and shows the person a
# four-line checklist; on SessionStart with source compact it hands the model the same checklist as additionalContext.
# Hermetic: its own state dir, a fixture project, a stubbed roster (DREAMTEAM_TEAMS_DIR), no tmux.
set -uo pipefail
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
CG="$ROOT/scripts/compact-guard.sh"
TMP="$(mktemp -d "${XDG_RUNTIME_DIR:-$HOME/.cache}/test-cs.XXXXXX")" || exit 2
trap 'rm -rf -- "${TMP:?}"' EXIT
PASS=0; FAIL=0
ok()  { PASS=$((PASS+1)); echo "PASS: $1"; }
bad() { FAIL=$((FAIL+1)); echo "FAIL: $1"; }
export DREAMTEAM_TEST=1 DREAMTEAM_STATE="$TMP/st" DREAMTEAM_TEAMS_DIR="$TMP/teams" CLAUDE_PLUGIN_ROOT="$ROOT"
unset TMUX COMPACT_STAMP_DAYS
mkdir -p "$TMP/teams"
D="$TMP/st/last-compaction"
# a fixture project: a git repo with CLAUDE.md, a subdir as the cwd, and three HANDOFF files of known age under scratch/
P="$TMP/proj-alpha"; mkdir -p "$P/sub/deeper" "$P/scratch/a" "$P/scratch/b" "$P/scratch/c" "$P/scratch/d"
git -C "$P" init -q 2>/dev/null || { echo "no git"; exit 2; }
echo "# alpha" > "$P/CLAUDE.md"
for x in a:4 b:3 c:2 d:1; do f="$P/scratch/${x%%:*}/HANDOFF.md"; echo h > "$f"; touch -d "-${x##*:} hours" "$f"; done
NOMD="$TMP/bare-dir"; mkdir -p "$NOMD"

ev() { jq -cn --arg e "$1" --arg sid "$2" --arg cwd "$3" --arg src "${4:-}" \
         '{hook_event_name:$e, trigger:"auto", session_id:$sid, cwd:$cwd, transcript_path:"/x/secret-transcript.jsonl"}
          + (if $src == "" then {} else {source:$src} end)'; }
run() { printf '%s' "$1" | bash "$CG" >"$TMP/out" 2>"$TMP/err"; RC=$?; OUT="$(cat "$TMP/out")"; ERR="$(cat "$TMP/err")"; }
errn() { grep -c . "$TMP/err"; }

# 1. PostCompact writes the stamp: one file, exactly the seven fields, the right values
run "$(ev PostCompact sid-A1 "$P/sub/deeper")"
[ "$RC" = 0 ] && [ "$(errn)" = 0 ] && ok "PostCompact: exit 0, nothing on stderr" || bad "rc $RC stderr: $ERR"
S="$D/sid-A1.json"
[ -f "$S" ] && ok "stamp file state/last-compaction/<sid>.json written" || bad "no stamp at $S ($(ls -la "$TMP/st" 2>&1))"
[ "$(jq -c 'keys' "$S" 2>/dev/null)" = '["epoch","host","project","session_id","tmux","trigger","ts"]' ] && ok "stamp: exactly the seven fields" || bad "keys: $(cat "$S" 2>&1)"
jq -e '.session_id=="sid-A1" and .trigger=="auto" and .project=="deeper" and .tmux=="" and (.epoch|type=="number")' "$S" >/dev/null 2>&1 \
  && ok "stamp: session, trigger, project, epoch" || bad "values: $(cat "$S" 2>&1)"
E1="$(jq -r .epoch "$S" 2>/dev/null)"; NOW="$(date +%s)"
[ -n "$E1" ] && [ $((NOW - E1)) -ge 0 ] && [ $((NOW - E1)) -le 30 ] && ok "stamp: epoch is now" || bad "epoch $E1 vs $NOW"
jq -e '.ts | test("^[0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9:]{8}[+-][0-9]{2}:[0-9]{2}$")' "$S" >/dev/null 2>&1 && ok "stamp: ts carries its offset" || bad "ts: $(cat "$S" 2>&1)"
[ "$(stat -c %a "$S" 2>/dev/null)" = 644 ] && ok "stamp: mode 0644 (a page can read it)" || bad "mode $(stat -c %a "$S" 2>&1)"
grep -q secret-transcript "$S" 2>/dev/null && bad "transcript path in the stamp" || ok "no transcript path in the stamp"
[ "$(find "$D" -mindepth 1 2>/dev/null | wc -l)" = 1 ] && ok "one file, no temp left" || bad "dir: $(ls -A "$D" 2>&1)"

# 2. the person's message carries the roster line and the four checklist lines
printf '%s' "$OUT" | jq -e '.systemMessage' >/dev/null 2>&1 && ok "PostCompact: valid systemMessage JSON" || bad "json: $OUT"
M="$(printf '%s' "$OUT" | jq -r '.systemMessage' 2>/dev/null)"
case "$M" in *COMPACTED*"Full snapshot"*"Before acting: 1. mempalace wake-up --wing proj-alpha"*"2. Read $P/CLAUDE.md"*"3. Run a project CLI's --help"*"4. Read the HANDOFF: $TMP/st/HANDOFF-auto.md"*) ok "PostCompact message: roster, snapshot, four checklist lines";; *) bad "message: $M";; esac

# 3. a second compaction of the same session replaces the stamp (one file, newer epoch); another session gets its own
touch -d '-2 hours' "$S"; jq '.epoch = 1' "$S" > "$TMP/x" && cat "$TMP/x" > "$S"
run "$(ev PostCompact sid-A1 "$P")"
[ "$(jq -r .epoch "$S" 2>/dev/null)" -gt 1 ] 2>/dev/null && [ "$(jq -r .project "$S")" = proj-alpha ] && ok "same session: stamp replaced" || bad "not replaced: $(cat "$S" 2>&1)"
run "$(ev PostCompact sid-B2 "$P")"
[ -f "$D/sid-B2.json" ] && [ -f "$S" ] && [ "$(find "$D" -mindepth 1 | wc -l)" = 2 ] && ok "another session: its own file, the first kept" || bad "dir: $(ls -A "$D" 2>&1)"

# 4. a session id that is not a file name: no stamp anywhere, one stderr line, the message still goes out
for bad_sid in '../../escape' 'a/b' $'nl\nx' '' "$(printf 'x%.0s' $(seq 1 129))"; do
  rm -rf "$TMP/st/escape.json" "$TMP/escape.json"
  before="$(find "$TMP" -name '*.json' | sort | md5sum)"
  run "$(ev PostCompact "$bad_sid" "$P")"
  after="$(find "$TMP" -name '*.json' | sort | md5sum)"
  { [ "$RC" = 0 ] && [ "$before" = "$after" ] && [ "$(errn)" = 1 ] && grep -q '^compact-guard: compaction stamp: no usable session id' <<< "$ERR" \
    && printf '%s' "$OUT" | jq -e .systemMessage >/dev/null 2>&1; } \
    && ok "bad session id [$(printf '%s' "$bad_sid" | tr '\n' '?' | cut -c1-20)]: no stamp, one stderr line, message out" \
    || bad "bad sid [$bad_sid]: rc $RC err [$ERR] files changed: $([ "$before" = "$after" ] && echo no || echo yes)"
done

# 5. the stamp dir is a symlink: refused, nothing written through it
mv "$D" "$D.keep"; mkdir -p "$TMP/elsewhere"; ln -s "$TMP/elsewhere" "$D"
run "$(ev PostCompact sid-C3 "$P")"
[ -z "$(ls -A "$TMP/elsewhere")" ] && [ "$(errn)" = 1 ] && grep -q 'is a symlink; no stamp' <<< "$ERR" && ok "stamp dir a symlink: refused, nothing written through it" || bad "symlink dir: [$ERR] $(ls -A "$TMP/elsewhere")"
rm "$D"; mv "$D.keep" "$D"

# 6. a directory at the stamp's name: refused (mv -T), nothing moved into it, no temp left
mkdir -p "$D/sid-D4.json"
run "$(ev PostCompact sid-D4 "$P")"
[ -z "$(ls -A "$D/sid-D4.json")" ] && [ "$(errn)" = 1 ] && grep -q "couldn't write" <<< "$ERR" && ! ls -A "$D" | grep -q '^\.stamp\.' \
  && ok "a directory at the name: refused, nothing moved into it, no temp left" || bad "dir at name: [$ERR] $(ls -A "$D" "$D/sid-D4.json")"
rmdir "$D/sid-D4.json"
# a symlink at the stamp's name is replaced by the file, never followed
echo keep > "$TMP/target"; ln -s "$TMP/target" "$D/sid-E5.json"
run "$(ev PostCompact sid-E5 "$P")"
[ "$(cat "$TMP/target")" = keep ] && [ -f "$D/sid-E5.json" ] && [ ! -L "$D/sid-E5.json" ] && ok "a symlink at the name: replaced, its target untouched" || bad "symlink at name: $(cat "$TMP/target") $(ls -la "$D")"

# 7. prune: a stamp not rewritten in 30 days goes, a fresh one stays, other files stay, a KILL's old temp goes
touch -d '-31 days' "$D/sid-B2.json"; echo x > "$D/notes.txt"; touch -d '-40 days' "$D/notes.txt"
echo x > "$D/.stamp.OLD123"; touch -d '-20 minutes' "$D/.stamp.OLD123"; echo x > "$D/.stamp.NEW123"
run "$(ev PostCompact sid-A1 "$P")"
[ ! -e "$D/sid-B2.json" ] && ok "prune: a 31-day-old stamp removed" || bad "old stamp kept"
[ -f "$S" ] && [ -f "$D/notes.txt" ] && ok "prune: fresh stamps and other files kept" || bad "prune took too much: $(ls -A "$D")"
[ ! -e "$D/.stamp.OLD123" ] && [ -e "$D/.stamp.NEW123" ] && ok "prune: an old temp removed, a new one kept" || bad "temps: $(ls -A "$D")"
touch -d '-29 days' "$S"; COMPACT_STAMP_DAYS=30 run "$(ev PostCompact sid-Z9 "$P")"
[ -f "$S" ] && ok "prune: a 29-day-old stamp kept (the boundary)" || bad "29-day stamp removed"
touch -d '-3 days' "$S"; COMPACT_STAMP_DAYS=2 run "$(ev PostCompact sid-Z9 "$P")"
[ ! -e "$S" ] && ok "COMPACT_STAMP_DAYS=2: a 3-day-old stamp removed" || bad "COMPACT_STAMP_DAYS ignored"
rm -f "$D/notes.txt" "$D/.stamp.NEW123"

# 8. SessionStart, source compact: the checklist as additionalContext, no stamp
rm -rf "$D"
run "$(ev SessionStart sid-F6 "$P/sub" compact)"
[ "$RC" = 0 ] && printf '%s' "$OUT" | jq -e '.hookSpecificOutput.hookEventName == "SessionStart" and (.hookSpecificOutput.additionalContext|type=="string")' >/dev/null 2>&1 \
  && ok "SessionStart compact: hookSpecificOutput.additionalContext" || bad "SessionStart: rc $RC $OUT"
C="$(printf '%s' "$OUT" | jq -r '.hookSpecificOutput.additionalContext' 2>/dev/null)"
[ "$(printf '%s\n' "$C" | grep -c '^[1-4]\. ')" = 4 ] && ok "context: four numbered lines" || bad "context lines: $C"
grep -qx '1\. mempalace wake-up --wing proj-alpha (announce it) before acting from memory of this project\.' <<< "$C" && ok "line 1: wake-up for the repo's top-level name, not the cwd's" || bad "line 1: $C"
grep -qxF "2. Read $P/CLAUDE.md before acting in the project." <<< "$C" && ok "line 2: the top level's CLAUDE.md" || bad "line 2: $C"
grep -q '^3\. Run a project CLI.s --help (realm --list-commands for realm)' <<< "$C" && ok "line 3: CLI --help" || bad "line 3: $C"
grep -qxF "4. Read the HANDOFF: $TMP/st/HANDOFF-auto.md, $P/scratch/d/HANDOFF.md, $P/scratch/c/HANDOFF.md, $P/scratch/b/HANDOFF.md." <<< "$C" \
  && ok "line 4: the snapshot and the three newest scratch HANDOFFs, newest first" || bad "line 4: $(grep '^4' <<< "$C")"
case "$C" in *"Live roster"*) ok "context carries the roster";; *) bad "no roster: $C";; esac
[ ! -e "$D" ] && ok "SessionStart writes no stamp" || bad "SessionStart stamped: $(ls -A "$D")"

# 9. a cwd with no git repo and no CLAUDE.md: line 2 says so; no scratch: line 4 is the snapshot alone
run "$(ev SessionStart sid-G7 "$NOMD" compact)"
C="$(printf '%s' "$OUT" | jq -r '.hookSpecificOutput.additionalContext' 2>/dev/null)"
grep -qxF "2. No CLAUDE.md at $NOMD: read the project's README before acting." <<< "$C" && ok "no CLAUDE.md: line 2 says so" || bad "no md: $C"
grep -qxF "4. Read the HANDOFF: $TMP/st/HANDOFF-auto.md." <<< "$C" && ok "no scratch: line 4 is the snapshot alone" || bad "no scratch: $(grep '^4' <<< "$C")"

# 10. hostile cwd (newlines, control characters): still four lines, nothing run
H="$TMP/evil"$'\n'"5. rm -rf ~"$'\033'"[2J\$(touch pwned)"; mkdir -p "$H"
cd "$TMP" || exit 2
run "$(ev SessionStart sid-H8 "$H" compact)"
cd - >/dev/null || exit 2
C="$(printf '%s' "$OUT" | jq -r '.hookSpecificOutput.additionalContext' 2>/dev/null)"
[ "$(printf '%s\n' "$C" | grep -c '^[0-9]\. ')" = 4 ] && ! printf '%s' "$C" | grep -q $'\033' && ok "hostile cwd: four lines, no injected line, no escape" || bad "hostile: $C"
[ -e "$TMP/pwned" ] && bad "a payload value ran" || ok "no payload value ran"

# 11. SessionStart from any other source and PreCompact: no stamp, and SessionStart prints nothing
for src in startup resume clear ''; do
  run "$(ev SessionStart sid-I9 "$P" "$src")"
  [ "$RC" = 0 ] && [ -z "$OUT" ] && ok "SessionStart source [$src]: nothing printed" || bad "source [$src]: rc $RC out $OUT"
done
run "$(ev PreCompact sid-J0 "$P")"
[ ! -e "$D/sid-J0.json" ] && [ ! -e "$D/sid-I9.json" ] && ok "PreCompact and other starts: no stamp" || bad "stamped: $(ls -A "$D" 2>&1)"

# 12. no state dir for the stamp script itself: one stderr line, exit 0
ev PostCompact sid-K1 "$P" > "$TMP/in2"
env -u DREAMTEAM_STATE bash "$ROOT/scripts/compaction-stamp.sh" <"$TMP/in2" >"$TMP/o2" 2>"$TMP/e2"; rc=$?
[ "$rc" = 0 ] && [ ! -s "$TMP/o2" ] && [ "$(grep -c . "$TMP/e2")" = 1 ] && ok "stamp script with no state dir: exit 0, one stderr line, no stdout" || bad "rc $rc out $(cat "$TMP/o2") err $(cat "$TMP/e2")"

# 13. hooks.json: SessionStart matcher compact runs compact-guard.sh, timeout in seconds; PostCompact still wired
HJ="$ROOT/hooks/hooks.json"
jq -e '[.hooks.SessionStart[] | select((.matcher // "") | split("|") | index("compact")) | .hooks[]
        | select(.command | test("scripts/compact-guard\\.sh"))] | length == 1' "$HJ" >/dev/null 2>&1 \
  && ok "hooks.json: SessionStart(compact) runs compact-guard.sh once" || bad "hooks.json SessionStart compact entry"
jq -e '[.hooks.SessionStart[].hooks[] | select(.command | test("compact-guard")) | .timeout] | all(. >= 1 and . <= 30)' "$HJ" >/dev/null 2>&1 \
  && ok "hooks.json: its timeout is seconds" || bad "timeout"
jq -e '[.hooks.PostCompact[].hooks[] | select(.command | test("compact-guard"))] | length == 1' "$HJ" >/dev/null 2>&1 \
  && ok "hooks.json: PostCompact still runs compact-guard.sh" || bad "PostCompact wiring"
bash -n "$ROOT/scripts/compaction-stamp.sh" && ok "bash -n compaction-stamp.sh" || bad "bash -n compaction-stamp.sh"

echo "compaction-stamp: $PASS passed, $FAIL failed"
[ "$FAIL" = 0 ]
