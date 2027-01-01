#!/usr/bin/env bash
# Mutation run for the block-message agent count of scripts/mem-gate.sh against tests/test-mem-gate.sh. By hand, not
# under run.sh. Each mutant is applied to a COPY of the gate (with the lib and reservation helper beside it) and the
# suite in a temp tree, never the real files. An unmutated BASELINE runs first and must pass. A mutant is RED only when
# the suite exits 1 with at least one FAIL line; NOT APPLIED (its text is not found exactly once), SURVIVED (rc 0) and
# BROKEN (anything else, a timeout too) are problems.
set -uo pipefail
unset CLAUDE_PLUGIN_ROOT
export PYTHONDONTWRITEBYTECODE=1 PYTHONPYCACHEPREFIX=/dev/null/pyc
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ROOT="$(cd "$HERE/.." && pwd)"
WORK="$(mktemp -d "${TMPDIR:-$HOME/.cache}/mgc-perturb.XXXXXX")"
trap 'rm -rf "$WORK"' EXIT

cat > "$WORK/apply.py" <<'PY'
import pathlib, sys
G, T = "scripts/mem-gate.sh", "tests/test-mem-gate.sh"
M = {
 "M01 old message: not counted":        (G, 'agents=${2:-$(block_count)}', 'agents=${2:-not counted (RAM block fires before the count)}'),
 "M02 reservations left out":           (G, 'echo "$(( 10#$pg + RESV_N )) (process count', 'echo "$(( 10#$pg )) (process count'),
 "M03 the CLI count on a RAM block":    (G, '  pg=$(timeout -k 0.5 1 pgrep -fc "[${CNEEDLE:0:1}]${CNEEDLE:1}" 2>/dev/null); rc=$?', "  pg=$(count_agents); rc=$?"),
 "M04 unreadable printed as 0":         (G, '  else echo "unreadable (pgrep gave', '  else echo "0 (pgrep gave'),
 "M05 no process-count wording":        (G, ' (process count, incl. ${RESV_N} reserved;', ' (incl. ${RESV_N} reserved;'),
 "M06 cap block loses its own count":   (G, ' reserved, not yet running)." "$NAGENTS"', ' reserved, not yet running)."'),
 "M07 count read as octal":             (G, '$(( 10#$pg + RESV_N ))', '$(( pg + RESV_N ))'),
 "M08 no number check on pgrep":        (G, '  if dreamteam_uint "${pg:-x}" 100000 && {', '  if true && {'),
 "M09 no kill-after on the count":      (G, "timeout -k 0.5 1 pgrep -fc", "timeout 1 pgrep -fc"),
 "M10 the count not bounded at all":    (G, "timeout -k 0.5 1 pgrep -fc", "pgrep -fc"),
 "M11 exit status of the count ignored": (G, ' && { [ "$rc" -eq 0 ] || { [ "$rc" -eq 1 ] && [ "$((10#$pg))" -eq 0 ]; }; }; then', '; then'),
 "M12 exit 1 believed with any count":  (G, '{ [ "$rc" -eq 1 ] && [ "$((10#$pg))" -eq 0 ]; }', '[ "$rc" -eq 1 ]'),
 "M13 exit 1 never believed":           (G, ' || { [ "$rc" -eq 1 ] && [ "$((10#$pg))" -eq 0 ]; }; }; then', '; }; then'),
 "M14 reservation count read as octal": (G, 'RESV_MB=$((10#$RESV_MB)); RESV_N=$((10#$RESV_N))', 'RESV_MB=$((10#$RESV_MB))'),
 "M15 oversized count accepted":        (G, '  if dreamteam_uint "${pg:-x}" 100000 && {', '  if dreamteam_uint "${pg:-x}" 1000000 && {'),
 "M16 reservation MB read as octal":    (G, 'RESV_MB=$((10#$RESV_MB)); RESV_N=$((10#$RESV_N))', 'RESV_N=$((10#$RESV_N))'),
 "M17 the timeout parent counted":      (G, 'pgrep -fc "[${CNEEDLE:0:1}]${CNEEDLE:1}"', 'pgrep -fc "$CNEEDLE"'),
 "M18 needle not validated":            (G, '  [[ "$CNEEDLE" =~ ^[A-Za-z0-9][A-Za-z0-9/_-]{0,63}$ ]] || { echo "unreadable (the count needle', '  true || { echo "unreadable (the count needle'),
 "M19 no time budget on the count":     (G, '  if [ "$left" -lt "$COUNT_NEED_MS" ]; then', '  if false; then'),
 "M20 lock wait not cut to the hook":   (G, '[ "$wait_ms" -gt "$lock_left" ] && wait_ms=$lock_left', ':'),
 "M21 the clock restarts at the lock":  (G, 'flock -w "$HLOCK_WAIT" 9 || invalid', 'T0_MS=$(now_ms); flock -w "$HLOCK_WAIT" 9 || invalid'),
 "M22 budget not the hook timeout":     (G, 'HOOK_MS=5000', 'HOOK_MS=6000'),
 "M23 lock wait not validated":         (G, '|| invalid "DREAMTEAM_HOST_LOCK_WAIT is', '|| true "DREAMTEAM_HOST_LOCK_WAIT is'),
 "M24 a lock wait of .5 refused again": (G, '[[ "$HLOCK_WAIT" == *[0-9]* && "$HLOCK_WAIT" =~ ^([0-9]*)(\\.([0-9]*))?$ ]]', '[[ "$HLOCK_WAIT" =~ ^([0-9]{1,4})(\\.([0-9]{1,3}))?$ ]]'),
 "M25 an exponent wait accepted":       (G, '=~ ^([0-9]*)(\\.([0-9]*))?$ ]]', '=~ ^([0-9]*)(\\.([0-9]*))?(e[0-9]+)?$ ]]'),
 "M26 no reserve after the lock":       (G, 'POST_LOCK_MS=1000', 'POST_LOCK_MS=0'),
 "M27 only an argv led by the needle":  (G, 'pgrep -fc "[${CNEEDLE:0:1}]${CNEEDLE:1}"', 'pgrep -fc "^[${CNEEDLE:0:1}]${CNEEDLE:1}"'),
 "M28 a long wait saturates again":     (G, '[ "${#wip}" -le 9 ] || invalid "DREAMTEAM_HOST_LOCK_WAIT has', '[ "${#wip}" -le 9 ] || wip=999999999 || invalid "DREAMTEAM_HOST_LOCK_WAIT has'),
 "M29 leading zeros not dropped":       (G, 'wip=${wip#"${wip%%[!0]*}"}', ':'),
 "M30 the fraction not read":           (G, '+ 10#${frac:0:3} ))', ' ))'),
 "M31 the integer cap one digit wide":  (G, '[ "${#wip}" -le 9 ] || invalid', '[ "${#wip}" -le 10 ] || invalid'),
 "M32 the fraction not padded":         (G, 'frac="${BASH_REMATCH[3]}000"', 'frac="${BASH_REMATCH[3]}"'),
 "M33 the fraction cut from digit two":  (G, '+ 10#${frac:0:3} ))', '+ 10#${frac:1:3} ))'),
 "M34 one-pass ints: no number check": ('scripts/lib/config.sh', 'if ($x | type) == "number" and $x == ($x | floor) and $x >= 0 and $x <= 10000000', 'if true'),
 "M35 one-pass: the last reason wins": ('scripts/lib/config.sh', '| ([ $r[] | select(has("e")) ] | first) as $bad', '| ([ $r[] | select(has("e")) ] | last) as $bad'),
 "M36 one-pass: pos 0 passes": ('scripts/lib/config.sh', 'then (if $t == "pos" and $x < 1 then', 'then (if false then'),
 "M37 one-pass: not an object not seen": ('scripts/lib/config.sh', 'if type != "object" then "O"', 'if false then "O"'),
 "M38 one input pass: a bad field hides the rest": (G, '(try (.tool_input.subagent_type // .tool_input.name // "agent") catch "agent" | r)', '(.tool_input.subagent_type // .tool_input.name // "agent" | r)'),
 "M39 one input pass: two values read as one": (G, 'if ($all | type) != "array" or ($all | length) != 1 then', 'if ($all | type) != "array" or ($all | length) < 1 then'),
 "M40 one input pass: a bad read stands aside": (G, '[ "$INSTATUS" = one ] && [ "$INEND" = END ] || {', '{ [ "$INSTATUS" = one ] || exit 0; } || {'),
 "M41 one input pass: no END check": (G, '[ "$INSTATUS" = one ] && [ "$INEND" = END ] || {', '[ "$INSTATUS" = one ] || {'),
 "M42 cfg-many: a default over 10^7 passes": ('scripts/lib/config.sh', '[ "$((10#${line##*:}))" -le 10000000 ] ||', 'true ||'),
 "M43 the CLI count not cut to the hook": (G, 'NAGENTS=$(count_agents "$CLI_WAIT")', 'NAGENTS=$(count_agents)'),
 "M44 the CLI asked with no time left": ('scripts/lib.sh', '[ "$wait" = 0 ] || cli=$(timeout', 'cli=$(timeout'),
 "M45 no reserve after the count":     (G, 'POST_COUNT_MS=1000; CLI_MIN_MS=500', 'POST_COUNT_MS=0; CLI_MIN_MS=500'),
}
if sys.argv[1] == "--list":
    print("\n".join(M)); sys.exit(0)
root, name = pathlib.Path(sys.argv[1]), sys.argv[2]
f, a, b = M[name]
p = root / f; s = p.read_text()
if s.count(a) != 1:
    print(f"found {s.count(a)} times in {f}"); sys.exit(1)
p.write_text(s.replace(a, b))
PY

mk() {
  rm -rf "$WORK/t"; mkdir -p "$WORK/t/scripts/lib" "$WORK/t/tests"
  cp "$ROOT/scripts/mem-gate.sh" "$ROOT/scripts/lib.sh" "$ROOT/scripts/reservation.sh" "$WORK/t/scripts/"
  cp -r "$ROOT/scripts/lib/." "$WORK/t/scripts/lib/"
  cp "$ROOT/tests/test-mem-gate.sh" "$WORK/t/tests/"
  mkdir -p "$WORK/t/hooks"; cp "$ROOT/hooks/hooks.json" "$WORK/t/hooks/"   # the suite pins the gate's budget to it
}
suite() { OUT="$(timeout -k 5 120 bash "$WORK/t/tests/test-mem-gate.sh" </dev/null 2>&1)"; RC=$?; }

mk; suite
if [ "$RC" -ne 0 ]; then echo "BASELINE: FAILED (rc $RC); no mutant can be judged"; printf '%s\n' "$OUT" | grep FAIL | head; exit 2; fi
echo "BASELINE: $(printf '%s\n' "$OUT" | tail -n 1)"
red=0 problems=0 n=0
while IFS= read -r name; do
  [[ -n "${PERTURB_ONLY:-}" && ! "$name" =~ $PERTURB_ONLY ]] && continue   # PERTURB_ONLY: an ERE on the mutant name, to run a few
  n=$((n+1)); mk
  why="$(python3 -B "$WORK/apply.py" "$WORK/t" "$name")"; arc=$?
  if [ "$arc" -ne 0 ]; then echo "$name: NOT APPLIED ($why)"; problems=$((problems+1)); continue; fi
  suite
  if [ "$RC" -eq 1 ] && grep -q 'FAIL:' <<<"$OUT"; then
    red=$((red+1)); echo "$name: RED ($(grep -c 'FAIL:' <<<"$OUT") failing; first: $(grep -m1 'FAIL:' <<<"$OUT" | cut -c1-110))"
  elif [ "$RC" -eq 0 ]; then echo "$name: SURVIVED"; problems=$((problems+1))
  else echo "$name: BROKEN (rc $RC)"; problems=$((problems+1)); fi
done < <(python3 -B "$WORK/apply.py" --list)
echo "$n mutants, $red RED, problems=$problems"
[ "$problems" -eq 0 ]
