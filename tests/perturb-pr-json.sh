#!/usr/bin/env bash
# Mutation run for the --json code of scripts/pr-gate.sh, pr-merge.sh and cascade.sh (dreamteam#199) against
# tests/test-pr-json.sh. By hand, not under run.sh, and only where a gate host lets it run. Each mutant is applied to a
# COPY of the tree's scripts/ and the suite, never the real files. The suite's comparison with main's scripts is off here
# (it runs without --json, which no mutant touches). An unmutated BASELINE must pass first. A mutant is RED when a FAIL
# line shows, and its run ends there; NOT APPLIED (its text is not there exactly as often as stated), SURVIVED (the suite
# passes) and BROKEN (no FAIL line and not passed, a timeout too) are problems.
#   perturb-pr-json.sh [<ERE>]   only the mutants whose name matches    --list, --apply-only: judge nothing
set -uo pipefail
export PYTHONDONTWRITEBYTECODE=1 PYTHONPYCACHEPREFIX=/dev/null/pyc
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
WORK="$(mktemp -d "${TMPDIR:-$HOME/.cache}/prj-perturb.XXXXXX")"
trap 'rm -rf -- "${WORK:?}"' EXIT
cat > "$WORK/apply.py" <<'PY'
import pathlib, sys
G, P, C = "scripts/pr-gate.sh", "scripts/pr-merge.sh", "scripts/cascade.sh"
M = {}
for n, f, fn in (("gate", G, "gate"), ("merge", P, "merge"), ("cascade", C, "cascade")):
    M[f"J01 {n}: no jq is exit 5 again"] = (f, "_fallback 6 no_jq; exit 6; }", "_fallback 5 no_jq; exit 5; }")
    M[f"J02 {n}: later signals not ignored"] = (f, "  trap '' TERM HUP INT; trap - EXIT\n", "  trap - EXIT\n")
    M[f"J03 {n}: the emitter records over an earlier signal"] = (f, '  if [ -z "$SIG" ]; then trap ', '  if true; then trap ')
    M[f"J04 {n}: a signal leaves the object to the EXIT trap"] = (f, f"INT; trap - EXIT\n  SIG=$1; {fn}_json \"$2\"", 'INT\n  SIG=$1; exit "$2"')
    M[f"J05 {n}: the signal not recorded"] = (f, f'  SIG=$1; {fn}_json "$2"', f'  {fn}_json "$2"')
    M[f"J06 {n}: TERM exits as HUP"] = (f, "for s in TERM:143 HUP:129", "for s in TERM:129 HUP:129")
    M[f"J07 {n}: HUP not caught"] = (f, "for s in TERM:143 HUP:129 INT:130", "for s in TERM:143 INT:130")
M.update({
 "J10 cascade: an unknown merge reads complete": (C, '[ "$rc" = 0 ] && [ "$UNK" -gt 0 ] && R=merge_result_unknown', ':'),
 "J11 cascade: outcome not unknown":        (C, '  [ "$R" = merge_result_unknown ] && o=unknown\n', ''),
 "J12 cascade: ok true when unknown":       (C, 'ok: ($rc == 0 and $o != "unknown")', 'ok: ($rc == 0)'),
 "J13 cascade: unknown counted as merged":  (C, '"${merged_count:+$((merged_count - UNK))}"', '"${merged_count:-}"'),
 "J14 cascade: every row merged":           (C, 'mrow() { if [ "$mres" = true ]; then', 'mrow() { if true; then'),
 "J15 cascade: no object reads as merged":  (C, '[ -n "$mres" ] || mres=unknown', '[ -n "$mres" ] || mres=true'),
 "J16 cascade: merged null reads as merged": (C, 'then .merged else "unknown" end', 'then .merged else true end'),
 "J17 cascade: merged of any type":         (C, 'and (.merged | type) == "boolean" then', 'then'),
 "J18 cascade: any tool's object":          (C, 'if .tool == "pr-merge" and (.merged', 'if (.merged'),
 "J19 cascade: no unknown row when stopped": (C, 'R=merge_result_unknown; row unknown ;;', 'R=merge_result_unknown ;;'),
 "J20 cascade: unknown and stopped is merge_failed": (C, '"1 unknown") R=merge_result_unknown;', '"1 unknown") R=merge_failed;'),
 "J21 cascade: merged, then ended: failed":  (C, '      "1 true") R=interrupted_after_merge;', '      "1 never") R=interrupted_after_merge;'),
 "J22 cascade: merged, then ended: not counted": (C, 'R=interrupted_after_merge; merged_count=$((merged_count + 1));', 'R=interrupted_after_merge;'),
 "J23 cascade: exit 5's row always merged":  (C, 'merged_count=$((merged_count + 1)); mrow; R=branch_kept', 'merged_count=$((merged_count + 1)); row merged; R=branch_kept'),
 "J24 cascade: branch_kept not named":      (C, 'mrow; R=branch_kept', 'mrow'),
 "J25 cascade: pr-merge asked without --json": (C, 'mobj=$(bash "$MERGE" --json "${margs[@]}"', 'mobj=$(bash "$MERGE" "${margs[@]}"'),
 "J26 cascade: the merge's exit code lost":  (C, '"$repo" "$pr") || mrc=$?\n    mres=', '"$repo" "$pr") || :\n    mres='),
 "J27 cascade: --json after a gate option's value lost": (C, '--post-rebase|--gate-rc|--suite|--suite-sha|--ran-on) skip=1', '--post-rebase) skip=1'),
 "J28 merge: --json after --allow-base's value lost": (P, '--merged-by|--allow-base) skip=1', '--merged-by) skip=1'),
 "J29 merge: the temp file left after a signal": (P, '  [ -z "${lerr_f:-}" ] || rm -f -- "$lerr_f"', '  :'),
 "J30 merge: main's EXIT trap replaces the object's": (P, '[ "$JSON" = 1 ] || trap \'rm -f -- "$lerr_f"\' EXIT', 'trap \'rm -f -- "$lerr_f"\' EXIT'),
 "J31 merge: the object's EXIT trap cleared": (P, 'unset -f lerr; [ "$JSON" = 1 ] || trap - EXIT', 'unset -f lerr; trap - EXIT'),
 "J32 merge: exit 5 reads as an error":     (P, '5) o=merged ;;', '5) o=error ;;'),
})
if sys.argv[1] == "--list":
    print("\n".join(M)); sys.exit(0)
f, old, new = M[sys.argv[2]]
p = pathlib.Path(sys.argv[1]) / f; t = p.read_text(encoding="utf-8")
if t.count(old) != 1: print(f"found {t.count(old)} times"); sys.exit(3)
p.write_text(t.replace(old, new), encoding="utf-8")
PY
names="$(python3 -B "$WORK/apply.py" --list)" && [ -n "$names" ] || { echo "MUTANT LIST: unreadable or empty; nothing was judged"; exit 2; }
[ "${1:-}" != --list ] || { printf '%s\n' "$names"; exit 0; }
ONLY=0; [ "${1:-}" != --apply-only ] || { ONLY=1; shift; }
[ $# -eq 0 ] || names="$(grep -E -- "$1" <<<"$names")" || { echo "MUTANT LIST: no name matches '$1'; nothing was judged"; exit 2; }
mk() { rm -rf -- "${WORK:?}/t"; mkdir -p "$WORK/t/tests/lib" && cp -r "$ROOT/scripts" "$WORK/t/scripts" && cp "$ROOT/tests/test-pr-json.sh" "$WORK/t/tests/" \
  && cp "$ROOT/tests/lib/sen-stamp-key.sh" "$WORK/t/tests/lib/" && mkdir -p "$WORK/none"; }
suite() {  # RC 0 passed, 1 a FAIL line (the run ends there), 99 anything else; the suite is its own process group
  local pid i=0 max=${PERTURB_CAP:-600}
  set -m; PR_JSON_GIT="$WORK/none" bash "$WORK/t/tests/test-pr-json.sh" > "$WORK/out" 2>&1 </dev/null & pid=$!; set +m
  while kill -0 "$pid" 2>/dev/null && [ "$i" -lt "$max" ] && ! grep -q '^FAIL' "$WORK/out"; do sleep 1; i=$((i + 1)); done
  if grep -q '^FAIL' "$WORK/out"; then RC=1; kill -TERM -- -"$pid" 2>/dev/null; sleep 1; kill -KILL -- -"$pid" 2>/dev/null; wait "$pid" 2>/dev/null; return; fi
  if kill -0 "$pid" 2>/dev/null; then kill -KILL -- -"$pid" 2>/dev/null; wait "$pid" 2>/dev/null; RC=99; return; fi
  if wait "$pid" && grep -qE '^pr-json: [1-9][0-9]* passed, 0 failed' "$WORK/out"; then RC=0; else RC=99; grep -q '^FAIL' "$WORK/out" && RC=1; fi
}
if [ "$ONLY" = 0 ]; then
  mk && suite
  [ "$RC" -eq 0 ] || { echo "BASELINE: FAILED (rc $RC); no mutant can be judged"; grep '^FAIL' "$WORK/out" | head -n 5; exit 2; }
  echo "BASELINE: $(tail -n 1 "$WORK/out")"
fi
red=0 problems=0 n=0
while IFS= read -r name; do
  n=$((n + 1)); mk || { echo "$name: BROKEN (no copy)"; problems=$((problems + 1)); continue; }
  if ! why="$(python3 -B "$WORK/apply.py" "$WORK/t" "$name")"; then echo "$name: NOT APPLIED ($why)"; problems=$((problems + 1)); continue; fi
  if [ "$ONLY" = 1 ]; then for f in pr-gate pr-merge cascade; do bash -n "$WORK/t/scripts/$f.sh" || { echo "$name: BROKEN ($f.sh does not parse)"; problems=$((problems + 1)); }; done; continue; fi
  suite
  case "$RC" in
    1) red=$((red + 1)); echo "$name: RED ($(grep -m1 '^FAIL' "$WORK/out" | cut -c1-110))" ;;
    0) echo "$name: SURVIVED"; problems=$((problems + 1)) ;;
    *) echo "$name: BROKEN (rc $RC)"; problems=$((problems + 1)) ;;
  esac
done <<< "$names"
[ "$ONLY" = 0 ] || { echo "$n mutants apply-checked, none judged, problems=$problems"; [ "$problems" -eq 0 ]; exit; }
echo "$n mutants, $red RED, problems=$problems"
[ "$problems" -eq 0 ]
