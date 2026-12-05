#!/usr/bin/env bash
# dreamteam — tests/test-sen-watch-sweep-stderr.sh: sen-watch.sh keeps the sweep's stderr.
#
# 2026-11-12→12-05 the sweep's mail and languishing blocks were SyntaxErrors (claude-config #181) and sen-watch ran
# the sweep with `2>/dev/null`: 23 days of silence read as "no mail, no languishing ask" (Flow 16c8a7f9, friction
# f9011fc). An instrument that can fail silently is not an instrument. What sen-watch must hold now:
#   • every stderr line of the sweep reaches the watch, prefixed `[sweep] stderr: `, and the plan's sweep-last.txt;
#   • one line per failure: a python error's File / source / caret / XError lines fold into one; a bash error line
#     is one already; a non-zero exit of the sweep is a line of its own;
#   • stdout lines are untouched (prefixed `[sweep] ` as before); a sweep with no stderr adds no stderr line.
# ISOLATION: sweep_once and fold_stderr are cut out of the script and run against a stub sweep (SEN_SWEEP) and a
# temp sweep-last.txt (SWEEP_LAST); the REAL functions run unmodified. No tmux, no plan, no mail.
#
# Run standalone:  bash tests/test-sen-watch-sweep-stderr.sh
set -uo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
W="$ROOT/scripts/sen-watch.sh"
TMP="$(mktemp -d)"; trap 'rm -rf "$TMP"' EXIT
PASS=0; FAIL=0
pass() { echo "PASS: $1"; PASS=$((PASS + 1)); }
fail() { echo "FAIL: $1"; FAIL=$((FAIL + 1)); }
finish() { echo "---"; echo "$PASS passed, $FAIL failed"; [ "$FAIL" -eq 0 ]; exit; }

grep -q 'sen-sweep.sh 2>/dev/null' "$W" && fail "the sweep's stderr is still dropped (2>/dev/null on the call)" || pass "no 2>/dev/null on the sweep call"
grep -q '^( sleep 20; while true; do sweep_once; sleep 900; done ) &$' "$W" && pass "the 15-min loop runs sweep_once" || fail "the 15-min loop does not run sweep_once"
source <(sed -n '/^fold_stderr() {/,/^}/p; /^sweep_once() {/,/^}/p' "$W")
declare -F sweep_once >/dev/null && pass "sweep_once is defined in sen-watch.sh" || { fail "sweep_once is not defined in sen-watch.sh"; finish; }
declare -F fold_stderr >/dev/null && pass "fold_stderr is defined in sen-watch.sh" || { fail "fold_stderr is not defined in sen-watch.sh"; finish; }

# a run: stub sweep → out.txt (the watch's view) and last.txt (the plan's file); the tee's branch is asynchronous,
# so the plan file is read once it holds as many lines as the watch saw (bounded wait)
run() {   # run <stub> → $OUT, $LAST
  OUT="$TMP/out.txt"; LAST="$TMP/last.txt"; rm -f "$OUT" "$LAST"
  SEN_SWEEP="$1" SWEEP_LAST="$LAST" sweep_once > "$OUT" 2> "$TMP/err.txt"
  n=$(wc -l < "$OUT"); for _ in $(seq 40); do [ -f "$LAST" ] && [ "$(wc -l < "$LAST")" -ge "$n" ] && break; sleep 0.1; done
}

# 1. a sweep with stdout, a SyntaxError, a Traceback and a bash error on stderr, exit 0
cat > "$TMP/sweep-mixed.sh" <<'SH'
#!/usr/bin/env bash
echo "pane money: ctx 48% → /compact sent (item 2)"
printf '%s\n' '  File "<string>", line 6' '    for i in items: print(f"mail [{q}] {i.get(\"threadId\")}")' '                                               ^' 'SyntaxError: unexpected character after line continuation character' >&2
printf '%s\n' 'Traceback (most recent call last):' '  File "<string>", line 3, in <module>' '    raise ValueError("boom")' 'ValueError: boom' >&2
echo 'bash: line 3: nosuchcmd: command not found' >&2
echo "CHECK vault-locked warn · no session token"
exit 0
SH
chmod +x "$TMP/sweep-mixed.sh"; run "$TMP/sweep-mixed.sh"
grep -qxF '[sweep] pane money: ctx 48% → /compact sent (item 2)' "$OUT" && pass "a stdout line reaches the watch as before" || fail "stdout line missing or changed: $(cat "$OUT")"
grep -qxF '[sweep] CHECK vault-locked warn · no session token' "$OUT" && pass "a stdout line after the errors reaches the watch too" || fail "the second stdout line is missing"
exp='[sweep] stderr: File "<string>", line 6 · for i in items: print(f"mail [{q}] {i.get(\"threadId\")}") · ^ · SyntaxError: unexpected character after line continuation character'
[ "$(grep -c 'SyntaxError' "$OUT")" = 1 ] && grep -qxF "$exp" "$OUT" && pass "a 4-line SyntaxError is ONE stderr line: File · source · caret · SyntaxError" || fail "the SyntaxError is not one folded line: $(grep -n 'SyntaxError\|File\|\^' "$OUT")"
exp='[sweep] stderr: Traceback (most recent call last): · File "<string>", line 3, in <module> · raise ValueError("boom") · ValueError: boom'
[ "$(grep -c 'ValueError' "$OUT")" = 1 ] && grep -qxF "$exp" "$OUT" && pass "a 4-line Traceback is ONE stderr line ending at the exception" || fail "the Traceback is not one folded line: $(grep -n 'ValueError\|Traceback' "$OUT")"
grep -qxF '[sweep] stderr: bash: line 3: nosuchcmd: command not found' "$OUT" && pass "a bash error line is one stderr line as it is" || fail "the bash error line is missing or changed"
[ "$(grep -c '^\[sweep\] stderr: ' "$OUT")" = 3 ] && pass "three failures, three stderr lines, nothing dropped" || fail "stderr line count: $(grep -c '^\[sweep\] stderr: ' "$OUT") (3 expected)"
grep -q 'exited' "$OUT" && fail "a sweep that exits 0 got an 'exited' line" || pass "exit 0: no 'exited' line"
grep -qE '^\[sweep\] (  File|    |SyntaxError|ValueError|Traceback)' "$OUT" && fail "an unfolded stderr line reached the watch" || pass "no raw stderr fragment reached the watch unprefixed"
[ -s "$TMP/err.txt" ] && fail "sweep_once itself wrote to stderr: $(head -c 200 "$TMP/err.txt")" || pass "sweep_once leaves nothing on its own stderr"
[ "$(grep -c '^[0-9][0-9]:[0-9][0-9] stderr: ' "$LAST")" = 3 ] && pass "the plan's sweep-last.txt holds the three stderr lines, time-prefixed" || fail "sweep-last.txt stderr lines: $(grep -c 'stderr: ' "$LAST" 2>/dev/null) (3 expected): $(cat "$LAST" 2>/dev/null)"
grep -q '^[0-9][0-9]:[0-9][0-9] pane money: ctx 48%' "$LAST" && pass "the plan's sweep-last.txt still holds the stdout lines" || fail "sweep-last.txt lost the stdout line"

# 2. negative control: no stderr → no stderr line
printf '#!/usr/bin/env bash\necho "only stdout"\n' > "$TMP/sweep-quiet.sh"; chmod +x "$TMP/sweep-quiet.sh"; run "$TMP/sweep-quiet.sh"
[ "$(cat "$OUT")" = '[sweep] only stdout' ] && pass "a sweep with no stderr adds no stderr line (negative control)" || fail "quiet sweep output: $(cat "$OUT")"

# 3. a non-zero exit is a failure line of its own, after the stderr it printed
printf '#!/usr/bin/env bash\necho "curl: (7) Failed to connect" >&2\nexit 3\n' > "$TMP/sweep-rc.sh"; chmod +x "$TMP/sweep-rc.sh"; run "$TMP/sweep-rc.sh"
grep -qxF '[sweep] stderr: curl: (7) Failed to connect' "$OUT" && grep -qxF '[sweep] stderr: sen-sweep.sh exited 3' "$OUT" && pass "exit 3: its stderr line and an 'exited 3' line" || fail "exit 3 output: $(cat "$OUT")"

# 4. a sweep that is not there: bash's own error and the exit code, never silence
run "$TMP/no-such-sweep.sh"
grep -q '^\[sweep\] stderr: .*no-such-sweep.sh: No such file or directory' "$OUT" && grep -qxF '[sweep] stderr: sen-sweep.sh exited 127' "$OUT" && pass "a missing sweep script is two lines: bash's error and exited 127" || fail "missing sweep output: $(cat "$OUT")"

# 5. an error group that never reaches its exception line (the interpreter killed mid-traceback) is flushed at the end
printf '#!/usr/bin/env bash\nprintf "%%s\\n" "Traceback (most recent call last):" "  File \\"x.py\\", line 1, in <module>" >&2\n' > "$TMP/sweep-cut.sh"; chmod +x "$TMP/sweep-cut.sh"; run "$TMP/sweep-cut.sh"
grep -qxF '[sweep] stderr: Traceback (most recent call last): · File "x.py", line 1, in <module>' "$OUT" && pass "a cut-off traceback is still one line (flushed at the end)" || fail "cut-off traceback output: $(cat "$OUT")"

finish
