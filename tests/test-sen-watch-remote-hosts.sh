#!/usr/bin/env bash
# dreamteam - tests/test-sen-watch-remote-hosts.sh: the CHECK-fail follower also follows the hosts of a configured list.
# Before, a CHECK that failed on another host was never printed. sen-watch.sh now starts scripts/lib/check-fail-follow.sh
# once more per listed host (CHECK_FAIL_HOST), each with its own state dir ($STATE/hosts/<host>) and an ssh source.
# Hermetic: `ssh` is a stand-in on PATH that prints a file per host; no network, no journal, state in a temp dir.
# Run standalone:  bash tests/test-sen-watch-remote-hosts.sh
set -uo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
F="$ROOT/scripts/lib/check-fail-follow.sh"; W="$ROOT/scripts/sen-watch.sh"
TMP="$(mktemp -d)" || exit 1
own_pids() { python3 -I - "$TMP" <<'PY'
import os, sys
pre = ("SEN_WATCH_STATE=" + sys.argv[1] + "/").encode()
for d in os.listdir("/proc"):
    if not d.isdigit() or int(d) == os.getppid(): continue
    try:
        env = open("/proc/%s/environ" % d, "rb").read().split(b"\0")
        dead = open("/proc/%s/stat" % d).read().rsplit(")", 1)[1].split()[0] == "Z"
    except OSError: continue
    if not dead and any(e.startswith(pre) for e in env): print(d)
PY
}
trap 'for p in $(own_pids); do kill -KILL "$p" 2>/dev/null; done; rm -rf "${TMP:?}"' EXIT
PASS=0; FAIL=0
pass() { echo "PASS: $1"; PASS=$((PASS + 1)); }
fail() { echo "FAIL: $1"; FAIL=$((FAIL + 1)); }
eq() { [ "$2" = "$3" ] && pass "$1" || fail "$1 (got: $(printf '%s' "$2" | head -c 300 | tr '\n' '|'))"; }
until_() { local i; for i in $(seq 1 "${TRIES:-100}"); do eval "$1" && return 0; sleep 0.1; done; return 1; }   # 10 s at most (TRIES)
lines() { grep -c -- "$1" "$2" 2>/dev/null || true; }

# the stand-in: logs its arguments, one call per line; <host>.down = unreachable (255); else <host>.txt, then it stays
# open, as `journalctl -f` does, until <host>.down appears (a dropped connection)
mkdir -p "$TMP/bin" "$TMP/net"
cat > "$TMP/bin/ssh" <<'EOF'
#!/usr/bin/env bash
printf '%s\n' "$*" >> "$NET/calls"
for a in "$@"; do [ -e "$NET/$a.txt" ] && h=$a; done
[ -n "${h:-}" ] && [ ! -e "$NET/$h.down" ] || exit 255
[ ! -e "$NET/$h.hang" ] || { cat "$NET/$h.hang"; exec sleep 300; }   # connected, and then nothing
cat "$NET/$h.txt"
while [ ! -e "$NET/$h.down" ]; do sleep 0.1; done
exit 255
EOF
printf '#!/bin/sh\nexec sleep 300\n' > "$TMP/bin/journalctl"   # this host's own journal is never read here
chmod +x "$TMP/bin/ssh" "$TMP/bin/journalctl"
export PATH="$TMP/bin:$PATH" NET="$TMP/net" CHECK_FAIL_TEST_MODE=1 CHECK_FAIL_BACKOFF=0.1
L() { printf '2026-12-14T08:%02d:00.000000-08:00 %s bash[42]: CHECK %s %s · %s · daily\n' "$1" "$2" "$3" "$4" "$5"; }
net() { rm -f "$NET"/*; : > "$NET/calls"; }
follow() {   # follow <state dir> <host> <out>: the follower in the background; FP = its pid
  SEN_WATCH_STATE="$TMP/$1" CHECK_FAIL_HOST="$2" setsid bash "$F" > "$TMP/$3" 2> "$TMP/$3.err" & FP=$!; }
stop() { kill -TERM "$FP" 2>/dev/null; wait "$FP" 2>/dev/null; }

# --- one host
net; L 1 alpha disk-space fail full > "$NET/alpha.txt"
follow s1 alpha o1; until_ '[ -s "$TMP/s1/hosts/alpha/check-fail-state.json" ]'
eq "a fail on a listed host is printed, the host at the end" "$(cat "$TMP/o1")" "[check-fail] CHECK disk-space fail · full · daily (on alpha)"
[ -s "$TMP/s1/hosts/alpha/check-fail-state.json" ] && [ ! -e "$TMP/s1/check-fail-state.json" ] && pass "the host has a state file of its own" || fail "the host has a state file of its own"
c=$(head -1 "$NET/calls")
case "$c" in *"-o BatchMode=yes"*"-o ConnectTimeout="*"-o ServerAliveInterval="*"-- alpha journalctl --user -f -n 200 -o short-iso-precise") pass "ssh never prompts, gives up on a dead line and follows the user journal";; *) fail "ssh never prompts, gives up on a dead line and follows the user journal (got: $c)";; esac
stop
follow s1 alpha o1b; until_ '[ "$(lines . "$NET/calls")" -ge 2 ]'; sleep 0.5; stop
eq "a restart does not print the same fail again" "$(cat "$TMP/o1b")" ""
net; L 1 alpha disk-space fail "$(head -c 400 /dev/zero | tr '\0' x)" > "$NET/alpha.txt"
follow s2 alpha o2; until_ '[ -s "$TMP/o2" ]'; stop
case "$(cat "$TMP/o2")" in *"xxx (on alpha)") pass "a long detail does not cut the host off";; *) fail "a long detail does not cut the host off";; esac
for bad in '-oProxyCommand=x' 'a b' 'a;b' '../x' '.'; do
  net; CHECK_FAIL_ONCE=1 SEN_WATCH_STATE="$TMP/s3" CHECK_FAIL_HOST="$bad" timeout 5 bash "$F" > "$TMP/o3" 2>&1; rc=$?
  [ "$rc" = 22 ] && [ ! -s "$NET/calls" ] && [ ! -e "$TMP/s3/hosts" ] && pass "refused as a host: $bad" || fail "refused as a host: $bad (rc $rc)"
done

# --- a host that cannot be read
export CHECK_FAIL_UNREAD_AFTER=0
net; : > "$NET/alpha.txt"; : > "$NET/alpha.down"
follow s4 alpha o4; until_ '[ "$(lines . "$NET/calls")" -ge 5 ]'; stop
eq "an unreadable host is said once, not at every try" "$(lines 'cannot read alpha' "$TMP/o4")" "1"
eq "and nothing else is printed" "$(lines . "$TMP/o4")" "1"
: > "$NET/calls"; follow s4 alpha o4b; until_ '[ "$(lines . "$NET/calls")" -ge 4 ]'; stop
eq "nor again after a restart in the same outage" "$(cat "$TMP/o4b")" ""
L 1 alpha disk-space ok fine > "$NET/alpha.txt"; rm "$NET/alpha.down"
follow s4 alpha o4c; until_ '[ -s "$TMP/s4/hosts/alpha/check-fail-state.json" ]'; sleep 0.3
eq "a host that is back is no line" "$(cat "$TMP/o4c")" ""
: > "$NET/alpha.down"; until_ '[ -s "$TMP/o4c" ]'; stop
eq "the next outage is said" "$(lines 'cannot read alpha' "$TMP/o4c")" "1"
export CHECK_FAIL_UNREAD_AFTER=600
net; : > "$NET/alpha.txt"; : > "$NET/alpha.down"
follow s5 alpha o5; until_ '[ "$(lines . "$NET/calls")" -ge 5 ]'; stop
eq "a short outage is not said" "$(cat "$TMP/o5")" ""
[ ! -d "$TMP/s5/hosts/alpha" ] || echo $(($(date +%s) - 700)) > "$TMP/s5/hosts/alpha/unread-since"
follow s5 alpha o5b; until_ '[ -s "$TMP/o5b" ]'; stop
eq "its length counts over a restart" "$(lines 'cannot read alpha' "$TMP/o5b")" "1"
export CHECK_FAIL_UNREAD_AFTER=0 CHECK_FAIL_FIRST_LINE=1
net; : > "$NET/alpha.txt"; : > "$NET/alpha.hang"
follow s11 alpha o11; until_ '[ "$(lines . "$NET/calls")" -ge 3 ]'; stop
eq "a host whose ssh hangs is given up, tried again, and said once" "$(lines 'cannot read alpha' "$TMP/o11") $(lines . "$TMP/o11")" "1 1"
eq "without a word on stderr (it would end the watch)" "$(cat "$TMP/o11.err")" ""
# by an exit, not by the signal: without a fifo the follower waits for it bare, and bash says "Alarm clock" on stderr
sleep 20 | CHECK_FAIL_READ_MARKS="$TMP/m1:$TMP/m2" python3 -I "$ROOT/scripts/lib/check-fail-dedupe.py" "$TMP/s11.json" & sp=$!
wait "$sp"; eq "the deduper ends by an exit of its own" "$?" "3"; pkill -P $$ -x sleep
net; : > "$NET/alpha.txt"; echo 'Welcome to alpha' > "$NET/alpha.hang"
follow s12 alpha o12; until_ '[ "$(lines . "$NET/calls")" -ge 3 ]'; stop
eq "a line that is not the journal's does not count as read" "$(lines 'cannot read alpha' "$TMP/o12") $(lines . "$TMP/o12")" "1 1"
net; { echo 'Welcome to alpha'; L 1 alpha disk-space fail full; } > "$NET/alpha.txt"
follow s13 alpha o13; until_ '[ -s "$TMP/o13" ]'; sleep 2
eq "a host that was read and is then quiet is kept" "$(lines . "$NET/calls") $(cat "$TMP/o13")" "1 [check-fail] CHECK disk-space fail · full · daily (on alpha)"
stop; unset CHECK_FAIL_FIRST_LINE; export CHECK_FAIL_UNREAD_AFTER=600

# --- sen-watch.sh's block with a list
sed -n -e '/^lineout() {/,/^}/p' -e '/^# CF-BEGIN/,/^# CF-END/p' "$W" > "$TMP/parent.sh"
# what the cleanup leaves the moment it returns, before this shell's death makes the kernel end the rest
cat >> "$TMP/parent.sh" <<'EOF'
trap 'cf_cleanup; for d in "$SEN_WATCH_STATE" "$SEN_WATCH_STATE"/hosts/*/; do [ -d "$d" ] || continue; flock -n "$d/check-fail.lock" true && echo free || echo held; done > "$SEN_WATCH_STATE/atexit"' EXIT
wait
EOF
self=$(hostname -s 2>/dev/null || hostname)
parent() {   # parent <state dir> <out> [VAR=value ...]: the block in the background; FP = its pid
  local s=$1 o=$2; shift 2
  env CF_DIR="$ROOT/scripts/lib" SEN_WATCH_STATE="$TMP/$s" SEN_WATCH_CHECK_SRC="cat $NET/local.lines; exec sleep 300" "$@" bash "$TMP/parent.sh" > "$TMP/$o" 2> "$TMP/$o.err" & FP=$!; }
net; L 1 here disk-space fail full > "$NET/local.lines"
L 1 alpha disk-space fail full > "$NET/alpha.txt"; L 1 beta disk-space fail full > "$NET/beta.txt"; : > "$NET/gamma.txt"; : > "$NET/gamma.down"; : > "$NET/$self.txt"
printf '# hosts\n#delta\nalpha\n\n  beta   # the second\ngamma#glued\nalpha\n%s\n-oProxyCommand=x\n' "$self" > "$TMP/hosts"
parent s6 o6 SEN_WATCH_CHECK_HOSTS_FILE="$TMP/hosts"
until_ '[ "$(lines "CHECK disk-space" "$TMP/o6")" -ge 3 ] && grep -q gamma "$NET/calls"'
eq "the same fail on this host and on two others is three lines" "$(sort "$TMP/o6")" "$(printf '[check-fail] CHECK disk-space fail · full · daily%s\n' '' ' (on alpha)' ' (on beta)' | sort)"
eq "each listed host is read by one follower; this host, a repeat and a bad name by none" "$(grep -o -- '-- [^ ]* journalctl' "$NET/calls" | sort -u | tr '\n' ' ')" "-- alpha journalctl -- beta journalctl -- gamma journalctl "
grep -q 'holds the lock' "$TMP/o6.err" && fail "a repeat starts no second follower" || pass "a repeat starts no second follower"
eq "alpha is asked once" "$(lines '-- alpha ' "$NET/calls")" "1"
grep -q 'not a host name: -oProxyCommand=x' "$TMP/o6.err" && pass "a bad name in the list is said" || fail "a bad name in the list is said"
[ "$(own_pids | wc -l)" -gt 3 ] && pass "control: this run's processes are seen" || fail "control: this run's processes are seen"
kill -TERM "$FP"; wait "$FP"; rc=$?
until_ '[ -z "$(own_pids)" ]'
eq "TERM ends every follower" "$rc $(own_pids | wc -l)" "143 0"
eq "and the cleanup returns with this host's lock and all three others free (the next watch starts at once)" "$(sort "$TMP/s6/atexit" | uniq -c | tr -s ' ')" " 4 free"

net; L 1 here disk-space fail full > "$NET/local.lines"; L 1 alpha disk-space fail full > "$NET/alpha.txt"; echo alpha > "$TMP/hosts1"
parent s10 o10 SEN_WATCH_CHECK_HOSTS_FILE="$TMP/hosts1"; until_ '[ "$(lines . "$TMP/o10")" -ge 2 ]'; n=$(own_pids | wc -l)
kill -KILL "$FP"; wait "$FP" 2>/dev/null; until_ '[ -z "$(own_pids)" ]'
[ "$n" -gt 3 ] && [ -z "$(own_pids)" ] && pass "KILL of the watch ends every follower too" || fail "KILL of the watch ends every follower too ($n before, $(own_pids | wc -l) after)"

net; L 1 here disk-space fail full > "$NET/local.lines"; : > "$NET/alpha.txt"
parent s7 o7 SEN_WATCH_CHECK_HOSTS_FILE="$TMP/none"; until_ '[ -s "$TMP/o7" ]'; sleep 0.5; kill -TERM "$FP"; wait "$FP" 2>/dev/null
eq "without a list only this host is followed, as before" "$(lines . "$NET/calls") $(cat "$TMP/o7") $(cat "$TMP/o7.err")" "0 [check-fail] CHECK disk-space fail · full · daily "
mkdir -p "$TMP/home/.config/dreamteam"; echo alpha > "$TMP/home/.config/dreamteam/check-fail-hosts"
parent s8 o8 HOME="$TMP/home"; until_ 'grep -q "alpha journalctl" "$NET/calls"' && pass "the list's place is ~/.config/dreamteam/check-fail-hosts" || fail "the list's place is ~/.config/dreamteam/check-fail-hosts"
kill -TERM "$FP"; wait "$FP" 2>/dev/null
net; L 1 here disk-space fail full > "$NET/local.lines"; : > "$NET/alpha.txt"
parent s9 o9 SEN_WATCH_CHECK_HOSTS_FILE="$TMP/none" CHECK_FAIL_HOST=alpha; until_ '[ -s "$TMP/o9" ]'; kill -TERM "$FP"; wait "$FP" 2>/dev/null
eq "CHECK_FAIL_HOST in the caller's environment does not redirect this host's follower" "$(lines . "$NET/calls") $(cat "$TMP/o9")" "0 [check-fail] CHECK disk-space fail · full · daily"

echo "$PASS passed, $FAIL failed"
[ "$FAIL" = 0 ]
