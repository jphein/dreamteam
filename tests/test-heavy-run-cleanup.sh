#!/usr/bin/env bash
# Every heavy-run suite's EXIT trap acts only in the suite's own shell (friction 2026-12-27 12:58). bash 5.2 can run the
# EXIT trap inside a background child that is killed before its exec, and a trap that removes the suite's temp dir then
# takes it from under the running suite (15 cases of test-heavy-run-admit.sh red at once on serialhub).
# That window is a few microseconds wide, so this takes each suite's own trap lines and runs the trap's body: in a child
# the directory must stay, in the suite's own shell it must go. A suite whose trap is not found is a FAIL, never a skip.
set -uo pipefail
R="$(cd "$(dirname "$0")/.." && pwd)"
pass=0; fail=0
ok()  { echo "PASS: $*"; pass=$((pass + 1)); }
bad() { echo "FAIL: $*"; fail=$((fail + 1)); }
W=$(mktemp -d "${XDG_RUNTIME_DIR:-$HOME/.cache}/test-heavy-run-cleanup.XXXXXX") || { echo "FAIL: mktemp"; exit 1; }
trap '[ "$BASHPID" != "$$" ] || rm -rf -- "$W"' EXIT
n=0
for f in "$R"/tests/test-heavy-run*.sh; do
  s=$(basename "$f" .sh); [ "$s" != test-heavy-run-cleanup ] || continue
  n=$((n + 1))
  lines=$(grep -E "^(cleanup\(\) \{ .*\}|trap (cleanup|'.*') EXIT)\$" "$f")
  [ "$(grep -c '^trap ' <<<"$lines")" = 1 ] || { bad "$s: want one EXIT trap line at the start of a line, got: ${lines:-none}"; continue; }
  mkdir "$W/$s"
  { printf '%s\n' 'set -uo pipefail; T=$1; W=$1; BG=""; BGS=()' "$lines"   # T or W: the names the suites give their directory
    # body: the command the trap runs, as bash holds it
    printf '%s\n' 'eval "set -- $(trap -p EXIT)"; body=$3' \
      '( trap - EXIT; eval "$body" ) & wait $!' \
      '[ -d "$T" ] && echo child-kept || echo child-removed'; } > "$W/$s.sh"
  out=$(bash "$W/$s.sh" "$W/$s" 2>&1)
  [ "$out" = child-kept ] && ok "$s: a child that runs the trap leaves the suite's directory alone" || bad "$s: in a child: [$out]"
  [ ! -e "$W/$s" ] && ok "$s: the suite's own exit removes it" || bad "$s: the directory outlived the suite's own exit"
done
[ "$n" -ge 11 ] && ok "$n suites looked at" || bad "only $n suites found"
echo "heavy-run cleanup: $pass passed, $fail failed"; [ "$fail" = 0 ]
