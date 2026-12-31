#!/usr/bin/env bash
# Every tests/test-pr-merge-*.sh that runs scripts/pr-merge.sh ends a call that never returns (friction row 2026-12-30 06:35: one
# call outlived its test by 41 h at about 70% CPU on a gate host). Each suite gets a script that spins, through MERGE_SCRIPT, with
# a limit of 1 s: it must end red by itself, soon, name the reason, and leave no such script running. The suites run side by side.
set -uo pipefail
D="$(cd "$(dirname "$0")" && pwd)"
t=$(mktemp -d "${TMPDIR:-/tmp}/prmb.XXXXXX")
cleanup(){ pkill -KILL -f "$t/.*/spin" 2>/dev/null; }   # every suite's script ($t/<suite>/spin); run before the verdict and on exit
trap 'cleanup; rm -rf "${t:?}"' EXIT
# the suites it runs set their own; this keeps any pr-merge.sh run from here off a real tree too (test-pr-merge-ledger.sh N2)
export DREAMTEAM_LEDGER_ROOT="$t/ledger"
fails=0; ok(){ echo "ok:   $1"; }; bad(){ echo "FAIL: $1"; fails=$((fails+1)); }
suites=()
for f in "$D"/test-pr-merge-*.sh; do
  [ "${f##*/}" != "${0##*/}" ] && grep -qF 'bash "$M"' "$f" && suites+=("${f##*/}")
done
[ "${#suites[@]}" -ge 5 ] && ok "(control: ${#suites[@]} suites run the script)" || bad "only ${#suites[@]} suites found"
for s in "${suites[@]}"; do   # a script of its own per suite, so what is left names its suite
  mkdir "$t/$s"; printf '#!/bin/bash\necho x >> "%s"\nwhile :; do :; done\n' "$t/$s/ran" > "$t/$s/spin"
  ( MERGE_SCRIPT="$t/$s/spin" PR_MERGE_TEST_LIMIT=1 timeout -k 2 20 bash "$D/$s" > "$t/$s/out" 2>&1; echo $? > "$t/$s/rc" ) &
done; wait
for s in "${suites[@]}"; do
  [ -s "$t/$s/ran" ] && [ "$(cat "$t/$s/rc")" = 1 ] && grep -q '^FAIL: pr-merge.sh was still running after 1s' "$t/$s/out" \
    && ok "$s ends a call that never returns, and says so" || bad "$s [rc $(cat "$t/$s/rc"), ran $(wc -l < "$t/$s/ran" 2>/dev/null)] $(tail -1 "$t/$s/out" | cut -c1-120)"
  left=$(pgrep -f "$t/$s/spin" | wc -l); [ "$left" = 0 ] && ok "$s leaves nothing running" || bad "$s left $left process(es) running"
done
# a suite that went red by leaving its script running must not leave it after this test either (the 41 h fault): the cleanup
# the EXIT trap runs ends every one, so nothing under this test's dir is still running once it has run
cleanup; n=1
for _ in $(seq 1 20); do n=$(pgrep -f "$t/" | wc -l); [ "$n" = 0 ] && break; sleep 0.1; done
[ "$n" = 0 ] && ok "after the cleanup nothing under the test's dir runs (pgrep -f: 0)" || bad "after the cleanup $n process(es) under the test's dir still run"
[ "$fails" = 0 ] && echo "pr-merge-bounded: all ok" || echo "pr-merge-bounded: $fails FAILED"
exit "$fails"
