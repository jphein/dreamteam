#!/usr/bin/env bash
# test-pane-peek.sh must give the same verdicts however the scheduler interleaves its pipelines.
#
# Its assertions ran under pipefail as `echo "$out" | grep -q PATTERN`. bash line-buffers a builtin's stdout, so echo
# writes one line at a time, and grep -q exits at its first match. When grep wins the race, echo's next write hits a
# closed pipe: with SIGPIPE ignored (a systemd unit's default) echo prints "write error: Broken pipe" and returns 1,
# with SIGPIPE default it dies 141. Either way pipefail turns a match into a FAIL, and a negated check
# (`… | grep -q X && bad || ok`) into a false pass. It flaked 1 run in 146 under load.
#
# Here strace delays every write() by 3 ms, so grep -q always wins: the race is forced, not hoped for.
#   bash tests/test-pane-peek-race.sh        (skips its forced runs where strace cannot trace)
set -uo pipefail
DIR="$(cd "$(dirname "$0")" && pwd)"
T="$DIR/test-pane-peek.sh"
PASS=0; FAIL=0
pass() { echo "PASS: $*"; PASS=$((PASS+1)); }
fail() { echo "FAIL: $*"; FAIL=$((FAIL+1)); }
TMP="$(mktemp -d)"; trap 'rm -rf -- "$TMP"' EXIT

# 1. static: no assertion pipes into a reader that may stop early (grep -q / -qx / -qi / -qE … at a pipe's end)
hits=$(grep -nE '\|[[:space:]]*grep[[:space:]]+-[A-Za-z]*q' "$T" || true)
[ -z "$hits" ] && pass "no pipeline in test-pane-peek.sh ends in grep -q" \
  || fail "test-pane-peek.sh pipes into grep -q ($(printf '%s\n' "$hits" | wc -l) lines), e.g. $(printf '%s\n' "$hits" | sed -n 1p | cut -c1-120)"

# 2. forced race: the whole file under a 3 ms delay on every write(), with SIGPIPE ignored and with it default
if command -v strace >/dev/null 2>&1 && strace -o /dev/null true 2>/dev/null; then
  for mode in ignore default; do
    (
      if [ "$mode" = ignore ]; then trap '' PIPE; fi
      exec strace -f -qq -o /dev/null -e trace=write -e inject=write:delay_enter=3000 bash "$T"
    ) > "$TMP/$mode.log" 2>&1
    rc=$?
    bp=$(grep -c 'Broken pipe' "$TMP/$mode.log")
    if [ "$rc" = 0 ] && [ "$bp" = 0 ]; then
      pass "forced race, SIGPIPE $mode: $(tail -n 1 "$TMP/$mode.log")"
    else
      fail "forced race, SIGPIPE $mode: rc=$rc, $bp broken-pipe lines, $(tail -n 1 "$TMP/$mode.log"); first: $(grep -m1 '^FAIL' "$TMP/$mode.log" | cut -c1-100)"
    fi
  done
else
  pass "(strace cannot trace here: the forced-race runs ran on hosts where it can)"
fi

echo "pane-peek-race: $PASS passed, $FAIL failed"
[ "$FAIL" = 0 ]
