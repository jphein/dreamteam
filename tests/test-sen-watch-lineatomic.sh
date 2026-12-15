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
#   • the same race through the OLD writer (sed -u) loses lines: the control that proves the race is real here;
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
out=$(race sed_pfx 6000 3000 | classify)
case "$out" in "whole=6000 bad=0") fail "CONTROL: the old sed -u writer lost nothing here, so this test would not see the race ($out)";; *) pass "CONTROL: the old sed -u writer loses lines in the same race ($out)";; esac

# --- the script no longer has a bare sed -u prefix writer ----------------------------------------------------
n=$(grep -c "sed -u 's/^/\[" "$W" || true)
[ "$n" = 0 ] && pass "no writer in sen-watch.sh is a bare sed -u prefix" || fail "$n bare sed -u prefix writer(s) remain"
for tag in plan-chat agent-mail sweep; do
  grep -q "lineout '\[$tag\] '" "$W" && pass "the [$tag] writer is lineout" || fail "the [$tag] writer is not lineout"
done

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
grep -q '^( while true; do heartbeat_once; sleep "${SEN_WATCH_HEARTBEAT_EVERY:-60}"; done ) &$' "$W" && pass "the heartbeat loop is armed, every 60 s by default" || fail "no armed heartbeat loop"
STATE="$TMP/nodir/none"; heartbeat_once 2>/dev/null; [ ! -e "$STATE/heartbeat" ] && pass "an unwritable state dir is no crash and writes nothing" || fail "wrote to a missing dir"

finish
