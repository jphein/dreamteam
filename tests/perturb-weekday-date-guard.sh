#!/usr/bin/env bash
# Mutation run for scripts/weekday-date-guard.{sh,py} against tests/test-weekday-date-guard.sh. By hand, not under run.sh.
# Each mutant is applied to a COPY of the guard, its config reader, hooks/hooks.json, the suite and this runner in a temp
# tree (never the real files). An unmutated BASELINE runs first and must pass. A mutant is RED only when the suite exits
# 1 with at least one FAIL line; NOT APPLIED (its text is not found exactly once), SURVIVED (rc 0) and BROKEN (anything
# else) are problems.
# The temp tree is checked before anything is written: a failed mkdir or mktemp stops the run (rc 2), so an empty WORK
# can never turn "$WORK/t" into "/t". The suite runs everything down to the "end of temp setup" line alone, with a TMPDIR
# that does not exist, to pin that.
set -uo pipefail
unset CLAUDE_PLUGIN_ROOT
export PYTHONDONTWRITEBYTECODE=1 PYTHONPYCACHEPREFIX=/dev/null/pyc
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ROOT="$(cd "$HERE/.." && pwd)"
die() { echo "weekday-date-guard perturb: $1; nothing was run" >&2; exit 2; }
if [ -n "${TMPDIR:-}" ]; then BASE="$TMPDIR"
else [ -n "${HOME:-}" ] || die "no TMPDIR and no HOME"; BASE="$HOME/.cache"; mkdir -p -- "$BASE" 2>/dev/null || die "cannot create $BASE"; fi
WORK="$(mktemp -d "$BASE/wdg-perturb.XXXXXX" 2>/dev/null)" || WORK=""
[ -n "$WORK" ] && [ -d "$WORK" ] || die "no temp dir under $BASE"
trap 'rm -rf -- "$WORK"' EXIT
# end of temp setup

cat > "$WORK/apply.py" <<'PY'
import pathlib, sys
G, W, T = "scripts/weekday-date-guard.py", "scripts/weekday-date-guard.sh", "tests/test-weekday-date-guard.sh"
H, P = "hooks/hooks.json", "tests/perturb-weekday-date-guard.sh"
STAMPG = '{\n        "matcher": "Bash|Read",\n        "hooks": [\n          {\n            "type": "command",\n            "command": "bash \\"${CLAUDE_PLUGIN_ROOT}/scripts/stamp-guard.sh\\"",\n            "timeout": 6\n          }\n        ]\n      }'
WDG = '{\n        "matcher": "Bash",\n        "hooks": [\n          {\n            "type": "command",\n            "command": "bash \\"${CLAUDE_PLUGIN_ROOT}/scripts/weekday-date-guard.sh\\"",\n            "timeout": 5\n          }\n        ]\n      }'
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
 "M14 explicit year ignored":             (G, "            y = int(year)", "            y = resolve_year(month, day, today(deadline))"),
 "M15 agree means block":                 (G, "        elif got_n != want:", "        elif got_n == want:"),
 "M16 no-such-day passes":                (G, "            out.append(f\"'{written}': date -d cannot read {iso} (no such day)\")", "            pass"),
 "M17 fix always the long name":          (G, "            fix = right if len(name) > 3 else right[:3]", "            fix = right"),
 "M18 bypass anywhere in the text":       (G, "    if BYPASS.match(cmd):", "    if 'WEEKDAY_DATE_OK=1' in cmd:"),
 "M19 bypass not logged":                 (G, "        log(\"BYPASS \" + \" | \".join(found))\n", ""),
 "M20 warn mode blocks":                  (G, "    if md == \"warn\":", "    if md == \"warnx\":"),
 "M21 off mode ignored":                  (G, "    if md == \"off\":\n        return 0\n", ""),
 "M22 missing config means off":          (G, "    return m if m in (\"warn\", \"off\") else \"enforce\"", "    return m if m in (\"warn\", \"enforce\") else \"off\""),
 "M23 every tool checked":                (G, "    if payload.get(\"tool_name\") != \"Bash\":\n        return 0\n", ""),
 "M24 only the text after the verb":      (G, "        found, skipped = findings(cmd)", "        found, skipped = findings(cmd[TRIGGER.search(cmd).end():])"),
 "M25 weekday from python, not date -d":  (G, "    rc, out = run_date(deadline, \"-d\", iso, \"+%u\")", "    rc, out = 0, str(datetime.date(y, month, day).isoweekday())"),
 "M26 today from python, not date":       (G, "    rc, out = run_date(deadline, \"+%F\")", "    rc, out = 0, datetime.date.today().isoformat()"),
 "M27 no dates asked":                    (G, "MAX_DATES = 40", "MAX_DATES = 0"),
 "M28 the right weekday not named":       (G, "            out.append(f\"'{written}': {iso} is a {right} (date -d {iso} +%A); write '{fix} {rest}'\")", "            out.append(f\"'{written}': {iso} is another day; write '{fix} {rest}'\")"),
 "M29 wrapper: any rc 2 blocks":          (W, '[ "$rc" -eq 2 ] && [[ "$ERR" == "DREAMTEAM WEEKDAY-DATE GUARD"* ]]', '[ "$rc" -eq 2 ]'),
 "M30 wrapper: failure is silent":        (W, 'echo "dreamteam weekday-date guard could not run (rc $rc; 124 or 137 is its 2 s timeout): this call\'s weekday+date pairs were not checked" >&2\n', ''),
 "M31 wrapper: fails closed":             (W, "were not checked\" >&2\nexit 0", "were not checked\" >&2\nexit 2"),
 "M32 wrapper: block message dropped":    (W, 'then printf \'%s\\n\' "$ERR" >&2; exit 2; fi', 'then exit 2; fi'),
 "M33 wiring: timeout in ms":             (H, '/scripts/weekday-date-guard.sh\\"",\n            "timeout": 5', '/scripts/weekday-date-guard.sh\\"",\n            "timeout": 5000'),
 "M34 wiring: on another matcher":        (H, '"matcher": "Bash",\n        "hooks": [\n          {\n            "type": "command",\n            "command": "bash \\"${CLAUDE_PLUGIN_ROOT}/scripts/weekday-date-guard.sh', '"matcher": "Read",\n        "hooks": [\n          {\n            "type": "command",\n            "command": "bash \\"${CLAUDE_PLUGIN_ROOT}/scripts/weekday-date-guard.sh'),
 "M35 wiring: guard not named":           (H, '/scripts/weekday-date-guard.sh\\"",', '/scripts/weekday-date-guard-x.sh\\"",'),
 "M36 wiring: also on PostToolUse":       (H, '"PostToolUse": [\n', '"PostToolUse": [\n      {"matcher": "Bash", "hooks": [{"type": "command", "command": "bash scripts/weekday-date-guard.sh", "timeout": 5}]},\n'),
 # round 1 of the cross-model review: one or more per finding
 "M37 any date failure is no such day":   (G, "    if rc == 1 and not real_day(y, month, day):", "    if rc != 0:"),
 "M38 a refusal of a real day blocks":    (G, "    if rc == 1 and not real_day(y, month, day):", "    if rc == 1:"),
 "M39 a timed-out date's group lives on": (G, "            os.killpg(p.pid, signal.SIGKILL)", "            p.kill()"),
 "M40 no today means a silent pass":      (G, "    raise HelperFailed(\"date +%F gave no date\")", "    return None"),
 "M41 no date budget":                    (G, "DATE_BUDGET = 1.5", "DATE_BUDGET = 30.0"),
 "M42 wrapper: the old 3 s + 1 s limits": (W, "timeout -k 0.5 2 python3", "timeout -k 1 3 python3"),
 "M43 suite: temp dir not checked":       (T, '[ -n "$TMP" ] && [ -d "$TMP" ] || die "no temp dir under $BASE"', 'true'),
 "M44 runner: temp dir not checked":      (P, '[ -n "$WO' 'RK" ] && [ -d "$WO' 'RK" ] || die "no temp dir under $BASE"', 'true'),
 "M45 weekday case-sensitive again":      (G, r'(?![\w/-]|[.:]\w)", re.IGNORECASE)', r'(?![\w/-]|[.:]\w)")'),
 "M46 weekday lookup not normalised":     (G, "        want = LOOKUP[name.lower()]", "        want = DAYS.get(name) or SHORT.get(name)"),
 "M47 any non-digit ends the date":       (G, r"(?![\w/-]|[.:]\w)", r"(?![\d])"),
 "M48 a dot or colon always ends it":     (G, r"|[.:]\w)", r")"),
 "M49 cap 41":                            (G, "MAX_DATES = 40", "MAX_DATES = 41"),
 "M50 a repeated date asked again":       (G, "        if iso not in asked:\n", "        if True:\n"),
 "M51 the cap counts pairs":              (G, "        if iso not in asked:\n", "        if sum(1 for _ in PAIR.finditer(text[:m.start()])) >= MAX_DATES:\n            return out, 1\n        if iso not in asked:\n"),
 "M52 the cap note dropped":              (G, "        if skipped:\n", "        if False:\n"),
 "M53 malformed payload is silent":       (G, "        return cannot(\"unreadable payload\")", "        return 0"),
 "M54 wiring: type prompt":               (H, '"type": "command",\n            "command": "bash \\"${CLAUDE_PLUGIN_ROOT}/scripts/weekday-date-guard.sh', '"type": "prompt",\n            "command": "bash \\"${CLAUDE_PLUGIN_ROOT}/scripts/weekday-date-guard.sh'),
 "M55 wiring: the command only echoes":   (H, '"command": "bash \\"${CLAUDE_PLUGIN_ROOT}/scripts/weekday-date-guard.sh\\"",', '"command": "echo scripts/weekday-date-guard.sh",'),
 "M56 wiring: before stamp-guard":        (H, STAMPG + ",\n      " + WDG, WDG + ",\n      " + STAMPG),
 "M57 wiring: registered twice":          (H, '    "PreToolUse": [\n', '    "PreToolUse": [\n      {"matcher": "Bash", "hooks": [{"type": "command", "command": "bash \\"${CLAUDE_PLUGIN_ROOT}/scripts/weekday-date-guard.sh\\"", "timeout": 5}]},\n'),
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
  rm -rf -- "$WORK/t"; mkdir -p -- "$WORK/t/scripts/lib" "$WORK/t/tests" "$WORK/t/hooks" || die "cannot build $WORK/t"
  cp "$ROOT/scripts/weekday-date-guard.sh" "$ROOT/scripts/weekday-date-guard.py" "$WORK/t/scripts/"
  cp "$ROOT/scripts/lib/config_merge.py" "$WORK/t/scripts/lib/"
  cp "$ROOT/tests/test-weekday-date-guard.sh" "$ROOT/tests/perturb-weekday-date-guard.sh" "$WORK/t/tests/"
  cp "$ROOT/hooks/hooks.json" "$WORK/t/hooks/"
}
suite() { OUT="$(timeout 180 bash "$WORK/t/tests/test-weekday-date-guard.sh" </dev/null 2>&1)"; RC=$?; }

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
