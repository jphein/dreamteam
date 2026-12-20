#!/usr/bin/env bash
# Mutation run for scripts/weekday-date-guard.{sh,py} against tests/test-weekday-date-guard.sh. By hand, not under run.sh.
# Each mutant is applied to a COPY of the guard, its config reader, hooks/hooks.json and the suite in a temp tree (never the real files).
# An unmutated BASELINE runs first and must pass. A mutant is RED only when the suite exits 1 with at least one FAIL
# line; NOT APPLIED (its text is not found exactly once), SURVIVED (rc 0) and BROKEN (anything else) are problems.
set -uo pipefail
unset CLAUDE_PLUGIN_ROOT
export PYTHONDONTWRITEBYTECODE=1 PYTHONPYCACHEPREFIX=/dev/null/pyc
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ROOT="$(cd "$HERE/.." && pwd)"
WORK="$(mktemp -d "${TMPDIR:-$HOME/.cache}/wdg-perturb.XXXXXX")"
trap 'rm -rf "$WORK"' EXIT

cat > "$WORK/apply.py" <<'PY'
import pathlib, sys
G, W, T = "scripts/weekday-date-guard.py", "scripts/weekday-date-guard.sh", "tests/test-weekday-date-guard.sh"
H = "hooks/hooks.json"
M = {
 "M01 raven send not a trigger":          (G, r'(?:raven\s+send|', r'(?:'),
 "M02 flow expect not a trigger":         (G, r'flow\s+(?:order|checkpoint|expect)', r'flow\s+(?:order|checkpoint)'),
 "M03 ask add not a trigger":             (G, r'|ask\s+add)', r')'),
 "M04 no word start before a verb":       (G, r'(?<![\w.-])(?:raven', r'(?:raven'),
 "M05 no word end after a verb":          (G, r'ask\s+add)(?![\w-])")', r'ask\s+add)")'),
 "M06 no word start before a day":        (G, r'PAIR = re.compile(r"(?<![A-Za-z])(', r'PAIR = re.compile(r"('),
 "M07 no space needed after a day":       (G, r'"),?\s+(?:', r'"),?\s*(?:'),
 "M08 comma not allowed":                 (G, r'"),?\s+(?:', r'")\s+(?:'),
 "M09 no full-year form":                 (G, r"(?:(\d{4})-)?(\d{1,2})", r"()?(\d{1,2})"),
 "M10 shape check gone":                  (G, "        if not (1 <= month <= 12 and 1 <= day <= 31):\n            continue\n", ""),
 "M11 window back 61":                    (G, "BACK, AHEAD = 60, 305", "BACK, AHEAD = 61, 305"),
 "M12 window ahead 0":                    (G, "BACK, AHEAD = 60, 305", "BACK, AHEAD = 60, 0"),
 "M13 year is always this year":          (G, "            y = resolve_year(month, day, now)", "            y = now.year"),
 "M14 explicit year ignored":             (G, "            y = int(year)", "            y = resolve_year(month, day, today())"),
 "M15 agree means block":                 (G, "        elif got_n != want:", "        elif got_n == want:"),
 "M16 no-such-day passes":                (G, "            out.append(f\"'{written}': date -d cannot read {iso} (no such day)\")", "            pass"),
 "M17 fix always the long name":          (G, "            fix = right if len(name) > 3 else right[:3]", "            fix = right"),
 "M18 bypass anywhere in the text":       (G, "    if BYPASS.match(cmd):", "    if 'WEEKDAY_DATE_OK=1' in cmd:"),
 "M19 bypass not logged":                 (G, "        log(\"BYPASS \" + \" | \".join(found))\n", ""),
 "M20 warn mode blocks":                  (G, "    if md == \"warn\":", "    if md == \"warnx\":"),
 "M21 off mode ignored":                  (G, "    if md == \"off\":\n        return 0\n", ""),
 "M22 missing config means off":          (G, "    return m if m in (\"warn\", \"off\") else \"enforce\"", "    return m if m in (\"warn\", \"enforce\") else \"off\""),
 "M23 every tool checked":                (G, "    if not isinstance(payload, dict) or payload.get(\"tool_name\") != \"Bash\":", "    if not isinstance(payload, dict):"),
 "M24 only the text after the verb":      (G, "    found = findings(cmd)", "    found = findings(cmd[TRIGGER.search(cmd).end():])"),
 "M25 weekday from python, not date -d":  (G, "            got = run_date(\"-d\", iso, \"+%u\")", "            got = str(datetime.date(y, month, day).isoweekday()) if (1 <= month <= 12 and day <= 28) else None"),
 "M26 today from python, not date":       (G, "    out = run_date(\"+%F\")", "    out = datetime.date.today().isoformat()"),
 "M27 no dates asked":                    (G, "MAX_DATES = 40", "MAX_DATES = 0"),
 "M28 the right weekday not named":       (G, "            out.append(f\"'{written}': {iso} is a {right} (date -d {iso} +%A); write '{fix} {rest}'\")", "            out.append(f\"'{written}': {iso} is another day; write '{fix} {rest}'\")"),
 "M29 wrapper: any rc 2 blocks":          (W, '[ "$rc" -eq 2 ] && [[ "$ERR" == "DREAMTEAM WEEKDAY-DATE GUARD"* ]]', '[ "$rc" -eq 2 ]'),
 "M30 wrapper: failure is silent":        (W, 'echo "dreamteam weekday-date guard could not run (rc $rc; 124 is its 3 s timeout): this call\'s weekday+date pairs were not checked" >&2\n', ''),
 "M31 wrapper: fails closed":             (W, "were not checked\" >&2\nexit 0", "were not checked\" >&2\nexit 2"),
 "M32 wrapper: block message dropped":    (W, 'then printf \'%s\\n\' "$ERR" >&2; exit 2; fi', 'then exit 2; fi'),
 "M33 wiring: timeout in ms":             (H, '/scripts/weekday-date-guard.sh\\"",\n            "timeout": 5', '/scripts/weekday-date-guard.sh\\"",\n            "timeout": 5000'),
 "M34 wiring: on another matcher":        (H, '"matcher": "Bash",\n        "hooks": [\n          {\n            "type": "command",\n            "command": "bash \\"${CLAUDE_PLUGIN_ROOT}/scripts/weekday-date-guard.sh', '"matcher": "Read",\n        "hooks": [\n          {\n            "type": "command",\n            "command": "bash \\"${CLAUDE_PLUGIN_ROOT}/scripts/weekday-date-guard.sh'),
 "M35 wiring: guard not named":           (H, '/scripts/weekday-date-guard.sh\\"",', '/scripts/weekday-date-guard-x.sh\\"",'),
 "M36 wiring: also on PostToolUse":       (H, '"PostToolUse": [\n', '"PostToolUse": [\n      {"matcher": "Bash", "hooks": [{"type": "command", "command": "bash scripts/weekday-date-guard.sh", "timeout": 5}]},\n'),
}
if sys.argv[1] == "--list":
    print("\n".join(M)); sys.exit(0)
root, name = pathlib.Path(sys.argv[1]), sys.argv[2]
f, old, new = M[name]
p = root / f
s = p.read_text()
if s.count(old) != 1:
    print(f"count {s.count(old)}"); sys.exit(3)
p.write_text(s.replace(old, new))
PY

mk() {
  rm -rf "$WORK/t"; mkdir -p "$WORK/t/scripts/lib" "$WORK/t/tests"
  cp "$ROOT/scripts/weekday-date-guard.sh" "$ROOT/scripts/weekday-date-guard.py" "$WORK/t/scripts/"
  cp "$ROOT/scripts/lib/config_merge.py" "$WORK/t/scripts/lib/"
  cp "$ROOT/tests/test-weekday-date-guard.sh" "$WORK/t/tests/"
  mkdir -p "$WORK/t/hooks"; cp "$ROOT/hooks/hooks.json" "$WORK/t/hooks/"
}
suite() { OUT="$(timeout 120 bash "$WORK/t/tests/test-weekday-date-guard.sh" </dev/null 2>&1)"; RC=$?; }

mk; suite
if [ "$RC" -ne 0 ]; then echo "BASELINE: FAILED (rc $RC); no mutant can be judged"; printf '%s\n' "$OUT" | grep FAIL | head; exit 2; fi
echo "BASELINE: $(printf '%s\n' "$OUT" | tail -n 1)"
red=0 problems=0 n=0
while IFS= read -r name; do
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
