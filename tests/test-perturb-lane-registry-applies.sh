#!/usr/bin/env bash
# Every mutation of tests/perturb-lane-registry.sh still finds the text it changes, exactly once. The harness itself runs by
# hand and takes long, so a mutation whose text had moved went unseen (14 on 2026-12-22, ten on 2027-01-01).
set -uo pipefail
D="$(cd "$(dirname "$0")" && pwd)"; f=0
out=$(PERTURB_APPLY_ONLY=1 bash "$D/perturb-lane-registry.sh" 2>&1); rc=$?
if [ "$rc" = 0 ] && grep -qE '^perturb-lane-registry: [1-9][0-9]* apply, 0 not applied$' <<<"$out"; then echo "PASS: $(tail -1 <<<"$out")"
else f=1; echo "FAIL: rc=$rc"; echo "$out"; fi
# the control: the same question about a text that is not there is answered no
T=$(mktemp -d "${XDG_RUNTIME_DIR:-$HOME/.cache}/plr-applies.XXXXXX") || exit 2; trap 'rm -rf -- "$T"' EXIT
mkdir -p "$T/tests" && cp -r "$D/../scripts" "$D/../systemd" "$T/" && cp "$D/perturb-lane-registry.sh" "$T/tests/" || exit 2
sed -i 's/^alive() {/alive_moved() {/; s/cc_pid/cc_moved/g' "$T/scripts/lane-registry.sh"
out=$(PERTURB_APPLY_ONLY=1 ONLY='^indir' bash "$T/tests/perturb-lane-registry.sh" 2>&1); rc=$?
if [ "$rc" != 0 ] && grep -q '^indir: .*: NOT APPLIED$' <<<"$out"; then echo "PASS: a text that has moved is named and fails"
else f=1; echo "FAIL: control: rc=$rc"; echo "$out"; fi
exit "$f"
