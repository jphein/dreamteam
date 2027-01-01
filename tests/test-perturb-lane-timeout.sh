#!/usr/bin/env bash
# dreamteam — tests/test-perturb-lane-timeout.sh: tests/perturb-lane-registry.sh never counts a timed-out suite as red.
#
# PR 758 Oracle r2 row (comment 8116074144): the harness gave each suite a fixed 300 s, and at gpu1 load ~60 the
# registry suite took 407 s on its own, so a mutant there "went red" by a timeout, a kill nobody measured. The rule:
#   • the per-suite timeouts come from the control's own time (three times it, never under a floor), so a slow host
#     makes them longer;
#   • a suite that times out (124, or 137 after the kill) is TIMED OUT: no verdict, counted apart, and the harness fails.
# The check runs the real harness against a stand-in tree whose registry suite takes 2 s, then hangs for one mutant
# (exec sleep, the Oracle's missing stub) and fails for another after the same 2 s.
#
# Run standalone:  bash tests/test-perturb-lane-timeout.sh
set -uo pipefail
export LANE_LEXICON_ROOTS=   # launch() looks at no lexicon clone of the real HOME (test-lane-lexicon-hook.sh 9)
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
TMP="$(mktemp -d "${XDG_RUNTIME_DIR:-$HOME/.cache}/perturb-lane-timeout.XXXXXX")" || exit 2; trap 'rm -rf "$TMP"' EXIT
PASS=0; FAIL=0
pass() { echo "PASS: $1"; PASS=$((PASS + 1)); }
fail() { echo "FAIL: $1"; FAIL=$((FAIL + 1)); }

F="$TMP/fake"
mkdir -p "$F/tests" "$F/scripts/lib" "$F/systemd" "$F/docs" "$F/hooks" "$F/skills" || exit 2
echo '{}' > "$F/config.json"
cp "$ROOT/tests/perturb-lane-registry.sh" "$F/tests/" || exit 2
# the two lines the chosen mutants change, each exactly once
cat > "$F/scripts/lib/lane-launch-lib.sh" <<'EOF'
    echo "lane-launch-lib: raven where $1 failed (exit $wrc: the stand-in)"
  local cmd="bash -lc '. $ENVF; ${mf}claude --stand-in'"
EOF
cat > "$F/tests/test-lane-registry.sh" <<'EOF'
#!/usr/bin/env bash
L="$(cd "$(dirname "$0")/.." && pwd)/scripts/lib/lane-launch-lib.sh"
sleep 2
grep -qF '${mf}claude' "$L" || exec sleep 60                       # this mutant hangs the suite
grep -qF 'echo "lane-launch-lib: raven where' "$L" || exit 1        # this one fails it, after the same 2 s
exit 0
EOF
for s in test-lane-relaunch-parked-unregistered test-lane-relaunch-no-sid; do   # the harness's other suites: green here
  printf '#!/usr/bin/env bash\nexit 0\n' > "$F/tests/$s.sh"
done

start=$SECONDS
out=$(ONLY='^mail-from: (the name is never exported|a kept exit 22 is not said)$' PERTURB_SUITE_MIN_S=1 \
      timeout -k 5 90 bash "$F/tests/perturb-lane-registry.sh" 2>&1); rc=$?
took=$((SECONDS - start))
printf '%s\n' "$out" | sed 's/^/    | /'

[ "$rc" -ne 124 ] && [ "$rc" -ne 137 ] && [ "$took" -lt 60 ] && pass "the harness finished by itself in ${took} s (the hung suite was stopped by a timeout derived from the control)" || fail "the harness did not finish within 90 s (rc $rc after ${took} s): a fixed per-suite timeout waited out the hang"
grep -q '^control: the suites are green' <<<"$out" && pass "control green on the stand-in tree" || fail "control was not green on the stand-in tree"
grep -qx 'mail-from: a kept exit 22 is not said: red' <<<"$out" && pass "a suite that fails after the control's own time is red: the timeout is not under the control's time" || fail "the slow-but-failing mutant was not red (a timeout under the control's time, or no run)"
grep -q '^mail-from: the name is never exported: TIMED OUT' <<<"$out" && pass "the hung suite is TIMED OUT, not red" || fail "the hung suite was not reported TIMED OUT"
grep -qx 'mail-from: the name is never exported: red' <<<"$out" && fail "the hung suite was counted red" || pass "the hung suite is not counted red"
grep -qE '^perturb-lane-registry: 1 red, 0 still green, 1 timed out, 0 not applied$' <<<"$out" && pass "the final line counts the timeout apart" || fail "the final line does not count the timeout apart"
[ "$rc" -ne 0 ] && pass "a timed-out mutant fails the harness (rc $rc)" || fail "the harness passed with a timed-out mutant"

echo "---"; echo "$PASS passed, $FAIL failed"; [ "$FAIL" -eq 0 ]
