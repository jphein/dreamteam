#!/usr/bin/env bash
# dreamteam — tests/test-sen-watch-sweep-stderr.sh: sen-watch.sh keeps the sweep's stderr.
#
# 2026-11-12→12-05 the sweep's mail and languishing blocks were SyntaxErrors (claude-config #181) and sen-watch ran
# the sweep with `2>/dev/null`: 23 days of silence read as "no mail, no languishing ask" (Flow 16c8a7f9, friction
# f9011fc). An instrument that can fail silently is not an instrument. What sen-watch must hold (#346, round 1):
#   • the sweep runs under a timeout; its stdout flows as before (prefixed `[sweep] `, every line newline-terminated,
#     a partial last write included); its stderr is collected to a file and emitted AFTER the stdout has ended, then
#     a non-zero exit as a record of its own (exit 124 = the timeout), outside the fold;
#   • ONE record per Python error group (a Traceback/File header, its indented lines, and the line that closes it: the
#     exception line, whatever its name, or any other non-indented line) and ONE record per other stderr LINE (a
#     two-line bash diagnostic is two records); a group cut off by a kill is still emitted;
#   • every non-printable byte in a record becomes visible text (^M ^[ ^H ^?) before it is emitted;
#   • a sweep with no stderr adds no record; every record reaches the watch and the plan's sweep-last.txt.
# ISOLATION: sweep_once and fold_stderr are cut out of the script and run against stub sweeps (SEN_SWEEP), a temp
# sweep-last.txt (SWEEP_LAST), a short bound (SWEEP_TIMEOUT); the REAL functions run unmodified. No tmux, no plan.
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
grep -q '^( sleep 20; while true; do sweep_once; remote_compact_once; sleep 900; done ) &$' "$W" && pass "the 15-min loop runs sweep_once, then remote_compact_once" || fail "the 15-min loop does not run sweep_once and remote_compact_once"
grep -q 'timeout -k 10 "$SWEEP_TIMEOUT" bash "$SEN_SWEEP" 2> "$err"' "$W" && pass "the sweep runs under timeout -k 10 with its stderr to a file" || fail "the sweep call is not bounded by timeout -k 10 with stderr to a file"
grep -q '^SWEEP_TIMEOUT="${SWEEP_TIMEOUT:-600}"\|SWEEP_TIMEOUT="${SWEEP_TIMEOUT:-600}"$' "$W" && pass "the bound is 600 s by default" || fail "the default bound is not 600 s"
source <(sed -n '/^lineout() {/,/^}/p; /^fold_stderr() {/,/^}/p; /^sweep_once() {/,/^}/p' "$W")
declare -F sweep_once >/dev/null && pass "sweep_once is defined in sen-watch.sh" || { fail "sweep_once is not defined in sen-watch.sh"; finish; }
declare -F fold_stderr >/dev/null && pass "fold_stderr is defined in sen-watch.sh" || { fail "fold_stderr is not defined in sen-watch.sh"; finish; }

# a run: stub sweep → out.txt (the watch's view) and last.txt (the plan's file); the tee's branch is asynchronous,
# so the plan file is read once it holds as many lines as the watch saw (bounded wait)
run() {   # run <stub> [timeout] → $OUT, $LAST
  OUT="$TMP/out.txt"; LAST="$TMP/last.txt"; rm -f "$OUT" "$LAST"
  STATE="$TMP" SEN_SWEEP="$1" SWEEP_LAST="$LAST" SWEEP_TIMEOUT="${2:-30}" sweep_once > "$OUT" 2> "$TMP/err.txt"
  n=$(wc -l < "$OUT"); for _ in $(seq 40); do [ -f "$LAST" ] && [ "$(wc -l < "$LAST")" -ge "$n" ] && break; sleep 0.1; done
}
stub() { printf '#!/usr/bin/env bash\n%s\n' "$2" > "$TMP/$1.sh"; chmod +x "$TMP/$1.sh"; }
nth() { grep -n -- "$1" "$OUT" | head -1 | cut -d: -f1; }   # line number of the first match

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
[ "$(grep -c 'SyntaxError' "$OUT")" = 1 ] && grep -qxF "$exp" "$OUT" && pass "a 4-line SyntaxError is ONE record: File · source · caret · SyntaxError" || fail "the SyntaxError is not one folded record: $(grep -n 'SyntaxError\|File\|\^' "$OUT")"
exp='[sweep] stderr: Traceback (most recent call last): · File "<string>", line 3, in <module> · raise ValueError("boom") · ValueError: boom'
[ "$(grep -c 'ValueError' "$OUT")" = 1 ] && grep -qxF "$exp" "$OUT" && pass "a 4-line Traceback is ONE record ending at the exception" || fail "the Traceback is not one folded record: $(grep -n 'ValueError\|Traceback' "$OUT")"
grep -qxF '[sweep] stderr: bash: line 3: nosuchcmd: command not found' "$OUT" && pass "a bash error line is one record as it is" || fail "the bash error line is missing or changed"
[ "$(grep -c '^\[sweep\] stderr: ' "$OUT")" = 3 ] && pass "three failures, three records, nothing dropped" || fail "record count: $(grep -c '^\[sweep\] stderr: ' "$OUT") (3 expected)"
[ "$(nth 'CHECK vault-locked')" -lt "$(nth 'stderr: ')" ] && pass "the records come AFTER the sweep's stdout has ended (the sweep is a batch)" || fail "a record came before the last stdout line: $(cat "$OUT")"
grep -q 'exited' "$OUT" && fail "a sweep that exits 0 got an 'exited' record" || pass "exit 0: no 'exited' record"
grep -qE '^\[sweep\] (  File|    |SyntaxError|ValueError|Traceback)' "$OUT" && fail "an unfolded stderr line reached the watch" || pass "no raw stderr fragment reached the watch unprefixed"
[ -s "$TMP/err.txt" ] && fail "sweep_once itself wrote to stderr: $(head -c 200 "$TMP/err.txt")" || pass "sweep_once leaves nothing on its own stderr"
[ "$(grep -c '^[0-9][0-9]:[0-9][0-9] stderr: ' "$LAST")" = 3 ] && pass "the plan's sweep-last.txt holds the three records, time-prefixed" || fail "sweep-last.txt records: $(grep -c 'stderr: ' "$LAST" 2>/dev/null) (3 expected): $(cat "$LAST" 2>/dev/null)"
grep -q '^[0-9][0-9]:[0-9][0-9] pane money: ctx 48%' "$LAST" && pass "the plan's sweep-last.txt still holds the stdout lines" || fail "sweep-last.txt lost the stdout line"
ls "$TMP"/sweep-stderr.* >/dev/null 2>&1 && fail "the stderr file was left behind" || pass "the stderr file is removed after the run"

# 2. negative control: no stderr → no record
stub quiet 'echo "only stdout"'; run "$TMP/quiet.sh"
[ "$(cat "$OUT")" = '[sweep] only stdout' ] && pass "a sweep with no stderr adds no record (negative control)" || fail "quiet sweep output: $(cat "$OUT")"

# 3. a group then exit 3: the group's record, then the exit record outside the fold (round 1 points 2 and 7)
stub rc3 'printf "%s\n" "Traceback (most recent call last):" "  File \"x.py\", line 1, in <module>" "RuntimeError: no" >&2; exit 3'; run "$TMP/rc3.sh"
[ "$(cat "$OUT")" = '[sweep] stderr: Traceback (most recent call last): · File "x.py", line 1, in <module> · RuntimeError: no'$'\n''[sweep] stderr: sen-sweep.sh exited 3' ] && pass "exit 3 after a group: the group's record, then 'exited 3' as its own record" || fail "group then exit 3 output: $(cat "$OUT")"

# 4. a sweep that is not there: bash's own error and the exit code, never silence
run "$TMP/no-such-sweep.sh"
grep -q '^\[sweep\] stderr: .*no-such-sweep.sh: No such file or directory' "$OUT" && grep -qxF '[sweep] stderr: sen-sweep.sh exited 127' "$OUT" && pass "a missing sweep script is two records: bash's error and exited 127" || fail "missing sweep output: $(cat "$OUT")"

# 5. a real kill mid-group (point 3): the header is still emitted, then the exit record
stub killed 'printf "%s\n" "Traceback (most recent call last):" "  File \"x.py\", line 1, in <module>" >&2; kill -9 $$'; run "$TMP/killed.sh"
[ "$(cat "$OUT")" = '[sweep] stderr: Traceback (most recent call last): · File "x.py", line 1, in <module>'$'\n''[sweep] stderr: sen-sweep.sh exited 137' ] && pass "kill -9 mid-group: the header is one record, then exited 137" || fail "kill mid-group output: $(cat "$OUT")"

# 6. an exception name the old pattern did not know, then a second failure (point 1): two records, not one
stub kbd 'printf "%s\n" "Traceback (most recent call last):" "  File \"x.py\", line 1, in <module>" "KeyboardInterrupt" "bash: line 9: zz: command not found" >&2'; run "$TMP/kbd.sh"
[ "$(cat "$OUT")" = '[sweep] stderr: Traceback (most recent call last): · File "x.py", line 1, in <module> · KeyboardInterrupt'$'\n''[sweep] stderr: bash: line 9: zz: command not found' ] && pass "KeyboardInterrupt closes the group; the next failure is its own record" || fail "unmatched exception output: $(cat "$OUT")"

# 7. CR, ESC and BS in stderr become visible text (point 4): nothing can repaint a [sweep] line
stub ctl 'printf "bad\r[sweep] forged\033[2Jx\010y\n" >&2'; run "$TMP/ctl.sh"
[ "$(cat "$OUT")" = '[sweep] stderr: bad^M[sweep] forged^[[2Jx^Hy' ] && pass "CR, ESC and BS in a record are ^M ^[ ^H" || fail "control bytes output: $(cat -v "$OUT")"
grep -q $'\r\|\033\|\010' "$OUT" "$LAST" && fail "a raw control byte reached the watch or sweep-last.txt" || pass "no raw control byte in the watch or in sweep-last.txt"

# 8. a partial stdout write, then stderr, then the newline (point 5): the stdout line is whole, the record is separate
stub partial 'printf "partial"; echo "oops" >&2; sleep 0.2; printf "\n"'; run "$TMP/partial.sh"
[ "$(cat "$OUT")" = '[sweep] partial'$'\n''[sweep] stderr: oops' ] && pass "a partial stdout write never merges with a record" || fail "partial stdout output: $(cat "$OUT")"
stub nonl 'printf "tail without newline"'; run "$TMP/nonl.sh"
[ "$(cat "$OUT")" = '[sweep] tail without newline' ] && pass "a last stdout line without its newline is still one whole line" || fail "no-newline output: $(cat -A "$OUT")"

# 9. a two-line bash diagnostic is two records (point 6)
stub bash2 'printf "%s\n" "bash: line 1: syntax error near unexpected token \`)'"'"'" "bash: line 1: \`foo)'"'"'" >&2'; run "$TMP/bash2.sh"
[ "$(grep -c '^\[sweep\] stderr: bash: line 1: ' "$OUT")" = 2 ] && pass "a two-line bash diagnostic is two records" || fail "bash diagnostic output: $(cat "$OUT")"

# 10. the bound (point 3): a sweep that hangs is stopped at SWEEP_TIMEOUT and recorded as exited 124
stub hang 'echo "before the hang"; sleep 20'; t0=$(date +%s); run "$TMP/hang.sh" 1; dt=$(( $(date +%s) - t0 ))
[ "$(cat "$OUT")" = '[sweep] before the hang'$'\n''[sweep] stderr: sen-sweep.sh exited 124' ] && [ "$dt" -le 5 ] && pass "a hanging sweep is stopped at the bound (${dt}s) and recorded as exited 124" || fail "hang output after ${dt}s: $(cat "$OUT")"

# 11. a header cut off before its exception line, no kill: still one record, flushed at the end
stub cut 'printf "%s\n" "Traceback (most recent call last):" "  File \"x.py\", line 1, in <module>" >&2'; run "$TMP/cut.sh"
[ "$(cat "$OUT")" = '[sweep] stderr: Traceback (most recent call last): · File "x.py", line 1, in <module>' ] && pass "a cut-off traceback is still one record (flushed at the end)" || fail "cut-off traceback output: $(cat "$OUT")"

# 12. remote_compact_once (Flow 19f0b211): the remote-lane item 2 runs beside the sweep; its lines reach the watch
# prefixed, a failing or timed-out run is a line of its own, and a run that prints nothing adds nothing
source <(sed -n '/^lineout() {/,/^}/p; /^remote_compact_once() {/,/^}/p' "$W")
declare -F remote_compact_once >/dev/null && pass "remote_compact_once is defined in sen-watch.sh" || fail "remote_compact_once is not defined"
stub rc1 'echo "pane nebula@serialhub: ctx 47% → /compact sent (item 2)"'
[ "$(REMOTE_COMPACT="$TMP/rc1.sh" remote_compact_once)" = "[sweep] pane nebula@serialhub: ctx 47% → /compact sent (item 2)" ] && pass "a remote /compact line reaches the watch, prefixed" || fail "remote line not prefixed"
stub rc2 'echo partial; exit 3'
[ "$(REMOTE_COMPACT="$TMP/rc2.sh" remote_compact_once | tail -1)" = "[sweep] stderr: sweep-remote-compact.sh exited 3" ] && pass "a failing remote run is a line, not silence" || fail "failure not said"
stub rc3 'sleep 30'
[ "$(REMOTE_COMPACT="$TMP/rc3.sh" REMOTE_COMPACT_TIMEOUT=1 remote_compact_once | tail -1)" = "[sweep] stderr: sweep-remote-compact.sh exited 124" ] && pass "a hung remote run is cut and said (exit 124)" || fail "timeout not said"
stub rc4 'true'
[ -z "$(REMOTE_COMPACT="$TMP/rc4.sh" remote_compact_once)" ] && pass "a quiet run adds nothing" || fail "quiet run printed"

finish
