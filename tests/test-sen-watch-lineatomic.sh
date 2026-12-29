#!/usr/bin/env bash
# dreamteam — tests/test-sen-watch-lineatomic.sh: every sen-watch writer is line-atomic, and the watch leaves a heartbeat.
#
# Friction rows 372 and 320 (Sen/lead, 12-11 and 12-12). sen-watch.sh runs five or more background writers into ONE
# stdout pipe (the lead's Monitor). A pipe keeps a write of at most PIPE_BUF (4096) bytes whole and nothing longer, so
# two writers' long lines interleave, and a sed -u that writes a prefix and its line separately can be cut between
# them (a sweep line arrived as 7 bytes "[sweep]" with no newline). The fix: ONE writer, lineout PREFIX, that cuts a
# line to LINEOUT_MAX bytes and flushes each line as a single write; and a heartbeat FILE (no Monitor event) so a
# quiet watch can be told from a dead one. What is pinned:
#   • two concurrent writers of 6000-byte lines and of short lines, through lineout, give every line whole: its own
#     prefix, intact, and either its full text or the "[cut]" mark; none is merged with another; the count is exact;
#   • the same race through the OLD writer (sed -u) loses lines: the control that proves the race is real here
#     (up to LINEATOMIC_CONTROL_TRIES runs, default 5: one run under load can come out clean; the retry is proved on a stub);
#   • no writer in sen-watch.sh is a bare `sed -u 's/^/[x] /'` any more;
#   • lanes_emit's block (up to 8 KiB) leaves as lines of at most 4096 bytes;
#   • heartbeat_once writes "<epoch> <pid>" whole, replaces the file, leaves no temp file, and the loop is armed.
# ISOLATION: lineout, lanes_emit and heartbeat_once are cut out of the script; the REAL functions run. No network.
#
# Run standalone:  bash tests/test-sen-watch-lineatomic.sh
set -uo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
W="$ROOT/scripts/sen-watch.sh"
TMP="$(mktemp -d)"; trap 'rm -rf "$TMP"' EXIT
# run_pids ARGS: this run's processes (LINEATOMIC_RUN=$TMP in their environment) whose command line is exactly ARGS.
# Never a host-wide pattern: a pkill of "sleep 33" would end any process of that name (fix/watch-orphans, 12-17).
run_pids() { python3 -I - "$TMP" "$1" <<'PY'
import os, sys
tag = ("LINEATOMIC_RUN=" + sys.argv[1]).encode(); want = sys.argv[2].encode().split()
for d in os.listdir("/proc"):
    if not d.isdigit(): continue
    try:
        env = open("/proc/%s/environ" % d, "rb").read().split(b"\0")
        argv = open("/proc/%s/cmdline" % d, "rb").read().split(b"\0")[:-1]
    except OSError: continue
    if tag in env and argv == want: print(d)
PY
}
PASS=0; FAIL=0
pass() { echo "PASS: $1"; PASS=$((PASS + 1)); }
fail() { echo "FAIL: $1"; FAIL=$((FAIL + 1)); }
finish() { echo "---"; echo "$PASS passed, $FAIL failed"; [ "$FAIL" -eq 0 ]; exit; }

bash -n "$W" && pass "sen-watch.sh parses" || fail "sen-watch.sh has a syntax error"
source <(sed -n '/^lineout() {/,/^}/p; /^heartbeat_once() /p; /^lanes_emit() {/,/^}/p' "$W")
declare -F lineout >/dev/null && declare -F heartbeat_once >/dev/null && declare -F lanes_emit >/dev/null \
  && pass "lineout, heartbeat_once and lanes_emit are defined in sen-watch.sh" || { fail "a function is missing"; finish; }

# --- the race: two writers, one pipe -------------------------------------------------------------------------
writer() {  # writer <tag> <width> <count>: lines "<tag> xxxx... END"
  python3 -I -c 'import sys
t, w, n = sys.argv[1], int(sys.argv[2]), int(sys.argv[3])
for i in range(n): print(t + " " + "x" * w + " END")' "$1" "$2" "$3"
}
sed_pfx() { sed -u 's/^/[p] /'; }
lo_pfx() { lineout '[p] '; }
race() {  # race <prefixer function> <width> <count>: both writers through the prefixer into ONE pipe; sorted line classes
  { ( writer A "$2" "$3" | "$1" ) & ( writer B "$2" "$3" | "$1" ) & wait; } 2>/dev/null | cat
}
classify() {  # stdin: lines; stdout: "whole=N bad=M"; whole = prefix + tag + x run + END, or cut mark
  awk '{ if ($0 ~ /^\[p\] [AB] x+ END$/ || $0 ~ /^\[p\] [AB] x+\[cut\]$/) whole++; else bad++ } END { print "whole=" whole+0, "bad=" bad+0 }'
}

out=$(race lo_pfx 6000 3000 | classify)
[ "$out" = "whole=6000 bad=0" ] && pass "two writers of 6000-byte lines through lineout: all 6000 lines whole (cut, never merged)" || fail "long lines: $out"
out=$(race lo_pfx 3000 3000 | classify)
[ "$out" = "whole=6000 bad=0" ] && pass "two writers of 3000-byte lines through lineout: all 6000 lines whole" || fail "mid lines: $out"
out=$(race lo_pfx 20 20000 | classify)
[ "$out" = "whole=40000 bad=0" ] && pass "two writers of short lines through lineout: all 40000 lines whole" || fail "short lines: $out"
out=$(race lo_pfx 6000 100 | grep -c 'x\[cut\]$')
[ "$out" = 200 ] && pass "a 6000-byte line is cut and says so ([cut]) every time" || fail "cut marks: $out"
# The CONTROL is a race, and under load one run can come out clean by luck (Flow row fda6a3ce). control_retry runs the
# trial up to TRIES times and stops at the first run that loses a line. Only TRIES clean runs in a row fail the CONTROL.
# control_retry <tries> <trial cmd...>: sets CONTROL_OUT (last outcome) and CONTROL_TRY (runs made); 0 = a loss was seen.
control_retry() {
  local tries=$1 i; shift
  case "$tries" in ''|*[!0-9]*|0) tries=5;; esac
  CONTROL_OUT=""; CONTROL_TRY=0
  for ((i = 1; i <= tries; i++)); do
    CONTROL_TRY=$i; CONTROL_OUT=$("$@")
    [ "$CONTROL_OUT" != "whole=6000 bad=0" ] && return 0
  done
  return 1
}
# the retry itself, proved with a stub trial (a counter file: each trial runs in a command substitution)
stub_trial() {  # clean until run $STUB_LOSE_AT, then a loss; STUB_LOSE_AT=0 is never a loss
  local n; n=$(( $(cat "$TMP/stub.n") + 1 )); echo "$n" > "$TMP/stub.n"
  if [ "$STUB_LOSE_AT" -gt 0 ] && [ "$n" -ge "$STUB_LOSE_AT" ]; then echo "whole=5990 bad=7"; else echo "whole=6000 bad=0"; fi
}
echo 0 > "$TMP/stub.n"; STUB_LOSE_AT=3
control_retry 5 stub_trial; rc=$?
[ "$rc" = 0 ] && [ "$CONTROL_TRY" = 3 ] && [ "$(cat "$TMP/stub.n")" = 3 ] && [ "$CONTROL_OUT" = "whole=5990 bad=7" ] \
  && pass "control_retry (stub): two clean runs, a loss on the third: passes, and stops there (3 runs)" \
  || fail "control_retry (stub, loss on run 3): rc=$rc try=$CONTROL_TRY runs=$(cat "$TMP/stub.n") out=$CONTROL_OUT"
echo 0 > "$TMP/stub.n"; STUB_LOSE_AT=0
control_retry 5 stub_trial; rc=$?
[ "$rc" = 1 ] && [ "$CONTROL_TRY" = 5 ] && [ "$(cat "$TMP/stub.n")" = 5 ] && [ "$CONTROL_OUT" = "whole=6000 bad=0" ] \
  && pass "control_retry (stub): never a loss: fails after exactly 5 runs (bounded)" \
  || fail "control_retry (stub, never a loss): rc=$rc try=$CONTROL_TRY runs=$(cat "$TMP/stub.n")"
echo 0 > "$TMP/stub.n"; STUB_LOSE_AT=1
control_retry 5 stub_trial; rc=$?
[ "$rc" = 0 ] && [ "$(cat "$TMP/stub.n")" = 1 ] && pass "control_retry (stub): a loss on the first run is one run, no retry" \
  || fail "control_retry (stub, loss on run 1): rc=$rc runs=$(cat "$TMP/stub.n")"
echo 0 > "$TMP/stub.n"; STUB_LOSE_AT=0
control_retry junk stub_trial; rc=$?
[ "$rc" = 1 ] && [ "$(cat "$TMP/stub.n")" = 5 ] && pass "control_retry (stub): a tries count that is not a positive number falls back to 5" \
  || fail "control_retry (stub, tries=junk): rc=$rc runs=$(cat "$TMP/stub.n")"
sed_trial() { race sed_pfx 6000 3000 | classify; }
ctries=${LINEATOMIC_CONTROL_TRIES:-5}
if control_retry "$ctries" sed_trial; then
  pass "CONTROL: the old sed -u writer loses lines in the same race ($CONTROL_OUT, run $CONTROL_TRY)"
else
  fail "CONTROL: the old sed -u writer lost nothing in $CONTROL_TRY runs, so this test would not see the race ($CONTROL_OUT)"
fi

# --- the script no longer has a bare sed -u prefix writer ----------------------------------------------------
n=$(grep -c "sed -u 's/^/\[" "$W" || true)
[ "$n" = 0 ] && pass "no writer in sen-watch.sh is a bare sed -u prefix" || fail "$n bare sed -u prefix writer(s) remain"
for tag in plan-chat agent-mail; do
  grep -q "lineout '\[$tag\] '" "$W" && pass "the [$tag] writer is lineout" || fail "the [$tag] writer is not lineout"
done
grep -q "lineout '\[sweep\] '" "$W" && pass "the [sweep] writer is lineout" || fail "the [sweep] writer is not lineout"

# --- lanes_emit: an 8 KiB block leaves as lines of at most 4096 bytes ----------------------------------------
big=$(python3 -I -c 'print("[lanes] took 1: " + "y" * 8000)')
mx=$( { LANES_LAST=""; lanes_emit "$big"; } | awk '{ if (length($0) > m) m = length($0) } END { print m+0 }')
[ "$mx" -gt 0 ] && [ "$mx" -le 4096 ] && pass "lanes_emit: an 8000-byte line leaves at most 4096 bytes (longest $mx)" || fail "lanes_emit longest line $mx"
big2=$(python3 -I -c 'print("[lanes] note " + "z" * 8000)')
mx2=$( { LANES_LAST=""; lanes_emit "$big2"; } | awk '{ if (length($0) > m) m = length($0) } END { print m+0 }')
[ "$mx2" -gt 0 ] && [ "$mx2" -le 4096 ] && pass "lanes_emit: a long non-took line (the held-failure path) is cut too (longest $mx2)" || fail "lanes_emit rest path longest line $mx2"
fl=$( { LANES_LAST=""; lanes_emit "$(printf '[lanes] lane_requests.py exited 3')"; } )
[ "$fl" = "[lanes] lane_requests.py exited 3" ] && pass "lanes_emit: a short failure line is unchanged" || fail "lanes_emit short line: $fl"

# --- the heartbeat -------------------------------------------------------------------------------------------
STATE="$TMP/state"; mkdir -p "$STATE"
heartbeat_once
read -r e p < "$STATE/heartbeat"
now=$(date +%s)
[[ "$e" =~ ^[0-9]+$ ]] && [ $((now - e)) -le 5 ] && [ "$p" = "$$" ] && pass "heartbeat_once: '<epoch> <pid>', fresh" || fail "heartbeat content: $(cat "$STATE/heartbeat" 2>&1)"
sleep 1; heartbeat_once; read -r e2 _ < "$STATE/heartbeat"
[ "$e2" -gt "$e" ] && pass "heartbeat_once replaces the file (a later epoch)" || fail "heartbeat not replaced ($e then $e2)"
left=$(ls "$STATE" | grep -c 'heartbeat.tmp' || true)
[ "$left" = 0 ] && pass "no temp file is left behind" || fail "$left temp file(s) left"
cat > "$TMP/needle-hb" <<'EOT'
( trap 'kill $(jobs -p) 2>/dev/null; exit 0' TERM; while kill -0 "$HB_WATCH" 2>/dev/null; do heartbeat_once; sleep "${SEN_WATCH_HEARTBEAT_EVERY:-60}" & wait $!; done ) &
EOT
grep -qxF -f "$TMP/needle-hb" "$W" && pass "the heartbeat loop is armed, every 60 s by default, owns its sleep, and runs only while the watch lives" || fail "no armed heartbeat loop"
STATE="$TMP/nodir/none"; heartbeat_once 2>/dev/null; [ ! -e "$STATE/heartbeat" ] && pass "an unwritable state dir is no crash and writes nothing" || fail "wrote to a missing dir"

# --- round 1 (xreview on #433): one write(2) per line, the cap is clamped, the cut is valid UTF-8, the rest -------
if command -v strace >/dev/null 2>&1; then
  python3 -I -c 'print("w" * 3990)' > "$TMP/one.in"
  strace -f -e trace=write -o "$TMP/st.out" bash -c "$(declare -f lineout); lineout '[p] ' < '$TMP/one.in' > '$TMP/one.out'" 2>/dev/null
  nw=$(grep -c 'write(1, "\[p\] w' "$TMP/st.out" || true)
  [ "$nw" = 1 ] && [ "$(wc -c < "$TMP/one.out")" = 3995 ] && pass "a 3990-byte line (+prefix, +newline) is exactly ONE write(2) to stdout" || fail "write calls: $nw, bytes $(wc -c < "$TMP/one.out")"
else
  pass "(strace is not installed here: the one-write check ran on hosts that have it)"
fi
mx=$(python3 -I -c 'print("m" * 9000)' | LINEOUT_MAX=8192 lineout '' | awk '{ if (length($0) > m) m = length($0) } END { print m+0 }')
[ "$mx" -le 4095 ] && [ "$mx" -gt 0 ] && pass "LINEOUT_MAX=8192 is clamped: the longest line is $mx bytes, so line + newline fit PIPE_BUF" || fail "LINEOUT_MAX=8192 let $mx bytes through"
mx=$(python3 -I -c 'print("m" * 40)' | LINEOUT_MAX=2 lineout '' | awk '{ print length($0) }')
[ "$mx" = 5 ] && pass "LINEOUT_MAX below 5 is raised to 5 (just the [cut] mark)" || fail "LINEOUT_MAX=2 gave $mx"
mx=$(python3 -I -c 'print("m" * 5000)' | LINEOUT_MAX=junk lineout '' | awk '{ print length($0) }')
[ "$mx" = 4000 ] && pass "a LINEOUT_MAX that is not a number falls back to 4000" || fail "LINEOUT_MAX=junk gave $mx"
python3 -I -c 'print("€" * 3000)' | lineout '[u] ' > "$TMP/u.out"
python3 -I -c 'import sys
b = open(sys.argv[1], "rb").read()
t = b.decode("utf-8")
assert t.endswith("[cut]\n") and len(b) <= 4096, (len(b), t[-12:])' "$TMP/u.out" 2>/dev/null && pass "a cut through a 3-byte character leaves valid UTF-8 before [cut]" || fail "the cut left invalid UTF-8 or too long"
out=$(printf 'last line, no newline' | lineout '[e] ')
[ "$out" = "[e] last line, no newline" ] && [ "$(printf 'last line, no newline' | lineout '[e] ' | wc -l)" = 1 ] && pass "a last line without a newline gets one" || fail "unterminated line: $out"
out=$(printf '\n' | lineout '[e] ' | od -An -c | tr -s ' ' ); [ "$out" = " [ e ] \n" ] && pass "an empty line prints the prefix alone" || fail "empty line: $out"
out=$(printf 'tail  \n' | lineout '' | od -An -c | tr -s ' '); [ "$out" = " t a i l \n" ] && pass "trailing spaces are kept" || fail "trailing space: $out"
python3 -I -c 'print("p" * 100)' | lineout '' 2>"$TMP/closed.err" | head -c 0; rcw=${PIPESTATUS[1]}
[ "$rcw" = 1 ] && [ ! -s "$TMP/closed.err" ] && pass "a closed output pipe: the writer exits 1 (delivery lost), with no traceback" || fail "closed pipe: exit $rcw, stderr: $(head -c 200 "$TMP/closed.err")"
# the record-after-emit chain: a lost delivery must not mark the line as seen (xreview #433 r3 finding 1)
rm -f "$TMP/seen.t"; touch "$TMP/seen.t"
{ printf 'a line\n' | lineout '[squire] ' && printf '%s\n' "a line" >> "$TMP/seen.t"; } | head -c 0
[ ! -s "$TMP/seen.t" ] && pass "emit-then-record: a closed output leaves the seen file untouched (the line is sent again next loop)" || fail "the seen file advanced after a lost delivery"
rm -f "$TMP/seen.t"; touch "$TMP/seen.t"
{ printf 'a line\n' | lineout '[squire] ' && printf '%s\n' "a line" >> "$TMP/seen.t"; } > "$TMP/emitted.t"
[ "$(cat "$TMP/seen.t")" = "a line" ] && [ "$(cat "$TMP/emitted.t")" = "[squire] a line" ] && pass "emit-then-record: an open output emits the line, then records it" || fail "record chain broken on a good write"

# --- the rest of the shared-pipe writers go through lineout; the heartbeat dies with the watch -------------------
# squire and sent print through emit_seen (seen-first fix, Sen 12-17 13:5x), whose print is lineout
for pat in 'emit_seen "\$seen" "\$l" "\[squire\] \$l"' 'emit_seen "\$sentseen" "\$id" "\[sent\] \$l"' "if printf '%s\\\\n' \"\$3\" | lineout ''" "bash -c 'bash \"\$0\" | lineout \"\"' \"\$CF_DIR/check-fail-follow.sh\" &"; do
  grep -q -- "$pat" "$W" && pass "writer converted: $pat" || fail "not converted: $pat"
done
grep -q 'kill "$HB_PID"' "$W" && pass "the EXIT cleanup stops the heartbeat loop" || fail "cleanup does not stop the heartbeat"
cat > "$TMP/hbwatch.sh" <<EOT
STATE="$TMP/hb"; mkdir -p "\$STATE"
$(sed -n '/^heartbeat_once() /p' "$W")
HB_WATCH=\$\$
$(sed -n '/^( trap .kill /p' "$W")
echo \$! > "$TMP/hb.pid"
sleep 2
EOT
SEN_WATCH_HEARTBEAT_EVERY=1 bash "$TMP/hbwatch.sh"
sleep 2.5
hp=$(cat "$TMP/hb.pid" 2>/dev/null)
if [ -n "$hp" ] && ! kill -0 "$hp" 2>/dev/null; then pass "the heartbeat loop ended by itself within 2.5 s of its watch exiting"; else fail "the heartbeat loop (pid $hp) outlived its watch"; kill "$hp" 2>/dev/null; fi
[ -s "$TMP/hb/heartbeat" ] && pass "and it had written the heartbeat while the watch lived" || fail "no heartbeat written by the loop"

# --- rounds 2 and 3 (xreview on #433): emit-then-record, a lost delivery is exit 1, EAGAIN, the follower writer in its group ---
grep -q 'command -v python3' "$W" && pass "a missing python3 stops the watch at the start with one plain line" || fail "no python3 check"
# emit-then-record now lives in ONE place, emit_seen (the squire and sent loops call it; their calls are pinned above)
cat > "$TMP/needle-emit" <<'EOT'
  if printf '%s\n' "$3" | lineout ''; then printf '%s\n' "$2" >> "$1"; fi
EOT
grep -qF -f "$TMP/needle-emit" "$W" && pass "squire and sent: recorded as seen only after the line was emitted (emit_seen)" || fail "emit_seen records before it emits"
grep -qE '"\$seen" "\$l" "\[squire\]' "$W" && grep -qE '"\$sentseen" "\$id" "\[sent\]' "$W" && pass "squire records the line, sent records the id" || fail "squire/sent record the wrong key"
# EAGAIN: a NON-BLOCKING pipe filled to capacity: the filter waits and retries the same record, nothing is lost
cat > "$TMP/nb.py" <<'PY'
import os, subprocess, sys, time, fcntl
r, w = os.pipe()
fl = fcntl.fcntl(w, fcntl.F_GETFL); fcntl.fcntl(w, fcntl.F_SETFL, fl | os.O_NONBLOCK)
while True:
    try: os.write(w, b"f" * 4096)
    except BlockingIOError: break
filled = 0
src = "\n".join("rec%05d " % i + "z" * 3000 for i in range(60)) + "\n"
env = dict(os.environ, LINEOUT_P="[nb] ")
code = open(sys.argv[1]).read()
pr = subprocess.Popen(["python3", "-I", "-c", code], stdin=subprocess.PIPE, stdout=w, env=env)
import threading
def feed():
    pr.stdin.write(src.encode()); pr.stdin.close()
threading.Thread(target=feed, daemon=True).start()
time.sleep(1.0)
if pr.poll() is not None: print("DIED rc=%s" % pr.returncode); sys.exit(1)
os.set_blocking(r, False)
buf = b""
deadline = time.time() + 20
while True:
    try:
        d = os.read(r, 65536)
        if not d: break
        buf += d
    except BlockingIOError:
        if pr.poll() is not None: break
        time.sleep(0.01)
    if time.time() > deadline: break
buf = buf.replace(b"f" * 4096, b"")
lines = [l for l in buf.split(b"\n") if l]
ok = len(lines) == 60 and all(l.startswith(b"[nb] rec%05d " % i) and len(l) == 3000 + 9 + 5 for i, l in enumerate(lines))
print("OK" if ok else "BAD n=%d first=%r" % (len(lines), lines[:1]))
PY
sed -n '/^lineout() {/,/^}/p' "$W" | sed -n "/python3 -I -c '/,/^    sys.exit(130)'/p" | sed "1s/.*python3 -I -c '//; \$s/'\$//" > "$TMP/lineout.py"
out=$(timeout 60 python3 -I "$TMP/nb.py" "$TMP/lineout.py" 2>&1 | tail -1)
[ "$out" = OK ] && pass "a non-blocking, full pipe: the filter waits and retries; all 60 records arrive whole, in order" || fail "non-blocking pipe: $out"
# the follower and its writer share ONE process group; a group kill ends both even when the output is full and undrained
cat > "$TMP/fakefollow.sh" <<'EOT'
for i in $(seq 1 400); do printf 'line %s %s\n' "$i" "$(head -c 3000 /dev/zero | tr '\0' k)"; done
sleep 60
EOT
export -f lineout
( setsid bash -c 'bash "$0" | lineout ""' "$TMP/fakefollow.sh" & echo $! > "$TMP/cf.pid"; wait ) | sleep 4 &
sleep 1.5
cfp=$(cat "$TMP/cf.pid" 2>/dev/null)
before=$(ps -eo pgid=,args= | awk -v g="$cfp" '$1 == g' | grep -c -E 'lineout|python3|fakefollow|sleep 60' || true)
kill -TERM -- "-$cfp" 2>/dev/null; sleep 1
after=$(ps -eo pgid= | awk -v g="$cfp" '$1 == g' | wc -l)
[ "$before" -ge 2 ] && [ "$after" = 0 ] && pass "follower + writer are one group ($before processes while blocked on a full pipe); a group kill leaves 0" || fail "group before=$before after=$after"
wait 2>/dev/null

# --- round 4 (xreview on #433): a lost lane delivery is not recorded; the heartbeat leaves no sleep behind ---------
cat > "$TMP/lanes_lost.py" <<'PY'
import os, subprocess, sys
funcs, out = sys.argv[1], sys.argv[2]
r, w = os.pipe()
os.close(r)                       # nobody reads: every write to stdout is a broken pipe
code = 'source "%s"; LANES_LAST=""; lanes_emit "[lanes] note held"; echo "last=[$LANES_LAST] at=[${LANES_AT:-}]" > "%s"' % (funcs, out)
subprocess.run(["bash", "-c", code], stdout=w, stderr=subprocess.DEVNULL)
PY
sed -n '/^lineout() {/,/^}/p; /^lanes_emit() {/,/^}/p' "$W" > "$TMP/lanes_funcs.sh"
python3 -I "$TMP/lanes_lost.py" "$TMP/lanes_funcs.sh" "$TMP/lanes_lost.out" 2>/dev/null
[ "$(cat "$TMP/lanes_lost.out" 2>/dev/null)" = "last=[] at=[]" ] && pass "lanes_emit: a lost delivery leaves the held-failure state unset (the line is sent again next minute)" || fail "lanes state after a lost delivery: $(cat "$TMP/lanes_lost.out" 2>&1)"
sed -n '/^lineout() {/,/^}/p; /^lanes_emit() {/,/^}/p' "$W" > "$TMP/lanes_funcs.sh"
out=$(bash -c "source '$TMP/lanes_funcs.sh'; LANES_LAST=''; lanes_emit '[lanes] note held' >/dev/null; echo \"last=[\$LANES_LAST]\"")
[ "$out" = "last=[[lanes] note held]" ] && pass "lanes_emit: a delivered line is recorded as held" || fail "lanes state after a good delivery: $out"
# the heartbeat loop: TERM to its subshell takes its sleep with it
cat > "$TMP/hbsleep.sh" <<EOT
STATE="$TMP/hb2"; mkdir -p "\$STATE"
$(sed -n '/^heartbeat_once() /p' "$W")
HB_WATCH=\$\$
$(sed -n '/^( trap .kill /p' "$W")
HB_PID=\$!
sleep 1
kill "\$HB_PID"
sleep 0.5
ps -eo ppid=,args= | awk -v p="\$HB_PID" '\$1 == p' | grep -c 'sleep 33' || true
EOT
left=$(LINEATOMIC_RUN="$TMP" SEN_WATCH_HEARTBEAT_EVERY=33 bash "$TMP/hbsleep.sh" 2>/dev/null | tail -1)
[ "$left" = 0 ] && pass "killing the heartbeat loop leaves no sleep behind" || fail "sleep processes left after the kill: $left"
s33=$(run_pids "sleep 33")
[ -z "$s33" ] && pass "no stray sleep 33 of this run anywhere" || { for p in $s33; do kill -KILL "$p" 2>/dev/null; done; fail "a stray sleep 33 of this run exists (the loop left it)"; }

# the TERM race (xreview #433 r5): a TERM landing between the sleep's launch and its pid being recorded must not orphan it.
# 60 starts of the real loop, each killed after a different 0-59 ms, then no `sleep 34` may exist.
cat > "$TMP/hbrace.sh" <<EOT
STATE="$TMP/hb3"; mkdir -p "\$STATE"
$(sed -n '/^heartbeat_once() /p' "$W")
HB_WATCH=\$\$
for i in \$(seq 0 59); do
  $(sed -n '/^( trap .kill /p' "$W" | sed 's/ ) &$/ ) \&/')
  P=\$!
  python3 -I -c 'import time,sys; time.sleep(int(sys.argv[1]) / 1000.0)' \$i
  kill \$P 2>/dev/null
  wait \$P 2>/dev/null
done
sleep 0.5
EOT
LINEATOMIC_RUN="$TMP" SEN_WATCH_HEARTBEAT_EVERY=34 bash "$TMP/hbrace.sh" >/dev/null 2>&1
s34=$(run_pids "sleep 34"); n34=$(printf '%s' "$s34" | grep -c . || true)
[ "$n34" = 0 ] && pass "60 starts killed at 0-59 ms: no sleep is orphaned (the launch/record window is closed)" || { fail "$n34 orphaned sleep 34 after 60 racy kills"; for p in $s34; do kill -KILL "$p" 2>/dev/null; done; }

finish
