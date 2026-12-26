#!/usr/bin/env bash
# dreamteam — scripts/host-io-check.sh --json (dreamteam#199): the JSON sidecar beside the line (schema 1, docs/CHECKS.md
# "The JSON sidecar"), with the run's numbers as items. Hermetic: the pressure file is a fixture, the probe is the real
# one on a 1-second run in this test's temp dir, the checks dir is the test's own. Exit 0 = all pass.
set -uo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"; HC="$ROOT/scripts/host-io-check.sh"
T=$(mktemp -d "${TMPDIR:-/tmp}/host-io-json.XXXXXX") || { echo "FAIL: mktemp"; exit 1; }
trap 'rm -rf -- "${T:?}"' EXIT
pass=0; fail=0
ok() { pass=$((pass+1)); echo "PASS: $1"; }; bad() { fail=$((fail+1)); echo "FAIL: $1${2:+ — $2}"; }
C="$T/checks"; printf 'some avg10=1.00 avg60=2.00 avg300=1.00 total=1\nfull avg10=0.50 avg60=3.40 avg300=1.00 total=1\n' > "$T/psi"
run_hc() { env -u CHECK_LINE_JSON -u CHECK_LINE_ITEMS TMPDIR="$T" DREAMTEAM_CHECKS_DIR="$C" DREAMTEAM_CHECK_HOST=familiar DREAMTEAM_IO_PROBE_DIR="$T/probe" \
           DREAMTEAM_IO_PROBE_SECS=1 DREAMTEAM_PSI_IO="$T/psi" DREAMTEAM_IO_FSYNC_WARN_MS=600000 bash "$HC" ${HCARGS[@]+"${HCARGS[@]}"} > "$T/out" 2> "$T/err"; }

# without --json: the line as before, no sidecar
HCARGS=(); run_hc; rc=$?
[ "$rc" = 0 ] && grep -q "^CHECK familiar-io ok · " "$C/familiar-io.line" && [ ! -e "$C/familiar-io.json" ] && ok "no --json: the line, no sidecar" || bad "plain run" "rc $rc: $(cat "$T/err")"
plain_out=$(cat "$T/out")
# --json: the same line on stdout and in the file, and a sidecar whose line equals it, with the numbers as items
HCARGS=(--json); run_hc; rc=$?
[ "$rc" = 0 ] && [ "$(cat "$T/out")" = "$(cat "$C/familiar-io.line")" ] && ok "--json: stdout is the published line" || bad "--json stdout" "rc $rc: $(cat "$T/out") / $(cat "$T/err")"
case "$(cat "$T/out")" in "CHECK familiar-io ok · fsync p99 "*) ok "--json: the line has the same shape as without it" ;; *) bad "--json line shape" "$(cat "$T/out") vs $plain_out" ;; esac
jq -e --rawfile l "$C/familiar-io.line" '.schema == 1 and .name == "familiar-io" and .status == "ok" and (.line + "\n") == $l
   and ([.items[][0]] == ["fsync_p99_ms","fsync_max_ms","read_p99_ms","io_full_avg60_pct","probe_dir"])
   and (.items | map(length) | all(. == 2))
   and (.items[0][1] | test("^[0-9]+([.][0-9]+)?$")) and .items[3][1] == "3.40"' "$C/familiar-io.json" >/dev/null \
  && ok "the sidecar: schema 1, its line is the published line, items are [metric, value] for the five numbers" || bad "sidecar" "$(cat "$C/familiar-io.json" 2>&1)"
[ "$(jq -r '.items[4][1]' "$C/familiar-io.json")" = "$T/probe" ] && ok "the probe dir is an item" || bad "probe dir item" "$(cat "$C/familiar-io.json")"
# a failed run with --json: the sidecar carries the fail line and no items
printf 'garbage\n' > "$T/psi"; HCARGS=(--json); run_hc; rc=$?
[ "$rc" = 0 ] && jq -e '.status == "fail" and .items == [] and (.fact | startswith("pressure unreadable"))' "$C/familiar-io.json" >/dev/null && ok "--json on a failed run: the fail line, items []" || bad "fail sidecar" "rc $rc: $(cat "$C/familiar-io.json" 2>&1)"
printf 'full avg10=0.50 avg60=3.40 avg300=1.00 total=1\n' > "$T/psi"
# an inherited CHECK_LINE_JSON / CHECK_LINE_ITEMS is not obeyed: only the argument turns the sidecar on
rm -f "$C/familiar-io.json"; printf 'evil\trow\n' > "$T/evil.tsv"; HCARGS=()
env CHECK_LINE_JSON=1 CHECK_LINE_ITEMS="$T/evil.tsv" TMPDIR="$T" DREAMTEAM_CHECKS_DIR="$C" DREAMTEAM_CHECK_HOST=familiar DREAMTEAM_IO_PROBE_DIR="$T/probe" DREAMTEAM_IO_PROBE_SECS=1 DREAMTEAM_PSI_IO="$T/psi" DREAMTEAM_IO_FSYNC_WARN_MS=600000 bash "$HC" > /dev/null 2>&1
[ ! -e "$C/familiar-io.json" ] && ok "an inherited CHECK_LINE_JSON=1 writes no sidecar (set by the argument only)" || bad "inherited json" "$(cat "$C/familiar-io.json")"
HCARGS=(--json); env CHECK_LINE_ITEMS="$T/evil.tsv" TMPDIR="$T" DREAMTEAM_CHECKS_DIR="$C" DREAMTEAM_CHECK_HOST=familiar DREAMTEAM_IO_PROBE_DIR="$T/probe" DREAMTEAM_IO_PROBE_SECS=1 DREAMTEAM_PSI_IO="$T/psi" DREAMTEAM_IO_FSYNC_WARN_MS=600000 bash "$HC" --json > /dev/null 2>&1
! grep -q evil "$C/familiar-io.json" && ok "an inherited CHECK_LINE_ITEMS is not read" || bad "inherited items" "$(cat "$C/familiar-io.json")"
# the items temp file is gone afterwards
[ -z "$(find "$T" -maxdepth 1 -name 'host-io-items.*')" ] && ok "no items temp file left behind" || bad "temp left" "$(ls -A "$T")"
# arguments
bash "$HC" --json extra > /dev/null 2>&1; [ "$?" = 22 ] && ok "--json with an extra argument: exit 22" || bad "--json extra"
bash "$HC" --frob > /dev/null 2>&1; [ "$?" = 22 ] && ok "an unknown argument: exit 22" || bad "unknown arg"

echo "host-io-json: $pass passed, $fail failed"
[ "$fail" = 0 ]
