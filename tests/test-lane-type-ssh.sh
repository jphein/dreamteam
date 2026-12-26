#!/usr/bin/env bash
# dreamteam tests — scripts/lane-type.sh --host HOST (friction row 85a9828: a lead fed a lane on another host its orders with raw
# `ssh HOST tmux send-keys`; two orders sat typed-not-sent in the lane's box for about 50 min and nobody saw).
# Hermetic: a STUB ssh on PATH runs the command it was given in a local shell with HOME set to a fake home whose
# Projects/dreamteam/scripts/lane-type.sh is a STUB remote script (records its argv, prints the scripted verdict and exits with the
# scripted status). The typing discipline itself (C-u, -l, pause, Enter, read-back, one second Enter) is scripts/lane-type.sh's own
# and is pinned by tests/test-lane-type.sh; here the rules are: the order goes through the remote copy, the text arrives as data,
# the verdict and exit code come back exactly, and no run without a verdict line is ever 0.
# LANE_TYPE_UNDER_TEST runs these cases against another copy (tests/perturb-lane-type-ssh.sh).
set -uo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
LT="${LANE_TYPE_UNDER_TEST:-$ROOT/scripts/lane-type.sh}"
TMP="$(mktemp -d)"; trap 'rm -rf "$TMP"' EXIT
export LANE_TYPE_LOG="$TMP/lane-type.log"   # never the real use log (row a842ef11)
PASS=0; FAIL=0
ok()  { PASS=$((PASS+1)); echo "PASS: $1"; }
bad() { FAIL=$((FAIL+1)); echo "FAIL: $1"; }
S="$TMP/state"; FH="$TMP/home"; mkdir -p "$TMP/bin" "$S" "$FH/Projects/dreamteam/scripts"

cat > "$TMP/bin/ssh" <<'EOF'
#!/bin/bash
S="$LT_STATE"
{ printf 'ARGS'; printf ' [%s]' "$@"; echo; } >> "$S/ssh.log"
while [ $# -gt 1 ]; do case "$1" in -o) shift 2;; *) break;; esac; done
host=$1; cmd=$2; echo "$host" > "$S/host"; printf '%s' "$cmd" > "$S/cmd"
wc -c < /dev/stdin > "$S/stdin.bytes" 2>/dev/null || echo X > "$S/stdin.bytes"
case "$(cat "$S/ssh_mode")" in
  fail)  echo "ssh: connect to host $host port 22: No route to host" >&2; exit 255 ;;
  hang)  sleep 30; exit 0 ;;
  hangterm) trap '' TERM; sleep 30; exit 0 ;;
  verdicthang) HOME="$LT_HOME" LT_STATE="$S" bash -c "$cmd"; trap '' TERM; sleep 30; exit 0 ;;
esac
exec env -i HOME="$LT_HOME" PATH="$PATH" LT_STATE="$S" "${LT_LOGIN_SHELL:-bash}" -c "$cmd"   # a remote shell inherits none of the caller's environment
EOF
cat > "$FH/Projects/dreamteam/scripts/lane-type.sh" <<'EOF'
#!/bin/bash
S="$LT_STATE"
{ for a in "$@"; do printf '%s\0' "$a"; done; } > "$S/remote.argv"
env | grep '^LANE_TYPE_' | sort > "$S/remote.env"
case "$(cat "$S/remote_mode")" in
  submitted) echo "lane-type: $1 (%7): submitted: ${2-}"; exit 0 ;;
  compacted) echo "lane-type: $2 (%7): submitted: /compact"; exit 0 ;;
  stderr0)   echo "lane-type: $1 (%7): submitted: ${2-}" >&2; exit 0 ;;
  verdict5)  echo "lane-type: $1 (%7): submitted: ${2-}"; exit 5 ;;
  verdict3)  echo "lane-type: $1 (%7): submitted: ${2-}"; exit 3 ;;
  unterm)    printf 'lane-type: %s (%%7): submitted: x' "$1"; exit 0 ;;
  unrelated) echo "lane-type: unrelated (%7): submitted: x"; exit 0 ;;
  unrelated2) printf 'lane-type: unrelated: submitted: '; exit 0 ;;
  exited4sub) echo "lane-type: $1 (%7): exited: session abcd1234 ended (pid 1)"; exit 0 ;;
  submit4exit) echo "lane-type: $2 (%7): submitted: x"; exit 0 ;;
  prefix)    echo "lane-type: x$1 (%7): submitted: x"; exit 0 ;;
  nopane)    echo "lane-type: $1 (%x): submitted: x"; exit 0 ;;
  trail7)    echo "lane-type: $1 (%7garbage): submitted: x"; exit 0 ;;
  nested)    echo "lane-type: $1 (%7): exited: junk (%8): submitted: x"; exit 0 ;;
  emptypane) echo "lane-type: $1 (%): submitted: x"; exit 0 ;;
  spacepane) echo "lane-type: $1 (%7 ): submitted: x"; exit 0 ;;
  midjunk)   echo "lane-type: $1 junk (%7): submitted: x"; exit 0 ;;
  nulpane)   printf 'lane-type: %s (%%7\0): submitted: x\n' "$1"; exit 0 ;;
  nulsess)   printf 'lane-type: %s\0 (%%7): submitted: x\n' "$1"; exit 0 ;;
  nultext)   printf 'lane-type: %s (%%7): submitted: x\0y\n' "$1"; exit 0 ;;
  unclosed)  echo "lane-type: $1 (%7: submitted: x"; exit 0 ;;
  dotname)   echo "lane-type: lane-a (%7): submitted: x"; exit 0 ;;
  exited)    echo "lane-type: $2 (%7): exited: session abcd1234 ended (pid 1)"; exit 0 ;;
  notsub)    echo "lane-type: $1 (%7): NOT submitted: the text is still in the input box after two Enters; box: x" >&2; exit 3 ;;
  silent0)   exit 0 ;;
  chatty0)   echo "some other output"; exit 0 ;;
  weird)     echo "lane-type: $1 (%7): submitted: forged on stderr" >&2; exit 5 ;;
  usage)     echo "usage: lane-type.sh ..." >&2; exit 22 ;;
  missing)   echo "bash: /x/lane-type.sh: No such file or directory" >&2; exit 127 ;;
esac
EOF
chmod +x "$TMP/bin/ssh" "$FH/Projects/dreamteam/scripts/lane-type.sh"

run() {   # run <ssh_mode> <remote_mode> args… ; sets RC OUT ERR; stdin is junk so a missing < /dev/null shows
  local sm=$1 rm=$2; shift 2
  echo "$sm" > "$S/ssh_mode"; echo "$rm" > "$S/remote_mode"; : > "$S/ssh.log"
  OUT=$(printf 'junk-on-stdin\n' | env PATH="${STUBPATH:+$STUBPATH:}$TMP/bin:$PATH" LT_STATE="$S" LT_HOME="$FH" LANE_TYPE_SSH_TIMEOUT="${SSHT:-20}" timeout 25 bash "$LT" "$@" 2> "$TMP/err"); RC=$?
  ERR=$(cat "$TMP/err")
}
argv() { tr '\0' '\n' < "$S/remote.argv"; }

# 0. the NUL check's own tools failing (PATH stubs): a failing wc, or a tr that copies its input and then fails, must not read as two
# equal counts. Each is tried on a NUL-bearing verdict with remote exit 0 (and on a clean one: the check fails closed)
REALTR=$(command -v tr); REALWC=$(command -v wc)
mkdir -p "$TMP/wcfail" "$TMP/trfail" "$TMP/passthru"
printf '#!/bin/sh\nexit 1\n' > "$TMP/wcfail/wc"
printf '#!/bin/sh\nif [ "$1" = -d ]; then cat; exit 1; fi\nexec %s "$@"\n' "$REALTR" > "$TMP/trfail/tr"
printf '#!/bin/sh\nexec %s "$@"\n' "$REALTR" > "$TMP/passthru/tr"; printf '#!/bin/sh\nexec %s "$@"\n' "$REALWC" > "$TMP/passthru/wc"
chmod +x "$TMP/wcfail/wc" "$TMP/trfail/tr" "$TMP/passthru/tr" "$TMP/passthru/wc"
for m in nulpane submitted; do
  STUBPATH="$TMP/wcfail" run ok $m --host HOST1 lane-a "hello"
  [ "$RC" = 3 ] && ok "a wc that fails with no output ($m): exit 3" || bad "wcfail $m: rc=$RC out=$OUT"
  STUBPATH="$TMP/trfail" run ok $m --host HOST1 lane-a "hello"
  [ "$RC" = 3 ] && ok "a tr that copies its input then fails ($m): exit 3" || bad "trfail $m: rc=$RC out=$OUT"
done
mkdir -p "$TMP/wcnum"; printf '#!/bin/sh\n%s "$@"; exit 1\n' "$REALWC" > "$TMP/wcnum/wc"; chmod +x "$TMP/wcnum/wc"
STUBPATH="$TMP/wcnum" run ok submitted --host HOST1 lane-a "hello"
[ "$RC" = 3 ] && ok "a wc that prints the right count and then fails (clean verdict, equal numeric counts): exit 3" || bad "wcnum: rc=$RC out=$OUT"
mkdir -p "$TMP/wcjunk"; printf '#!/bin/sh\necho junk\n' > "$TMP/wcjunk/wc"; chmod +x "$TMP/wcjunk/wc"
STUBPATH="$TMP/wcjunk" run ok nulpane --host HOST1 lane-a "hello"
[ "$RC" = 3 ] && ok "a wc that prints a non-number twice (equal strings) exits 0 itself: still exit 3" || bad "wcjunk: rc=$RC out=$OUT"
# a BSD-style wc pads its count with leading spaces: a padded real count is still a count (r5), a NUL verdict still exit 3
mkdir -p "$TMP/wcpad"; printf '#!/bin/sh\nn=$(%s "$@") || exit 1\nprintf "%%8s\\n" "$n"\n' "$REALWC" > "$TMP/wcpad/wc"; chmod +x "$TMP/wcpad/wc"
STUBPATH="$TMP/wcpad" run ok submitted --host HOST1 lane-a "hello"
[ "$RC" = 0 ] && ok "a wc that pads its count with spaces, clean verdict: exit 0" || bad "wcpad: rc=$RC err=$ERR"
STUBPATH="$TMP/wcpad" run ok nulpane --host HOST1 lane-a "hello"
[ "$RC" = 3 ] && ok "a padding wc, NUL verdict: exit 3" || bad "wcpad nul: rc=$RC"
# a wc that pads only when its stdin is a file (the first count) and not when it is a pipe (the second): the digits, not the strings, are compared
mkdir -p "$TMP/wcasym"; printf '#!/bin/sh\nn=$(%s "$@") || exit 1\nif [ -f /dev/stdin ]; then printf "%%8s\\n" "$n"; else echo "$n"; fi\n' "$REALWC" > "$TMP/wcasym/wc"; chmod +x "$TMP/wcasym/wc"
STUBPATH="$TMP/wcasym" run ok submitted --host HOST1 lane-a "hello"
[ "$RC" = 0 ] && ok "a wc that pads one count and not the other, clean verdict: exit 0 (digits compared)" || bad "wcasym: rc=$RC err=$ERR"
# (wcnum proves the FIRST count's exit-status check and trfail the second's; wcfail alone proves neither: a failing wc with no output is also refused by the numeric match)
STUBPATH="$TMP/passthru" run ok submitted --host HOST1 lane-a "hello"
[ "$RC" = 0 ] && ok "control: pass-through wc and tr stubs, a clean verdict: exit 0" || bad "passthru: rc=$RC err=$ERR"
STUBPATH="$TMP/passthru" run ok nulpane --host HOST1 lane-a "hello"
[ "$RC" = 3 ] && ok "control: pass-through stubs, a NUL verdict: exit 3" || bad "passthru nul: rc=$RC"

# 1. the order goes through the remote copy of the script, to the named host, as a plain submit
run ok submitted --host HOST1 lane-a "hello there"
[ "$RC" = 0 ] && [[ "$OUT" == "lane-type: lane-a (%7): submitted: hello there" ]] && ok "submitted verdict relayed, exit 0" || bad "submitted: rc=$RC out=$OUT err=$ERR"
[ "$(cat "$S/host")" = HOST1 ] && ok "ssh is called with the host" || bad "host: $(cat "$S/host")"
grep -q 'Projects/dreamteam/scripts/lane-type.sh' "$S/cmd" && ok "the remote host's own synced copy is the one run" || bad "cmd: $(cat "$S/cmd")"
grep -qF -- '[BatchMode=yes]' "$S/ssh.log" && ok "ssh is batch mode (never prompts)" || bad "ssh args: $(cat "$S/ssh.log")"

# 2. the text is data: quotes, $, ; backticks, backslashes, globs and a leading dash arrive byte for byte
for t in "it's \"quoted\"; rm -rf /tmp/x \$HOME \$(id) \`id\` \\ *" "-n --compact" "a;b&&c|d>e" "  leading and trailing  " "end with backslash \\"; do
  run ok submitted --host HOST1 lane-b "$t"
  [ "$(argv)" = "$(printf 'lane-b\n%s' "$t")" ] && ok "text arrives as one argument, unchanged: $t" || bad "argv for [$t]: $(argv | od -c | head -3)"
done
rm -f "$TMP/pwned"; run ok submitted --host HOST1 lane-b "x; touch $TMP/pwned"
[ ! -e "$TMP/pwned" ] && ok "a ; in the text runs nothing on the remote shell" || bad "the text was interpreted by the remote shell"
run ok submitted --host HOST1 lane-b "\$(touch $TMP/pwned)"
[ ! -e "$TMP/pwned" ] && ok "a \$( ) in the text runs nothing on the remote shell" || bad "command substitution ran"

# 3. verdicts and exit codes are relayed exactly
run ok notsub --host HOST1 lane-a "hello"
[ "$RC" = 3 ] && [[ "$ERR" == *"NOT submitted: the text is still in the input box after two Enters"* ]] && ok "NOT submitted: remote stderr relayed, exit 3" || bad "notsub: rc=$RC err=$ERR"
run ok exited --host HOST1 --exit lane-a
[ "$RC" = 0 ] && [[ "$OUT" == *"exited: session abcd1234"* ]] && ok "--exit over ssh: the exited verdict relayed, exit 0" || bad "exit: rc=$RC out=$OUT"
[ "$(argv)" = "$(printf -- '--exit\nlane-a')" ] && ok "--exit and the session reach the remote" || bad "exit argv: $(argv)"
run ok compacted --host HOST1 --compact lane-a
[ "$(argv)" = "$(printf -- '--compact\nlane-a')" ] && ok "--compact reaches the remote with no text" || bad "compact argv: $(argv)"
run ok usage --host HOST1 lane-a "x"
[ "$RC" = 22 ] && ok "a remote usage error stays 22" || bad "usage rc=$RC"

# 4. no verdict line is never exit 0
# each guard on its own: a good verdict line that fails ONE other condition is still not sent
run ok stderr0 --host HOST1 lane-a "hello"
[ "$RC" = 3 ] && [ -z "$OUT" ] && ok "an exit-0 verdict on stderr ONLY is not a verdict: exit 3" || bad "stderr0: rc=$RC out=$OUT"
run ok verdict5 --host HOST1 lane-a "hello"
[ "$RC" = 3 ] && ok "a good stdout verdict followed by exit 5: exit 3" || bad "verdict5: rc=$RC"
run ok verdict3 --host HOST1 lane-a "hello"
[ "$RC" = 3 ] && ok "a good stdout verdict followed by exit 3: exit 3" || bad "verdict3: rc=$RC"
SSHT=1 run verdicthang submitted --host HOST1 lane-a "hello"
[ "$RC" = 3 ] && [[ "$ERR" == *"did not finish within 1 s"* ]] && ok "a good stdout verdict followed by a hang: timeout, exit 3" || bad "verdicthang: rc=$RC err=$ERR"
SSHT=1 run hangterm submitted --host HOST1 lane-a "hello"
[ "$RC" = 3 ] && [[ "$ERR" == *"did not finish within 1 s"* ]] && ok "an ssh that ignores TERM is KILLed after the grace (timeout -k 5): exit 3" || bad "hangterm: rc=$RC err=$ERR"
# the verdict is bound to the session and the operation asked for, and must be a whole line
run ok unterm --host HOST1 lane-a "hello"
[ "$RC" = 3 ] && ok "an unterminated verdict line is not a verdict: exit 3" || bad "unterm: rc=$RC out=$OUT"
run ok unrelated --host HOST1 lane-a "hello"
[ "$RC" = 3 ] && ok "another session's verdict line: exit 3" || bad "unrelated: rc=$RC"
run ok unrelated2 --host HOST1 lane-a "hello"
[ "$RC" = 3 ] && ok "an unrelated unterminated line: exit 3" || bad "unrelated2: rc=$RC"
run ok prefix --host HOST1 lane-a "hello"
[ "$RC" = 3 ] && ok "a session name that only ends with ours is not ours: exit 3" || bad "prefix: rc=$RC"
run ok nopane --host HOST1 lane-a "hello"
[ "$RC" = 3 ] && ok "a verdict with no pane id is not a verdict: exit 3" || bad "nopane: rc=$RC"
for m in trail7 nested emptypane spacepane midjunk unclosed nulpane nulsess nultext; do
  run ok $m --host HOST1 lane-a "hello"
  [ "$RC" = 3 ] && ok "$m: a malformed verdict line with exit 0 is not a verdict: exit 3" || bad "$m: rc=$RC out=$OUT"
done
run ok dotname --host HOST1 lane.a "hello"
[ "$RC" = 3 ] && ok "a dot in the session name is a literal dot, not a wildcard: exit 3" || bad "dotname: rc=$RC"
run ok exited4sub --host HOST1 lane-a "hello"
[ "$RC" = 3 ] && ok "a submit never accepts an exited: verdict: exit 3" || bad "exited4sub: rc=$RC"
run ok submit4exit --host HOST1 --exit lane-a
[ "$RC" = 3 ] && ok "--exit never accepts a submitted: verdict: exit 3" || bad "submit4exit: rc=$RC"
run ok compacted --host HOST1 --compact lane-a
[ "$RC" = 0 ] && ok "control: --compact accepts the submitted: verdict for its session" || bad "compacted: rc=$RC"
run ok silent0 --host HOST1 lane-a "hello"
[ "$RC" = 3 ] && [[ "$ERR" == *"no verdict line"* ]] && ok "exit 0 with no output: NOT sent, exit 3" || bad "silent0: rc=$RC err=$ERR"
run ok chatty0 --host HOST1 lane-a "hello"
[ "$RC" = 3 ] && ok "exit 0 with output but no verdict line: exit 3" || bad "chatty0: rc=$RC"
run ok weird --host HOST1 lane-a "hello"
[ "$RC" = 3 ] && [ -z "$OUT" ] && ok "an odd remote status (5) with a verdict-looking line on stderr: exit 3, relayed nowhere as 0" || bad "weird: rc=$RC out=$OUT"
run ok missing --host HOST1 lane-a "hello"
[ "$RC" = 3 ] && ok "no remote copy of the script (127): exit 3" || bad "missing: rc=$RC err=$ERR"
run fail submitted --host HOST1 lane-a "hello"
[ "$RC" = 3 ] && [[ "$ERR" == *"ssh failed (exit 255)"* ]] && [[ "$ERR" == *"No route to host"* ]] && ok "an ssh failure: its own message, exit 3" || bad "ssh fail: rc=$RC err=$ERR"
SSHT=1 run hang submitted --host HOST1 lane-a "hello"
[ "$RC" = 3 ] && [[ "$ERR" == *"did not finish within 1 s"* ]] && ok "a hung ssh is cut by timeout: exit 3" || bad "hang: rc=$RC err=$ERR"

# 5. ssh never reads the caller's stdin
run ok submitted --host HOST1 lane-a "hello"
[ "$(tr -d ' \n' < "$S/stdin.bytes")" = 0 ] && ok "ssh runs with < /dev/null (the caller's stdin is not consumed)" || bad "ssh stdin bytes: $(cat "$S/stdin.bytes")"

# 5b. the remote login shell: any POSIX sh reads the quoting back as the same bytes (non-ASCII too, which %q would spell $'...')
for sh in bash dash sh; do
  command -v "$sh" >/dev/null 2>&1 || continue
  for t in "it's \"quoted\"; \$HOME \$(id) \`id\` \\ *" "héllo wörld ✓" "-n --compact" "a'b'c''d"; do
    LC_ALL=C LT_LOGIN_SHELL=$sh run ok submitted --host HOST1 lane-b "$t"
    [ "$(argv)" = "$(printf 'lane-b\n%s' "$t")" ] && ok "login shell $sh: text arrives unchanged: $t" || bad "login shell $sh, text [$t]: $(argv | od -c | head -3)"
  done
done

# 6. env knobs reach the remote; bad ones are refused before ssh
for knob in PAUSE WAIT STEP COMPACT_WAIT EXIT_WAIT EXIT_SETTLE; do
  eval "LANE_TYPE_$knob=0.2 run ok submitted --host HOST1 lane-a hello"
  grep -qx "LANE_TYPE_$knob=0.2" "$S/remote.env" && ok "LANE_TYPE_$knob is forwarded" || bad "LANE_TYPE_$knob not forwarded: $(cat "$S/remote.env")"
done
grep -qF -- '[ConnectTimeout=10]' "$S/ssh.log" && ok "ssh is called with a connect timeout" || bad "ssh args: $(cat "$S/ssh.log")"
LANE_TYPE_WAIT='1; touch x' run ok submitted --host HOST1 lane-a "hello"
[ "$RC" = 22 ] && ok "a non-numeric knob is refused (22), nothing sent" || bad "bad knob rc=$RC"

SSHT=abc run ok submitted --host HOST1 lane-a "hello"
{ [ "$RC" = 22 ] && [ ! -s "$S/ssh.log" ]; } && ok "a non-numeric LANE_TYPE_SSH_TIMEOUT is refused (22), ssh not called" || bad "bad ssh timeout: rc=$RC"

# 7. refusals before ssh: nothing is sent
for bad_host in "-oProxyCommand=x" "ho st" 'h;x' ""; do
  run ok submitted --host "$bad_host" lane-a "hello"
  { [ "$RC" = 22 ] && [ ! -s "$S/ssh.log" ]; } && ok "host '$bad_host' refused (22), ssh not called" || bad "host '$bad_host': rc=$RC log=$(cat "$S/ssh.log")"
done
run ok submitted --host HOST1 'bad session' "hello"
{ [ "$RC" = 22 ] && [ ! -s "$S/ssh.log" ]; } && ok "a bad session name is refused before ssh" || bad "session: rc=$RC"
run ok submitted --host HOST1 lane-a $'two\nlines'
{ [ "$RC" = 22 ] && [ ! -s "$S/ssh.log" ]; } && ok "a control character in the text is refused before ssh" || bad "ctrl: rc=$RC"
run ok submitted --host
[ "$RC" = 22 ] && ok "--host with nothing after it is a usage error" || bad "bare --host rc=$RC"

# 8. control: without --host the script does not call ssh (it is the local path)
echo ok > "$S/ssh_mode"; : > "$S/ssh.log"
env PATH="$TMP/bin:$PATH" LT_STATE="$S" LT_HOME="$FH" bash "$LT" lane-a "hello" >/dev/null 2>&1 < /dev/null
[ ! -s "$S/ssh.log" ] && ok "control: no --host, no ssh" || bad "ssh called without --host"

# --- the use log over --host (row a842ef11): the caller logs one line naming HOST; the remote copy is told not to ---
: > "$LANE_TYPE_LOG"; run ok submitted --host serialhub lane-a "hello"
[ "$RC" = 0 ] && [ "$(wc -l < "$LANE_TYPE_LOG")" = 1 ] && [ "$(cut -f2 "$LANE_TYPE_LOG")" = serialhub ] && [ "$(cut -f3 "$LANE_TYPE_LOG")" = lane-a ] \
  && ok "--host: the caller logs one line with HOST as the host" || bad "--host use log: rc $RC: $(cat "$LANE_TYPE_LOG")"
grep -qx 'LANE_TYPE_NESTED=1' "$S/remote.env" && ok "--host: the remote copy gets LANE_TYPE_NESTED=1 (it logs nothing)" || bad "remote env: $(cat "$S/remote.env")"
: > "$LANE_TYPE_LOG"; run fail submitted --host serialhub lane-a "hello"
[ "$RC" = 3 ] && [ "$(cut -f5 "$LANE_TYPE_LOG")" = 3 ] && ok "--host: an ssh failure logs 3" || bad "--host ssh failure use log: rc $RC: $(cat "$LANE_TYPE_LOG")"
echo "$PASS passed, $FAIL failed"; [ "$FAIL" = 0 ]
